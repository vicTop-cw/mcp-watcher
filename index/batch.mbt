// 事件增量管线 · 批量事务版（A 组优化 ③）

// 背景：原 apply_event 是「单事件单事务」——一个去抖窗口里几百条事件就是几百次
// BEGIN/COMMIT，WAL 模式下每次提交都要写 WAL 帧并推进写位置；大仓持续编译时
// 这就是守护进程约 1 MB/s 持续写 IO 的主因（实测 E:/IDEProjects/AI 侧
// pid 17476 写 IO ≈ 1.1 MB/s，D:/work/clip 侧仅 ≈ 40 KB/s，差异正来自事件量）。
//
// 本模块把「一个 tick 内的全部增量事件」合并为单事务：
//   · push 时若尚未开事务则 BEGIN，事件按序执行但**不提交**；
//   · 由事件源在 tick 结束处调用 flush() 一次性 COMMIT；
//   · 批量上限 max_batch 兜底（默认 512），超限立即提交，避免超长写事务；
//   · COMMIT 失败则 ROLLBACK 并逐条重放（每次独立事务，退化为原语义），
//     保证「要么整批成功、要么逐条重试」，不因批量引入丢事件的新风险。
//
// 语义等价性：upsert/delete 均为幂等操作，单事务内执行 N 条与 N 个事务逐条
// 执行结果一致；唯一差异是外部可见的中间态消失（对索引查询是改善）。

///|
/// 批量增量索引器（持有 IndexHandle，跨 tick 复用）
pub struct BatchIndex {
  h : IndexHandle
  mut in_txn : Bool
  // 累计投递的事件（诊断计数 + 提交失败时的重放依据，保持 push 次数语义）
  mut applied : Array[@watch.FsEvent]
  // 批内按路径去重：同一路径一个批只执行最新一次动作
  mut order : Array[String]
  mut latest : Map[String, @watch.FsEvent]
  max_batch : Int32
  // ARCH-04：索引专属源头过滤（exclude/防自噬/内置段）——事件管线拆分后
  // watch 层只做防自噬（rejects_self），索引语义的排除移到本入口，用户
  // 规则从此可以订阅 index.exclude 命中的路径（不改变规则可见事件集）
  filter : @watch.SourceFilter
}

///|
/// 构造（默认批量上限 512）
pub fn BatchIndex::new(h : IndexHandle) -> BatchIndex {
  BatchIndex::with_limit(h, max_batch=512)
}

///|
/// 指定批量上限（超过即刻提交，避免单个写事务过长占锁）
pub fn BatchIndex::with_limit(
  h : IndexHandle,
  max_batch~ : Int32,
) -> BatchIndex {
  {
    h,
    in_txn: false,
    applied: [],
    order: [],
    latest: Map([]),
    max_batch: if max_batch <= 0 {
      512
    } else {
      max_batch
    },
    filter: @watch.SourceFilter::inactive(),
  }
}

///|
/// 指定索引旁路过滤器（ARCH-04；exclude/防自噬/内置段的索引语义排除）
pub fn BatchIndex::with_filter(
  h : IndexHandle,
  filter~ : @watch.SourceFilter,
  max_batch~ : Int32,
) -> BatchIndex {
  {
    h,
    in_txn: false,
    applied: [],
    order: [],
    latest: Map([]),
    max_batch: if max_batch <= 0 {
      512
    } else {
      max_batch
    },
    filter,
  }
}

///|
/// 单事件执行体（不管理事务边界，与 apply_event 的动作分流保持一致）
fn apply_one(h : IndexHandle, ev : @watch.FsEvent) -> Unit {
  match ev.event_type {
    @config.EventType::Create =>
      upsert_path(h.db, h.cfg, h.db_path, h.watch_dir, ev.path)
    @config.EventType::Modify =>
      // 目录 modify 忽略（内容变更不改变目录节点元数据）
      if !ev.is_dir {
        upsert_path(h.db, h.cfg, h.db_path, h.watch_dir, ev.path)
      }
    @config.EventType::Delete => delete_path(h.db, ev.path)
    // 见 events.mbt：事件流无 old/new，delete+create 幂等覆盖
    @config.EventType::Rename => ()
    _ => ()
  }
}

///|
/// 投递一条增量事件（并入当前批；达到上限则立即提交）
pub fn BatchIndex::push(self : BatchIndex, ev : @watch.FsEvent) -> Unit {
  // ARCH-04：索引语义排除在入口判定（防自噬 + 内置段 + 配置 exclude）。
  // 被拒事件不进批量事务，语义与入库层 should_skip 一致且更前置。
  if self.filter.rejects(ev.path) {
    return
  }
  if !self.in_txn {
    let _ = txn_begin(self.h.db)
    self.in_txn = true
  }
  // 动作延迟到 flush 执行：同一路径在本批内多次到达（编辑器保存、编译产物
  // 反复 touch）只保留最新一次，避免 N 次重复 upsert 把同一行写 N 遍。
  if self.latest.get(ev.path) is None {
    self.order.push(ev.path)
  }
  self.latest.set(ev.path, ev)
  self.applied.push(ev)
  if self.applied.length() >= self.max_batch {
    // ARCH-03：超限按预算分片提交（非整批），保持协作让出节奏
    let _ = self.flush_budget(self.max_batch)
  }
}

///|
/// 提交当前批（tick 结束 / 停机前调用）。无未提交内容时为空操作。
pub fn BatchIndex::flush(self : BatchIndex) -> Unit {
  if !self.in_txn {
    return
  }
  // 全量语义：全部执行 + 单次 COMMIT（停机前调用，保证落盘完整）
  let _ = self.flush_budget(self.order.length())
}

///|
/// ARCH-03：按预算分片提交——最多执行 budget 条去重后事件并 COMMIT，
/// 剩余留在批中（保持 BEGIN 状态，下个 tick 继续）。
///
/// 背景：协作式单线程 async 下，on_tick 的整批 flush（最多 512 条 upsert +
/// COMMIT）是同步阻塞段——大批量提交期间 TTL 到期、热重载 timer、interval
/// 触发全部被延迟（与 P3 修复的 watch 饿死同类风险）。分片把单次阻塞上界
/// 从「整批」压到「预算条数」，协作者获得确定性的让出节奏。
///
/// 返回本次实际执行条数。
pub fn BatchIndex::flush_budget(self : BatchIndex, budget : Int32) -> Int32 {
  if !self.in_txn {
    return 0
  }
  let eff_budget = if budget <= 0 { self.order.length() } else { budget }
  // 本片要执行的路径（order 前缀切片）
  let take = if self.order.length() <= eff_budget {
    self.order.length()
  } else {
    eff_budget
  }
  let slice : Array[@watch.FsEvent] = []
  let keep_order : Array[String] = []
  let keep_latest : Map[String, @watch.FsEvent] = Map([])
  for i in 0..<self.order.length() {
    let bp = self.order[i]
    if i < take {
      match self.latest.get(bp) {
        Some(ev) => slice.push(ev)
        None => ()
      }
    } else {
      keep_order.push(bp)
      match self.latest.get(bp) {
        Some(ev) => keep_latest.set(bp, ev)
        None => ()
      }
    }
  }
  // applied 同步裁剪：只保留未在本片执行的事件（提交失败重放口径）
  let keep_applied : Array[@watch.FsEvent] = self.applied.filter(fn(
    ev : @watch.FsEvent,
  ) {
    keep_latest.get(ev.path) is Some(_)
  })
  for ev in slice {
    apply_one(self.h, ev)
  }
  // 剩余事件若还有，COMMIT 后必须重新开事务（见下）
  let has_remainder = keep_applied.length() > 0
  self.applied = keep_applied
  self.order = keep_order
  self.latest = keep_latest
  self.in_txn = false
  match txn_commit(self.h.db) {
    true => {
      if has_remainder {
        // 未执行部分留在批中：重新 BEGIN，下个 tick 的 flush_budget 继续
        let _ = txn_begin(self.h.db)
        self.in_txn = true
      }
      slice.length()
    }
    false => {
      // 提交失败：回滚并把全部未提交事件（含本片未执行 + 剩余）逐条重放
      let _ = txn_rollback(self.h.db)
      let replay : Array[@watch.FsEvent] = []
      for ev in slice {
        replay.push(ev)
      }
      for ev in self.applied {
        replay.push(ev)
      }
      self.applied = []
      self.order = []
      self.latest = Map([])
      record_error(
        self.h.db,
        "批量事务提交失败（" +
        replay.length().to_string() +
        " 条）；回退逐条重放",
      )
      for ev in replay {
        apply_event(self.h, ev)
      }
      slice.length()
    }
  }
}

///|
/// 当前批中未提交的事件数（诊断 / 测试用）
pub fn BatchIndex::pending_count(self : BatchIndex) -> Int32 {
  self.applied.length()
}
