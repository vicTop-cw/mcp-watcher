// ============================================================================
// action/p3_persist_native_test.mbt —— P3 持久化往返测试（native 专属）
//
// ProductTracker::save / load 走 @mon.fs_write_atomic / fs_read_text，
// 依赖 native C FFI（js/wasm 无文件系统），故本文件门控为 native 专属。
//
// 复审口径（2026-12-01 / ADR-DRAFT-01）：
//   - created_at_ns 以十进制字符串无损序列化，save→load 必须**位级相等**
//     （epoch ns ≈ 1.7e18 > 2^53，旧 Number 路径丢低位 ≈256ns，此断言曾缺失）；
//   - 旧 Number 格式行仍可读（兼容旧持久化数据）。
// ============================================================================

///|
test "save/load 往返：created_at_ns 位级无损（含 2^53 以上大值）" {
  // 显式注入 created_at（register_at 是持久化测试的合法入口——
  // 测的是序列化，不是时钟），取值跨 Double 精度边界
  let tracker : @action.ProductTracker = @action.ProductTracker::new().register_at(
    "persist.tmp", 3600, 1_700_000_000_123_456_789L,
  )
  let path = "tests/harness/.p3-tracker-test.jsonl"
  match tracker.save(path) {
    Err(_) => assert_true(false)
    Ok(_) => ()
  }
  let loaded = @action.ProductTracker::load(path)
  assert_eq(loaded.records.length(), 1)
  assert_eq(loaded.records[0].path, "persist.tmp")
  assert_eq(loaded.records[0].ttl_seconds, 3600)
  // 位级相等：旧实现经 Int64::to_double 会在此处丢失低位
  assert_eq(loaded.records[0].created_at_ns, 1_700_000_000_123_456_789L)
  let _ = @mon.fs_remove(path)
}

///|
test "load：旧 Number 格式的 created_at_ns 行仍可读（兼容旧数据）" {
  let path = "tests/harness/.p3-tracker-legacy.jsonl"
  let legacy = "{\"path\":\"legacy.tmp\",\"created_at_ns\":1700000000123456789,\"ttl_seconds\":60}\n"
  match @mon.fs_write_atomic(path, legacy) {
    Err(_) => assert_true(false)
    Ok(_) => ()
  }
  let loaded = @action.ProductTracker::load(path)
  assert_eq(loaded.records.length(), 1)
  assert_eq(loaded.records[0].path, "legacy.tmp")
  assert_eq(loaded.records[0].ttl_seconds, 60)
  // 旧数据经 Double 有 ≈256ns 量化误差：只要求量级正确（允许误差 < 1e4 ns）
  let delta = loaded.records[0].created_at_ns - 1_700_000_000_123_456_789L
  let abs_delta = if delta < 0L { -delta } else { delta }
  assert_true(abs_delta < 10_000L)
  let _ = @mon.fs_remove(path)
}

///|
/// 真实墙钟保险：async 用例在每个时间敏感步骤前重装（async 测试会在
/// await 点交错，其他用例的 uninstall 可能翻转全局时钟）
fn ps_real() -> Unit {
  @rx.install_real_clock()
}

///|
async test "save/load 往返：重启后按真实时间推进仍能判定到期" {
  ps_real()
  let tracker = @action.ProductTracker::new().register("restart.tmp", 1)
  let path = "tests/harness/.p3-tracker-restart.jsonl"
  match tracker.save(path) {
    Err(_) => assert_true(false)
    Ok(_) => ()
  }
  // "重启"：新 tracker 实例从磁盘恢复（created_at_ns 来自持久化）
  let loaded = @action.ProductTracker::load(path)
  assert_eq(loaded.records.length(), 1)
  // 真实墙钟推进 ≥ TTL 后，恢复出的记录必须按绝对 created_at_ns 正常到期
  @async.sleep(1100)
  ps_real()
  assert_eq(loaded.expired_records(@action.now_ns()).length(), 1)
  let _ = @mon.fs_remove(path)
}

///|
test "load：文件不存在时返回空表（不崩溃）" {
  let tracker = @action.ProductTracker::load("E:/nonexistent-dir/nope.jsonl")
  assert_eq(tracker.records.length(), 0)
}
