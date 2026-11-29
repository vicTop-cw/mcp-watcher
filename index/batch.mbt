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
    self.flush()
  }
}

///|
/// 提交当前批（tick 结束 / 停机前调用）。无未提交内容时为空操作。
pub fn BatchIndex::flush(self : BatchIndex) -> Unit {
  if !self.in_txn {
    return
  }
  let order = self.order
  let latest = self.latest
  self.applied = []
  self.order = []
  self.latest = Map([])
  self.in_txn = false
  let deduped : Array[@watch.FsEvent] = []
  for bp in order {
    match latest.get(bp) {
      Some(ev) => {
        apply_one(self.h, ev)
        deduped.push(ev)
      }
      None => ()
    }
  }
  match txn_commit(self.h.db) {
    true => ()
    false => {
      let _ = txn_rollback(self.h.db)
      record_error(
        self.h.db,
        "批量事务提交失败（" +
        deduped.length().to_string() +
        " 条）；回退逐条重放",
      )
      for ev in deduped {
        apply_event(self.h, ev)
      }
    }
  }
}

///|
/// 当前批中未提交的事件数（诊断 / 测试用）
pub fn BatchIndex::pending_count(self : BatchIndex) -> Int32 {
  self.applied.length()
}
