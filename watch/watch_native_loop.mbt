// ============================================================================
// native 自建文件监控循环（P0 修复）
//
// 背景（缺陷）：旧实现走 rx 的 `Observable::debounce_real`，该算子依赖
//   `@rx.drive_real_clock` 在后台 async 任务里周期 tick 才能把挂起值 emit。
//   而 rx 的 native 监控源订阅闭包内部是 **C FFI 阻塞睡眠**（moonbit_sleep_ms）
//   的轮询循环，在 MoonBit 协作式单线程 async 下永不 yield——一旦它开始跑，
//   时钟驱动任务就再也得不到调度，debounce 挂起的事件永不 emit。
//   表现：`debounce_ms > 0` 时（默认 200）索引库完全不增量更新，规则也不触发；
//   `debounce_ms = 0`（不走去抖）才正常。
//
// 修复：native 目标不再使用 rx 的阻塞订阅闭包，改为本包自建 async 拉取循环：
//   · 拉取用 `@async.sleep`（协作式让出），其它任务（时钟驱动 / TTL 清扫）
//     正常调度；
//   · 去抖在本循环内用 pending 表实现（尾沿合并，不依赖时钟算子）；
//   · 路径统一规范化为 '/'（与 walk 建库一致，修复 Windows 混合分隔符）。
//
// 底层仍复用 rx monitor 的 C 实现（ReadDirectoryChangesW 内核事件，
// 编码：kind(1) + path_len(4 大端) + path），仅替换调度方式。
// ============================================================================

///|
/// 拉取间隔（毫秒）：C 侧事件队列的低频拉取频率
const POLL_SLEEP_MS : Int64 = 50L

///|
/// 单次拉取缓冲容量（字节）
const POLL_BUF_CAP : Int32 = 8192

///|
/// C 侧：启动内核监听（幂等由调用方保证）
#owned(path)
extern "c" fn moonbit_watch_start(path : Bytes, recursive : Int32) = "moonbit_watch_start"

///|
/// C 侧：拉取一批事件到 out，返回写入字节数
#borrow(out)
extern "c" fn moonbit_watch_poll(out : Bytes, cap : Int32) -> Int32 = "moonbit_watch_poll"

///|
/// C 侧：停止内核监听
extern "c" fn moonbit_watch_stop() = "moonbit_watch_stop"

///|
/// 去抖挂起项：同一路径在窗口内的多次事件合并为最后一条（尾沿语义）
priv struct WatchPending {
  path : String
  mut ev : FsEvent
  mut at : Int64
}

///|
/// C 侧 kind 编码 → 事件类型
fn kind_to_event_type(kind : Int32) -> @config.EventType {
  match kind {
    1 => @config.EventType::Create
    2 => @config.EventType::Modify
    3 => @config.EventType::Delete
    _ => @config.EventType::Modify
  }
}

///|
/// native 监控主循环（在独立 async 任务中运行，非阻塞）
///
/// 语义：
///   1. 取 roots 公共祖先为唯一 watch 根（跨盘符降级为第一个根）；
///   2. 每 POLL_SLEEP_MS 拉取一批内核事件，按路径过滤后进入 pending 表；
///   3. 同一路径静默满 debounce_ms 后投递事件总线（debounce_ms=0 立即投递）；
///   4. paused 为 true 时丢弃窗口内事件（与旧 pause/resume 语义一致）。
pub async fn watch_loop_native(
  roots : Array[String],
  recursive : Bool,
  bus : @rx.EventBus[FsEvent],
  debounce_ms : Int64,
  paused : Ref[Bool],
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
  moonbit_watch_start(@utf8.encode(watch_root), if recursive { 1 } else { 0 })
  let buf = Bytes::make(POLL_BUF_CAP, 0)
  let pending : Array[WatchPending] = []
  let mut tick = 0L
  let stopped = Ref::Ref(false)
  while !stopped.val {
    @async.sleep(POLL_SLEEP_MS.to_int())
    tick = tick + POLL_SLEEP_MS
    let n = moonbit_watch_poll(buf, POLL_BUF_CAP)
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
          if path_under_any(p, roots) {
            let fe = FsEvent::new(kind_to_event_type(kind), p, false, 0, 0)
            let mut found = false
            for it in pending {
              if it.path == p {
                it.ev = fe
                it.at = tick
                found = true
              }
            }
            if !found {
              pending.push({ path: p, ev: fe, at: tick, })
            }
          }
        }
        None => ()
      }
      off = off + plen_i
    }
    // 尾沿去抖：静默满窗口的事件投递总线，未满的继续挂起
    if pending.length() > 0 {
      let keep : Array[WatchPending] = []
      for it in pending {
        if tick - it.at >= debounce_ms {
          if !paused.val {
            bus.publish(event_name(it.ev), it.ev)
          }
        } else {
          keep.push(it)
        }
      }
      pending.clear()
      for it in keep {
        pending.push(it)
      }
    }
  }
  moonbit_watch_stop()
}
