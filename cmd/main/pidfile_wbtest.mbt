// ============================================================================
// cmd/main · pidfile 归属判定单元测试（pidfile 自清理回归）
//
// 背景：`run` 的两条退出路径（stop-after 进程级退出 / 任务自然结束）都必须
//   清理自身 pidfile。原实现只在「任务自然结束」路径清理，stop-after 走
//   `exit_process()` 直接退出 → test-mode 下 watch_dir 里残留 pidfile，
//   下次 `status` 报「陈旧残留」、`start` 需要额外自愈。
// 修复：抽出 `cleanup_self_state()` 供两条路径共用；删除前用
//   `pidfile_owned_by()` 做防误删判定（只在内容仍指向本进程时删）。
// ============================================================================

///|
test "pidfile_owned_by: 内容指向本进程时为真" {
  let content = pidfile_content("w1", 1234)
  assert_true(pidfile_owned_by(content, 1234))
}

///|
test "pidfile_owned_by: 指向其他进程时为假（防误删新实例登记）" {
  let content = pidfile_content("w1", 1234)
  assert_false(pidfile_owned_by(content, 5678))
}

///|
test "pidfile_owned_by: 缺少 pid 字段时为假" {
  assert_false(pidfile_owned_by("watch_id=w1\n", 1234))
}

///|
test "pidfile_owned_by: 空内容 / 畸形内容为假" {
  assert_false(pidfile_owned_by("", 1234))
  assert_false(pidfile_owned_by("garbage", 1234))
  assert_false(pidfile_owned_by("watch_id=w1\npid=abc\n", 1234))
}

///|
// 回归：pidfile 写侧原样拼接 watch_id，读侧必须按**第一个** `=` 切分。
// 旧实现要求 split("=") 后恰好两段，watch_id 含 `=` 时整行被忽略 →
// 真实运行的守护被 status/stop/start 判成「陈旧 pidfile」。
test "parse_pidfile: watch_id 含 = 时 write→parse 往返不丢" {
  let content = pidfile_content("proj=a", 4242)
  match parse_pidfile(content) {
    Err(_) => assert_true(false)
    Ok(info) => {
      assert_true(info.watch_id == "proj=a")
      assert_eq(info.pid, 4242)
    }
  }
}
