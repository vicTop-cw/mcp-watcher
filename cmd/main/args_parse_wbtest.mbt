// ============================================================================
// cmd/main · 数值旗标解析 fail-closed 单元测试
//
// 回归锁：旧实现所有数值旗标都是 `parse_xx(v) catch { _ => 原值 }` ——
//   `--limit abc`   静默按默认 100 条返回；
//   `--min-size abc` 静默退回「不过滤」（返回本应被过滤掉的行）；
//   `--mtime-after abc` 静默退回「不限时间」；
//   `--limit` 末尾缺值同样静默忽略。
// 四种情形退出码全是 0，与同批 `--type flie` / `--format json` 已修的
// fail-closed 口径相反（调用方把「参数写错」读成「就是这些结果」）。
// ============================================================================

///|
test "parse_args: 数值旗标取值非整数 → 记入 arg_errors（不再静默降级）" {
  let args = parse_args(["main.exe", "search", "E:/w", "--limit", "abc"])
  assert_eq(args.arg_errors.length(), 1)
  assert_true(args.arg_errors[0].contains("--limit"))
  assert_true(args.arg_errors[0].contains("abc"))
  // 未被错误值污染：默认值保持不动（关键是不执行查询，由 main 退出 1）
  assert_eq(args.limit, 100)

  let a2 = parse_args(["main.exe", "search", "E:/w", "--min-size", "kb"])
  assert_true(
    a2.arg_errors.length() == 1 && a2.arg_errors[0].contains("--min-size"),
  )
  let a3 = parse_args(["main.exe", "search", "E:/w", "--max-size", "1O0"])
  assert_true(
    a3.arg_errors.length() == 1 && a3.arg_errors[0].contains("--max-size"),
  )
  let a4 = parse_args([
    "main.exe", "search", "E:/w", "--mtime-after", "yesterday",
  ])
  assert_true(
    a4.arg_errors.length() == 1 && a4.arg_errors[0].contains("--mtime-after"),
  )
  let a5 = parse_args(["main.exe", "search", "E:/w", "--mtime-before", "x"])
  assert_true(
    a5.arg_errors.length() == 1 && a5.arg_errors[0].contains("--mtime-before"),
  )
}

///|
test "parse_args: 数值旗标末尾缺取值 → 记入 arg_errors" {
  let args = parse_args(["main.exe", "search", "E:/w", "--limit"])
  assert_eq(args.arg_errors.length(), 1)
  assert_true(args.arg_errors[0].contains("缺少取值"))
}

///|
test "parse_args: 合法数值与文档口径（--limit <=0 不限）零回归" {
  let ok = parse_args(["main.exe", "search", "E:/w", "--limit", "20"])
  assert_eq(ok.arg_errors.length(), 0)
  assert_eq(ok.limit, 20)

  // USAGE §4.7：`--limit <n>` 返回条数（<=0 不限）——负数必须继续放行
  let unlimited = parse_args(["main.exe", "search", "E:/w", "--limit", "-5"])
  assert_eq(unlimited.arg_errors.length(), 0)
  assert_eq(unlimited.limit, -5)

  let range = parse_args([
    "main.exe", "search", "E:/w", "--min-size", "10", "--max-size", "1024", "--mtime-after",
    "1700000000", "--mtime-before", "1800000000",
  ])
  assert_eq(range.arg_errors.length(), 0)
  assert_eq(range.min_size, 10L)
  assert_eq(range.max_size, 1024L)
  assert_eq(range.mtime_after, 1700000000L)
  assert_eq(range.mtime_before, 1800000000L)
}

///|
fn flag_err(r : Result[Int64, String]) -> Bool {
  match r {
    Ok(_) => false
    Err(_) => true
  }
}

///|
fn flag32_err(r : Result[Int32, String]) -> Bool {
  match r {
    Ok(_) => false
    Err(_) => true
  }
}

///|
test "parse_int64_flag / parse_int32_flag: 纯函数边界" {
  assert_eq(parse_int64_flag("--min-size", "42").unwrap(), 42L)
  assert_true(flag_err(parse_int64_flag("--min-size", "")))
  assert_true(flag_err(parse_int64_flag("--min-size", "4.2")))
  assert_eq(parse_int32_flag("--limit", "7").unwrap(), 7)
  assert_true(flag32_err(parse_int32_flag("--limit", "abc")))
  // Int32 越界必须报错（旧实现靠 Int64 再收敛，这里显式挡住）
  assert_true(flag32_err(parse_int32_flag("--limit", "3000000000")))
}
