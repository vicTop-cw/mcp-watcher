// native 自建文件监控循环（P0 修复 + A 组优化）

// 背景：旧实现走 rx 的 Observable::debounce_real，依赖 @rx.drive_real_clock 在后台 async 任务里周期 tick 才能把挂起值 emit。rx 的 native 监控源订阅闭包内部是 C FFI 阻塞睡眠（moonbit_sleep_ms）的轮询循环，在 MoonBit 协作式单线程 async 下永不 yield——一旦它开始跑，时钟驱动任务就再也得不到调度，debounce 挂起的事件永不 emit。表现：debounce_ms > 0 时（默认 200）索引库完全不增量更新，规则也不触发；debounce_ms = 0（不走去抖）才正常。

// 修复：native 目标不再使用 rx 的阻塞订阅闭包，改为本包自建 async 拉取循环：
//   · 拉取用 @async.sleep（协作式让出），其它任务（时钟驱动 / TTL 清扫）正常调度；
//   · 去抖在本循环内用 pending 表实现（尾沿合并，不依赖时钟算子）；
//   · 路径统一规范化为 '/'（与 walk 建库一致，修复 Windows 混合分隔符）。
//
// A 组优化（CPU / 写 IO）：
//   ① 源头过滤：parse 后先过 SourceFilter.rejects_self（ARCH-04 拆分后仅防自噬），
//      不发布到总线（exclude 从入库层前移到事件源）；短路顺序为
//      「长度/前缀 → 内置段名 → exclude glob」，命中即丢，避免后续规范化+
//      规则匹配+事务的整链路开销。
//   ② pending 由「数组线性表 + 每 tick 整表重建」改为 Map[String, …]：
//      同路径覆盖与查找 O(1)，tick 内无事件到期时零分配（原实现每 50ms
//      无条件 clear + 两次 push 重建，事件洪峰下退化为 O(n²)）。
//   ③ 每 tick 结束回调 on_tick()：索引侧据此把本 tick 的所有增量事件合并进
//      单事务提交（原来单事件单事务 → 数百次 BEGIN/COMMIT + WAL 落盘）。
//   ④ 自适应拉取节奏：有事件时保持 50ms（低延迟），连续空闲后退避到 200ms
//      （空闲期唤醒次数降为 1/4，CPU 与唤醒抖动同步下降）。

///|
const POLL_SLEEP_MS : Int64 = 50L

///|
const POLL_SLEEP_IDLE_MS : Int64 = 200L

///|
const POLL_IDLE_ROUNDS_TO_BACKOFF : Int32 = 5

///|
const POLL_BUF_CAP : Int32 = 8192

///|
/// 监听订阅的事件类别：文件名 + 目录名 + 内容写入 + 大小变更（全量语义）。
///
/// ⚠️ 只订 1|2（名称变更）会把「内容写入型 modify」整类事件弄丢——
/// 内核对既有文件的内容改写只发 FILE_NOTIFY_CHANGE_LAST_WRITE，不发名称
/// 变更通知；规则引擎的 modify 规则、索引的 mtime/size 刷新都会失明
/// （2026-11-28 门禁 e2e basic 挂死复现：modify 探针永不到达，server 等
/// 不到 stop-after 永久挂起）。写入洪流的治理靠 C 侧 exclude（索引库 +
/// 产物目录源头丢弃）与索引批量事务，不能靠砍事件类别。
const WATCH_FLAGS_DEFAULT : Int32 = 15

///|
// A 组①：改用本包自建监听（watch/watch_native_stubs.c）而非 rx 的 monitor stub。
// 差别在事件订阅范围与过滤位置：rx 订阅「内容写入 + 大小变更」，任何写文件都
// 产生内核通知，索引库自身写入会形成自激洪流；且 exclude 只能在 MoonBit 侧做。
// 自建 stub 只订阅「文件名 / 目录名变更」，并把 exclude 前移到 C 侧解析处丢弃。
// flags：1=名称变更 2=目录名变更 4=内容写入 8=大小变更（默认 3）。

///|
#borrow(path, excludes)
extern "c" fn mw_watch_start(
  path : Bytes,
  recursive : Int32,
  flags : Int32,
  excludes : Bytes,
) -> Int32 = "mw_watch_start"

///|
#borrow(out)
extern "c" fn mw_watch_poll(out : Bytes, cap : Int32) -> Int32 = "mw_watch_poll"

// P3-FIX：mw_watch_wait（C FFI 内核等待）已从空闲等待中移除——协作式 async
// 单线程下 FFI 阻塞冻结整个运行时线程，饿死兄弟任务（TTL 到期清扫 / 时钟
// 驱动）。C 侧实现保留，MoonBit 侧不再绑定。

///|
extern "c" fn mw_watch_stop() = "mw_watch_stop"

///|
extern "c" fn mw_watch_thread_id() -> UInt32 = "mw_watch_thread_id"

///|
/// 溢出计数（诊断用，C 侧实现；导出给测试 / 状态巡检调用）
pub extern "c" fn mw_watch_overflow() -> UInt32 = "mw_watch_overflow"

///|
/// 单调毫秒时钟（GetTickCount64，自系统启动起算；epoch 语义见下注）
///
/// ARCH-06 时钟口径声明（三套时钟并存，**不可互换**）：
///   - `mw_now_ms()`（本函数，C 侧 GetTickCount64）：watch 循环 tick 与
///     native 自建循环的去抖窗口计时——只做自启动单调毫秒差值运算；
///   - `@rx.real_now()`（@async.now，epoch 毫秒）：TTL / 热重载 / interval
///     等业务时间语义的唯一口径（action.now_ns 的毫秒源）；
///   - `now_ns()`（action 包）：TTL 登记与回收桶命名，= real_now × 1e6。
/// 两套毫秒钟分辨率相同但纪元不同（GetTickCount64 自启动 vs epoch），
/// delta 运算各自单调正确，但**跨模块时间线不可直接对拍**（排障时注意）。
extern "c" fn mw_now_ms() -> Int64 = "mw_now_ms"

///|

///|
priv struct WatchPending {
  mut ev : FsEvent
  mut at : Int64
}

///|
fn kind_to_event_type(kind : Int32) -> @config.EventType {
  match kind {
    1 => @config.EventType::Create
    2 => @config.EventType::Modify
    3 => @config.EventType::Delete
    _ => @config.EventType::Modify
  }
}

///|
pub async fn watch_loop_native(
  roots : Array[String],
  recursive : Bool,
  bus : @rx.EventBus[FsEvent],
  debounce_ms : Int64,
  paused : Ref[Bool],
  filter : SourceFilter,
  on_tick : () -> Unit,
) -> Unit {
  if roots.length() == 0 {
    return
  }
  let watch_root = match common_root(roots) {
    Some(r) => r
    None => {
      println(
        "⚠️ 监控根无公共前缀（跨盘符？），仅监控第一个根：" +
        roots[0],
      )
      roots[0]
    }
  }
  // ① 启动自建监听：只订阅名称/目录变更，并把 exclude 串下发到 C 侧
  let start_rc = mw_watch_start(
    @utf8.encode(watch_root),
    if recursive {
      1
    } else {
      0
    },
    WATCH_FLAGS_DEFAULT,
    @utf8.encode(filter.native_excludes()),
  )
  println(
    "[watch] native tid=" +
    mw_watch_thread_id().to_string() +
    " root=" +
    watch_root,
  )
  if start_rc != 0 {
    println(
      "⚠️ native 监听启动失败（rc=" +
      start_rc.to_string() +
      "）：该根目录不会有增量更新事件",
    )
  }
  let buf = Bytes::make(POLL_BUF_CAP, 0)
  // ② 去抖表：path → (最新事件, 最近发生时刻)
  let mut pending : Map[String, WatchPending] = Map([])
  let mut tick = 0L
  let mut sleep_ms = POLL_SLEEP_MS
  let mut idle_rounds = 0
  let stopped = Ref::Ref(false)
  // ARCH-02：C 侧环形缓冲溢出 / exclude 丢弃计数此前只导出不消费——
  // 洪峰丢事件后索引与规则同时漏报且无告警。此处周期检测，首次发现即
  // 打印告警（每 10s 最多一条，避免刷屏），让丢事件可发现。
  let mut last_overflow_report = 0L
  while !stopped.val {
    let ovf = mw_watch_overflow()
    if ovf > 0 && tick - last_overflow_report >= 10000L {
      println(
        "⚠️ [watch] 内核事件缓冲溢出/失效 " +
        ovf.to_string() +
        " 次——部分文件事件可能已丢失，建议降低变更洪峰或缩小监控范围",
      )
      last_overflow_report = tick
    }
    // A 组④（P3-FIX 修订）：空闲等待用 @async.sleep（协作式让出）而非
    // mw_watch_wait（C FFI 内核等待）。MoonBit 协作式 async 单线程下，
    // FFI 阻塞冻结整个运行时线程——watch 任务循环体无任何 await 让位点，
    // 兄弟任务（TTL 到期清扫 / 时钟驱动 / 热重载定时器）被永久饿死
    // （e2e 实测：R1→R2 登记贯通，但 45s 内清扫任务一轮未跑）。
    // @async.sleep 让出调度后空闲节奏不变（50ms 活跃 / 200ms 退避），
    // 空闲期唤醒次数与 CPU 占用仍为一个数量级（poll 为 μs 级，CPU 洪流
    // 的真实来源是 rx 订阅 LAST_WRITE 的写自激，与本循环节奏无关）。
    tick = mw_now_ms()
    let mut n = mw_watch_poll(buf, POLL_BUF_CAP)
    if n == 0 {
      @async.sleep(sleep_ms.to_int())
      tick = mw_now_ms()
      n = mw_watch_poll(buf, POLL_BUF_CAP)
    }
    let mut off = 0
    while off < n {
      let kind = buf[off].to_int()
      off = off + 1
      if off + 4 > n {
        break
      }
      let plen = (buf[off].to_int() << 24) |
        (buf[off + 1].to_int() << 16) |
        (buf[off + 2].to_int() << 8) |
        buf[off + 3].to_int()
      off = off + 4
      let plen_i = if plen < 0 { 0 } else { plen }
      match buf.get_view(start=off, end=off + plen_i) {
        Some(pv) => {
          let raw = @utf8.decode_lossy(pv)
          let p = normalize_slash(raw)
          // ① 源头过滤：不在监控根内 / 内置排除段 / exclude glob → 直接丢弃
          if path_under_any(p, roots) && !filter.rejects_self(p) {
            let fe = FsEvent::new(kind_to_event_type(kind), p, false, 0, 0)
            // P3-FIX：去抖 key = path + 事件类型。同 path 的 create→modify
            // 连发（如 python write_text 先建文件再写内容，同一 poll batch
            // 到达）若按 path 单键合并，create 会被 modify 尾沿覆盖——规则
            // 引擎按事件类型订阅（events=["create"]）时 create 事件整类丢失。
            // 按 (path, type) 独立合并：同类型多次事件仍尾沿去抖，不同类型
            // 各自投递，事件语义与规则订阅解耦。
            let key = p + "\u{1f}" + event_name(fe)
            match pending.get(key) {
              Some(it) => {
                it.ev = fe
                it.at = tick
              }
              None => pending.set(key, { ev: fe, at: tick, })
            }
          }
        }
        None => ()
      }
      off = off + plen_i
    }
    // ② 尾沿去抖：只有到期的才投递；无到期项时零分配（不再每 tick 重建整表）
    if pending.length() > 0 {
      let due : Array[String] = []
      for k in pending.keys() {
        match pending.get(k) {
          Some(it) => if tick - it.at >= debounce_ms { due.push(k) }
          None => ()
        }
      }
      if due.length() > 0 {
        for k in due {
          match pending.get(k) {
            Some(it) => if !paused.val { bus.publish(event_name(it.ev), it.ev) }
            None => ()
          }
        }
        // 投递完再剔除到期项：只在**确有到期事件**的 tick 重建一次，
        // 空闲或窗口未满的 tick 完全不分配（原实现每 tick 无条件重建）
        let keep : Map[String, WatchPending] = Map([])
        for k in pending.keys() {
          let mut expired = false
          for d in due {
            if d == k {
              expired = true
              break
            }
          }
          if !expired {
            match pending.get(k) {
              Some(it) => keep.set(k, it)
              None => ()
            }
          }
        }
        pending = keep
      }
    }
    // ③ 索引侧批量提交点（本 tick 的事件已全部投递）
    on_tick()
    // ④ 自适应节奏：活跃 50ms / 连续空闲退避到 200ms
    if n > 0 || pending.length() > 0 {
      idle_rounds = 0
      sleep_ms = POLL_SLEEP_MS
    } else {
      idle_rounds = idle_rounds + 1
      if idle_rounds >= POLL_IDLE_ROUNDS_TO_BACKOFF.to_int() {
        sleep_ms = POLL_SLEEP_IDLE_MS
      }
    }
  }
  mw_watch_stop()
}
