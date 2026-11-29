// ============================================================================
// util/logger_test.mbt —— 日志 JSON 输出与时间口径
// ============================================================================

///|
test "log_to_json：数值字段后不得出现多余引号" {
  let log = @util.RuleTriggerLog::new("r1", "a.md", "Modify", 42L, 1)
  let s = @util.log_to_json(log)
  // 修复前会生成 "trigger_time_ns":42","start_time_ns" 这样的非法 JSON
  assert_true(s.contains("\"trigger_time_ns\":42,"))
  assert_true(s.contains(",\"start_time_ns\":"))
}

///|
test "log_to_json：start/end 为 null 时字段仍合法" {
  let log = @util.RuleTriggerLog::new("r1", "a.md", "Modify", 1L, 0)
  let s = @util.log_to_json(log)
  assert_true(s.contains("\"start_time_ns\":null"))
  assert_true(s.contains("\"end_time_ns\":null"))
}
