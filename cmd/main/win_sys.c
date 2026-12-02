// Windows 平台桥：为 start/stop/status 提供真实进程语义
// - mw_exe_path：当前可执行文件绝对路径（UTF-8，兼容中文路径）
// - mw_getpid：当前进程 PID
// - mw_pid_alive：进程是否存活
// - mw_pid_kill：终止进程（TerminateProcess）
// - mw_stdout_unbuffered：stdout 无缓冲（P3-FIX）
#include <moonbit.h>
#include <windows.h>
#include <stdio.h>

// stdout 设为无缓冲。
// 背景：daemon（run 孤儿进程）的 stdout 重定向到 .mcp-watch.log 后走 C
// stdio 全缓冲（4KB），长驻进程不退出 → 日志长期停留在缓冲区不可见，
// 生命周期事件（product.created / expired / destroyed）无法作为 e2e 断言
// 证据源。无缓冲后每条 println 立即落盘（daemon 日志量级小，无性能负担）。
void mw_stdout_unbuffered(void) {
    setvbuf(stdout, NULL, _IONBF, 0);
}

// 把 C 字符串复制为 MoonBit 拥有的 Bytes
static moonbit_bytes_t utf8_to_bytes(const char* s, int32_t len) {
    moonbit_bytes_t out = moonbit_make_bytes(len, 0);
    if (len > 0) {
        memcpy(out, s, (size_t)len);
    }
    return out;
}

// 当前可执行文件路径（宽字符 API -> UTF-8）
moonbit_bytes_t mw_exe_path(void) {
    wchar_t wbuf[MAX_PATH * 2];
    DWORD n = GetModuleFileNameW(NULL, wbuf, (DWORD)(sizeof(wbuf) / sizeof(wchar_t)));
    if (n == 0) {
        return utf8_to_bytes("", 0);
    }
    char ubuf[MAX_PATH * 8];
    int m = WideCharToMultiByte(CP_UTF8, 0, wbuf, (int)n, ubuf, (int)sizeof(ubuf), NULL, NULL);
    if (m <= 0) {
        return utf8_to_bytes("", 0);
    }
    return utf8_to_bytes(ubuf, (int32_t)m);
}

// 当前进程 PID
int32_t mw_getpid(void) {
    return (int32_t)GetCurrentProcessId();
}

// PID 是否存活（存活返回 1，否则 0）
int32_t mw_pid_alive(int32_t pid) {
    if (pid <= 0) {
        return 0;
    }
    HANDLE h = OpenProcess(SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, FALSE, (DWORD)pid);
    if (h == NULL) {
        return 0;
    }
    DWORD w = WaitForSingleObject(h, 0);
    CloseHandle(h);
    return w == WAIT_TIMEOUT ? 1 : 0;
}

// OPS-02：读取指定 PID 的进程镜像路径（UTF-8）。
// 用于守护身份校验——PID 被复用时，若镜像路径 != 当前 exe，则不得视为
// 本项目的守护（否则 start 永久拒绝拉起、stop 误杀无关进程）。
// 读不到 / 无权限时返回空串（调用方据此拒绝操作，fail-closed）。
moonbit_bytes_t mw_pid_image_path(int32_t pid) {
    if (pid <= 0) {
        return utf8_to_bytes("", 0);
    }
    HANDLE h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, (DWORD)pid);
    if (h == NULL) {
        return utf8_to_bytes("", 0);
    }
    wchar_t wbuf[MAX_PATH * 2];
    DWORD len = (DWORD)(sizeof(wbuf) / sizeof(wchar_t));
    BOOL ok = QueryFullProcessImageNameW(h, 0, wbuf, &len);
    CloseHandle(h);
    if (!ok || len == 0) {
        return utf8_to_bytes("", 0);
    }
    char ubuf[MAX_PATH * 8];
    int m = WideCharToMultiByte(CP_UTF8, 0, wbuf, (int)len, ubuf, (int)sizeof(ubuf), NULL, NULL);
    if (m <= 0) {
        return utf8_to_bytes("", 0);
    }
    return utf8_to_bytes(ubuf, (int32_t)m);
}

// ---------------------------------------------------------------------------
// OPS-06：二进制文件拷贝（rebuild 子命令备份旧索引库用——fs_read_text 是
// 文本语义，会破坏 SQLite 二进制库）。逐块拷贝，成功返回 1，失败 0。
int32_t mw_copy_file(moonbit_bytes_t src, moonbit_bytes_t dst) {
  if (!src || !dst) return 0;
  int32_t src_len = Moonbit_array_length(src);
  int32_t dst_len = Moonbit_array_length(dst);
  if (src_len <= 0 || dst_len <= 0) return 0;
  char src_buf[1024];
  char dst_buf[1024];
  if (src_len >= 1000 || dst_len >= 1000) return 0;
  memcpy(src_buf, (const char *)src, (size_t)src_len);
  src_buf[src_len] = '\0';
  memcpy(dst_buf, (const char *)dst, (size_t)dst_len);
  dst_buf[dst_len] = '\0';
  FILE *in = fopen(src_buf, "rb");
  if (!in) return 0;
  FILE *out = fopen(dst_buf, "wb");
  if (!out) {
    fclose(in);
    return 0;
  }
  char chunk[65536];
  size_t n;
  int32_t ok = 1;
  while ((n = fread(chunk, 1, sizeof(chunk), in)) > 0) {
    if (fwrite(chunk, 1, n, out) != n) {
      ok = 0;
      break;
    }
  }
  if (ferror(in)) ok = 0;
  fclose(in);
  if (fclose(out) != 0) ok = 0;
  return ok;
}

// ---------------------------------------------------------------------------
// CODE-01：真 O_APPEND 追加写（test-mode results.jsonl 每条一次追加，
// 原读-改-写实现累计 O(N²) 字节；fopen "ab" 直写消除平方放大）
// 按 RX-MBT fs stub 同款模式：moonbit_bytes_t + Moonbit_array_length，
// borrow 语义下 bytes 在调用期间有效，C 侧不持有引用。
// 成功返回 1，失败 0。
int32_t mw_append_file(moonbit_bytes_t path, moonbit_bytes_t content) {
  if (!path || !content) return 0;
  int32_t path_len = Moonbit_array_length(path);
  int32_t content_len = Moonbit_array_length(content);
  if (path_len <= 0 || content_len < 0) return 0;
  char path_buf[1024];
  if (path_len >= 1000) return 0;
  memcpy(path_buf, (const char *)path, (size_t)path_len);
  path_buf[path_len] = '\0';
  FILE *f = fopen(path_buf, "ab");
  if (!f) return 0;
  size_t n = (size_t)content_len;
  if (n > 0 && fwrite((const void *)content, 1, n, f) != n) {
    fclose(f);
    return 0;
  }
  fclose(f);
  return 1;
}

// 终止 PID（成功返回 1，失败 0）
int32_t mw_pid_kill(int32_t pid) {
    if (pid <= 0) {
        return 0;
    }
    HANDLE h = OpenProcess(PROCESS_TERMINATE, FALSE, (DWORD)pid);
    if (h == NULL) {
        return 0;
    }
    BOOL ok = TerminateProcess(h, 0);
    CloseHandle(h);
    return ok ? 1 : 0;
}
