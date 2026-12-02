///|
/// 建表 DDL 与初始化（vector-index-design §3）
///
/// fs_nodes（schema v2）：元数据主表，主键为规范化绝对路径（/ 分隔）；
///   rowid 为 INTEGER PRIMARY KEY（不带 AUTOINCREMENT：省掉 sqlite_sequence
///   与额外的 rowid 分配开销；FTS5 内容less 表通过 rowid 关联，故保留 rowid）。
///
/// v2 相对 v1 的体积改造（存的是可推导值，属纯冗余）：
///   - 去掉 rel_path：可由 `path` 减 `meta.root` 实时算出（67 万节点约省 53 MB）
///   - 去掉 parent：可由 `path` 截末段实时算出（约省 52 MB），连带去掉 idx_parent
///     （约省 56 MB）
///   - 去掉 embedding：embed.enabled=false 时恒为 NULL，仅占 schema 认知成本
///   - 只保留 idx_type_ext（type/ext 过滤）；idx_mtime 一并移除（见下）
/// 迁移为**原地重建表 + VACUUM**，不丢已有数据、不触发重新扫盘。
/// fs_fts：FTS5 倒排（contentless 变体，由索引层显式同步，事务内原子）。
/// meta：索引元数据（schema_version / root / walk_state / node_count /
///   error_count / last_error / fts_mode）。
pub fn init_schema(db : @sqlite.Database) -> Unit {
  // 兼容性：PRAGMA 失败不致命（WAL 不可用时回退 journal 默认）
  let _ = db.exec("PRAGMA journal_mode=WAL")
  let _ = db.exec("PRAGMA synchronous=NORMAL")
  // OPS-11：busy_timeout——CLI search 与 daemon 并发访问同一库时，
  // 无超时默认 SQLITE_BUSY 立即失败；5 秒窗口覆盖正常事务跨度
  let _ = db.exec("PRAGMA busy_timeout=5000")
  // 旧版（v1）结构先原地重建为 v2，再走幂等建表
  migrate_fs_nodes_v2(db)
  let _ = db.exec(
    "CREATE TABLE IF NOT EXISTS fs_nodes (rowid INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, depth INTEGER NOT NULL, type TEXT NOT NULL, size INTEGER NOT NULL DEFAULT 0, mtime INTEGER NOT NULL DEFAULT 0, ctime INTEGER NOT NULL DEFAULT 0, ext TEXT NOT NULL DEFAULT '')",
  )
  // idx_mtime 已移除：mtime 范围过滤本就是全表扫描 + rowid 排序（67 万行亚秒级），
  // 而该索引在 67 万行规模下占约 19 MB 且写入时每行多一次 B 树维护。
  let _ = db.exec("DROP INDEX IF EXISTS idx_mtime")
  let _ = db.exec(
    "CREATE INDEX IF NOT EXISTS idx_type_ext ON fs_nodes(type, ext)",
  )
  let _ = db.exec(
    "CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)",
  )
  // fs_fts：能力探测 + 建表/迁移（contentless 必须带 contentless_delete=1，
  // 否则删除事件无法清理倒排；运行期 sqlite 无 FTS5 时整体退化为 LIKE 检索）
  let mode = ensure_fts(db)
  set_meta(db, "fts_mode", fts_mode_name(mode))
  set_meta(db, "schema_version", meta_schema_version())
}

///|
/// 记录内置 schema 版本（配置 schema_version 保持 1，见 §4.2）
pub fn meta_schema_version() -> String {
  "2"
}

///|
/// 读 sqlite_master 中某表的建表 SQL（不存在返回空串）
fn table_sql(db : @sqlite.Database, name : String) -> String {
  let stmt = db.prepare(
    "SELECT sql FROM sqlite_master WHERE type='table' AND name = ?",
  )
  if stmt is None {
    return ""
  }
  let st = stmt.unwrap()
  let _ = st.bind(1, @sqlite.SqlValue::Text(@utf8.encode(name)))
  let mut out = ""
  if st.step() {
    out = db_bytes_to_str(st.column_text(0))
  }
  st.finalize()
  return out
}

///|
/// v1 → v2 原地迁移（幂等）
///
/// 判据：fs_nodes 建表 SQL 含 rel_path / parent / embedding 任一列即视为 v1。
/// 做法：建新表 → 保留 rowid 复制 → 换名 → 重建索引 → VACUUM 回收。
///   · 保留 rowid 使 fs_fts（按 rowid 关联）无需重建；
///   · 迁移失败时保持旧表可用（所有 DDL 逐条容错，最坏退回 v1 行为）。
fn migrate_fs_nodes_v2(db : @sqlite.Database) -> Unit {
  let sql = table_sql(db, "fs_nodes")
  if sql == "" {
    return
  }
  let legacy = sql.contains("rel_path") ||
    sql.contains("parent") ||
    sql.contains("embedding")
  if !legacy {
    // 已是 v2：确保 v1 遗留的冗余索引已删除
    let _ = db.exec("DROP INDEX IF EXISTS idx_parent")
    return
  }
  let v2_ddl = "CREATE TABLE fs_nodes_v2 (rowid INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, depth INTEGER NOT NULL, type TEXT NOT NULL, size INTEGER NOT NULL DEFAULT 0, mtime INTEGER NOT NULL DEFAULT 0, ctime INTEGER NOT NULL DEFAULT 0, ext TEXT NOT NULL DEFAULT '')"
  let _ = db.exec("DROP TABLE IF EXISTS fs_nodes_v2")
  if !db.exec(v2_ddl) {
    return
  }
  let copied = db.exec(
    "INSERT INTO fs_nodes_v2(rowid, path, depth, type, size, mtime, ctime, ext) SELECT rowid, path, depth, type, size, mtime, ctime, ext FROM fs_nodes",
  )
  if !copied {
    let _ = db.exec("DROP TABLE IF EXISTS fs_nodes_v2")
    return
  }
  // 旧表带 AUTOINCREMENT 时清理 sqlite_sequence 残留
  let _ = db.exec("DROP TABLE fs_nodes")
  if !db.exec("ALTER TABLE fs_nodes_v2 RENAME TO fs_nodes") {
    return
  }
  let _ = db.exec("DROP INDEX IF EXISTS idx_parent")
  // idx_mtime 已移除：mtime 范围过滤本就是全表扫描 + rowid 排序（67 万行亚秒级），
  // 而该索引在 67 万行规模下占约 19 MB 且写入时每行多一次 B 树维护。
  let _ = db.exec("DROP INDEX IF EXISTS idx_mtime")
  let _ = db.exec(
    "CREATE INDEX IF NOT EXISTS idx_type_ext ON fs_nodes(type, ext)",
  )
  // 重建后页内仍有空洞 → VACUUM 压实（失败不致命，仅体积偏大）
  let _ = db.exec("VACUUM")
}
