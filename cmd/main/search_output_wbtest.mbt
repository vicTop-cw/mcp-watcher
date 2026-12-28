// ============================================================================
// cmd/main · search 输出渲染单元测试
//
// 回归锁：`--format jsonl` 的契约是「每行一条 JSON」。旧实现在两种格式之后
// 无条件打印 `命中：N 条`，机器侧（jq / while read / 下游脚本）会吃到非 JSON
// 脏行；tests/harness/index_only/run.py 曾为此写 try-parse 兜底。
// ============================================================================

///|
fn sample_file_node() -> @index.Node {
  {
    path: "E:/w/a.md",
    rel_path: "a.md",
    parent: Some("E:/w"),
    depth: 1,
    node_type: "file",
    size: 3L,
    mtime: 1700000000L,
    ctime: 1700000000L,
    ext: "md",
  }
}

///|
fn sample_dir_node() -> @index.Node {
  {
    path: "E:/w/sub",
    rel_path: "sub",
    parent: Some("E:/w"),
    depth: 1,
    node_type: "dir",
    size: 0L,
    mtime: 1700000001L,
    ctime: 1700000001L,
    ext: "",
  }
}

///|
test "render_search_lines: jsonl 输出只含 JSON 行（无统计行污染）" {
  let lines = render_search_lines(
    [sample_file_node(), sample_dir_node()],
    "jsonl",
  )
  assert_eq(lines.length(), 2)
  for line in lines {
    assert_true(line.has_prefix("{"))
    assert_true(line.has_suffix("}"))
    assert_false(line.contains("命中："))
  }
}

///|
test "render_search_lines: text 输出保留统计行且逐行一节点" {
  let lines = render_search_lines([sample_file_node()], "text")
  assert_eq(lines.length(), 2)
  assert_eq(lines[1], "  命中：1 条")
  assert_true(lines[0].contains("a.md | file | 3 | 1700000000 | md"))
}

///|
test "render_search_lines: jsonl 空结果不输出任何行（不打印 0 条统计）" {
  let lines = render_search_lines([], "jsonl")
  assert_eq(lines.length(), 0)
}

///|
/// 回归锁：search 参数必须 fail-closed。
///
/// 旧实现把 `--type` 原样拼进 SQL（`--type flie` 静默 0 命中）、
/// `--format` 非 "jsonl" 一律走 text（`--format json` 静默吐 text 表格），
/// 两者退出码都是 0 —— 与「参数错误 → 1」的文档口径相反。
test "validate_search_args: 未知 --type / --format 报错（不再静默降级）" {
  match validate_search_args("flie", "") {
    Ok(_) => abort("--type flie 必须报错")
    Err(e) => assert_true(e.contains("--type") && e.contains("flie"))
  }
  match validate_search_args("", "json") {
    Ok(_) => abort("--format json 必须报错")
    Err(e) => assert_true(e.contains("--format") && e.contains("json"))
  }
  match validate_search_args("dir", "yaml") {
    Ok(_) => abort("--format yaml 必须报错")
    Err(e) => assert_true(e.contains("--format"))
  }
}

///|
test "validate_search_args: 合法值与缺省放行（零回归）" {
  for pair in [("", ""), ("file", ""), ("dir", "text"), ("", "jsonl")] {
    match validate_search_args(pair.0, pair.1) {
      Ok(_) => ()
      Err(e) => abort("合法参数不应报错: " + e)
    }
  }
}

///|
/// 回归锁：`--ext` 文档口径是「小写、不含点」。旧实现把 ".MD" 原样绑进
/// `ext = ?` → 恒 0 命中（调用方以为「没这个扩展名的文件」）。
test "normalize_search_ext: 去前导点 + 小写；纯点/空报错" {
  assert_eq(normalize_search_ext(".MD").unwrap(), "md")
  assert_eq(normalize_search_ext("Md").unwrap(), "md")
  assert_eq(normalize_search_ext("json").unwrap(), "json")
  match normalize_search_ext(".") {
    Ok(_) =>
      abort("只有点的 --ext 必须报错（否则退化成不过滤）")
    Err(e) => assert_true(e.contains("--ext"))
  }
}
