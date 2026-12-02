// ============================================================================
// watch · 事件源头过滤（A 组优化 ①：exclude 前移）
//
// 背景：旧实现把 exclude / 防自噬判定全部留在入库层（index.should_skip），
// 于是 `.git`、`node_modules`、编译产物目录里的每一次内核通知都要穿过
// 「路径规范化 → pending 去抖表 → EventBus 发布 → 规则匹配 → 索引事务」
// 整条链路才被丢弃。大仓（数十万节点 + 持续编译）下这条链路本身就是 CPU
// 与写 IO 的主要来源。
//
// 本模块提供**源头级**廉价过滤：在事件解析成 FsEvent 之前就判掉明显无关的
// 路径。判定严格是入库层语义的**子集**（宁可放过、不可错杀）：
//   1. 索引库自噬：db_path 及其 -wal / -shm 伴生文件；
//   2. 内置排除目录名作为**中间路径段**出现（如 /node_modules/、/.git/）；
//      末段同名不在此判定，留给入库层按 is_dir 精确处理，保证不漏索引
//      一个恰好叫 `temp` 的普通文件；
//   3. 配置 exclude glob（沿用 index 层同一套 glob 语义，匹配绝对路径）。
//
// 未命中者一律放行，入库层仍会再判一次 should_skip（include 白名单、
// is_dir 语义只有入库层知道），因此这里是纯性能前置，不改变索引结果。
// ============================================================================

///|
/// 源头过滤器（不可变配置 + 纯函数判定，可在任意事件源复用）
pub struct SourceFilter {
  enabled : Bool
  db_path : String
  excludes : Array[String]
}

///|
/// 未启用（保持旧行为：全部放行）
pub fn SourceFilter::inactive() -> SourceFilter {
  { enabled: false, db_path: "", excludes: [], }
}

///|
/// 构造：db_path 用于防自噬，excludes 为配置 index.exclude
pub fn SourceFilter::new(
  db_path~ : String,
  excludes~ : Array[String],
) -> SourceFilter {
  { enabled: true, db_path: normalize_slash(db_path), excludes, }
}

///|
/// 内置硬排除目录名（与 index/builtin_excluded_name 保持一致）
fn source_builtin_dir_names() -> Array[String] {
  [".mcp-watcher-trash", ".git", "node_modules", "temp"]
}

///|
/// 该路径是否应在事件源头直接丢弃（ARCH-04 拆分后：**仅防自噬**）
///
/// 原 rejects 全量判定（内置目录段 + 配置 exclude）会让被拒事件不进总线，
/// 用户规则永远无法订阅这些路径——违背「索引旁路消费、不改变规则语义」的
/// 设计硬约束。拆分后：
///   - 源头（watch 循环 accept）：只判 `rejects_self`（守护自产文件，规则
///     订阅它们只会自激，属正确性需要）；
///   - 索引旁路（BatchIndex::push 入口）：全量 `rejects`（exclude 语义是
///     索引专属，不再影响规则可见事件集）；
///   - C 侧 native_excludes（内核洪流丢弃）：保留，作为**显式全局事件门禁**
///     ——`.git`/`_build`/`node_modules` 等产物目录的事件三目标均不可订阅
///     （放进 1024 环形缓冲会挤掉正常事件，性能硬约束），文档已声明。
pub fn SourceFilter::rejects_self(self : SourceFilter, path : String) -> Bool {
  if !self.enabled || self.db_path == "" {
    return false
  }
  let p = normalize_slash(path)
  p == self.db_path || p == self.db_path + "-wal" || p == self.db_path + "-shm"
}

///|
/// 该路径是否被索引语义排除（防自噬 + 内置段 + 配置 exclude；**仅索引旁路使用**）
pub fn SourceFilter::rejects(self : SourceFilter, path : String) -> Bool {
  if !self.enabled {
    return false
  }
  let p = normalize_slash(path)
  // 1) 索引库自噬：db 本体 + WAL/SHM 伴生（守护每写一次都会产生这些事件）
  if self.db_path != "" {
    if p == self.db_path ||
      p == self.db_path + "-wal" ||
      p == self.db_path + "-shm" {
      return true
    }
  }
  // 2) 内置排除目录名作为中间段出现（"含 /<name>/ 子串"即命中）
  for name in source_builtin_dir_names() {
    if p.contains("/" + name + "/") {
      return true
    }
  }
  // 3) 配置 exclude glob（绝对路径匹配；相对路径匹配留给入库层）
  for pat in self.excludes {
    if @util.glob_match(pat, p) {
      return true
    }
  }
  false
}

///|
/// 与具体仓库无关的构建产物 / 依赖 / 版本库内部目录名。
///
/// 这些目录里的文件只会在编译或依赖安装时被高频批量改写，对「文件检索」
/// 没有价值，却是内核通知洪流的绝对主体。C 侧监听用它们做**源头丢弃**，
/// 使事件根本不进入环形缓冲。（与 SourceFilter::rejects 的内置段名分开：
/// 后者保守、参与检索语义；这里只服务监听层性能，不改索引结果。）
fn native_excluded_segments() -> Array[String] {
  [
    ".git", ".hg", ".svn", "node_modules", "_build", ".mooncakes", ".venv", "venv",
    "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".gradle", ".mcp-watcher-trash",
  ]
}

///|
/// 生成 native 监听层使用的 exclude 串（换行分隔、小写、'/' 分隔）。
///
/// C 侧对事件路径做小写化 + 分隔符归一后逐条子串匹配，命中即丢弃。
/// 仅纳入「能与子串匹配对齐」的规则：内置产物目录（按 /name/ 匹配）与
/// 不含通配符的静态 exclude 路径；带通配符的 glob 仍由 MoonBit 侧判定。
pub fn SourceFilter::native_excludes(self : SourceFilter) -> String {
  let parts : Array[String] = []
  for seg in native_excluded_segments() {
    parts.push("/" + seg + "/")
  }
  if self.db_path != "" {
    let low = self.db_path.to_lower()
    parts.push(low)
    parts.push(low + "-wal")
    parts.push(low + "-shm")
  }
  for pat in self.excludes {
    if !pat.contains("*") && !pat.contains("?") && !pat.contains("[") {
      parts.push(normalize_slash(pat).to_lower())
    }
  }
  parts.join("\n")
}
