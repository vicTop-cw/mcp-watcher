// watch · 多根合并（方案 B）辅助函数回归网
//
// 锁定 `path_under` / `path_under_any` / `common_root` 的边界语义：
//   · 根本身、根内路径、根外路径、前缀同名兄弟目录（如 /a/b 与 /a/bx）；
//   · Windows 反斜杠与大小写混用（事件路径与配置路径分隔符可能不一致）；
//   · 跨盘符无公共前缀 → common_root 返回 None（降级只监控第一个根）。

///|
test "multi_root: path_under 根本身 / 根内 / 根外" {
  assert_true(@watch.path_under("E:/work/a", "E:/work/a"))
  assert_true(@watch.path_under("E:/work/a/b/c.txt", "E:/work/a"))
  assert_false(@watch.path_under("E:/work/b", "E:/work/a"))
  assert_false(@watch.path_under("E:/work", "E:/work/a"))
}

///|
test "multi_root: path_under 前缀同名兄弟目录不得误判" {
  // /work/ab 不是 /work/a 的子路径（字符串前缀 ≠ 路径前缀）
  assert_false(@watch.path_under("E:/work/ab/c.txt", "E:/work/a"))
  assert_false(@watch.path_under("E:/work/a2", "E:/work/a"))
  assert_true(@watch.path_under("E:/work/a/x", "E:/work/a"))
}

///|
test "multi_root: path_under 反斜杠与尾斜杠归一" {
  assert_true(@watch.path_under("E:\\work\\a\\b.txt", "E:/work/a"))
  assert_true(@watch.path_under("E:/work/a/b.txt", "E:\\work\\a\\"))
  assert_true(@watch.path_under("E:/work/a", "E:/work/a/"))
}

///|
test "multi_root: path_under_any 任一根命中即 true" {
  let roots : Array[String] = ["E:/work/a", "E:/work/b"]
  assert_true(@watch.path_under_any("E:/work/a/x", roots))
  assert_true(@watch.path_under_any("E:/work/b/x", roots))
  assert_true(@watch.path_under_any("E:/work/a", roots))
  assert_false(@watch.path_under_any("E:/work/c/x", roots))
  assert_false(@watch.path_under_any("E:/work/ac/x", roots))
  assert_false(@watch.path_under_any("E:/work/c/x", []))
}

///|
test "multi_root: common_root 取公共前缀目录" {
  assert_eq(@watch.common_root(["E:/work/a", "E:/work/b"]), Some("E:/work"))
  assert_eq(
    @watch.common_root(["E:/work/a", "E:/work/a/sub"]),
    Some("E:/work/a"),
  )
  assert_eq(@watch.common_root(["E:/work/a"]), Some("E:/work/a"))
  assert_eq(@watch.common_root([]), None)
}

///|
test "multi_root: common_root 跨盘符无公共前缀 → None（降级信号）" {
  assert_eq(@watch.common_root(["E:/work/a", "D:/work/b"]), None)
  assert_eq(@watch.common_root(["E:/work/a", "E:/other/b"]), Some("E:"))
}

///|
test "multi_root: common_root 反斜杠归一后仍可比" {
  assert_eq(@watch.common_root(["E:\\work\\a", "E:/work/b"]), Some("E:/work"))
}
