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

///|
test "Logger：缓冲区轮转真正生效（保留最近 cap 条）" {
  let cfg = @config.LoggingConfig::new()
  let logger = @util.Logger::new(cfg)
  // 默认容量 1000，先验证常规累积
  for i in 0..<3 {
    let _ = logger.log_trigger("r" + i.to_string(), "a.md", "Modify", 1)
  }
  assert_eq(logger.buffer_len(), 3)
  // 容量压到 2，继续写 3 条：只应保留最后 2 条
  let small = @util.Logger::new(cfg)
  let capped = @util.Logger::{ ..small, max_buffer_size: 2, }
  for i in 0..<5 {
    let _ = capped.log_trigger("r" + i.to_string(), "a.md", "Modify", 1)
  }
  assert_eq(capped.buffer_len(), 2)
  let snap = capped.snapshot()
  assert_eq(snap.at(0).rule_id, "r3")
  assert_eq(snap.at(1).rule_id, "r4")
}

///|
test "Logger：容量非正不缓存且不越界" {
  let cfg = @config.LoggingConfig::new()
  let logger = @util.Logger::new(cfg)
  let zero = @util.Logger::{ ..logger, max_buffer_size: 0, }
  let _ = zero.log_trigger("r1", "a.md", "Modify", 1)
  assert_eq(zero.buffer_len(), 0)
  let neg = @util.Logger::{ ..logger, max_buffer_size: -5, }
  let _ = neg.log_trigger("r2", "a.md", "Modify", 1)
  assert_eq(neg.buffer_len(), 0)
}

///|
test "Logger：drain 取走后缓冲清空，snapshot 不影响缓冲" {
  let cfg = @config.LoggingConfig::new()
  let logger = @util.Logger::new(cfg)
  let _ = logger.log_trigger("r1", "a.md", "Modify", 1)
  let _ = logger.log_trigger("r2", "b.md", "Delete", 2)
  assert_eq(logger.snapshot().length(), 2)
  assert_eq(logger.buffer_len(), 2)
  let taken = logger.drain()
  assert_eq(taken.length(), 2)
  assert_eq(logger.buffer_len(), 0)
}

///|
test "Logger：disabled 时不入缓冲" {
  let cfg = @config.LoggingConfig::{
    ..@config.LoggingConfig::new(),
    enabled: false,
  }
  let logger = @util.Logger::new(cfg)
  let _ = logger.log_trigger("r1", "a.md", "Modify", 1)
  assert_eq(logger.buffer_len(), 0)
}
