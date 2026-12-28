///|
/// FTS5 关键词检索 + 过滤条件 AND 组合（vector-index-design §6）
///
/// 关键词策略：FTS5 MATCH 命中 + path LIKE '%kw%' 兜底（CJK 分词局限，并集去重）；
///   过滤条件（type/ext/size/mtime）全部 AND 拼接，参数化 bind。
pub(all) struct SearchOptions {
  keyword : String
  node_type : String // "file" | "dir" | "" 不限
  ext : String // 小写，不含点
  min_size : Int64
  max_size : Int64 // 0 = 不限
  mtime_after : Int64 // 0 = 不限
  mtime_before : Int64 // 0 = 不限
  limit : Int32 // <=0 表示不限（SQLite LIMIT -1）
}

///|
/// 执行检索，返回 Node 列表（ORDER BY path）
pub fn search(db : @sqlite.Database, opts : SearchOptions) -> Array[Node] {
  // FTS 能力不足时只走 path LIKE 兜底：原实现把 MATCH 与 LIKE 写在同一条
  // SQL 里，fs_fts 缺失会让整条语句 prepare 失败 → 检索恒为空且无报错。
  let (sql, binds) = build_sql(opts, fts_searchable(db))
  let stmt = db.prepare(sql)
  if stmt is None {
    return []
  }
  let st = stmt.unwrap()
  let mut i = 1
  for b in binds {
    let _ = st.bind(i, b)
    i = i + 1
  }
  let out : Array[Node] = []
  // schema v2 不再存 rel_path / parent：rel 由 meta.root 前缀算出，parent 由 path 截末段
  let root = get_meta(db, "root").unwrap_or("")
  while st.step() {
    out.push(read_node(st, root))
  }
  st.finalize()
  out
}

///|
fn read_node(st : @sqlite.Statement, root : String) -> Node {
  let p = bytes_to_str(st.column_text(1))
  // depth 列是 SQLite INTEGER：驱动按 Int64 返回（`SqlValue::Int64`），
  // 旧实现只匹配 `SqlValue::Int` → 所有节点的 depth 恒为 0
  // （`search --format jsonl` 的 depth 字段、`--type dir` 的层级全部失真）。
  let dep = int_col(st, 2)
  let ty = bytes_to_str(st.column_text(3))
  let size = int64_col(st, 4)
  let mtime = int64_col(st, 5)
  let ctime = int64_col(st, 6)
  let ext = bytes_to_str(st.column_text(7))
  {
    path: p,
    rel_path: rel_of(root, p),
    parent: parent_of(p),
    depth: dep,
    node_type: ty,
    size,
    mtime,
    ctime,
    ext,
  }
}

///|
fn int64_col(st : @sqlite.Statement, idx : Int32) -> Int64 {
  match st.column(idx) {
    @sqlite.SqlValue::Int64(v) => v
    @sqlite.SqlValue::Int(v) => v.to_int64()
    _ => 0L
  }
}

///|
/// Int32 宽度整数列（SQLite INTEGER 由驱动按 Int64 返回，必须两种都收）
fn int_col(st : @sqlite.Statement, idx : Int32) -> Int32 {
  match st.column(idx) {
    @sqlite.SqlValue::Int(v) => v
    @sqlite.SqlValue::Int64(v) => v.to_int()
    _ => 0
  }
}

///|
/// 构造查询 SQL 与参数
fn build_sql(
  opts : SearchOptions,
  fts_ok : Bool,
) -> (String, Array[@sqlite.SqlValue]) {
  let binds : Array[@sqlite.SqlValue] = []
  let conditions : Array[String] = []
  if opts.keyword != "" {
    let pat = like_pattern(opts.keyword)
    if fts_ok {
      // FTS5 MATCH（参数化）
      conditions.push(
        "(rowid IN (SELECT rowid FROM fs_fts WHERE fs_fts MATCH ?) OR path LIKE ? ESCAPE '\\')",
      )
      binds.push(@sqlite.SqlValue::Text(@utf8.encode(fts_query(opts.keyword))))
      binds.push(@sqlite.SqlValue::Text(@utf8.encode(pat)))
    } else {
      // 无 FTS 能力：降级为 LIKE（v2 只存绝对 path，单列即可覆盖原双列语义）
      conditions.push("path LIKE ? ESCAPE '\\'")
      binds.push(@sqlite.SqlValue::Text(@utf8.encode(pat)))
    }
  }
  if opts.node_type != "" {
    conditions.push("type = ?")
    binds.push(@sqlite.SqlValue::Text(@utf8.encode(opts.node_type)))
  }
  if opts.ext != "" {
    conditions.push("ext = ?")
    binds.push(@sqlite.SqlValue::Text(@utf8.encode(opts.ext)))
  }
  if opts.min_size > 0L {
    conditions.push("size >= ?")
    binds.push(@sqlite.SqlValue::Int64(opts.min_size))
  }
  if opts.max_size > 0L {
    conditions.push("size <= ?")
    binds.push(@sqlite.SqlValue::Int64(opts.max_size))
  }
  if opts.mtime_after > 0L {
    conditions.push("mtime >= ?")
    binds.push(@sqlite.SqlValue::Int64(opts.mtime_after))
  }
  if opts.mtime_before > 0L {
    conditions.push("mtime <= ?")
    binds.push(@sqlite.SqlValue::Int64(opts.mtime_before))
  }
  let where_sql = if conditions.length() == 0 {
    "1=1"
  } else {
    conditions.join(" AND ")
  }
  let limit = if opts.limit <= 0 { -1 } else { opts.limit }
  binds.push(@sqlite.SqlValue::Int(limit))
  let sql = "SELECT rowid, path, depth, type, size, mtime, ctime, ext FROM fs_nodes WHERE " +
    where_sql +
    " ORDER BY path LIMIT ?"
  (sql, binds)
}

///|
/// LIKE 模式字面量（供 `path LIKE ? ESCAPE '\'` 使用）
///
/// 关键词里的 `%` / `_` / `\` 必须转义后再拼进 LIKE 模式，否则被 SQL 当成
/// 通配符：`_` 匹配任意单字符（搜 `_` 命中全库）、`%` 匹配任意串（搜 `%`
/// 命中全库），检索结果与「path/rel_path 子串匹配」的承诺不符。
/// 反斜杠必须**先**转义，否则会把后续插入的转义反斜杠再转一遍。
pub fn like_pattern(kw : String) -> String {
  let escaped = kw
    .replace_all(old="\\", new="\\\\")
    .replace_all(old="%", new="\\%")
    .replace_all(old="_", new="\\_")
  "%" + escaped + "%"
}

///|
/// FTS5 查询串：按空白拆 token，每 token 双引号包裹（短语），AND 连接；
///   token 内双引号**全部**替换为空格（防语法注入）；清洗后全空 → 合法
///   空短语（FTS5 匹配零行，不产生 "unterminated string" 畸形表达式）。
pub fn fts_query(kw : String) -> String {
  let tokens = kw.split(" ")
  let parts : Array[String] = []
  for tv in tokens {
    let t = tv.to_owned()
    // T0r167 F2：replace（单数）只替换首个匹配，多引号 token 残留引号 →
    // 畸形 FTS5 表达式；必须 replace_all 全量清洗
    let clean = t.replace_all(old="\"", new=" ")
    let trimmed = clean.trim().to_owned()
    if trimmed != "" {
      parts.push("\"" + trimmed + "\"")
    }
  }
  if parts.length() == 0 {
    // T0r167 F2：清洗后 keyword 为空（纯引号 / 纯空白）→ 合法空短语
    //（FTS5 匹配零行，不产生 "unterminated string" 畸形表达式）；
    // 原始 keyword 的**字面**匹配由 build_sql 的 LIKE '%kw%' 兜底承担。
    // parts 为空 ⟺ 每个 token 清洗后皆空，故此处无需再触碰 kw。
    "\"\""
  } else {
    parts.join(" AND ")
  }
}
