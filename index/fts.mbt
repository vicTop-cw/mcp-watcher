/// FTS5 能力探测与结构迁移（vector-index-design §3 的运行时守卫）
///
/// 背景（升级工具链后暴露的两处静默失效）：
///   1) fs_fts 是 contentless FTS5 表，普通 DELETE 会被 SQLite 拒绝
///      （"cannot DELETE from contentless fts5 table"），只有建表时带
///      contentless_delete=1 才允许按 rowid 删行；否则删除/改名事件留下
///      陈旧倒排 → 检索出现幽灵命中。
///   2) 运行期绑定的 sqlite3.dll 若未编译 FTS5（部分第三方运行时随附的精简
///      版本即是如此），CREATE VIRTUAL TABLE ... USING fts5 直接失败，而原
///      DDL 用 `let _ = db.exec(...)` 吞掉错误 → fs_fts 缺失 → 检索语句
///      prepare 失败 → search 永远返回空数组且无任何报错。
///
/// 因此把“能不能用 FTS”变成显式能力：结构必须为 contentless + 可删除才参与
/// 检索与同步；否则整体退化为 path LIKE 检索（功能可用、无幽灵、无静默）。

///|
/// 能力探测结果缓存：0 = 未探测、1 = 可用、2 = 不可用
/// 前提：进程内同一时刻只持有一个活动索引库（run_daemon / start 各起一个库）。
/// 若将来支持多库并行，需把缓存改为按库标识分键，并在各库 open 时分别重置。
let fts_cap_cache : Ref[Int32] = Ref::Ref(0)

///|
/// 清空能力探测缓存（库结构变更或换库时调用）
pub fn fts_cap_reset() -> Unit {
  fts_cap_cache.val = 0
}

///|
/// 既有 fs_fts 的结构是否可用于检索与删除同步（带缓存）
///
/// 判据：sqlite_master 中 fs_fts 的建表 SQL 含 contentless_delete=1。
/// 表不存在（未建 / 建表失败）或为旧结构（无该选项）→ false。
///
/// 库结构在一次 open 生命周期内不变，故探测一次后复用结果。原实现被
/// fts_upsert / fts_delete 逐节点调用，一次目录级事件会触发 O(节点数) 次
/// sqlite_master 查询与 MATCH 语句 prepare 试错，是索引写入路径的主要开销。
pub fn fts_searchable(db : @sqlite.Database) -> Bool {
  match fts_cap_cache.val {
    1 => true
    2 => false
    _ => {
      let ok = fts_probe(db)
      fts_cap_cache.val = if ok { 1 } else { 2 }
      ok
    }
  }
}

///|
/// 未缓存的真实探测（原 fts_searchable 实现）
fn fts_probe(db : @sqlite.Database) -> Bool {
  let stmt = db.prepare("SELECT sql FROM sqlite_master WHERE name = 'fs_fts'")
  if stmt is None {
    return false
  }
  let st = stmt.unwrap()
  let mut ok = false
  if st.step() {
    ok = bytes_to_str(st.column_text(0)).contains("contentless_delete=1")
  }
  st.finalize()
  // 结构合规之后仍需运行期探测：sqlite3 运行库未编译 FTS5 时，建表可能成功过
  // （或库由别的运行时创建），但 MATCH 语句 prepare 会 "no such module: fts5"
  // → 检索语句恒 prepare 失败 → search 返回空且无报错。仅有结构判定不足以
  // 证明可用，必须真的 prepare 一次带 MATCH 的语句。
  if ok {
    ok = fts_table_exists(db)
  }
  ok
}

///|
/// fs_fts 是否存在（prepare 探测：表缺失时 prepare 返回 None）
fn fts_table_exists(db : @sqlite.Database) -> Bool {
  let stmt = db.prepare("SELECT rowid FROM fs_fts WHERE fs_fts MATCH ?")
  if stmt is None {
    return false
  }
  let st = stmt.unwrap()
  st.finalize()
  true
}

///|
/// FTS 能力（检索层与同步层共同遵守）
pub(all) enum FtsMode {
  FtsFull
  FtsDisabled
}

///|
pub fn fts_mode(db : @sqlite.Database) -> FtsMode {
  if fts_searchable(db) {
    FtsFull
  } else {
    FtsDisabled
  }
}

///|
/// 建立或迁移 fs_fts，返回本次可用的能力
///
///   - 无表：按 contentless + contentless_delete=1 建表；
///   - 旧结构（不可删）：DROP 重建，同时清空派生索引（fs_nodes 与 walk_state），
///     由下一次 walk 全量重建，避免旧倒排与新结构混用；
///   - 运行期 sqlite 不支持该选项（或未编译 FTS5）：DROP 残留表，退化为 LIKE 检索。
pub fn ensure_fts(db : @sqlite.Database) -> FtsMode {
  // 结构可能被本函数改写，探测结果必须失效重探
  fts_cap_reset()
  if fts_table_exists(db) {
    if fts_searchable(db) {
      return FtsFull
    }
    // 旧结构：不可按 rowid 删除，重建并触发重扫（索引是派生数据，可安全丢弃）
    let _ = db.exec("DROP TABLE fs_fts")
    let _ = db.exec("DELETE FROM fs_nodes")
    let _ = db.exec("DELETE FROM meta WHERE key = 'walk_state'")
    let _ = db.exec("DELETE FROM meta WHERE key = 'node_count'")
  }
  let ddl = "CREATE VIRTUAL TABLE fs_fts USING fts5(path, name, rel_path, content='', contentless_delete=1, tokenize='unicode61 remove_diacritics 0')"
  let created = db.exec(ddl)
  // 结构到这里已被本函数改写（旧结构 DROP 后重建 / 新建 / 建表失败后清理），
  // 上面探测过旧结构时缓存已被置为「不可用(2)」，必须重新清空：
  // 否则 ensure_fts 会返回 FtsFull，而 fts_searchable 仍返回 false →
  // fts_upsert / fts_delete 全程跳过，新建的倒排表永远是空的（静默失效）。
  fts_cap_reset()
  if created {
    FtsFull
  } else {
    let _ = db.exec("DROP TABLE IF EXISTS fs_fts")
    FtsDisabled
  }
}

///|
/// 能力名（写 meta / 状态行展示）
pub fn fts_mode_name(m : FtsMode) -> String {
  match m {
    FtsFull => "full"
    FtsDisabled => "like-only"
  }
}
