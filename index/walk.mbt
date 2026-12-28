///|
/// 全量 walk 建库（显式栈，避免深目录栈溢出；断点/增量校验，vector-index-design §5.2）
///
/// P0 断点语义：
///   - 分批事务（每批提交并写 meta.walk_state = 当前目录）
///   - 中断重跑以 INSERT OR REPLACE 幂等覆盖（不产生重复节点）
///   - 已有库且 meta.walk_state = "done"、节点数 > 0 时跳过全量，直接进入增量
pub struct WalkResult {
  dirs : Int64
  files : Int64
  // 成功提交的事务数（诊断 + 事务成批的回归锁：缺 BEGIN 时 COMMIT 恒失败 ⇒ 0）
  commits : Int64
}

///|
priv struct WalkItem {
  dir : String
  rel : String
  depth : Int32
}

///|
/// 清空旧索引（rebuild / 首次建库）
fn clear_index(db : @sqlite.Database) -> Unit {
  if fts_searchable(db) {
    let _ = db.exec("DELETE FROM fs_fts")
  }
  let _ = db.exec("DELETE FROM fs_nodes")
}

///|
const WALK_BATCH : Int32 = 512

///|
/// 全量 walk；返回目录/文件计数
pub fn full_walk(
  db : @sqlite.Database,
  watch_dir : String,
  cfg : @config.IndexConfig,
  db_path : String,
) -> WalkResult {
  clear_index(db)
  let _ = txn_begin(db)
  let mut dirs = 0L
  let mut files = 0L
  let mut commits = 0L
  let mut batch = 0
  let stack : Array[WalkItem] = [{ dir: watch_dir, rel: ".", depth: 0, }]
  while stack.length() > 0 {
    let item = stack.pop().unwrap()
    let d = normalize_slash(item.dir)
    let rel = item.rel
    let depth = item.depth
    // 防自噬 / 排除在入栈时已检查；此处再查自身（watch_dir 本身不排除）
    let items = list_dir(d)
    for it in items {
      let is_dir = it.has_suffix("/")
      let name = if is_dir { it[0:it.length() - 1].to_owned() } else { it }
      let child = d + "/" + name
      let child_rel = if rel == "." { name } else { rel + "/" + name }
      if should_skip(cfg, db_path, child, child_rel, is_dir) {
        continue
      }
      let info = stat_path(child)
      match info {
        None => continue
        Some(i) => {
          if i.is_dir {
            let _ = upsert_node(
              db,
              child,
              depth + 1,
              "dir",
              0L,
              i.mtime,
              i.ctime,
              "",
            )
            stack.push({ dir: child, rel: child_rel, depth: depth + 1, })
            dirs = dirs + 1L
          } else {
            let _ = upsert_node(
              db,
              child,
              depth + 1,
              "file",
              i.size,
              i.mtime,
              i.ctime,
              ext_of(child),
            )
            files = files + 1L
          }
          batch = batch + 1
          if batch >= WALK_BATCH {
            if txn_commit(db) {
              commits = commits + 1L
            }
            set_meta(db, "walk_state", d)
            let _ = txn_begin(db)
            batch = 0
          }
        }
      }
    }
  }
  if txn_commit(db) {
    commits = commits + 1L
  }
  set_meta(db, "walk_state", "done")
  set_meta(db, "node_count", (dirs + files).to_string())
  { dirs, files, commits, }
}

///|
/// OPS-05：停机水位增量补扫——全树遍历但只对 mtime > since 的节点 upsert。
///
/// 背景：守护停机期间的文件变更没有事件接收者，重启后 walk_state=done 跳过
/// 全量 → 索引与文件系统静默不一致（检索结果缺失且无人知晓）。重启时以上
/// 一次心跳水位（meta.heartbeat，Unix 秒）为界补扫：覆盖停机期间的新增与
/// 修改；**删除事件不可恢复**（需要全量对比，诚实标注——由下次显式重建收口）。
///
/// 不做「目录 mtime 剪枝」：NTFS 覆盖写文件内容只更新文件自身 mtime、不更新
/// 父目录，剪枝会漏「目录 mtime 未变但文件被覆盖写」的场景。全树 stat 遍历
/// 远快于 full_walk（无逐条 upsert，命中写放大仅限水位后变更节点）。
pub fn incremental_rescan(
  db : @sqlite.Database,
  watch_dir : String,
  cfg : @config.IndexConfig,
  db_path : String,
  since_epoch_sec : Int64,
) -> WalkResult {
  let mut dirs = 0L
  let mut files = 0L
  let mut commits = 0L
  let mut batch = 0
  let stack : Array[WalkItem] = [{ dir: watch_dir, rel: ".", depth: 0, }]
  // 成批事务：与 full_walk 同款。原实现漏了这次 BEGIN —— 每条 upsert 落进
  // SQLite 隐式自动提交，末尾 `txn_commit` 恒返回 false（"no transaction is
  // active"）且被 `let _ =` 吞掉：所谓"每 512 条提交一批"实际从未成批。
  let _ = txn_begin(db)
  while stack.length() > 0 {
    let item = stack.pop().unwrap()
    let d = normalize_slash(item.dir)
    let rel = item.rel
    let depth = item.depth
    let items = list_dir(d)
    for it in items {
      let is_dir = it.has_suffix("/")
      let name = if is_dir { it[0:it.length() - 1].to_owned() } else { it }
      let child = d + "/" + name
      let child_rel = if rel == "." { name } else { rel + "/" + name }
      if should_skip(cfg, db_path, child, child_rel, is_dir) {
        continue
      }
      let info = stat_path(child)
      match info {
        None => continue
        Some(i) => {
          if i.mtime <= since_epoch_sec {
            // 水位前未变更：目录仍需下钻（其子项可能在水位后变更）
            if i.is_dir {
              stack.push({ dir: child, rel: child_rel, depth: depth + 1, })
            }
            continue
          }
          if i.is_dir {
            let _ = upsert_node(
              db,
              child,
              depth + 1,
              "dir",
              0L,
              i.mtime,
              i.ctime,
              "",
            )
            stack.push({ dir: child, rel: child_rel, depth: depth + 1, })
            dirs = dirs + 1L
          } else {
            let _ = upsert_node(
              db,
              child,
              depth + 1,
              "file",
              i.size,
              i.mtime,
              i.ctime,
              ext_of(child),
            )
            files = files + 1L
          }
          batch = batch + 1
          if batch >= WALK_BATCH {
            if txn_commit(db) {
              commits = commits + 1L
            }
            let _ = txn_begin(db)
            batch = 0
          }
        }
      }
    }
  }
  if txn_commit(db) {
    commits = commits + 1L
  }
  { dirs, files, commits, }
}
