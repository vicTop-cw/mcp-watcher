// ============================================================================
// glob_test —— util.glob 黑盒测试（仅使用公共 API）
// 覆盖：扩展名模式、单段不跨目录、** 跨段、通配边界、basename、整数解析。
// ============================================================================

///|
test "glob_match：扩展名模式按文件名匹配" {
  assert_true(@util.glob_match("*.md", "foo.md"))
  assert_true(@util.glob_match("*.md", "a.b.md"))
  assert_false(@util.glob_match("*.md", "foo.txt"))
}

///|
test "glob_match：单段模式不跨目录" {
  assert_false(@util.glob_match("*.md", "dir/foo.md"))
}

///|
test "glob_match：** 跨段匹配" {
  assert_true(@util.glob_match("**/*.tmp", "a/b/c.tmp"))
  assert_true(@util.glob_match("src/**/*.tmp", "src/a/b/c.tmp"))
  assert_false(@util.glob_match("src/**/*.tmp", "lib/a/c.tmp"))
}

///|
test "glob_match：精确模式" {
  assert_true(@util.glob_match("keep.tmp", "keep.tmp"))
  assert_false(@util.glob_match("keep.tmp", "keep.tmpx"))
}

///|
test "basename：取路径末段" {
  assert_eq(@util.basename("a/b/c.md"), "c.md")
  assert_eq(@util.basename("c.md"), "c.md")
}

///|
test "parse_int：正负与非法" {
  assert_eq(@util.parse_int("42"), Some(42))
  assert_eq(@util.parse_int("-7"), Some(-7))
  assert_eq(@util.parse_int("x"), None)
}

///|
test "glob_match：? 匹配段内单个字符" {
  assert_true(@util.glob_match("?.md", "a.md"))
  assert_false(@util.glob_match("?.md", "ab.md"))
  assert_false(@util.glob_match("?.md", ".md"))
  assert_true(@util.glob_match("log-?.txt", "log-1.txt"))
  assert_false(@util.glob_match("log-?.txt", "log-12.txt"))
  // 与 index 层 exclude 语义对齐（同一份 pattern 两层结论一致）
  assert_true(@util.glob_match("src/*/a?.rs", "src/x/ab.rs"))
}

///|
test "parse_int：Int32 边界外必须返回 None（不得静默回绕）" {
  assert_eq(@util.parse_int("2147483647"), Some(2147483647))
  assert_eq(@util.parse_int("2147483648"), None)
  assert_eq(@util.parse_int("3000000000"), None)
  assert_eq(@util.parse_int("-2147483648"), Some(-2147483647 - 1))
  assert_eq(@util.parse_int("-2147483649"), None)
  assert_eq(@util.parse_int("-"), None)
  assert_eq(@util.parse_int("+"), None)
}
