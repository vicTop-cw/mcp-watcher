/// 事件增量：upsert / delete / rename（vector-index-design §5.3 / §3.5）
///
/// 约定：单节点操作在调用方提供的**事务**内完成（walk 分批事务、事件单事务）；
///   fts 同步与元数据同事务，保证原子一致。

///|
/// stat FFI 返回解析
pub struct StatInfo {
  ok : Bool
  is_dir : Bool
  size : Int64
  mtime : Int64
  ctime : Int64
}

///|
#borrow(path)
extern "C" fn index_list_dir(path : Bytes) -> Bytes = "moonbit_index_list_dir"

///|
#borrow(path)
extern "C" fn index_stat(path : Bytes) -> Bytes = "moonbit_index_stat"

///|
#borrow(path)
extern "C" fn index_mkdir(path : Bytes) -> Bytes = "moonbit_index_mkdir"

///|
/// 列目录（目录条目带 "/" 后缀）
pub fn list_dir(path : String) -> Array[String] {
  let out : Array[String] = []
  let raw = index_list_dir(@utf8.encode(path))
  if raw.length() == 0 {
    return out
  }
  let txt = bytes_to_str(raw)
  parse_json_str_array(txt, out)
}

///|
/// stat 路径
pub fn stat_path(path : String) -> StatInfo? {
  let raw = index_stat(@utf8.encode(path))
  if raw.length() == 0 {
    return None
  }
  let txt = bytes_to_str(raw)
  let j = @json.parse(txt) catch { _ => return None }
  match j {
    @json.Json::Object(map) => {
      if !get_bool(map, "ok") {
        return None
      }
      let info : StatInfo = {
        ok: true,
        is_dir: get_bool(map, "is_dir"),
        size: get_int(map, "size"),
        mtime: get_int(map, "mtime"),
        ctime: get_int(map, "ctime"),
      }
      Some(info)
    }
    _ => None
  }
}

///|
/// 递归创建目录（父目录不存在则创建）
pub fn ensure_dir(path : String) -> Bool {
  let raw = index_mkdir(@utf8.encode(path))
  raw.length() > 0 && bytes_to_str(raw) == "{\"ok\":1}"
}

///|
/// 节点写入语句：rowid 绑 NULL 时自增，绑旧值则原地替换（保持 rowid 稳定）
const UPSERT_NODE_SQL : String = "INSERT OR REPLACE INTO fs_nodes(rowid, path, depth, type, size, mtime, ctime, ext) VALUES(?, ?, ?, ?, ?, ?, ?, ?)"

///|
/// upsert 节点（已在事务内）；返回实际 rowid
pub fn upsert_node(
  db : @sqlite.Database,
  path : String,
  depth : Int32,
  node_type : String,
  size : Int64,
  mtime : Int64,
  ctime : Int64,
  ext : String,
) -> Int64 {
  // 旧 rowid（保持稳定，避免 fts 残留）；不存在则绑 NULL 交给 SQLite 自增
  let old_rowid = rowid_of(db, path)
  match db.prepare(UPSERT_NODE_SQL) {
    None => old_rowid.unwrap_or(0L)
    Some(st) => {
      let rowid_bind = match old_rowid {
        Some(r) => @sqlite.SqlValue::Int64(r)
        None => @sqlite.SqlValue::Null
      }
      let _ = st.bind(1, rowid_bind)
      let _ = st.bind(2, @sqlite.SqlValue::Text(@utf8.encode(path)))
      let _ = st.bind(3, @sqlite.SqlValue::Int(depth))
      let _ = st.bind(4, @sqlite.SqlValue::Text(@utf8.encode(node_type)))
      let _ = st.bind(5, @sqlite.SqlValue::Int64(size))
      let _ = st.bind(6, @sqlite.SqlValue::Int64(mtime))
      let _ = st.bind(7, @sqlite.SqlValue::Int64(ctime))
      let _ = st.bind(8, @sqlite.SqlValue::Text(@utf8.encode(ext)))
      let _ = st.execute()
      st.finalize()
      let rowid = match old_rowid {
        Some(r) => r
        None => db.last_insert_rowid()
      }
      fts_upsert(db, rowid, path, "")
      rowid
    }
  }
}

///|
/// 按 path 查 rowid
fn rowid_of(db : @sqlite.Database, path : String) -> Int64? {
  let stmt = db.prepare("SELECT rowid FROM fs_nodes WHERE path = ?")
  if stmt is None {
    return None
  }
  let st = stmt.unwrap()
  let _ = st.bind(1, @sqlite.SqlValue::Text(@utf8.encode(path)))
  if st.step() {
    let v = st.column(0)
    st.finalize()
    match v {
      @sqlite.SqlValue::Int64(x) => Some(x)
      @sqlite.SqlValue::Int(x) => Some(x.to_int64())
      _ => None
    }
  } else {
    st.finalize()
    None
  }
}

///|
/// upsert 文件/目录（自动 stat；目录已存在则只刷新元数据）
pub fn upsert_path(
  db : @sqlite.Database,
  cfg : @config.IndexConfig,
  db_path : String,
  watch_dir : String,
  path : String,
) -> Unit {
  // 事件源可能给反斜杠路径，索引统一存正斜杠，这里与 walk 结果对齐，
  // 避免同一节点以两种形式各存一行（也保证 delete 的等值/范围匹配有效）。
  let path = normalize_slash(path)
  let info = stat_path(path)
  match info {
    None => return
    Some(i) => {
      if should_skip(cfg, db_path, path, rel_of(watch_dir, path), i.is_dir) {
        return
      }
      let rel = rel_of(watch_dir, path)
      let depth = depth_of(path) - depth_of(watch_dir)
      let ty = if i.is_dir { "dir" } else { "file" }
      let ext = if i.is_dir { "" } else { ext_of(path) }
      let _ = upsert_node(db, path, depth, ty, i.size, i.mtime, i.ctime, ext)
      // 目录：子文件夹内嵌补扫（§5.3）
      if i.is_dir {
        walk_subtree(db, cfg, db_path, watch_dir, path, rel, depth)
      }
    }
  }
}

///|
/// 子树前缀的索引友好半开区间 [lo, hi)：
/// 任何 "path/xxx" 都落在 path + "/" 与 path + "0" 之间（'/' = 0x2F < '0' = 0x30），
/// 让 fs_nodes.path 的 UNIQUE 索引承担范围扫描，
/// 避免 `path LIKE ? || '/%'` 在 SQLite 里退化成整表扫描。
fn prefix_bounds(path : String) -> (String, String) {
  (path + "/", path + "0")
}

///|
/// 删除节点（级联子树）；已在事务内
pub fn delete_path(db : @sqlite.Database, path : String) -> Unit {
  let path = normalize_slash(path)
  // 倒排仅在 FTS 可用时才需同步；不可用时跳过子树收集，
  // 省掉一次纯粹为 fts_delete 服务的整子树扫描。
  if fts_searchable(db) {
    let rows = select_rows_under(db, path)
    for r in rows {
      fts_delete(db, r)
    }
  }
  let (lo, hi) = prefix_bounds(path)
  // 拆成两条语句而非 `path = ? OR (path >= ? AND path < ?)`：
  // 后者虽然能走 MULTI-INDEX OR（两个子句各自命中 path 的 UNIQUE 索引），
  // 但仍要额外付出 OR 结果合并（有 ORDER BY 时再叠一层临时 B 树）的开销，
  // 且条件一旦退回前缀式 `path LIKE ? || '/%'` 就整表扫描（67 万节点库实测
  // SCAN）；拆开后两条各自是等值 / 范围查找，语义直白、不依赖优化器取舍。
  del_by_path_key(db, "DELETE FROM fs_nodes WHERE path = ?", path)
  del_by_range(db, "DELETE FROM fs_nodes WHERE path >= ? AND path < ?", lo, hi)
}

///|
/// 单键删除执行器（走 path 索引等值查找）
fn del_by_path_key(db : @sqlite.Database, sql : String, key : String) -> Unit {
  let stmt = db.prepare(sql)
  if stmt is Some(st0) {
    let st = st0
    let _ = st.bind(1, @sqlite.SqlValue::Text(@utf8.encode(key)))
    let _ = st.execute()
    st.finalize()
  }
}

///|
/// 半开区间删除执行器（走 path 索引范围扫描）
fn del_by_range(
  db : @sqlite.Database,
  sql : String,
  lo : String,
  hi : String,
) -> Unit {
  let stmt = db.prepare(sql)
  if stmt is Some(st0) {
    let st = st0
    let _ = st.bind(1, @sqlite.SqlValue::Text(@utf8.encode(lo)))
    let _ = st.bind(2, @sqlite.SqlValue::Text(@utf8.encode(hi)))
    let _ = st.execute()
    st.finalize()
  }
}

///|
/// rename 单事务原子迁移（§3.5）：调用方已 BEGIN，本函数不自行提交
pub fn rename_node(
  db : @sqlite.Database,
  watch_dir : String,
  old_path : String,
  new_path : String,
) -> Unit {
  // 冲突处理：目标已存在 → 先删除（级联），全在事务内
  delete_path(db, new_path)
  let old = normalize_slash(old_path)
  let new = normalize_slash(new_path)
  // 受影响行（自身 + 子树）
  let rows = select_under_rows(db, old)
  let delta = depth_of(new) - depth_of(old)
  for r in rows {
    let oldp = r.0
    let depth = r.1
    let ty = r.2
    let suffix = if oldp == old {
      ""
    } else {
      // 取旧路径在 old 之后的真实剩余段（含 "/"）。原实现写成
      // oldp[len:len]，切片恒为空 → 子树每一行都被 UPDATE 成父节点的新路径，
      // 撞 path UNIQUE 约束后 execute 失败（返回值被丢弃），子树整体留在
      // 旧路径下，索引出现指向已不存在路径的幽灵节点。
      oldp[old.length():].to_owned()
    }
    let newp = new + suffix
    let new_depth = depth + delta
    // 改扩展名的 rename（a.md → a.txt）路径变了但 ext 是独立列，旧实现只
    // UPDATE path/depth → ext 永久停在旧值，`search --ext txt` 漏命中、
    // `--ext md` 命中不存在的文件名。目录恒为空串。
    let new_ext = if ty == "dir" { "" } else { ext_of(newp) }
    // rowid 必须在 UPDATE 之前取：UPDATE 之后 oldp 已不在表中，
    // 按旧路径再查恒为 None，倒排里的旧路径词条永远删不掉。
    let old_rowid = rowid_of(db, oldp)
    let stmt = db.prepare(
      "UPDATE fs_nodes SET path = ?, depth = ?, ext = ? WHERE path = ?",
    )
    if stmt is Some(st0) {
      let st = st0
      let _ = st.bind(1, @sqlite.SqlValue::Text(@utf8.encode(newp)))
      let _ = st.bind(2, @sqlite.SqlValue::Int(new_depth))
      let _ = st.bind(3, @sqlite.SqlValue::Text(@utf8.encode(new_ext)))
      let _ = st.bind(4, @sqlite.SqlValue::Text(@utf8.encode(oldp)))
      let _ = st.execute()
      st.finalize()
    }
    // fts 同步：删除旧词条 + 插入新词条（rowid 取自 UPDATE 前的快照）
    if old_rowid is Some(v) {
      fts_delete(db, v)
      fts_upsert(db, v, newp, rel_of(watch_dir, newp))
    }
  }
}

///|
/// 子树补扫（目录 create / 事件内嵌）；已在事务内
fn walk_subtree(
  db : @sqlite.Database,
  cfg : @config.IndexConfig,
  db_path : String,
  watch_dir : String,
  dir : String,
  rel : String,
  depth : Int32,
) -> Unit {
  let items = list_dir(dir)
  for item in items {
    let is_dir = item.has_suffix("/")
    let name = if is_dir { item[0:item.length() - 1].to_owned() } else { item }
    let child = normalize_slash(dir) + "/" + name
    let child_rel = if rel == "." { name } else { rel + "/" + name }
    if should_skip(cfg, db_path, child, child_rel, is_dir) {
      continue
    }
    let info = stat_path(child)
    match info {
      None => continue
      Some(i) => {
        let ty = if i.is_dir { "dir" } else { "file" }
        let ext = if i.is_dir { "" } else { ext_of(child) }
        let _ = upsert_node(
          db,
          child,
          depth + 1,
          ty,
          i.size,
          i.mtime,
          i.ctime,
          ext,
        )
        if i.is_dir {
          walk_subtree(db, cfg, db_path, watch_dir, child, child_rel, depth + 1)
        }
      }
    }
  }
}

///|
/// 相对 watch_dir 的路径（watch_dir 自身为 "."）
pub fn rel_of(watch_dir : String, path : String) -> String {
  let w = normalize_slash(watch_dir)
  let p = normalize_slash(path)
  if p == w {
    return "."
  }
  if p.length() > w.length() && p[0:w.length()].to_owned() == w {
    if p[w.length()] == '/' {
      return p[w.length() + 1:p.length()].to_owned()
    }
  }
  // watch_dir 外（如规则文件目录补监控）按绝对路径段转相对展示
  p
}

///|
/// 父目录路径（根返回 None）
fn parent_of(path : String) -> String? {
  let p = normalize_slash(path)
  let idx = p.rev_find("/")
  match idx {
    None => None
    Some(i) => if i <= 0 { None } else { Some(p[0:i].to_owned()) }
  }
}

///|
/// 小写扩展名（不含点；dir 调用方置 "")
fn ext_of(path : String) -> String {
  let leaf = path_leaf(path)
  let idx = leaf.rev_find(".")
  match idx {
    None => ""
    Some(i) =>
      if i == 0 {
        ""
      } else {
        leaf[i + 1:leaf.length()].to_owned().to_lower()
      }
  }
}

///|
/// 受影响行（自身 + 子树）：(path, depth, type)
fn select_under_rows(
  db : @sqlite.Database,
  path : String,
) -> Array[(String, Int32, String)] {
  let path = normalize_slash(path)
  let out : Array[(String, Int32, String)] = []
  let (lo, hi) = prefix_bounds(path)
  let stmt = db.prepare(
    "SELECT path, depth, type FROM fs_nodes WHERE path = ? OR (path >= ? AND path < ?) ORDER BY depth",
  )
  if stmt is Some(st0) {
    let st = st0
    let _ = st.bind(1, @sqlite.SqlValue::Text(@utf8.encode(path)))
    let _ = st.bind(2, @sqlite.SqlValue::Text(@utf8.encode(lo)))
    let _ = st.bind(3, @sqlite.SqlValue::Text(@utf8.encode(hi)))
    while st.step() {
      let p = bytes_to_str(st.column_text(0))
      // depth 列是 SQLite INTEGER，驱动按 `SqlValue::Int64` 返回；旧实现只
      // match `SqlValue::Int` → 每行 depth 恒 0，rename_node 的
      // `new_depth = depth + delta` 把整棵子树压成同一个错误层级。
      // 与 query.mbt 的 read_node 同源，统一走 int_col。
      let d = int_col(st, 1)
      let ty = bytes_to_str(st.column_text(2))
      out.push((p, d, ty))
    }
    st.finalize()
  }
  out
}

///|
/// 受影响 rowid（delete 用）
fn select_rows_under(db : @sqlite.Database, path : String) -> Array[Int64] {
  let path = normalize_slash(path)
  let out : Array[Int64] = []
  let (lo, hi) = prefix_bounds(path)
  let stmt = db.prepare(
    "SELECT rowid FROM fs_nodes WHERE path = ? OR (path >= ? AND path < ?)",
  )
  if stmt is Some(st0) {
    let st = st0
    let _ = st.bind(1, @sqlite.SqlValue::Text(@utf8.encode(path)))
    let _ = st.bind(2, @sqlite.SqlValue::Text(@utf8.encode(lo)))
    let _ = st.bind(3, @sqlite.SqlValue::Text(@utf8.encode(hi)))
    while st.step() {
      match st.column(0) {
        @sqlite.SqlValue::Int64(v) => out.push(v)
        @sqlite.SqlValue::Int(v) => out.push(v.to_int64())
        _ => ()
      }
    }
    st.finalize()
  }
  out
}

///|
/// fts 同步（contentless：显式 INSERT OR REPLACE / DELETE）
fn fts_upsert(
  db : @sqlite.Database,
  rowid : Int64,
  path : String,
  rel : String,
) -> Unit {
  if !fts_searchable(db) {
    return
  }
  let stmt = db.prepare(
    "INSERT OR REPLACE INTO fs_fts(rowid, path, name, rel_path) VALUES(?, ?, ?, ?)",
  )
  if stmt is Some(st0) {
    let st = st0
    let _ = st.bind(1, @sqlite.SqlValue::Int64(rowid))
    let _ = st.bind(2, @sqlite.SqlValue::Text(@utf8.encode(path)))
    let _ = st.bind(3, @sqlite.SqlValue::Text(@utf8.encode(path_leaf(path))))
    let _ = st.bind(4, @sqlite.SqlValue::Text(@utf8.encode(rel)))
    let _ = st.execute()
    st.finalize()
  }
}

///|
fn fts_delete(db : @sqlite.Database, rowid : Int64) -> Unit {
  if !fts_searchable(db) {
    return
  }
  let stmt = db.prepare("DELETE FROM fs_fts WHERE rowid = ?")
  if stmt is Some(st0) {
    let st = st0
    let _ = st.bind(1, @sqlite.SqlValue::Int64(rowid))
    let _ = st.execute()
    st.finalize()
  }
}

///|
/// 解析 FFI JSON
fn get_bool(m : Map[String, @json.Json], key : String) -> Bool {
  match m.get(key) {
    Some(@json.Json::True) => true
    Some(@json.Json::False) => false
    // C stub 输出 {"ok":1} / {"is_dir":0}，数字布尔一并接受
    Some(@json.Json::Number(n, ..)) => n != 0.0
    _ => false
  }
}

///|
fn get_int(m : Map[String, @json.Json], key : String) -> Int64 {
  match m.get(key) {
    Some(@json.Json::Number(n, ..)) => n.to_int64()
    _ => 0L
  }
}

///|
fn parse_json_str_array(txt : String, out : Array[String]) -> Array[String] {
  let j = @json.parse(txt) catch { _ => return out }
  match j {
    @json.Json::Array(arr) =>
      for item in arr {
        match item {
          @json.Json::String(s) => out.push(s)
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
/// Bytes -> UTF-8 String（action 包同款解码）
fn bytes_to_str(b : Bytes) -> String {
  @utf8.decode_lossy(b)
}
