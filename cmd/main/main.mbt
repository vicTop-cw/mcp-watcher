// ============================================================================
// cmd/main · CLI 入口
//
// 子命令：
//   validate   校验 .mcp-watch.json 规则（语义校验 + 汇总）
//   start      启动守护进程（写 pidfile）
//   status     观测运行状态（pid / watch_id / 存活）
//   stop       终止守护进程并清理 pidfile（pid 存活校验，不误杀）
//   run        后台自治运行（守护进程主体）
//   reload     规则热重载（不停机）
//   search     工作区索引检索（native）
//   rebuild    索引全量重建（带 .bak 回滚点，OPS-06）
//   version    版本 + 构建时间一行输出（OPS-12）
//   help       打印完整用法
//
// run 支持 test-mode 参数（对齐 tests/harness/server_contract.md）：
//   --watch-dir <DIR>        被监听目录
//   --rules <FILE>           规则配置文件
//   --results <FILE.jsonl>   结果 JSONL 落盘
//   --ready <SENTINEL>       就绪哨兵文件
//   --stop-after <N>         触发 N 条后退出
//   --once                   前台运行一次，日志直出 stdout
//
// 四大支柱：后台常驻沉默自治 / 声明式规则系统 / 热重载 / 产物生命周期语义。
// ============================================================================

///|
/// 解析后的命令行参数
#derive(Eq, Debug)
pub(all) struct CliArgs {
  /// 子命令（validate / start / status / stop / run / reload / search / rebuild / version / help）
  command : String
  /// 规则配置文件路径
  rules : String
  /// 被监听目录
  watch_dir : String
  /// 结果 JSONL 路径
  results : String
  /// 就绪哨兵文件路径
  ready : String
  /// 触发多少条后停止（-1 = 不限）
  stop_after : Int64
  /// 去抖时长覆盖（-1 = 用配置值）
  debounce_ms : Int64
  /// 前台单次运行模式
  once : Bool
  // ── search 子命令参数（vector-index-design §6）──
  /// 检索关键词（FTS5 + path LIKE 兜底）
  keyword : String
  /// 节点类型过滤："file" / "dir" / "" 不限
  type_filter : String
  /// 扩展名过滤（小写不含点）
  ext_filter : String
  /// 最小 size（字节）
  min_size : Int64
  /// 最大 size（字节，0 = 不限）
  max_size : Int64
  /// mtime 下限（Unix 秒，0 = 不限）
  mtime_after : Int64
  /// mtime 上限（Unix 秒，0 = 不限）
  mtime_before : Int64
  /// 结果上限（默认 100）
  limit : Int32
  /// 输出格式："text" / "jsonl"
  format : String
  /// 显式索引库路径（缺省从配置读取）
  db : String
  /// 参数解析错误（fail-closed：数值旗标取值非法 / 缺取值）
  ///
  /// 旧实现用 `catch { _ => 原值 }` 把「取值写错」与「没写」一视同仁：
  /// `--limit abc` 静默按默认 100 条返回、`--min-size abc` 静默退化成
  /// 不过滤、`--mtime-after abc` 静默不限时间——退出码全是 0，与同批
  /// `--type` / `--format` / `--ext` 的 fail-closed 口径相反（BUG-18 同族）。
  /// 非空时 main 统一报错并退出 1，不再静默使用默认值。
  arg_errors : Array[String]
}

///|
pub extend CliArgs with Eq::{not_equal, equal}

///|
pub extend CliArgs with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// 构造 CLI 参数
pub fn CliArgs::new() -> CliArgs {
  {
    command: "help",
    rules: DEFAULT_RULES_FILE,
    watch_dir: "",
    results: "",
    ready: "",
    stop_after: NO_OVERRIDE,
    debounce_ms: NO_OVERRIDE,
    once: false,
    keyword: "",
    type_filter: "",
    ext_filter: "",
    min_size: 0L,
    max_size: 0L,
    mtime_after: 0L,
    mtime_before: 0L,
    limit: 100,
    format: "text",
    db: "",
    arg_errors: [],
  }
}

///|
/// 解析命令行参数
pub fn parse_args(argv : Array[String]) -> CliArgs {
  let out = CliArgs::new()
  // ⚠️ @env.args() 的布局随目标不同：native 的 args[0] 是**可执行文件路径**，
  // 子命令在 args[1]；js 的 args 是完整 process.argv（[node, 脚本, 子命令, ...]），
  // 子命令在 args[2]。兼容三种布局：扫描「首个已知子命令」，其后全部按旗标解析。
  // CODE-02：扫描限定在**前 3 个 token**——旧实现扫描整个 argv，旗标值恰好
  // 等于子命令名（如 `--rules run`、路径含独立 token "search"）会把该值
  // 误判为命令。子命令只可能出现在 args[0..2] 布局位。
  let known : Array[String] = [
    "validate", "run", "status", "stop", "start", "reload", "search", "rebuild",
    "version", "help",
  ]
  let start = Ref::Ref(-1)
  let mut cmd = "help"
  let scan_upto = if argv.length() < 3 { argv.length() } else { 3 }
  for i0 in 0..<scan_upto {
    if known.contains(argv[i0]) {
      start.val = i0
      cmd = argv[i0]
      break
    }
  }
  let command = cmd
  let mut rules = out.rules
  let mut watch_dir = out.watch_dir
  let mut results = out.results
  let mut ready = out.ready
  let mut stop_after = out.stop_after
  let mut debounce_ms = out.debounce_ms
  let mut once = false
  let mut keyword = out.keyword
  let mut type_filter = out.type_filter
  let mut ext_filter = out.ext_filter
  let mut min_size = out.min_size
  let mut max_size = out.max_size
  let mut mtime_after = out.mtime_after
  let mut mtime_before = out.mtime_before
  let mut limit = out.limit
  let mut format = out.format
  let mut db = out.db
  // fail-closed：数值旗标取值非法 / 缺取值一律记账，main 统一退出 1
  let arg_errors : Array[String] = []
  let i = Ref::Ref(start.val + 1)
  while i.val < argv.length() {
    let a = argv[i.val]
    if a == "--rules" && i.val + 1 < argv.length() {
      rules = argv[i.val + 1]
      i.val = i.val + 2
    } else if a == "--watch-dir" && i.val + 1 < argv.length() {
      watch_dir = argv[i.val + 1]
      i.val = i.val + 2
    } else if a == "--results" && i.val + 1 < argv.length() {
      results = argv[i.val + 1]
      i.val = i.val + 2
    } else if a == "--ready" && i.val + 1 < argv.length() {
      ready = argv[i.val + 1]
      i.val = i.val + 2
    } else if is_numeric_flag(a) {
      // 数值旗标统一入口：缺取值 / 取值非整数都记进 arg_errors（不被静默吞）
      if i.val + 1 >= argv.length() {
        arg_errors.push(a + " 缺少取值")
        i.val = i.val + 1
      } else {
        let v = argv[i.val + 1]
        if a == "--limit" {
          match parse_int32_flag(a, v) {
            Ok(n) => limit = n
            Err(m) => arg_errors.push(m)
          }
        } else {
          match parse_int64_flag(a, v) {
            Ok(n) =>
              if a == "--stop-after" {
                stop_after = n
              } else if a == "--debounce-ms" {
                debounce_ms = n
              } else if a == "--min-size" {
                min_size = n
              } else if a == "--max-size" {
                max_size = n
              } else if a == "--mtime-after" {
                mtime_after = n
              } else {
                mtime_before = n
              }
            Err(m) => arg_errors.push(m)
          }
        }
        i.val = i.val + 2
      }
    } else if a == "--once" {
      once = true
      i.val = i.val + 1
    } else if a == "--keyword" && i.val + 1 < argv.length() {
      keyword = argv[i.val + 1]
      i.val = i.val + 2
    } else if a == "--type" && i.val + 1 < argv.length() {
      type_filter = argv[i.val + 1]
      i.val = i.val + 2
    } else if a == "--ext" && i.val + 1 < argv.length() {
      ext_filter = argv[i.val + 1]
      i.val = i.val + 2
    } else if a == "--format" && i.val + 1 < argv.length() {
      format = argv[i.val + 1]
      i.val = i.val + 2
    } else if a == "--db" && i.val + 1 < argv.length() {
      db = argv[i.val + 1]
      i.val = i.val + 2
    } else if (command == "search" || command == "rebuild") &&
      !a.has_prefix("-") &&
      watch_dir == "" {
      // T0r167 F4：文档口径 `search <watch_dir>` 位置参数
      //（首个非旗标 token；--watch-dir 旗标口径向后兼容）
      // OPS-06：rebuild 同款位置参数口径
      watch_dir = a
      i.val = i.val + 1
    } else {
      i.val = i.val + 1
    }
  }
  {
    command,
    rules,
    watch_dir,
    results,
    ready,
    stop_after,
    debounce_ms,
    once,
    keyword,
    type_filter,
    ext_filter,
    min_size,
    max_size,
    mtime_after,
    mtime_before,
    limit,
    format,
    db,
    arg_errors,
  }
}

///|
/// 取值必须是整数的旗标（fail-closed 判定入口）
fn is_numeric_flag(a : String) -> Bool {
  a == "--stop-after" ||
  a == "--debounce-ms" ||
  a == "--min-size" ||
  a == "--max-size" ||
  a == "--mtime-after" ||
  a == "--mtime-before" ||
  a == "--limit"
}

///|
/// Int64 旗标取值解析（纯函数，便于回归锁）
///
/// 旧实现 `parse_int64(...) catch { _ => 原值 }`：`--mtime-after abc` 静默
/// 退回「不限时间」，`--min-size abc` 静默退回「不过滤」——参数写错却当成
/// 合法默认执行，退出码 0（与 `--type flie` 已修的 fail-open 同一类缺陷）。
fn parse_int64_flag(flag : String, v : String) -> Result[Int64, String] {
  match (Some(@string.parse_int64(v)) catch { _ => None }) {
    Some(n) => Ok(n)
    None => Err(flag + " 取值必须是整数，实际: '" + v + "'")
  }
}

///|
/// Int32 旗标取值解析（`--limit`；纯函数，便于回归锁）
fn parse_int32_flag(flag : String, v : String) -> Result[Int32, String] {
  match @util.parse_int(v) {
    Some(n) => Ok(n)
    None =>
      Err(
        flag +
        " 取值必须是整数（Int32 范围内），实际: '" +
        v +
        "'",
      )
  }
}

///|
/// 退出码
const EXIT_SUCCESS = 0

///|
const EXIT_FAILURE = 1

// ============================================================================
// 命名常量（硬编码收敛 · 2026-11-20 排查修复）
// ============================================================================

///|
/// 默认规则文件名（CliArgs 缺省值，与 config-schema.md 对齐）
const DEFAULT_RULES_FILE = ".mcp-watch.json"

///|
/// 默认 pidfile 文件名（pidfile_path 缺省值）
const DEFAULT_PIDFILE_NAME = ".mcp-watch.pid"

///|
/// 产物 TTL 追踪表文件名（JSONL，与 pidfile 同目录）
const DEFAULT_TRACKER_FILE_NAME = ".mcp-watch.ttl"

///|
/// TTL 到期清扫周期（毫秒；P3 生命周期闭环：追踪表内存态可能因重启丢失，
/// 故由独立后台任务按真实时间周期扫描 + 回收进回收站）
const TTL_SWEEP_INTERVAL_MS : Int64 = 10000L

///|
/// 热重载防抖保底窗口（毫秒；debounce_ms <= 0 时使用，
/// 编辑器保存突发合并窗口）
const RELOAD_WINDOW_MIN_MS : Int64 = 300L

///|
/// 真实时钟驱动间隔（毫秒；rx 时间算子依赖真实时钟被周期驱动）
const CLOCK_DRIVE_INTERVAL_MS : Int64 = 100L

///|
/// 日志落盘 / 内存轮转周期（毫秒；OBS-01：run_daemon 的 log/records 累加器
/// 此前只有写入无轮转，长驻守护随事件数线性吃内存直至 OOM；日志配置对
/// 守护实际无效。5s 周期把累积记录追加到 JSONL 并清空内存有界）。
const LOG_FLUSH_INTERVAL_MS : Int64 = 5000L

///|
/// 日志内存轮转硬上限（落盘失败时的兜底：超过即丢弃最旧，
/// 防止磁盘故障场景下内存无界增长）。
const LOG_BUFFER_CAP : Int32 = 1000

///|
/// 命令行「未覆盖」哨兵（-1 = 使用配置值 / 缺省值，而非 0）
const NO_OVERRIDE : Int64 = -1L

///|
/// 终止当前进程（native：C exit，保证 stop-after 后守护进程真正退出）
///
/// 为什么需要：rx 的 watch 订阅是同步阻塞的无限循环，dispose 只在订阅循环
/// 返回后才生效，无法从外部停止。test-mode 的 --stop-after 要真正结束进程，
/// 只能在结果落盘后调用进程级 exit。
///
/// wasm / js：无真实文件监控（rx monitor 在这两个目标不发内核事件），
/// 不会走到 stop-after 分支；这里提供 no-op stub 保证三目标可编译。
#cfg(target="native")
extern "C" fn exit_process(code : Int32) = "exit"

///|
#cfg(not(target="native"))
fn exit_process(code : Int32) -> Unit {
  let _ = code
  ()
}

///|
/// stdout 无缓冲（native：C setvbuf；P3-FIX——daemon 孤儿进程 stdout 重定向
/// 到 .mcp-watch.log 后走 stdio 全缓冲，长驻不退出导致日志不可见，生命周期
/// 事件无法作为 e2e 断言证据源。必须在任何输出前调用）
#cfg(target="native")
extern "C" fn mw_stdout_unbuffered() = "mw_stdout_unbuffered"

///|
#cfg(not(target="native"))
fn mw_stdout_unbuffered() -> Unit {
  ()
}

///|
/// 守护进程 pidfile 路径（相对于 watch_dir）
pub fn pidfile_path(watch_dir : String) -> String {
  if watch_dir == "" {
    DEFAULT_PIDFILE_NAME
  } else {
    watch_dir + "/" + DEFAULT_PIDFILE_NAME
  }
}

///|
/// 解析 pidfile 内容
#derive(Eq, Debug)
pub(all) struct PidInfo {
  /// 监控实例 id
  watch_id : String
  /// 进程 id
  pid : Int32
}

///|
pub extend PidInfo with Eq::{not_equal, equal}

///|
pub extend PidInfo with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// 解析 pidfile 内容
pub fn parse_pidfile(content : String) -> Result[PidInfo, String] {
  let mut watch_id = ""
  let mut pid = 0
  for line_view in content.split("\n") {
    let line = line_view.to_owned()
    let trimmed = line.trim()
    if trimmed == "" {
      continue
    }
    // 只按**第一个** '=' 切分：watch_id 由配置自报、校验层只要求非空，
    // 写侧 pidfile_content 原样拼接；若按全部 '=' 切分（旧实现要求
    // parts.length()==2），watch_id 含 '=' 时整行被静默忽略 →
    // 读回 Err「缺少 watch_id」→ status/stop/start 把一个真实运行的守护
    // 判成陈旧 pidfile。写入与解析必须对同一文法互逆。
    match trimmed.find("=") {
      Some(eq) => {
        let key = trimmed[0:eq].trim()
        let val = trimmed[eq + 1:trimmed.length()].trim()
        if key == "watch_id" {
          watch_id = val.to_owned()
        } else if key == "pid" {
          match @util.parse_int(val.to_owned()) {
            Some(p) => pid = p
            None => return Err("pidfile 中 pid 格式无效")
          }
        }
      }
      None => ()
    }
  }
  if watch_id == "" {
    return Err("pidfile 缺少 watch_id")
  }
  if pid == 0 {
    return Err("pidfile 缺少 pid")
  }
  Ok({ watch_id, pid, })
}

///|
/// 构造 pidfile 内容
pub fn pidfile_content(watch_id : String, pid : Int32) -> String {
  "watch_id=" + watch_id + "\npid=" + pid.to_string() + "\n"
}

///|
/// 产物 TTL 追踪表持久化路径（与 pidfile 同目录，JSONL 逐行）
pub fn tracker_file_path(watch_dir : String) -> String {
  if watch_dir == "" {
    DEFAULT_TRACKER_FILE_NAME
  } else {
    watch_dir + "/" + DEFAULT_TRACKER_FILE_NAME
  }
}

///|
/// 追踪表内容变化时才落盘（空表/无变化不写，避免 10s 周期写盘在
/// index 场景自激出 modify 事件）
fn persist_tracker_if_changed(
  tracker_ref : Ref[@action.ProductTracker],
  last_text : Ref[String],
  tracker_path : String,
) -> Unit {
  let text = tracker_ref.val.to_jsonl()
  if text != last_text.val {
    last_text.val = text
    match tracker_ref.val.save(tracker_path) {
      Ok(_) => ()
      Err(e) => println("  [lifecycle] 追踪表持久化失败：" + e)
    }
  }
}

///|
/// 守护进程主体（async）
///
/// test-mode 下把结果写 JSONL；非 test-mode 走标准输出。
pub async fn run_daemon(cfg : @config.Config, args : CliArgs) -> Unit {
  @rx.install_real_clock()
  // 守护进程自注册 pidfile：start 依赖它确认拉起结果，stop/status 依赖它
  // 判断进程真实存活（此前用时间戳占位，导致 stop 无法工作）。
  // OPS-04：**写入时机推迟到 watch 订阅挂载后**——此前在 run_daemon 开头即写，
  // 而 index 全量 walk（最长 30 分钟）发生在写 pidfile 之后、watch 挂载之前，
  // start 父进程等到 pidfile 即报"启动成功"，监控实际尚未挂接（窗口期事件
  // 全部丢失）。就绪语义 = watch 订阅已挂载（见 spawn_watch_task_multi 下方
  // 的 OPS-04 注册块）。定义提前：cleanup_self_state 全程可见。
  let self_pid = current_pid()
  let self_pidfile = if cfg.watch_dir == "" {
    ""
  } else {
    pidfile_path(cfg.watch_dir)
  }
  let bus : @rx.EventBus[@watch.FsEvent] = @rx.EventBus::new()
  let log : Ref[Array[String]] = Ref::Ref([])
  let records : Ref[Array[@scheduler.ExecRecord]] = Ref::Ref([])
  let policy = @action.build_policy(@scheduler.allowed_programs(cfg))
  // EP-01a：internal 动作上下文（reload_config 复用 CLI reload 通道；
  // paused 门控共享给 watch 订阅）；EP-01d：共享规则表（热切换）
  let rules_ref = Ref::Ref(cfg.rules)
  let state = @scheduler.WatcherState::new(
    args.rules,
    cfg.watch_id,
    cfg.watch_dir,
    rules_ref=Some(rules_ref),
  )
  let reg = @scheduler.build_internal_registry(state)
  // EP-02b：已挂账 id 集——热重载增量重挂的差集依据
  let attached_ids : Ref[Array[String]] = Ref::Ref([])
  // ARCH-05：订阅句柄账本（id → bus 订阅 ids / interval 订阅）+ 已挂 events
  // 快照（热重载时据此 diff：events 变更 → 注销重挂；移除 → 注销）
  let subscription_ids : Ref[Map[String, Array[Int32]]] = Ref::Ref(
    Map([], capacity=0),
  )
  let interval_subs : Ref[Map[String, Array[@rx.Subscription]]] = Ref::Ref(
    Map([], capacity=0),
  )
  let attached_events : Ref[Map[String, Array[String]]] = Ref::Ref(
    Map([], capacity=0),
  )
  // P3：产物生命周期——独立事件总线 + TTL 追踪表（JSONL 持久化，重启不丢）。
  // 规则动作成功后由 run_action 登记 TTL 并发 product.created；清扫任务按
  // 真实时间周期扫到期产物并移入回收站，发 product.destroyed。
  let lifecycle_bus = @action.new_lifecycle_bus()
  let tracker_path = tracker_file_path(cfg.watch_dir)
  let tracker_ref : Ref[@action.ProductTracker] = Ref::Ref(
    @action.ProductTracker::load(tracker_path),
  )
  // 追踪表上次落盘内容（内容变化才写盘，避免空转周期性自激 modify 事件）
  let last_tracker_text : Ref[String] = Ref::Ref("")
  let lifecycle_events : Ref[Array[@action.LifecycleEvent]] = Ref::Ref([])
  // 登记→即时落盘：run_action 先 register 后发 product.created（顺序契约），
  // 订阅回调据此在登记后立刻持久化——10s sweep 周期内宕机也不丢登记。
  let _ = lifecycle_bus.subscribe("product.created", fn(
    _ev : @rx.TriggerEvent[@action.LifecycleEvent],
  ) {
    persist_tracker_if_changed(tracker_ref, last_tracker_text, tracker_path)
  })
  // CAP-01：验收失败产物（product.invalid）接回收流。订阅回调只入队
  // （Bus 回调是同步上下文，trash 的 fs FFI 是 async），实际回收在清扫
  // 任务每轮处理——延迟上限 = 一个清扫周期（TTL_SWEEP_INTERVAL_MS），
  // 换取协作式调度安全。坏产物不进 TTL 追踪（无需等期），直接物理回收；
  // trash 失败打可诊断日志留账，不静默。
  let invalid_queue : Ref[Array[String]] = Ref::Ref([])
  let _ = lifecycle_bus.subscribe("product.invalid", fn(
    trigger : @rx.TriggerEvent[@action.LifecycleEvent],
  ) {
    invalid_queue.val.push(trigger.payload.path)
  })
  let n = @scheduler.attach_rules(
    cfg.rules,
    bus,
    policy,
    cfg.watch_dir,
    cfg.logging,
    log,
    records,
    watch_id=cfg.watch_id,
    registry=reg,
    rules_ref=Some(rules_ref),
    attached_ids=Some(attached_ids),
    subscription_ids=Some(subscription_ids),
    interval_subs=Some(interval_subs),
    tracked=tracker_ref,
    lifecycle_bus=Some(lifecycle_bus),
    lifecycle_events~,
  )
  // ARCH-05：首次挂订后记录每规则的 events 快照（热重载 diff 依据）
  for r in cfg.rules {
    attached_events.val.set(r.id, @scheduler.event_names_of(r))
  }
  println("  已注册订阅：" + n.to_string())

  // EP-01d：rules_file 变更 → 防抖 → internal reload_config 热重载。
  // 防抖窗口 = 配置 debounce_ms；为 0 时取 300ms 保底防抖（编辑器保存
  // 突发必须合并，防每事件一次 reload）
  let reload_window = if cfg.debounce_ms > 0 {
    cfg.debounce_ms.to_int64()
  } else {
    RELOAD_WINDOW_MIN_MS
  }
  // EP-02b + ARCH-05：热切换成功后完整 diff 重挂——
  //   移除的 id     → unregister bus 订阅 + dispose interval 订阅 + 清账
  //   events 变更   → 同上注销旧形状后按新 events 重挂（旧实现静默失灵：
  //                   events 从 create 改 modify 时旧订阅仍在、新订阅从未挂）
  //   新增的 id     → attach 新订阅（既有行为）
  // 既有 id 的 condition/actions 修改由 live 分派覆盖，无需重挂
  let reattach = fn(new_rules : Array[@config.Rule]) -> Unit {
    let new_ids : Array[String] = []
    for r in new_rules {
      new_ids.push(r.id)
    }
    // ① 移除 + events 变更的 id：注销旧订阅、清账
    let stale : Array[String] = []
    for id in attached_ids.val {
      let removed = !new_ids.contains(id)
      let reshaped = match
        (
          attached_events.val.get(id),
          new_rules.iter().find_first(fn(r : @config.Rule) { r.id == id }),
        ) {
        _ if removed => false
        (Some(old_ev), Some(r)) => {
          let new_ev = @scheduler.event_names_of(r)
          // 集合比较（顺序无关）：长度不同或任一旧事件不在新集中即视为变更
          old_ev.length() != new_ev.length() ||
          old_ev.iter().any(fn(e : String) { !new_ev.contains(e) })
        }
        _ => false
      }
      if removed || reshaped {
        stale.push(id)
        match subscription_ids.val.get(id) {
          Some(ids) =>
            for sid in ids {
              let _ = bus.registry.unregister(sid)
            }
          None => ()
        }
        match interval_subs.val.get(id) {
          Some(subs) =>
            for s in subs {
              s.dispose()
            }
          None => ()
        }
        subscription_ids.val.set(id, [])
        interval_subs.val.set(id, [])
      }
    }
    for id in stale {
      let keep = attached_ids.val.filter(fn(x : String) { x != id })
      attached_ids.val = keep
      let _ = attached_events.val.remove(id)
    }
    // ② 新增 / events 变更的规则：按新形状挂订
    let fresh : Array[@config.Rule] = []
    for r in new_rules {
      if !attached_ids.val.contains(r.id) || stale.contains(r.id) {
        fresh.push(r)
      }
    }
    if fresh.length() > 0 {
      let _ = @scheduler.attach_rules(
        fresh,
        bus,
        policy,
        cfg.watch_dir,
        cfg.logging,
        log,
        records,
        watch_id=cfg.watch_id,
        registry=reg,
        rules_ref=Some(rules_ref),
        attached_ids=Some(attached_ids),
        subscription_ids=Some(subscription_ids),
        interval_subs=Some(interval_subs),
        tracked=tracker_ref,
        lifecycle_bus=Some(lifecycle_bus),
        lifecycle_events~,
      )
      for r in fresh {
        attached_events.val.set(r.id, @scheduler.event_names_of(r))
      }
      println(
        "[reload] 重挂规则订阅：" +
        fresh.length().to_string() +
        " 条（免重启生效）",
      )
    }
  }
  let nrl = @scheduler.attach_rules_file_reload(
    bus,
    state,
    reg,
    reload_window,
    log,
    on_rules_swapped=Some(reattach),
  )
  println("  rules_file 热重载订阅：" + nrl.to_string())

  // OPS-04：pidfile 就绪注册——**提前到 index 全量 walk 之前**。
  // 原设计在 watch 订阅挂载后写 pidfile，但全量 walk（最长 30 分钟）发生在
  // 写 pidfile 之前，start 父进程 5 秒等待窗口内 pidfile 迟迟不出现 → 超时
  // 报"未完成启动登记"。改为先写 pidfile（start 及时登记），walk 与 watch
  // 订阅在后台进行——start 报"启动成功"时守护已在运行，walk 完成前事件由
  // watch 订阅兜底（事件先入 bus，索引补扫后 catch-up）。
  if self_pidfile != "" {
    match write_file(self_pidfile, pidfile_content(cfg.watch_id, self_pid)) {
      Ok(_) =>
        println(
          "  pidfile  ：" +
          self_pidfile +
          "（pid=" +
          self_pid.to_string() +
          "）",
        )
      Err(e) => println("  ⚠ pidfile 写入失败：" + e)
    }
  }

  // ═══ index 索引（vector-index-design §5）：P0 阶段可选能力 ═══
  // 启动顺序（§5.2 防丢事件）：先全量 walk 建库（含断点/增量校验），
  // 完成后再订阅事件流做增量 upsert/delete；建库失败 → 旁路降级，不
  // 影响既有规则行为（缺省 index.enabled=false，等价现状）。
  let index_handle : Ref[@index.IndexHandle?] = Ref::Ref(None)
  // A 组优化：批量索引器（tick 内事件合并单事务）+ 事件源头过滤器
  // （exclude / 防自噬前移到 watch 层，避免无关事件穿过整条管线）
  let index_batcher : Ref[@index.BatchIndex?] = Ref::Ref(None)
  let source_filter : Ref[@watch.SourceFilter] = Ref::Ref(
    @watch.SourceFilter::inactive(),
  )
  if cfg.index.enabled {
    match @index.open_index(cfg.watch_dir, cfg.index, false) {
      Err(e) =>
        println(
          "  [index] 建库失败（旁路降级，不影响规则监控）：" +
          e,
        )
      Ok(h) => {
        index_handle.val = Some(h)
        let sf = @watch.SourceFilter::new(
          db_path=h.db_path,
          excludes=cfg.index.exclude,
        )
        // ARCH-04：索引语义排除移入 batcher 入口（watch 层只保留防自噬），
        // 用户规则从此可订阅 index.exclude 命中的路径
        index_batcher.val = Some(
          @index.BatchIndex::with_filter(h, filter=sf, max_batch=512),
        )
        source_filter.val = sf
        for l in @index.status_lines(h) {
          println("  " + l)
        }
        // OPS-05：停机水位补扫——上次心跳（meta.heartbeat，Unix 秒）距今超过
        // 两个心跳周期，说明停机期间有变更未被事件覆盖；按 mtime>水位增量
        // 补扫（新增/修改；删除事件不可恢复，由下次显式重建收口）。补扫在
        // watch 挂载前同步执行：期间 pidfile 尚未登记，start 会如实等待。
        let hb = @index.get_meta(h.db, "heartbeat")
        match hb {
          Some(v) =>
            match (Some(@string.parse_int64(v)) catch { _ => None }) {
              Some(hb_sec) => {
                let now_sec = @rx.real_now() / 1000L
                if now_sec - hb_sec > 120L {
                  println(
                    "  [index] 检测到停机窗口（心跳距今 " +
                    (now_sec - hb_sec).to_string() +
                    "s），执行增量补扫…",
                  )
                  let r = @index.incremental_rescan(
                    h.db,
                    cfg.watch_dir,
                    cfg.index,
                    h.db_path,
                    hb_sec,
                  )
                  println(
                    "  [index] 补扫完成：目录 " +
                    r.dirs.to_string() +
                    "、文件 " +
                    r.files.to_string() +
                    " 节点已同步",
                  )
                }
              }
              None => ()
            }
          None => ()
        }
        // 建库完成后再挂增量订阅，防丢事件（§5.2）
        let _ = bus.subscribe("*.*", fn(ev : @rx.TriggerEvent[@watch.FsEvent]) {
          match index_batcher.val {
            None => ()
            Some(b) => b.push(ev.payload)
          }
        })
        println("  [index] 事件增量订阅已挂载（批量事务模式）")
      }
    }
  }

  // 创建就绪哨兵文件（test-mode）
  if args.ready != "" {
    match write_file(args.ready, "") {
      Ok(_) => println("  就绪哨兵已创建：" + args.ready)
      Err(e) => println("  创建就绪哨兵失败：" + e)
    }
  }

  let count = Ref::Ref(0L)
  // 事件落盘（test-mode）：规则订阅先注册，故本回调执行时真实记录已写入
  // records。用增量游标逐条落盘，保证每行对应一次真实的 rule+action 执行。
  if args.results != "" {
    let _ = write_file(args.results, "")
    let cursor = Ref::Ref(0)
    let _ = bus.subscribe("*.*", fn(ev : @rx.TriggerEvent[@watch.FsEvent]) {
      let _ = ev
      let all = records.val
      while cursor.val < all.length() {
        let line = result_json_from_record(all[cursor.val])
        append_file(args.results, line)
        cursor.val = cursor.val + 1
        count.val = count.val + 1L
        if args.stop_after >= 0L && count.val >= args.stop_after {
          println(
            "  已达到 stop-after=" +
            args.stop_after.to_string() +
            "，退出",
          )
          // 优雅退出：刷新（append_file 已是同步写）、清理自身运行时状态
          // （就绪哨兵 + pidfile）、终止进程
          // rx watch 订阅无法从外部停止，必须进程级退出
          cleanup_self_state(self_pidfile, self_pid, args.ready)
          exit_process(EXIT_SUCCESS)
        }
      }
    })
  }
  // 后台监控任务（rx 订阅同步阻塞，必须放独立 async 任务）
  @async.with_task_group(fn(group : @async.TaskGroup) {
    // EP-01d：真实时钟驱动——rx 时间算子（debounce_real / timer）在真实
    // 时钟安装**并被驱动**后才按真实时间运行；缺驱动则 watch 防抖永不
    // 触发（潜在缺陷顺带修复）
    // EP-02a：真实时钟驱动——install_real_clock 只注入墙钟，不推进；
    // 缺驱动则 debounce_real / @rx.timer（rules_file 热重载）/ @rx.interval
    // 等 default_clock 时间算子永不触发（此前 [CPU-PROBE] 注释停用，
    // 2026-12-01 ADR 结论：daemon 的热重载与 interval 触发源依赖本驱动，
    // 恢复启用；TTL 清扫走 @async.sleep + now_ns()，与本驱动无关）。
    // 空转度量见 reports/2026-12-01-mvp-remediation/02-gate-readings.md。
    let _ = group.spawn(async fn() {
      @rx.drive_real_clock(CLOCK_DRIVE_INTERVAL_MS)
    })
    // ⚠️ 方案 B（vector-index-design §2）：规则文件目录 + watch_dir 合并为
    // **单个监控任务**。rx 的 watch 订阅是同步阻塞轮询（Sleep() 永不
    // yield），MoonBit 协作式 async 下多 watch 任务会互相饿死（双 watch
    // 缺陷根因），故只允许一个监控任务；多根目录由公共祖先 + 事件路径
    // 过滤实现等价闭环（watch 包 spawn_watch_task_multi）。
    let roots : Array[String] = []
    roots.push(cfg.watch_dir)
    let rules_dir = @scheduler.rules_file_dir(args.rules)
    if !@scheduler.dir_covers(cfg.watch_dir, rules_dir) {
      roots.push(rules_dir)
      println(
        "  规则文件在主监控目录外，已并入监控根：" +
        rules_dir,
      )
    }
    let _ = group.spawn(async fn() {
      @watch.spawn_watch_task_multi(
        roots,
        cfg.recursive,
        bus,
        debounce_ms=cfg.debounce_ms.to_int64(),
        paused=state.paused,
        source_filter=source_filter.val,
        on_tick=fn() {
          match index_batcher.val {
            None => ()
            // ARCH-03：分片预算提交——每次 tick 最多 128 条 upsert + COMMIT，
            // 剩余留下个 tick；协作式单线程下的阻塞上界从整批（512）压到
            // 预算值，TTL/热重载/interval 获得确定性让出节奏
            Some(b) => {
              let _ = b.flush_budget(128)
            }
          }
        },
      )
    })
    // P3：TTL 到期清扫任务——按真实时间周期扫追踪表，把到期产物移入
    // `<watch_dir>/.mcp-watcher-trash/<纳秒桶>/`（可恢复）。Ref 原地清扫：
    // 失败留账下轮重试、源已不在按 already-gone 幂等收口、count 为
    // 「不再需要追踪数」（不得谎报为"已移入回收站"，失败走 trash_failed 日志）。
    // 持久化仅在内容变化时写盘。
    let _ = group.spawn(async fn() -> Unit {
      for ;; {
        @async.sleep(TTL_SWEEP_INTERVAL_MS.to_int())
        let count = tracker_ref.val.sweep_expired_to_trash_inplace(
          cfg.watch_dir,
          bus=Some(lifecycle_bus),
          events=lifecycle_events,
        )
        if count > 0 {
          println(
            "  [lifecycle] TTL 清扫：" +
            count.to_string() +
            " 个产物已回收",
          )
        }
        // CAP-01：处理验收失败产物队列（product.invalid → trash → destroyed）
        for bad_path in invalid_queue.val {
          match @action.trash_file_typed(bad_path, cfg.watch_dir) {
            Ok(bucket_rel) => {
              println(
                "  [invalid] 验收失败产物已回收: " +
                bad_path +
                " -> " +
                bucket_rel,
              )
              let destroyed = @action.LifecycleEvent::new_with_message(
                @config.LifecycleEventType::Destroyed,
                bad_path,
                "acceptance 失败自动回收 -> " + bucket_rel,
              )
              lifecycle_events.val.push(destroyed)
              let _ = lifecycle_bus.publish("product.destroyed", destroyed)
            }
            Err(@action.TrashError::NotFound) =>
              // 事件入队到处理间已被移走——幂等收口
              println(
                "  [invalid] 产物已不存在（幂等收口）: " + bad_path,
              )
            Err(@action.TrashError::Failed(e)) =>
              println(
                "  [invalid] ⚠ 回收失败留账: " + bad_path + " err=" + e,
              )
          }
        }
        invalid_queue.val = []
        persist_tracker_if_changed(tracker_ref, last_tracker_text, tracker_path)
      }
    })
    // OBS-01：日志落盘 + 内存轮转任务——把 log/records 累加器周期刷盘并清空。
    // 修复前：轮转只在全仓无调用点的死代码 run_scheduler 里，生产 daemon
    // 的 log/records 只增不清，长驻进程最终 OOM；logging.enabled 对守护无效。
    let log_path = daemon_log_path(cfg, cfg.watch_dir)
    // OPS-05：心跳水位——每 12 轮（约 60s）把当前 epoch 秒写进 meta.heartbeat，
    // 作为下次启动补扫的时间下界（停机期间变更按 mtime>水位增量补扫）
    let hb_rounds : Ref[Int32] = Ref::Ref(0)
    let _ = group.spawn(async fn() -> Unit {
      for ;; {
        @async.sleep(LOG_FLUSH_INTERVAL_MS.to_int())
        let n = log.val.length() + records.val.length()
        if n > LOG_BUFFER_CAP {
          println(
            "  ⚠ 日志缓冲区 " +
            n.to_string() +
            " 条超过硬上限 " +
            LOG_BUFFER_CAP.to_string() +
            "，本轮强制落盘并清空",
          )
        }
        let _ = flush_daemon_logs(log_path, cfg.logging.enabled, log, records)
        hb_rounds.val = hb_rounds.val + 1
        if hb_rounds.val >= 12 {
          hb_rounds.val = 0
          match index_handle.val {
            Some(h) =>
              @index.set_meta(
                h.db,
                "heartbeat",
                (@rx.real_now() / 1000L).to_string(),
              )
            None => ()
          }
        }
      }
    })
    // 等待任务完成（stop-after 触发时，watch 任务会自然结束）
  })
  // 退出前清理本进程的运行时状态（就绪哨兵 + 仅指向自身的 pidfile）
  cleanup_self_state(self_pidfile, self_pid, args.ready)
}

///|
/// 退出前清理本进程写入的运行时状态
///
/// - 就绪哨兵：存在即删；
/// - pidfile：仅当内容中的 pid 仍等于本进程时才删（避免误删新实例登记的
///   记录——交替启动/停止时存在竞态窗口）。
///
/// 两条退出路径（stop-after 进程级退出、任务自然结束）都必须调用它，
/// 否则 test-mode 下 pidfile 会残留在 watch_dir 里，让下次 `status` 显示
/// 「陈旧残留」、`start` 需要额外自愈。
fn cleanup_self_state(
  self_pidfile : String,
  self_pid : Int32,
  ready : String,
) -> Unit {
  if ready != "" {
    let _ = @mon.fs_remove(ready)
  }
  if self_pidfile != "" {
    if file_exists(self_pidfile) {
      let own = match read_file(self_pidfile) {
        Ok(c) => pidfile_owned_by(c, self_pid)
        Err(_) => false
      }
      if own {
        remove_file_quiet(self_pidfile)
      }
    }
  }
}

///|
/// 判断 pidfile 内容是否仍归属指定 pid
///
/// 用于清理时的**防误删**判定：解析失败、字段缺失、pid 不等一律视为不归属
/// （保留文件，交由 `status` / `start` 的陈旧残留自愈逻辑处理）。
fn pidfile_owned_by(content : String, pid : Int32) -> Bool {
  match parse_pidfile(content) {
    Ok(info) => info.pid == pid
    Err(_) => false
  }
}

///|
/// 由真实执行记录构造结果 JSONL 行（对齐 server_contract.md §3）
///
/// 所有字段直接取自 scheduler 在动作真正执行后写入的 ExecRecord：
/// rule_id / event / path / action_type / exit / stdout / stderr 均为真实值，
/// 不再从日志字符串猜测。
pub fn result_json_from_record(r : @scheduler.ExecRecord) -> String {
  let obj = @json.Json::object({
    "rule_id": @json.Json::string(r.rule_id),
    "event": @json.Json::string(r.event),
    "path": @json.Json::string(r.path),
    "action_type": @json.Json::string(r.action_type),
    "exit": @json.Json::number(r.exit_code.to_double()),
    "stdout": @json.Json::string(r.stdout),
    "stderr": @json.Json::string(r.stderr),
    "ts": @json.Json::number(@rx.real_now().to_double()),
  })
  @json.Json::stringify(obj) + "\n"
}

///|
/// 读文件（返回内容或错误文本）
pub fn read_file(path : String) -> Result[String, String] {
  let r = @mon.fs_read_text(path)
  match r {
    Ok(s) => Ok(s)
    Err(e) => Err(fs_error_text(e))
  }
}

///|
/// 把 rx 的 FsError 转成可读文本
pub fn fs_error_text(e : @mon.FsError) -> String {
  match e {
    @mon.FsError::NotFound => "NotFound"
    @mon.FsError::Io => "Io"
    @mon.FsError::OutOfMemory => "OutOfMemory"
  }
}

///|
/// 写文件
pub fn write_file(path : String, content : String) -> Result[Unit, String] {
  let r = @mon.fs_write_atomic(path, content)
  match r {
    Ok(_) => Ok(())
    Err(e) => Err(fs_error_text(e))
  }
}

///|
/// 追加文件（native 走 C FFI O_APPEND 真追加；失败读-改-写兜底）
///
/// CODE-01：test-mode 每条 ExecRecord 调一次追加，读-改-写实现累计写
/// O(N²) 字节（stop-after 2000 时明显劣化）。走 win_sys.c 的
/// mw_append_file（fopen "ab"），FFI 失败再退回读-改-写兜底。
pub fn append_file(path : String, content : String) -> Unit {
  if mw_append_file(@utf8.encode(path), @utf8.encode(content)) == 1 {
    return
  }
  let old : String = match @mon.fs_read_text(path) {
    Ok(s) => s
    Err(_) => ""
  }
  let _ = @mon.fs_write_atomic(path, old + content)
}

///|
/// CODE-01：O_APPEND 真追加 C FFI（win_sys.c；成功返回 1）
#borrow(path, content)
extern "C" fn mw_append_file(path : Bytes, content : Bytes) -> Int32 = "mw_append_file"

///|
/// OPS-06：二进制文件拷贝 C FFI（win_sys.c；成功返回 1）——索引库备份用
#borrow(src, dst)
extern "C" fn mw_copy_file(src : Bytes, dst : Bytes) -> Int32 = "mw_copy_file"

///|
/// OPS-09：日志轮转阈值（字符数；约 4MB）。超过则改名 .1 并新建空日志。
const LOG_ROTATE_CHARS : Int32 = 4_000_000

///|
/// OPS-09：若日志文件超过阈值，把当前内容搬到 `<path>.1` 并清空原文件。
/// 失败时静默保留（日志轮转不得阻断守护启动）。
fn rotate_log_if_needed(path : String) -> Unit {
  match @mon.fs_read_text(path) {
    Ok(text) =>
      if text.length() > LOG_ROTATE_CHARS {
        let _ = @mon.fs_write_atomic(path + ".1", text)
        let _ = @mon.fs_write_atomic(path, "")
      }
    Err(_) => ()
  }
}

///|
/// OBS-01：守护日志落盘路径。配置 `logging.log_dir` 为空时用 watch_dir；
/// 文件名为 `mcp-watcher.log`（与 stdout 的 `.mcp-watch.log` 区分）。
pub fn daemon_log_path(cfg : @config.Config, watch_dir : String) -> String {
  let dir = if cfg.logging.log_dir == "" {
    watch_dir
  } else {
    cfg.logging.log_dir
  }
  let name = if cfg.logging.log_file == "" {
    "mcp-watcher.log"
  } else {
    cfg.logging.log_file
  }
  if dir.has_suffix("/") || dir.has_suffix("\\") {
    dir + name
  } else {
    dir + "/" + name
  }
}

///|
/// OBS-01：把内存中的规则触发日志与执行记录批量刷盘（一次 append）。
/// 返回清空后的记录数。日志关闭时仅清空内存（不写盘）。
pub fn flush_daemon_logs(
  path : String,
  enabled : Bool,
  log : Ref[Array[String]],
  records : Ref[Array[@scheduler.ExecRecord]],
) -> Int32 {
  let messages = log.val
  let execs = records.val
  let count = messages.length() + execs.length()
  if count == 0 {
    return 0
  }
  if enabled {
    let mut text = ""
    for msg in messages {
      let obj = @json.Json::object({
        "kind": @json.Json::string("message"),
        "message": @json.Json::string(msg),
        "ts": @json.Json::number(@rx.real_now().to_double()),
      })
      text = text + @json.Json::stringify(obj) + "\n"
    }
    for r in execs {
      text = text + result_json_from_record(r)
    }
    append_file(path, text)
  }
  // 落盘后（或日志关闭时）清空内存，防止长驻进程无界增长
  // （LOG_BUFFER_CAP 作为观测阈值：超限时打一条告警，但不影响清空）
  log.val = []
  records.val = []
  count
}

///|
/// 检查文件是否存在（通过尝试读取）
pub fn file_exists(path : String) -> Bool {
  match read_file(path) {
    Ok(_) => true
    Err(_) => false
  }
}

// ============================================================================
// 平台桥（Windows）：真实 exe 路径 / pid / 进程存活与终止
// ============================================================================

///|
extern "C" fn mw_exe_path_bytes() -> Bytes = "mw_exe_path"

///|
extern "C" fn mw_getpid_impl() -> Int32 = "mw_getpid"

///|
extern "C" fn mw_pid_alive_impl(pid : Int32) -> Int32 = "mw_pid_alive"

///|
extern "C" fn mw_pid_kill_impl(pid : Int32) -> Int32 = "mw_pid_kill"

///|
extern "C" fn mw_pid_image_path_bytes(pid : Int32) -> Bytes = "mw_pid_image_path"

///|
/// 当前可执行文件绝对路径（UTF-8）
pub fn current_exe_path() -> String {
  @utf8.decode_lossy(mw_exe_path_bytes())
}

///|
/// 当前进程 PID
pub fn current_pid() -> Int32 {
  mw_getpid_impl()
}

///|
/// PID 是否存活
pub fn pid_alive(pid : Int32) -> Bool {
  pid > 0 && mw_pid_alive_impl(pid) == 1
}

///|
/// OPS-02：PID 是否归属本项目的守护进程（镜像路径 == 当前 exe）。
/// PID 复用后，无关进程占用旧 PID 时返回 false——start 据此拒绝误判
/// 「已在运行」，stop 据此拒绝误杀无关进程（破坏性风险）。
/// Windows 路径大小写不敏感，比较前统一小写。
pub fn pid_is_own_watcher(pid : Int32) -> Bool {
  if !pid_alive(pid) {
    return false
  }
  let image = @utf8.decode_lossy(mw_pid_image_path_bytes(pid))
  let exe = current_exe_path()
  if image == "" || exe == "" {
    // 读不到镜像路径 → fail-closed，拒绝视为本守护
    return false
  }
  normalize_path_lower(image) == normalize_path_lower(exe)
}

///|
/// 路径规范化：统一分隔符 + 小写（Windows 路径比较用）
fn normalize_path_lower(p : String) -> String {
  let mut out = ""
  for ch in p {
    if ch == '\\' {
      out = out + "/"
    } else if ch >= 'A' && ch <= 'Z' {
      match (ch.to_int() + 32).to_char() {
        Some(lower) => out = out + lower.to_string()
        None => out = out + ch.to_string()
      }
    } else {
      out = out + ch.to_string()
    }
  }
  out
}

///|
/// 终止 PID（返回是否成功）
pub fn pid_kill(pid : Int32) -> Bool {
  pid > 0 && mw_pid_kill_impl(pid) == 1
}

///|
/// 删除文件（忽略不存在）
pub fn remove_file_quiet(path : String) -> Unit {
  let _ = @mon.fs_remove(path)
}

// ============================================================================
// 子命令实现
// ============================================================================

///|
async fn main {
  // P3-FIX：stdout 无缓冲——daemon 的 stdout 重定向到 .mcp-watch.log 后走
  // stdio 全缓冲，长驻进程日志不可见（生命周期事件断言失效）。必须在任何
  // 输出前调用，故置于 main 最前。
  mw_stdout_unbuffered()
  let argv = @env.args()
  let args = parse_args(argv)
  // fail-closed：数值旗标取值非法 / 缺取值一律报错退出 1（不再静默用默认值）。
  // 与 --type/--format/--ext 的「参数错误 → 1」口径一致（USAGE §4.7）。
  if args.arg_errors.length() > 0 {
    for e in args.arg_errors {
      println("✗ 参数错误：" + e)
    }
    println(
      "  提示：数值类旗标必须给整数（如 --limit 20）；修好后重试",
    )
    @env.exit(EXIT_FAILURE)
  }
  match args.command {
    "validate" => {
      // T0r167 F3：接通退出码（文档口径 0=通过 / 1=失败，此前恒 0）
      let code = cmd_validate(args)
      if code != EXIT_SUCCESS {
        @env.exit(code)
      }
    }
    "run" => if args.once { cmd_run_once(args) } else { cmd_run(args) }
    "status" => cmd_status(args)
    "stop" => cmd_stop(args)
    "start" => {
      // 接通退出码：0=启动成功 / 1=启动失败（含「已在运行」）
      let code = cmd_start(args)
      if code != EXIT_SUCCESS {
        @env.exit(code)
      }
    }
    "reload" => {
      let _ = cmd_reload(args)
    }
    "search" => {
      let code = cmd_search(args)
      if code != EXIT_SUCCESS {
        @env.exit(code)
      }
    }
    // OPS-06：rebuild 子命令——带备份回滚点的索引全量重建（原「损坏只能
    // 删库重建」无回滚点，重建失败即丢全部索引）
    "rebuild" => {
      let code = cmd_rebuild(args)
      if code != EXIT_SUCCESS {
        @env.exit(code)
      }
    }
    // OPS-12：version 子命令——版本 + 构建时间一行输出
    "version" => cmd_version()
    _ => cmd_help()
  }
}

///|
/// OPS-12：Unix 秒 → "YYYY-MM-DD HH:MM:SS UTC"（Hinnant civil-from-days
/// 逆变换，与 cron 包同源算法；本地无时区库，明确标注 UTC 口径）
fn fmt_utc(sec : Int64) -> String {
  let days = (sec / 86400L).to_int()
  let sod = (sec % 86400L).to_int()
  let z = days + 719468
  let era = (if z >= 0 { z } else { z - 146096 }) / 146097
  let doe = z - era * 146097
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let y = yoe + era * 400
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp = (5 * doy + 2) / 153
  let d = doy - (153 * mp + 2) / 5 + 1
  let m = if mp < 10 { mp + 3 } else { mp - 9 }
  let yy = if m <= 2 { y + 1 } else { y }
  fn p2(v : Int32) -> String {
    if v < 10 {
      "0" + v.to_string()
    } else {
      v.to_string()
    }
  }

  yy.to_string() +
  "-" +
  p2(m) +
  "-" +
  p2(d) +
  " " +
  p2(sod / 3600) +
  ":" +
  p2(sod % 3600 / 60) +
  ":" +
  p2(sod % 60) +
  " UTC"
}

///|
/// OPS-12：exe 构建时间（可执行文件 mtime）。
/// 作用：同一 APP_VERSION 的两次构建可区分（「状态声明 = 代码真实」——
/// 用户报障时须核对实际运行的二进制是哪一次构建）。
/// stat 不可得（如 js/wasm 调试场景）返回 None，调用方降级省略该段。
fn exe_build_stamp() -> String? {
  let exe = current_exe_path()
  if exe == "" {
    return None
  }
  match @index.stat_path(exe) {
    Some(info) => if info.ok { Some(fmt_utc(info.mtime)) } else { None }
    None => None
  }
}

///|
/// OPS-12：`version` 子命令——一行输出版本 + 构建时间
fn cmd_version() -> Unit {
  let mut line = "mcp-watcher v" + @util.APP_VERSION
  match exe_build_stamp() {
    Some(ts) => line = line + " (built " + ts + ")"
    None => ()
  }
  println(line)
}

///|
fn cmd_help() -> Unit {
  // OPS-12：头部行附构建时间，区分同版本号的不同构建
  let mut head = "mcp-watcher · AI 工作区自治运行时 (v" +
    @util.APP_VERSION
  match exe_build_stamp() {
    Some(ts) => head = head + "，构建 " + ts
    None => ()
  }
  println(head + ")")
  println("========================================================")
  println("四大支柱：")
  println(
    "  1) 后台常驻、沉默自治（不占用 Agent 的一轮对话）",
  )
  println(
    "  2) 声明式规则系统（非程序员能写、AI 能自己写）",
  )
  println("  3) 热重载（规则变了不停机）")
  println(
    "  4) 产物生命周期语义（TTL / trash / 加密，不是泛泛的跑命令）",
  )
  println("")
  println("用法：")
  println("  mcp-watcher validate --rules <FILE>")
  println("  mcp-watcher start --rules <FILE> --watch-dir <DIR>")
  println("  mcp-watcher run --rules <FILE> --watch-dir <DIR> [--once]")
  println("  mcp-watcher status [--rules <FILE>] [--watch-dir <DIR>]")
  println("  mcp-watcher reload --rules <FILE>")
  println("  mcp-watcher stop [--rules <FILE>] [--watch-dir <DIR>]")
  println("  mcp-watcher search <watch_dir> [--keyword <kw>] [--type file|dir]")
  println(
    "              [--ext <ext>] [--min-size <bytes>] [--max-size <bytes>]",
  )
  println("              [--mtime-after <ts>] [--mtime-before <ts>]")
  println("              [--limit <n>] [--format text|jsonl] [--db <path>]")
  println(
    "    （索引检索：需配置 index.enabled=true 且服务已建库；退出码 0/1/2）",
  )
  // OPS-06：rebuild 子命令帮助
  println("  mcp-watcher rebuild <watch_dir> [--db <path>]")
  println(
    "    （索引全量重建：旧库备份为 .bak 回滚点；须先 stop 守护；退出码 0/1/2）",
  )
  println("")
  // OPS-12：version 子命令帮助
  println("  mcp-watcher version")
  println(
    "    （输出版本号 + 可执行文件构建时间，区分同版本不同构建）",
  )
  println("")
  println(
    "run 的 test-mode 参数（对齐 tests/harness/server_contract.md）：",
  )
  println("  --results <FILE.jsonl>   结果 JSONL 落盘")
  println("  --ready <SENTINEL>       就绪哨兵文件")
  println("  --stop-after <N>         触发 N 条后退出")
  println("  --debounce-ms <N>        去抖时长覆盖")
  println("  --once                   前台运行一次，日志直出 stdout")
  println("")
  println("设计文档：README.md · workbuddy/plan/*")
}

///|
/// validate 子命令：跑 loader + validator，返回退出码 0/1
///
/// 退出码：
///   0 - 校验通过
///   1 - 校验失败
fn cmd_validate(args : CliArgs) -> Int32 {
  let text = read_file(args.rules)
  match text {
    Err(e) => {
      println(
        "✗ 读取规则文件失败：" + args.rules + "（" + e + "）",
      )
      return EXIT_FAILURE
    }
    Ok(content) =>
      match @config.Config::from_json(content) {
        Err(e) => {
          println("✗ 规则校验失败：\n" + e)
          return EXIT_FAILURE
        }
        Ok(cfg) => {
          println("✓ 规则校验通过")
          println("  规则数：" + cfg.rules.length().to_string())
          println(
            "  watch_dir：" +
            (if cfg.watch_dir == "" { "(未设置)" } else { cfg.watch_dir }),
          )
          println("  recursive：" + cfg.recursive.to_string())
          println("  debounce_ms：" + cfg.debounce_ms.to_string())
          for r in cfg.rules {
            println(
              "  - " +
              r.id +
              " events=[" +
              r.events.join(",") +
              "] patterns=[" +
              r.patterns.join(",") +
              "] actions=" +
              r.actions.length().to_string(),
            )
          }
          return EXIT_SUCCESS
        }
      }
  }
}

///|
/// start 子命令：写 pidfile，拒绝重复启动
///
/// 退出码：
///   0 - 启动成功
///   1 - 启动失败（pidfile 已存在、配置错误等）
async fn cmd_start(args : CliArgs) -> Int32 {
  // 1. 读取并校验配置
  let text = read_file(args.rules)
  match text {
    Err(e) => {
      println(
        "✗ 读取规则文件失败：" + args.rules + "（" + e + "）",
      )
      return EXIT_FAILURE
    }
    Ok(content) =>
      match @config.Config::from_json(content) {
        Err(e) => {
          println("✗ 规则校验失败：\n" + e)
          return EXIT_FAILURE
        }
        Ok(cfg) => {
          // 2. 确定 watch_dir
          let watch_dir = if args.watch_dir == "" {
            cfg.watch_dir
          } else {
            args.watch_dir
          }
          if watch_dir == "" {
            println(
              "✗ 未指定监控目录（--watch-dir 或配置里的 watch_dir）",
            )
            return EXIT_FAILURE
          }
          // 3. 检查 pidfile 是否已存在
          let pidfile = pidfile_path(watch_dir)
          if file_exists(pidfile) {
            // 尝试读取现有 pidfile
            match read_file(pidfile) {
              Ok(content) =>
                match parse_pidfile(content) {
                  Ok(info) =>
                    if pid_is_own_watcher(info.pid) &&
                      info.watch_id == cfg.watch_id {
                      println(
                        "✗ 守护进程已在运行（watch_id=" +
                        info.watch_id +
                        "，pid=" +
                        info.pid.to_string() +
                        "）",
                      )
                      println(
                        "  如需重新启动，请先执行：mcp-watcher stop",
                      )
                      return EXIT_FAILURE
                    } else {
                      println(
                        "⚠ 检测到陈旧/不归属本守护的 pidfile（pid=" +
                        info.pid.to_string() +
                        "），清理后重新启动",
                      )
                      remove_file_quiet(pidfile)
                    }
                  Err(_) => {
                    println("⚠ pidfile 格式无效，清理后重新启动")
                    remove_file_quiet(pidfile)
                  }
                }
              Err(_) => {
                println("⚠ 无法读取 pidfile，清理后重新启动")
                remove_file_quiet(pidfile)
              }
            }
          }
          // 4. 派生后台守护进程（孤儿进程：父进程退出后仍存活）
          let exe = current_exe_path()
          if exe == "" {
            println(
              "✗ 无法定位当前可执行文件路径，无法启动后台进程",
            )
            return EXIT_FAILURE
          }
          let child_argv : Array[String] = [
            "run",
            "--rules",
            args.rules,
            "--watch-dir",
            watch_dir,
          ]
          // 守护进程自建索引（index.enabled=true 时需要），不吞用户可见日志
          // 子进程 stdout/stderr 重定向到日志文件：避免继承父进程的控制台
          // 句柄（否则 `start` 在管道/重定向场景下会阻塞到父 shell 超时）
          let out_log = watch_dir + "/.mcp-watch.log"
          let err_log = watch_dir + "/.mcp-watch.err.log"
          // OPS-09：启动前轮转 stdout 日志——append=true 无限追加会导致
          // 长驻守护磁盘耗尽；超过阈值时把当前日志改名 .1（保留一份历史），
          // 新进程从空文件开始。
          rotate_log_if_needed(out_log)
          rotate_log_if_needed(err_log)
          let child_out = @process.redirect_to_file(out_log, append=true)
          let child_err = @process.redirect_to_file(err_log, append=true)
          let child_pid = @process.spawn_orphan(
            exe,
            child_argv,
            stdout=child_out,
            stderr=child_err,
            no_console_window=true,
          )
          // 5. 等待子进程自行登记 pidfile（最多 5 秒）
          let mut registered : PidInfo? = None
          for i = 0; i < 50 && registered is None; i = i + 1 {
            @async.sleep(100)
            if file_exists(pidfile) {
              match read_file(pidfile) {
                Ok(c) =>
                  match parse_pidfile(c) {
                    Ok(info) => registered = Some(info)
                    Err(_) => ()
                  }
                Err(_) => ()
              }
            }
          }
          match registered {
            Some(info) => {
              // OPS-07：核对登记的 pid/watch_id 与本次 spawn 的一致——
              // 5 秒等待窗口内若 pidfile 被并发 start 覆盖（check-then-act
              // 竞态），登记的可能不是本进程派生的守护
              if info.pid != child_pid {
                println(
                  "✗ 登记不匹配：pidfile pid=" +
                  info.pid.to_string() +
                  " ≠ 派生子进程 pid=" +
                  child_pid.to_string() +
                  "（疑似并发 start 竞态）",
                )
                println(
                  "  本次不重复启动；请用 status 核对实际守护归属",
                )
                return EXIT_FAILURE
              }
              if info.watch_id != cfg.watch_id {
                println(
                  "✗ 登记不匹配：pidfile watch_id=" +
                  info.watch_id +
                  " ≠ 本次 watch_id=" +
                  cfg.watch_id,
                )
                return EXIT_FAILURE
              }
              println("✓ 守护进程启动成功")
              println("  watch_id：" + info.watch_id)
              println("  pid：" + info.pid.to_string())
              println("  watch_dir：" + watch_dir)
              println("  pidfile：" + pidfile)
              println("  规则数：" + cfg.rules.length().to_string())
              println("")
              println(
                "  提示：如需停止守护进程，执行：mcp-watcher stop",
              )
              return EXIT_SUCCESS
            }
            None => {
              println("✗ 守护进程未在 5 秒内完成启动登记")
              println(
                "  子进程 pid（spawn_orphan 返回值）：" +
                child_pid.to_string(),
              )
              println(
                "  排查：直接前台运行 'mcp-watcher run' 查看错误输出",
              )
              return EXIT_FAILURE
            }
          }
        }
      }
  }
}

///|
/// 读取并校验规则配置；失败时打印原因并返回 None
///
/// `status` / `stop` 只在**没有 `--watch-dir`** 时才需要它（从配置里取
/// watch_dir）。传了 `--watch-dir` 时只靠目录定位 pidfile，不读规则文件——
/// 否则在 watch_dir 之外执行 `stop --watch-dir <DIR>` 会因默认规则路径
/// `.mcp-watch.json` 不存在而直接失败，守护进程无法停止。
fn load_config(path : String) -> @config.Config? {
  match read_file(path) {
    Err(e) => {
      println("✗ 无法读取规则文件：" + path + "（" + e + "）")
      None
    }
    Ok(content) =>
      match @config.Config::from_json(content) {
        Err(e) => {
          println("✗ 规则校验失败：\n" + e)
          None
        }
        Ok(c) => Some(c)
      }
  }
}

///|
/// status 子命令：扫描 pidfile，显示状态
fn cmd_status(args : CliArgs) -> Unit {
  // 1. 确定 watch_dir：--watch-dir 优先（pidfile 定位只需目录，不依赖规则文件）
  let mut cfg : @config.Config? = None
  let watch_dir = if args.watch_dir != "" {
    args.watch_dir
  } else {
    match load_config(args.rules) {
      None => return
      Some(c) => {
        cfg = Some(c)
        c.watch_dir
      }
    }
  }
  if watch_dir == "" {
    println(
      "✗ 未指定监控目录（--watch-dir 或配置里的 watch_dir）",
    )
    return
  }
  // 2. 扫描 pidfile
  let pidfile = pidfile_path(watch_dir)
  println("mcp-watcher 状态")
  // 仅当本次真的从规则文件里取 watch_dir 时才显示它（避免误导）
  match cfg {
    None => ()
    Some(_) => println("  规则文件：" + args.rules)
  }
  println("  watch_dir：" + watch_dir)
  println("  pidfile：" + pidfile)

  if !file_exists(pidfile) {
    println("  状态：未运行（pidfile 不存在）")
    println("  提示：执行 'mcp-watcher start' 启动守护进程")
  } else {
    match read_file(pidfile) {
      Ok(content) =>
        match parse_pidfile(content) {
          Ok(info) => {
            println("  watch_id：" + info.watch_id)
            println("  pid：" + info.pid.to_string())
            if pid_alive(info.pid) {
              println("  状态：运行中（进程存活）")
              println("  提示：执行 'mcp-watcher stop' 停止守护进程")
            } else {
              println("  状态：已停止（pidfile 为陈旧残留）")
              println(
                "  提示：执行 'mcp-watcher stop' 清理，或直接 start 重新拉起",
              )
            }
          }
          Err(e) => println("  状态：pidfile 格式错误 - " + e)
        }
      Err(e) => println("  状态：无法读取 pidfile - " + e)
    }
  }
  // 3. 显示配置摘要（仅当成功加载了规则文件）
  match cfg {
    None => ()
    Some(c) => {
      println("")
      println("  配置摘要：")
      println("    规则数  ：" + c.rules.length().to_string())
      println(
        "    事件源  ：rx monitor（native ReadDirectoryChangesW / js fs.watch）",
      )
      println("    派发    ：rx EventBus（规则内核）")
      println(
        "    执行    ：rx run_command + ExecPolicy（白名单，argv 不走 shell）",
      )
    }
  }
  // OPS-08：健康探针——status 不再只看 pid 存活。展示可观测性基线：
  // ① 规则执行日志落盘路径与存在性（OBS-01 后 daemon 每 5s 刷盘）；
  // ② TTL 追踪表行数（有登记但未清扫时会持续增长）；
  // ③ stdout 日志大小线索。进程存活但日志长期不动 = 实质失效。
  println("")
  println("  健康探针：")
  let log_path = match cfg {
    None => watch_dir + "/mcp-watcher.log"
    Some(c) => daemon_log_path(c, watch_dir)
  }
  println("    执行日志：" + log_path)
  if file_exists(log_path) {
    match read_file(log_path) {
      Ok(text) =>
        println(
          "      已落盘 " +
          count_nonempty_lines(text).to_string() +
          " 条记录",
        )
      Err(e) => println("      读取失败：" + e)
    }
  } else {
    println(
      "      ⚠ 日志文件不存在（守护可能未产生执行记录）",
    )
  }
  let tracker_path = tracker_file_path(watch_dir)
  if file_exists(tracker_path) {
    match read_file(tracker_path) {
      Ok(text) =>
        println(
          "    TTL 追踪表：" +
          count_nonempty_lines(text).to_string() +
          " 条待回收登记",
        )
      Err(e) => println("    TTL 追踪表读取失败：" + e)
    }
  } else {
    println("    TTL 追踪表：空（无待回收登记）")
  }
}

///|
/// OPS-08：统计非空行数（日志 / JSONL 追踪表的记录数）
fn count_nonempty_lines(text : String) -> Int32 {
  let mut n = 0
  for line in text.split("\n") {
    if !line.is_empty() {
      n = n + 1
    }
  }
  n
}

///|
/// stop 子命令：终止守护进程
async fn cmd_stop(args : CliArgs) -> Unit {
  // 1. 确定 watch_dir：--watch-dir 优先（pidfile 定位只需目录，不依赖规则文件）
  let watch_dir = if args.watch_dir != "" {
    args.watch_dir
  } else {
    match load_config(args.rules) {
      None => return
      Some(c) => c.watch_dir
    }
  }
  if watch_dir == "" {
    println(
      "✗ 未指定监控目录（--watch-dir 或配置里的 watch_dir）",
    )
    return
  }
  let pidfile = pidfile_path(watch_dir)
  if !file_exists(pidfile) {
    println("守护进程未运行（pidfile 不存在）：" + pidfile)
    return
  }
  // 3. 解析 pidfile 并终止进程
  match read_file(pidfile) {
    Err(e) => println("✗ 无法读取 pidfile：" + e)
    Ok(content) =>
      match parse_pidfile(content) {
        Err(e) => {
          println("✗ pidfile 格式错误：" + e + "，已清理")
          remove_file_quiet(pidfile)
        }
        Ok(info) => {
          if !pid_alive(info.pid) {
            println(
              "pid=" +
              info.pid.to_string() +
              " 已不存在，清理陈旧 pidfile",
            )
            remove_file_quiet(pidfile)
            return
          }
          // OPS-02：kill 前校验目标进程身份（镜像路径必须与本 exe 一致），
          // 防 Windows PID 复用后误杀无关进程（破坏性风险）
          if !pid_is_own_watcher(info.pid) {
            println(
              "✗ 拒绝终止：pid=" +
              info.pid.to_string() +
              " 不是本守护进程（镜像路径不匹配，疑似 PID 复用）",
            )
            println(
              "  已保留 pidfile 供人工核查；如确认无误请手动删除",
            )
            return
          }
          let killed = pid_kill(info.pid)
          // 4. 等待进程真正退出（最多 3 秒）
          let mut alive = true
          for i = 0; i < 30 && alive; i = i + 1 {
            if pid_alive(info.pid) {
              @async.sleep(100)
            } else {
              alive = false
            }
          }
          if killed && !alive {
            println(
              "✓ 守护进程已停止（pid=" + info.pid.to_string() + "）",
            )
          } else if killed {
            println(
              "⚠ 已发送终止信号，但 pid=" +
              info.pid.to_string() +
              " 仍在运行",
            )
          } else {
            println(
              "✗ 终止 pid=" +
              info.pid.to_string() +
              " 失败（权限或已退出）",
            )
          }
          if !alive || killed {
            remove_file_quiet(pidfile)
            println("  已清理 pidfile：" + pidfile)
          }
        }
      }
  }
}

///|
/// reload 子命令：热重载配置
///
/// 退出码：
///   0 - 重载成功
///   1 - 重载失败
fn cmd_reload(args : CliArgs) -> Int32 {
  let result = @scheduler.reload_config(args.rules)
  if result.ok {
    println("✓ 热重载成功")
    println("  规则数：" + result.rule_count.to_string())
    return EXIT_SUCCESS
  } else {
    println("✗ 热重载失败：" + result.error)
    return EXIT_FAILURE
  }
}

///|
/// search 参数白名单校验（纯函数，便于回归锁）
///
/// 文档口径：`--type file|dir`、`--format text|jsonl`（"" = 未指定）。
/// 旧实现把未知值直接放行：`--type flie` 原样绑进 `type = ?` ⇒ 静默 0 命中，
/// `--format json` 因非 "jsonl" 落 text 分支 ⇒ 静默吐文本表格——两者退出码
/// 仍是 0，与「参数错误 → 1」的承诺相反（机器侧会把空结果当真）。
pub fn validate_search_args(
  type_filter : String,
  format : String,
) -> Result[Unit, String] {
  if type_filter != "" && type_filter != "file" && type_filter != "dir" {
    return Err("--type 只接受 file 或 dir，实际: '" + type_filter + "'")
  }
  if format != "" && format != "text" && format != "jsonl" {
    return Err("--format 只接受 text 或 jsonl，实际: '" + format + "'")
  }
  Ok(())
}

///|
/// `--ext` 归一（纯函数）：去前导点 + 小写，与索引列 `ext` 的存储口径对齐
///
/// 索引侧 ext 恒为「小写、不含点」（`index/upsert.mbt::ext_of`），旧实现把
/// `--ext .MD` 原样绑进 `ext = ?` ⇒ 恒 0 命中（看起来像「没有这类文件」）。
/// 只有点（"."）归一后为空串会退化成「不过滤」，必须报错而非静默放宽。
pub fn normalize_search_ext(ext : String) -> Result[String, String] {
  let mut s = ext.to_lower()
  while s.has_prefix(".") {
    s = s[1:].to_owned()
  }
  if s == "" {
    return Err("--ext 不能为空（扩展名不含点，如 md）")
  }
  Ok(s)
}

///|
/// search 子命令：只读查询索引库（vector-index-design §6）
///
/// 用法：mcp-watch search <watch_dir> [--keyword <kw>] [--type file|dir]
///              [--ext <ext>] [--min-size <bytes>] [--max-size <bytes>]
///              [--mtime-after <ts>] [--mtime-before <ts>]
///              [--limit <n>] [--format text|jsonl] [--db <path>]
/// 退出码：
///   0 - 查询成功（可无命中）
///   1 - 参数错误 / 配置校验失败
///   2 - 索引未启用 / 库不存在 / 库损坏
fn cmd_search(args : CliArgs) -> Int32 {
  // 1. watch_dir 为位置参数，必填
  let watch_dir = args.watch_dir
  if watch_dir == "" {
    println("✗ search 缺少 watch_dir 位置参数")
    println("  用法：mcp-watch search <watch_dir> [--keyword <kw>] ...")
    return EXIT_FAILURE
  }
  // 1.5 参数白名单（fail-closed）：未知 --type/--format 不得静默降级
  match validate_search_args(args.type_filter, args.format) {
    Err(e) => {
      println("✗ 参数错误：" + e)
      return EXIT_FAILURE
    }
    Ok(_) => ()
  }
  // 1.6 --ext 归一（去前导点 + 小写；纯点报错，避免退化成不过滤）
  let ext_filter = if args.ext_filter == "" {
    ""
  } else {
    match normalize_search_ext(args.ext_filter) {
      Err(e) => {
        println("✗ 参数错误：" + e)
        return EXIT_FAILURE
      }
      Ok(v) => v
    }
  }
  // 2. 读取配置（<watch_dir>/.mcp-watch.json）
  let rules_file = watch_dir + "/" + DEFAULT_RULES_FILE
  let text = read_file(rules_file)
  let cfg = match text {
    Err(e) => {
      println("✗ 读取配置失败：" + rules_file + "（" + e + "）")
      return EXIT_FAILURE
    }
    Ok(content) =>
      match @config.Config::from_json(content) {
        Err(e) => {
          println("✗ 配置校验失败：\n" + e)
          return EXIT_FAILURE
        }
        Ok(c) => c
      }
  }
  // 3. 校验 index.enabled
  if !cfg.index.enabled {
    println(
      "✗ 索引未启用，请在配置中开启 index.enabled 并启动服务",
    )
    return EXIT_INDEX_DISABLED
  }
  // 4. 定位索引库：--db 显式 > 配置 db_path > <watch_dir>/.mcp-watch-index.db
  let db_path = if args.db != "" {
    args.db
  } else {
    @index.resolve_db_path(watch_dir, cfg.index)
  }
  if !file_exists(db_path) {
    println("✗ 索引库不存在：" + db_path)
    println(
      "  请先启动服务建库；若库损坏，删除库文件后重新启动服务",
    )
    return EXIT_INDEX_DISABLED
  }
  // 5. 打开索引（--db 显式覆盖配置库路径；存在库时增量校验，walk 未完成会自动补全）
  let idx_cfg : @config.IndexConfig = { ..cfg.index, db_path, }
  match @index.open_index(watch_dir, idx_cfg, false) {
    Err(e) => {
      println("✗ 索引库不可用：" + e)
      println(
        "  提示：库损坏时删除库文件后重新启动服务建库",
      )
      return EXIT_INDEX_DISABLED
    }
    Ok(h) => {
      // 6. 构造查询条件（全部 AND 组合）
      let opts : @index.SearchOptions = {
        keyword: args.keyword,
        node_type: args.type_filter,
        ext: ext_filter,
        min_size: args.min_size,
        max_size: args.max_size,
        mtime_after: args.mtime_after,
        mtime_before: args.mtime_before,
        limit: args.limit,
      }
      let nodes = @index.search(h.db, opts)
      // 7. 输出（jsonl 模式 stdout 必须纯 JSON 行，统计行只属于 text）
      for line in render_search_lines(nodes, args.format) {
        println(line)
      }
      let _ = @index.close(h)
      return EXIT_SUCCESS
    }
  }
}

///|
/// search 输出的逐行渲染（纯函数，便于回归锁）
///
/// `--format jsonl` 的契约是「每行一条 JSON」：命中统计行**只能**出现在 text
/// 模式。旧实现把 `命中：N 条` 无条件打印在两种格式之后，机器侧必须逐行
/// try-parse 再跳过非法行（tests/harness/index_only/run.py 就为它写了兜底），
/// 否则 `jq` / `while read` 之类直接吃到脏行。
fn render_search_lines(
  nodes : Array[@index.Node],
  format : String,
) -> Array[String] {
  let out : Array[String] = []
  if format == "jsonl" {
    for n in nodes {
      out.push(@index.node_to_json(n))
    }
  } else {
    for n in nodes {
      let ex = if n.ext == "" { "-" } else { n.ext }
      out.push(
        truncate_path(n.path, 80) +
        " | " +
        n.node_type +
        " | " +
        n.size.to_string() +
        " | " +
        n.mtime.to_string() +
        " | " +
        ex,
      )
    }
    out.push("  命中：" + nodes.length().to_string() + " 条")
  }
  out
}

///|
/// 截断超长路径（text 表格用）
fn truncate_path(p : String, max : Int32) -> String {
  if p.length() <= max {
    p
  } else {
    p[:max - 3].to_owned() + "..."
  }
}

///|
/// search 专用退出码（§6.3）
const EXIT_INDEX_DISABLED = 2

///|
/// run 子命令：后台自治运行
async fn cmd_run(args : CliArgs) -> Unit {
  let text = read_file(args.rules)
  let cfg = match text {
    Err(e) => {
      println(
        "✗ 读取规则文件失败：" + args.rules + "（" + e + "）",
      )
      return
    }
    Ok(content) =>
      match @config.Config::from_json(content) {
        Err(e) => {
          println("✗ 规则校验失败：\n" + e)
          return
        }
        Ok(c) => c
      }
  }
  // 命令行覆盖 watch_dir
  let watch_dir = if args.watch_dir == "" {
    cfg.watch_dir
  } else {
    args.watch_dir
  }
  if watch_dir == "" {
    println(
      "✗ 未指定监控目录（--watch-dir 或配置里的 watch_dir）",
    )
    return
  }
  let cfg2 = if args.debounce_ms >= 0L {
    cfg.with_watch_dir(watch_dir).with_debounce_ms(args.debounce_ms.to_int())
  } else {
    cfg.with_watch_dir(watch_dir)
  }
  println("mcp-watcher 启动")
  println("  watch_dir：" + cfg2.watch_dir)
  println("  规则数  ：" + cfg2.rules.length().to_string())
  // 就绪哨兵（先建，避免事件早于监听的竞态）
  if args.ready != "" {
    let _ = write_file(args.ready, "")
    println("  就绪哨兵：" + args.ready)
  }
  run_daemon(cfg2, args)
}

///|
/// run --once 子命令：前台运行一次，日志直出 stdout
///
/// 语义：
///   - 启动监控任务
///   - 等待第一条事件
///   - 执行匹配规则
///   - 打印日志到 stdout
///   - 退出
async fn cmd_run_once(args : CliArgs) -> Unit {
  // 1. 读取并校验配置
  let text = read_file(args.rules)
  let cfg = match text {
    Err(e) => {
      println(
        "✗ 读取规则文件失败：" + args.rules + "（" + e + "）",
      )
      return
    }
    Ok(content) =>
      match @config.Config::from_json(content) {
        Err(e) => {
          println("✗ 规则校验失败：\n" + e)
          return
        }
        Ok(c) => c
      }
  }
  // 2. 确定 watch_dir
  let watch_dir = if args.watch_dir == "" {
    cfg.watch_dir
  } else {
    args.watch_dir
  }
  if watch_dir == "" {
    println(
      "✗ 未指定监控目录（--watch-dir 或配置里的 watch_dir）",
    )
    return
  }
  println("mcp-watcher 单次运行模式")
  println("  watch_dir：" + watch_dir)
  println("  规则数  ：" + cfg.rules.length().to_string())
  println("  按 Ctrl+C 退出")
  println("")

  // 3. 构建执行策略
  let policy = @action.build_policy(@scheduler.allowed_programs(cfg))

  // 4. 启动监控任务（异步）
  @rx.install_real_clock()
  let bus : @rx.EventBus[@watch.FsEvent] = @rx.EventBus::new()
  let log : Ref[Array[String]] = Ref::Ref([])
  let records : Ref[Array[@scheduler.ExecRecord]] = Ref::Ref([])

  // EP-01a：internal 动作上下文（与 run_daemon 同款接线）
  let state = @scheduler.WatcherState::new(args.rules, cfg.watch_id, watch_dir)
  let reg = @scheduler.build_internal_registry(state)

  // 挂载规则
  let n = @scheduler.attach_rules(
    cfg.rules,
    bus,
    policy,
    watch_dir,
    cfg.logging,
    log,
    records,
    watch_id=cfg.watch_id,
    registry=reg,
  )
  println("  已注册订阅：" + n.to_string())

  // 订阅事件并打印日志
  let _ = bus.subscribe("*.*", fn(ev : @rx.TriggerEvent[@watch.FsEvent]) {
    let fe = ev.payload
    println("[" + fe.event_type.to_string() + "] " + fe.path)
    for msg in log.val {
      println("  " + msg)
    }
  })

  // 启动监控
  @async.with_task_group(fn(group : @async.TaskGroup) {
    // EP-02a：真实时钟驱动——缺驱动则 debounce_real/interval 等时间算子
    // 挂在虚拟时钟上永不触发（与 run_daemon 同款接线，EP-01d 首立）
    let _ = group.spawn(async fn() {
      @rx.drive_real_clock(CLOCK_DRIVE_INTERVAL_MS)
    })
    let _ = group.spawn(async fn() {
      @watch.spawn_watch_task(
        watch_dir,
        cfg.recursive,
        bus,
        debounce_ms=cfg.debounce_ms.to_int64(),
        paused=state.paused,
      )
    })
  })
}

///|
/// rebuild 子命令：带备份回滚点的索引全量重建（OPS-06）
///
/// 流程：旧库（+wal/shm 伴生）备份为 `.bak` → open_index(rebuild=true)
/// 全量重建 → 重建成功后 `.bak` 保留为回滚点（人工确认后删除）；重建失败
/// 提示从 `.bak` 恢复。守护运行中拒绝执行（双写冲突）。
///
/// 用法：mcp-watch rebuild <watch_dir> [--db <path>]
/// 退出码：
///   0 - 重建成功
///   1 - 参数错误 / 配置校验失败 / 守护运行中
///   2 - 索引未启用 / 重建失败
fn cmd_rebuild(args : CliArgs) -> Int32 {
  let watch_dir = args.watch_dir
  if watch_dir == "" {
    println("✗ rebuild 缺少 watch_dir 位置参数")
    println("  用法：mcp-watch rebuild <watch_dir> [--db <path>]")
    return EXIT_FAILURE
  }
  // 守护运行中拒绝（双写冲突 + 备份不完整风险）
  let pidfile = pidfile_path(watch_dir)
  if file_exists(pidfile) {
    match read_file(pidfile) {
      Ok(c) =>
        match parse_pidfile(c) {
          Ok(info) =>
            if pid_is_own_watcher(info.pid) {
              println(
                "✗ 守护进程运行中（pid=" +
                info.pid.to_string() +
                "），拒绝重建",
              )
              println(
                "  请先执行：mcp-watcher stop --watch-dir " + watch_dir,
              )
              return EXIT_FAILURE
            }
          Err(_) => ()
        }
      Err(_) => ()
    }
  }
  let rules_file = watch_dir + "/" + DEFAULT_RULES_FILE
  let cfg = match read_file(rules_file) {
    Err(e) => {
      println("✗ 读取配置失败：" + rules_file + "（" + e + "）")
      return EXIT_FAILURE
    }
    Ok(content) =>
      match @config.Config::from_json(content) {
        Err(e) => {
          println("✗ 配置校验失败：\n" + e)
          return EXIT_FAILURE
        }
        Ok(c) => c
      }
  }
  if !cfg.index.enabled {
    println("✗ 索引未启用，无需重建")
    return EXIT_INDEX_DISABLED
  }
  let db_path = if args.db != "" {
    args.db
  } else {
    @index.resolve_db_path(watch_dir, cfg.index)
  }
  if !file_exists(db_path) {
    println(
      "✗ 索引库不存在：" +
      db_path +
      "（用 start 直接建库即可，无需 rebuild）",
    )
    return EXIT_INDEX_DISABLED
  }
  // ① 备份旧库（含 wal/shm 伴生；守护已停，wal 应已 checkpoint，存在则一并备）
  let bak = db_path + ".bak"
  if mw_copy_file(@utf8.encode(db_path), @utf8.encode(bak)) != 1 {
    println("✗ 旧库备份失败：" + db_path + " → " + bak)
    println(
      "  已中止重建（原库未动，请手动检查磁盘/权限）",
    )
    return EXIT_INDEX_DISABLED
  }
  for suffix in ["-wal", "-shm"] {
    if file_exists(db_path + suffix) {
      let _ = mw_copy_file(
        @utf8.encode(db_path + suffix),
        @utf8.encode(bak + suffix),
      )
    }
  }
  println(
    "  旧库已备份：" +
    bak +
    "（回滚点，重建成功确认后可手动删除）",
  )
  // ② 全量重建（clear_index + full_walk；失败从 .bak 恢复）
  //
  // --db 显式覆盖必须同时用于备份与重建：旧实现只把 args.db 用于定位/备份，
  // open_index 却仍传 cfg.index（配置里的 db_path），于是 `rebuild <dir> --db X`
  // 备份的是 X、实际重建的却是配置默认库——X 一字未动，默认库被重建/新建。
  // 与 USAGE §4.7「--db 显式指定优先于配置 db_path」相反，且失败回滚点与
  // 实际被写的库对不上。
  let idx_cfg : @config.IndexConfig = { ..cfg.index, db_path, }
  match @index.open_index(watch_dir, idx_cfg, true) {
    Ok(h) => {
      println("✓ 索引重建成功")
      for l in @index.status_lines(h) {
        println("  " + l)
      }
      @index.close(h)
      EXIT_SUCCESS
    }
    Err(e) => {
      println("✗ 索引重建失败：" + e)
      println("  回滚：将备份复制回原位后重试")
      println("    copy /Y \"" + bak + "\" \"" + db_path + "\"")
      EXIT_INDEX_DISABLED
    }
  }
}
