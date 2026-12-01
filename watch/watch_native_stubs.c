// ============================================================================
// watch_native_stubs.c —— mcp-watcher 自建 Windows 目录监听（A 组优化核心）
//
// 为什么不用 rx 的 monitor stub：
//   实测（E:\IDEProjects\AI，67 万节点）同一进程在「不启动监听」时 CPU 0%，
//   启动监听后单一线程稳定 70%~100%。rx 的 stub 有两个对本项目是负担的默认：
//     ① 订阅 FILE_NOTIFY_CHANGE_LAST_WRITE | SIZE —— 任何一次文件写入都产生
//        内核通知。索引库自身的 WAL 写、日志写、编译器产物写因此形成
//        「写库 → 通知 → 处理 → 再写库」的自激洪流，这才是 CPU 的真实来源，
//        而不是拉取循环的空转（拉取循环实测每轮 200ms 阻塞休眠）。
//     ② 过滤只能在 MoonBit 侧做，事件必须先穿过内核队列 → 环形缓冲 → 解析
//        才可能被丢，洪峰期这条路径本身就是主要开销。
//
// 本 stub 的通用优化（不针对任何具体仓库/机器）：
//   ① 只在 C 侧订阅调用方要求的事件类别，默认仅「文件名 / 目录名变更」
//      （create / delete / rename），不订阅内容写入，写入洪流从内核侧直接消失；
//      调用方确实需要内容变动时可显式打开 MW_FLAG_WRITE。
//   ② exclude 前移到 C 侧：调用方传入换行分隔的小写子串模式，命中者在内核
//      通知解析完立即丢弃，不进环形缓冲、不产生 MoonBit 对象、不触发事务。
//   ③ 环形缓冲 1024 条（rx 版 256 条，大仓洪峰期丢事件严重）。
//   ④ 统计计数器 raw / dropped / pushed，供 --stat 与诊断使用。
//
// 事件编码（与 MoonBit 侧解析一致，保持兼容）：
//   每条 = kind(1) + path_len(4 大端) + path(UTF-8, 分隔符统一 '/')
//   kind: 1=Created 2=Modified 3=Deleted
// ============================================================================

#include <stdio.h>
#include <stdarg.h>
#include <moonbit.h>
#include <windows.h>
#include <string.h>
#include <stdlib.h>

#define MW_BUF_CAP 1024
#define MW_PATH_MAX 1024
#define MW_MAX_EXCLUDES 64
#define MW_EXCL_LEN 256

// 事件类别位（与 MoonBit 侧常量保持一致）
#define MW_FLAG_NAME 1        // 文件名变更（create/delete/rename）
#define MW_FLAG_DIR 2         // 目录名变更
#define MW_FLAG_WRITE 4       // 内容写入（会产生写入洪流，默认不订阅）
#define MW_FLAG_SIZE 8        // 大小变更（同上）

typedef struct {
  uint8_t kind;
  uint32_t len;
  char path[MW_PATH_MAX];
} mw_ev_t;

static mw_ev_t g_buf[MW_BUF_CAP];
static volatile int g_head = 0;
static volatile int g_tail = 0;

static CRITICAL_SECTION g_cs;
static int g_cs_ready = 0;
static HANDLE g_data_event = NULL;   // 有新事件时 SetEvent，供拉取方阻塞等待
static HANDLE g_stop_event = NULL;
static HANDLE g_started_event = NULL;
static HANDLE g_thread = NULL;
static HANDLE g_dir = NULL;
static volatile unsigned long g_thread_id = 0;   // 监听线程 id（诊断用）
static volatile unsigned int g_overflow = 0;     // 缓冲溢出/枚举失效次数（诊断用）

static char g_root[MW_PATH_MAX];
static wchar_t g_root_w[MW_PATH_MAX];
static int g_recursive = 1;
static DWORD g_filter_flags = MW_FLAG_NAME | MW_FLAG_DIR;

static char g_excludes[MW_MAX_EXCLUDES][MW_EXCL_LEN];
static int g_excl_n = 0;

// 诊断计数（跨 start 不清零，便于观察长周期行为）
static volatile long long g_raw = 0;
static volatile long long g_dropped = 0;
static volatile long long g_pushed = 0;
static volatile long long g_kind[4] = {0,0,0,0};
static ULONGLONG g_last_beat = 0;
static volatile long long g_poll_calls = 0;
static volatile long long g_wait_calls = 0;
static volatile long long g_wait_hits = 0;

// ---------------------------------------------------------------------------
// 小工具
// ---------------------------------------------------------------------------

/// 小写化并统一分隔符：src → dst（dst 容量 cap）
static void normalize_lower(const char *src, int len, char *dst, int cap) {
  int j = 0;
  for (int i = 0; i < len && j < cap - 1; i++) {
    char c = src[i];
    if (c == '\\') {
      c = '/';
    } else if (c >= 'A' && c <= 'Z') {
      c = (char)(c - 'A' + 'a');
    }
    dst[j++] = c;
  }
  dst[j] = '\0';
}

/// 是否命中任一 exclude 子串
static int is_excluded(const char *low) {
  for (int i = 0; i < g_excl_n; i++) {
    if (g_excludes[i][0] != '\0' && strstr(low, g_excludes[i]) != NULL) {
      return 1;
    }
  }
  return 0;
}

/// 入缓冲（满则丢最旧）
static void buf_push(uint8_t kind, const char *path, uint32_t len) {
  EnterCriticalSection(&g_cs);
  int next = (g_head + 1) % MW_BUF_CAP;
  if (next == g_tail) {
    g_tail = (g_tail + 1) % MW_BUF_CAP;
    g_dropped++;
  }
  g_buf[g_head].kind = kind;
  if (len >= MW_PATH_MAX) {
    len = MW_PATH_MAX - 1;
  }
  g_buf[g_head].len = len;
  memcpy(g_buf[g_head].path, path, len);
  g_buf[g_head].path[len] = '\0';
  g_head = next;
  g_pushed++;
  LeaveCriticalSection(&g_cs);
  if (g_data_event) {
    SetEvent(g_data_event);
  }
}

// ---------------------------------------------------------------------------
// 后台监听线程
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// 诊断：溢出 / 枚举失效时按需追加记录（MW_WATCH_DIAG 指向文件路径）
// ---------------------------------------------------------------------------
static void mw_diag_line(const char *fmt, ...) {
  const char *dp = getenv("MW_WATCH_DIAG");
  if (!dp || !*dp) return;
  FILE *f = fopen(dp, "ab");
  if (!f) return;
  va_list ap;
  va_start(ap, fmt);
  vfprintf(f, fmt, ap);
  va_end(ap);
  fputc('\n', f);
  fclose(f);
}

static void mw_diag_overflow(unsigned int n, DWORD err) {
  const char *dp = getenv("MW_WATCH_DIAG");
  if (!dp || !*dp) return;
  FILE *f = fopen(dp, "ab");
  if (!f) return;
  fprintf(f, "overflow #%u err=%lu\n", n, (unsigned long)err);
  fclose(f);
}

// MoonBit 侧诊断出口：把一行文本同步追加到 MW_WATCH_DIAG 文件
//（stdio 缓冲在进程被杀时会丢，诊断必须每条 fopen/append/fclose）
MOONBIT_FFI_EXPORT
void mw_diag_text(moonbit_bytes_t text) {
  if (!text) return;
  int len = (int)Moonbit_array_length(text);
  if (len <= 0) return;
  char tmp[MW_PATH_MAX];
  if (len >= MW_PATH_MAX) len = MW_PATH_MAX - 1;
  memcpy(tmp, text, len);
  tmp[len] = '\0';
  mw_diag_line("%s", tmp);
}

static DWORD WINAPI mw_watch_thread(LPVOID arg) {
  g_thread_id = (unsigned long)GetCurrentThreadId();
  mw_diag_line("start tid=%lu recursive=%d filter=0x%lx", g_thread_id, g_recursive, (unsigned long)g_filter_flags);
  int root_wlen = MultiByteToWideChar(CP_UTF8, 0, g_root, -1, NULL, 0);
  if (root_wlen <= 0 || root_wlen > MW_PATH_MAX) {
    if (g_started_event) SetEvent(g_started_event);
    return 1;
  }
  MultiByteToWideChar(CP_UTF8, 0, g_root, -1, g_root_w, root_wlen);

  HANDLE h = CreateFileW(
      g_root_w,
      FILE_LIST_DIRECTORY,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
      NULL, OPEN_EXISTING,
      FILE_FLAG_BACKUP_SEMANTICS,
      NULL);
  if (h == INVALID_HANDLE_VALUE) {
    if (g_started_event) SetEvent(g_started_event);
    return 2;
  }
  g_dir = h;
  if (g_started_event) SetEvent(g_started_event);

  // 根路径去掉尾部分隔符（用于拼接相对路径）
  int root_len = (int)strlen(g_root);
  while (root_len > 0 &&
      (g_root[root_len - 1] == '\\' || g_root[root_len - 1] == '/')) {
    root_len--;
  }

  static char raw[65536];
  char full[MW_PATH_MAX];
  char low[MW_PATH_MAX];
  wchar_t full_w[MW_PATH_MAX];

  while (1) {
    DWORD bytes = 0;
    BOOL ok = ReadDirectoryChangesW(
        h, raw, sizeof(raw),
        g_recursive ? TRUE : FALSE,
        g_filter_flags,
        &bytes, NULL, NULL);
    if (!ok || bytes == 0) {
      if (WaitForSingleObject(g_stop_event, 0) == WAIT_OBJECT_0) break;
      g_overflow++;
      mw_diag_overflow(g_overflow, GetLastError());
      Sleep(100);
      continue;
    }
    ULONGLONG now = GetTickCount64();
    if (now - g_last_beat >= 1000) {
      g_last_beat = now;
      mw_diag_line("beat tid=%lu raw=%lld dropped=%lld pushed=%lld overflow=%u poll=%lld wait=%lld whist=%lld k1=%lld k2=%lld k3=%lld k4=%lld",
                   g_thread_id, g_raw, g_dropped, g_pushed, g_overflow,
                   g_poll_calls, g_wait_calls, g_wait_hits, g_kind[0], g_kind[1], g_kind[2], g_kind[3]);
    }
    FILE_NOTIFY_INFORMATION *fi = (FILE_NOTIFY_INFORMATION *)raw;
    while (1) {
      DWORD action = fi->Action;
      // 只把 create / delete / rename 映射成索引事件；其余（如内容写入）丢弃，
      // 因为默认根本不订阅，这里只是防御
      uint8_t kind = 0;
      switch (action) {
        case FILE_ACTION_ADDED: kind = 1; break;
        case FILE_ACTION_REMOVED: kind = 3; break;
        case FILE_ACTION_RENAMED_OLD_NAME: kind = 3; break;
        case FILE_ACTION_RENAMED_NEW_NAME: kind = 1; break;
        case FILE_ACTION_MODIFIED: kind = 2; break;
        default: kind = 0; break;
      }
      g_raw++;
      if (kind != 0) {
        int fname_wlen = (int)(fi->FileNameLength / sizeof(WCHAR));
        int w = MultiByteToWideChar(CP_UTF8, 0, g_root, root_len,
            full_w, MW_PATH_MAX);
        if (w <= 0) w = 0;
        if (w + 1 + fname_wlen < MW_PATH_MAX) {
          full_w[w++] = L'\\';
          memcpy(full_w + w, fi->FileName, fname_wlen * sizeof(WCHAR));
          w += fname_wlen;
        }
        int n = WideCharToMultiByte(CP_UTF8, 0, full_w, w, full,
            MW_PATH_MAX - 1, NULL, NULL);
        if (n > 0) {
          full[n] = '\0';
          // 源头过滤：命中 exclude 直接丢弃，不进缓冲
          normalize_lower(full, n, low, sizeof(low));
          if (is_excluded(low)) {
            g_dropped++;
          } else {
            buf_push(kind, full, (uint32_t)n);
            if (kind <= 4) g_kind[kind - 1]++;
          }
        }
      }
      if (fi->NextEntryOffset == 0) break;
      fi = (FILE_NOTIFY_INFORMATION *)((char *)fi + fi->NextEntryOffset);
    }
  }

  if (g_dir) {
    CloseHandle(g_dir);
    g_dir = NULL;
  }
  return 0;
}

// ---------------------------------------------------------------------------
// FFI
// ---------------------------------------------------------------------------

///|
/// 启动监听。
/// root：UTF-8 绝对目录；recursive：1 递归；flags：MW_FLAG_* 位或；
/// excludes：换行分隔的小写子串模式（可空串），命中者在内核通知层丢弃。
/// 返回 0 成功。
MOONBIT_FFI_EXPORT
int32_t mw_watch_start(
    moonbit_bytes_t root,
    int32_t recursive,
    int32_t flags,
    moonbit_bytes_t excludes) {
  if (!g_cs_ready) {
    InitializeCriticalSection(&g_cs);
    g_cs_ready = 1;
  }
  if (!root) return -1;
  int root_len = (int)Moonbit_array_length(root);
  if (root_len <= 0 || root_len >= MW_PATH_MAX) return -2;
  memcpy(g_root, root, root_len);
  g_root[root_len] = '\0';
  g_recursive = recursive ? 1 : 0;

  // flags 映射：默认（0 或未给）用名称+目录变更
  if (flags <= 0) flags = MW_FLAG_NAME | MW_FLAG_DIR;
  DWORD f = 0;
  if (flags & MW_FLAG_NAME) f |= FILE_NOTIFY_CHANGE_FILE_NAME;
  if (flags & MW_FLAG_DIR) f |= FILE_NOTIFY_CHANGE_DIR_NAME;
  if (flags & MW_FLAG_WRITE) f |= FILE_NOTIFY_CHANGE_LAST_WRITE;
  if (flags & MW_FLAG_SIZE) f |= FILE_NOTIFY_CHANGE_SIZE;
  if (f == 0) f = FILE_NOTIFY_CHANGE_FILE_NAME | FILE_NOTIFY_CHANGE_DIR_NAME;
  g_filter_flags = f;

  // exclude 解析
  g_excl_n = 0;
  if (excludes) {
    int elen = (int)Moonbit_array_length(excludes);
    int s = 0;
    for (int i = 0; i <= elen && g_excl_n < MW_MAX_EXCLUDES; i++) {
      if (i == elen || excludes[i] == '\n') {
        int n = i - s;
        if (n > 0 && n < MW_EXCL_LEN) {
          memcpy(g_excludes[g_excl_n], excludes + s, n);
          g_excludes[g_excl_n][n] = '\0';
          g_excl_n++;
        }
        s = i + 1;
      }
    }
  }

  EnterCriticalSection(&g_cs);
  g_head = 0;
  g_tail = 0;
  LeaveCriticalSection(&g_cs);

  if (g_data_event) {
    CloseHandle(g_data_event);
    g_data_event = NULL;
  }
  g_data_event = CreateEvent(NULL, FALSE, FALSE, NULL);
  g_started_event = CreateEvent(NULL, TRUE, FALSE, NULL);
  g_stop_event = CreateEvent(NULL, TRUE, FALSE, NULL);
  if (!g_data_event || !g_started_event || !g_stop_event) return -3;

  g_thread = CreateThread(NULL, 0, mw_watch_thread, NULL, 0, NULL);
  if (!g_thread) return -4;
  WaitForSingleObject(g_started_event, 3000);
  return 0;
}

///|
/// 拉取事件（编码字节流）。返回字节数，0 表示无事件。
MOONBIT_FFI_EXPORT
int32_t mw_watch_poll(moonbit_bytes_t out, int32_t out_cap) {
  g_poll_calls++;
  if (!out || out_cap <= 0) return 0;
  int32_t pos = 0;
  EnterCriticalSection(&g_cs);
  while (g_tail != g_head) {
    mw_ev_t *ev = &g_buf[g_tail];
    int need = 1 + 4 + (int)ev->len;
    if (pos + need > out_cap) break;
    out[pos++] = (char)ev->kind;
    out[pos++] = (char)((ev->len >> 24) & 0xFF);
    out[pos++] = (char)((ev->len >> 16) & 0xFF);
    out[pos++] = (char)((ev->len >> 8) & 0xFF);
    out[pos++] = (char)(ev->len & 0xFF);
    memcpy(out + pos, ev->path, ev->len);
    pos += ev->len;
    g_tail = (g_tail + 1) % MW_BUF_CAP;
  }
  LeaveCriticalSection(&g_cs);
  return pos;
}

///|
/// 阻塞等待：缓冲有事件或被唤醒返回 1，超时返回 0。
MOONBIT_FFI_EXPORT
int32_t mw_watch_wait(int32_t timeout_ms) {
  g_wait_calls++;
  if (!g_cs_ready) return 0;
  EnterCriticalSection(&g_cs);
  int has = (g_tail != g_head);
  LeaveCriticalSection(&g_cs);
  if (has) { g_wait_hits++; return 1; }
  if (!g_data_event) {
    if (timeout_ms > 0) Sleep((DWORD)timeout_ms);
    return 0;
  }
  DWORD ms = (timeout_ms < 0) ? 0 : (DWORD)timeout_ms;
  return (WaitForSingleObject(g_data_event, ms) == WAIT_OBJECT_0) ? 1 : 0;
}

///|
/// 单调毫秒时钟（用于去抖到期判定）
MOONBIT_FFI_EXPORT
int64_t mw_watch_now_ms(void) {
  return (int64_t)GetTickCount64();
}

///|
/// 统计：高 32 位 raw（内核通知总数），低 32 位 dropped（被排除/溢出丢弃数）
MOONBIT_FFI_EXPORT
int64_t mw_watch_stats(void) {
  long long raw = g_raw;
  long long dropped = g_dropped;
  return (int64_t)(((raw & 0xFFFFFFFFLL) << 32) | (dropped & 0xFFFFFFFFLL));
}

///|
/// 停止监听
MOONBIT_FFI_EXPORT
void mw_watch_stop(void) {
  if (g_stop_event) {
    SetEvent(g_stop_event);
    if (g_thread) {
      WaitForSingleObject(g_thread, 3000);
      CloseHandle(g_thread);
      g_thread = NULL;
    }
    CloseHandle(g_stop_event);
    g_stop_event = NULL;
  }
  if (g_started_event) {
    CloseHandle(g_started_event);
    g_started_event = NULL;
  }
  if (g_data_event) {
    SetEvent(g_data_event);
    CloseHandle(g_data_event);
    g_data_event = NULL;
  }
  if (g_dir) {
    CloseHandle(g_dir);
    g_dir = NULL;
  }
  EnterCriticalSection(&g_cs);
  g_head = 0;
  g_tail = 0;
  LeaveCriticalSection(&g_cs);
}

///|
/// 监听线程 id（诊断用）
MOONBIT_FFI_EXPORT
uint32_t mw_watch_thread_id(void) {
  return (uint32_t)g_thread_id;
}

///|
/// 缓冲溢出 / 枚举失效次数（诊断用）
MOONBIT_FFI_EXPORT
uint32_t mw_watch_overflow(void) {
  return g_overflow;
}
