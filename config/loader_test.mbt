// ============================================================================
// config · 配置加载与校验单元测试
// ============================================================================

///|
/// 有效配置解析
test "valid_config: 解析成功" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-watch-1\",\"watch_dir\":\".\",\"recursive\":true,\"debounce_ms\":100,\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\",\"modify\"],\"patterns\":[\"**/*.txt\"],\"exclude\":[],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hello\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => {
      assert_eq(cfg.schema_version, 1)
      assert_eq(cfg.watch_id, "test-watch-1")
      assert_eq(cfg.watch_dir, ".")
      assert_eq(cfg.rules.length(), 1)
      let rule = cfg.rules[0]
      assert_eq(rule.id, "rule-1")
      assert_eq(rule.events.length(), 2)
      assert_eq(rule.patterns.length(), 1)
      assert_eq(rule.actions.length(), 1)
    }
    Err(_) => assert_true(false)
  }
}

///|
/// 缺少 watch_id 应报错
test "missing_watch_id: 报错" {
  let json = "{\"schema_version\":1,\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(err) => assert_true(err.contains("watch_id 不能为空"))
  }
}

///|
/// 空 watch_id 应报错
test "empty_watch_id: 报错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(err) => assert_true(err.contains("watch_id 不能为空"))
  }
}

///|
/// 缺少 watch_dir 应报错
test "missing_watch_dir: 报错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(err) => assert_true(err.contains("watch_dir 不能为空"))
  }
}

///|
/// schema_version < 1 应报错
test "invalid_schema_version: 报错" {
  let json = "{\"schema_version\":0,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(err) => assert_true(err.contains("schema_version 必须 >= 1"))
  }
}

///|
/// 缺少规则应报错
test "missing_rules: 报错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\"}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(err) => assert_true(err.contains("至少需要一条规则"))
  }
}

///|
/// 规则缺少 id 应报错
test "rule_missing_id: 报错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(err) => assert_true(err.contains("规则缺少 id"))
  }
}

///|
/// 规则缺少 events 应报错
test "rule_missing_events: 报错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(err) => assert_true(err.contains("缺少 events"))
  }
}

///|
/// 规则缺少 patterns 应报错
test "rule_missing_patterns: 报错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(err) => assert_true(err.contains("缺少 patterns"))
  }
}

///|
/// 规则缺少 actions 应报错
test "rule_missing_actions: 报错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(err) => assert_true(err.contains("缺少 actions"))
  }
}

///|
/// 规则 id 重复应报错
test "duplicate_rule_id: 报错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test1\"]}]},{\"id\":\"rule-1\",\"events\":[\"modify\"],\"patterns\":[\"**/*.txt\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test2\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(err) => assert_true(err.contains("规则 id 重复"))
  }
}

///|
/// 累积式校验 - 多个错误一次性报告
test "cumulative_validation: 多错误报告" {
  let json = "{\"schema_version\":0,\"watch_id\":\"\",\"watch_dir\":\"\",\"rules\":[]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(err) => {
      assert_true(err.contains("schema_version 必须 >= 1"))
      assert_true(err.contains("watch_id 不能为空"))
      assert_true(err.contains("watch_dir 不能为空"))
      assert_true(err.contains("至少需要一条规则"))
    }
  }
}

///|
/// debounce_ms 为负数应报错
test "negative_debounce_ms: 报错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"debounce_ms\":-1,\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(err) => assert_true(err.contains("debounce_ms 不能为负"))
  }
}

///|
/// 默认 schema_version 为 1
test "default_schema_version: 默认为1" {
  let json = "{\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => assert_eq(cfg.schema_version, 1)
    Err(_) => assert_true(false)
  }
}

///|
/// 默认 recursive 为 true
test "default_recursive: 默认为true" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => assert_eq(cfg.recursive, true)
    Err(_) => assert_true(false)
  }
}

///|
/// 默认 debounce_ms 为 0
test "default_debounce_ms: 默认为0" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => assert_eq(cfg.debounce_ms, 0)
    Err(_) => assert_true(false)
  }
}

///|
/// validate 函数公开入口
test "validate_function: 公开入口" {
  let cfg = @config.Config::default()
  match @config.validate(cfg) {
    Ok(_) => abort("empty config must fail")
    Err(err) => {
      assert_true(err.contains("watch_id 不能为空"))
      assert_true(err.contains("watch_dir 不能为空"))
      assert_true(err.contains("至少需要一条规则"))
    }
  }
}

///|
/// 带条件的规则解析
test "rule_with_condition: 解析成功" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*.txt\"],\"condition\":{\"kind\":\"size_gt\",\"expr\":\"1024\"},\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"large\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => {
      let rule = cfg.rules[0]
      match rule.condition {
        Some(cond) => {
          assert_eq(cond.kind, "size_gt")
          assert_eq(cond.expr, "1024")
        }
        None => assert_true(false)
      }
    }
    Err(_) => assert_true(false)
  }
}

///|
/// 带 exclude 的规则解析
test "rule_with_exclude: 解析成功" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"exclude\":[\"**/node_modules/**\",\"**/.git/**\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => assert_eq(cfg.rules[0].exclude.length(), 2)
    Err(_) => assert_true(false)
  }
}

///|
/// stop_after 字段解析
test "rule_with_stop_after: 解析成功" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"stop_after\":true,\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => assert_eq(cfg.rules[0].stop_after, true)
    Err(_) => assert_true(false)
  }
}

///|
/// 多动作规则解析
test "rule_with_multiple_actions: 解析成功" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"first\"]},{\"kind\":\"command\",\"argv\":[\"echo\",\"second\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => assert_eq(cfg.rules[0].actions.length(), 2)
    Err(_) => assert_true(false)
  }
}

///|
/// JSON 解析失败
test "invalid_json: 报错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\""
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(err) => assert_true(err.contains("JSON 解析失败"))
  }
}

///|
/// extensions 字段解析
test "extensions_field: 解析成功" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"extensions\":[\"ext1\",\"ext2\"],\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => assert_eq(cfg.extensions.length(), 2)
    Err(_) => assert_true(false)
  }
}

///|
/// watch_dir 存在性在加载时不做校验（运行时由 watch 后端检查）
test "watch_dir_existence_at_runtime: 加载时通过" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\"/nonexistent/path/that/does/not/exist\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => assert_true(true)
    Err(_) => assert_true(false)
  }
}

///|
/// 规则冲突检测：模式重叠
test "rule_conflict_detection: pattern_overlap" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*.txt\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test1\"]}]},{\"id\":\"rule-2\",\"events\":[\"create\"],\"patterns\":[\"**/*.txt\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test2\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) =>
      // 配置应成功加载，但应输出警告
      assert_eq(cfg.rules.length(), 2)
    Err(_) => assert_true(false)
  }
}

///|
/// 规则冲突检测：无冲突
test "rule_conflict_detection: no_conflict" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*.txt\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test1\"]}]},{\"id\":\"rule-2\",\"events\":[\"create\"],\"patterns\":[\"**/*.md\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test2\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => assert_eq(cfg.rules.length(), 2)
    Err(_) => assert_true(false)
  }
}

///|
/// 规则冲突检测：优先级提示
test "rule_conflict_detection: priority_warning" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*.txt\"],\"priority\":10,\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test1\"]}]},{\"id\":\"rule-2\",\"events\":[\"create\"],\"patterns\":[\"**/*.txt\"],\"priority\":5,\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test2\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => assert_eq(cfg.rules.length(), 2)
    Err(_) => assert_true(false)
  }
}

///|
/// 日志配置：默认启用
test "logging_config: default_enabled" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*.txt\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => {
      assert_eq(cfg.logging.enabled, true)
      assert_eq(cfg.logging.log_file, "mcp-watcher.log")
    }
    Err(_) => assert_true(false)
  }
}

///|
/// 日志配置：禁用日志
test "logging_config: disabled" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"logging\":{\"enabled\":false},\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*.txt\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => assert_eq(cfg.logging.enabled, false)
    Err(_) => assert_true(false)
  }
}

///|
/// 日志配置：自定义日志目录和文件名
test "logging_config: custom_dir_and_file" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"logging\":{\"enabled\":true,\"log_dir\":\"/var/log\",\"log_file\":\"mywatcher.log\"},\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*.txt\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => {
      assert_eq(cfg.logging.enabled, true)
      assert_eq(cfg.logging.log_dir, "/var/log")
      assert_eq(cfg.logging.log_file, "mywatcher.log")
    }
    Err(_) => assert_true(false)
  }
}

///|
/// 优先级级别：Critical
test "priority_level: critical" {
  assert_eq(@config.PriorityLevel::from_priority(100).to_string(), "Critical")
  assert_eq(@config.PriorityLevel::from_priority(150).to_string(), "Critical")
}

///|
/// 优先级级别：High
test "priority_level: high" {
  assert_eq(@config.PriorityLevel::from_priority(50).to_string(), "High")
  assert_eq(@config.PriorityLevel::from_priority(99).to_string(), "High")
}

///|
/// 优先级级别：Medium
test "priority_level: medium" {
  assert_eq(@config.PriorityLevel::from_priority(0).to_string(), "Medium")
  assert_eq(@config.PriorityLevel::from_priority(49).to_string(), "Medium")
}

///|
/// 优先级级别：Low
test "priority_level: low" {
  assert_eq(@config.PriorityLevel::from_priority(-1).to_string(), "Low")
  assert_eq(@config.PriorityLevel::from_priority(-50).to_string(), "Low")
}

///|
/// 优先级级别：Debug
test "priority_level: debug" {
  assert_eq(@config.PriorityLevel::from_priority(-100).to_string(), "Debug")
  assert_eq(@config.PriorityLevel::from_priority(-200).to_string(), "Debug")
}

///|
/// 规则冲突检测：事件类型冲突
test "rule_conflict_detection: event_type_conflict" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*.txt\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test1\"]}]},{\"id\":\"rule-2\",\"events\":[\"create\"],\"patterns\":[\"**/*.log\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test2\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => assert_eq(cfg.rules.length(), 2)
    Err(_) => assert_true(false)
  }
}

///|
/// 规则冲突检测：动作冲突
test "rule_conflict_detection: action_conflict" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*.txt\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]},{\"id\":\"rule-2\",\"events\":[\"create\"],\"patterns\":[\"**/*.txt\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => assert_eq(cfg.rules.length(), 2)
    Err(_) => assert_true(false)
  }
}

///|
/// 规则冲突检测：exclude 冲突
test "rule_conflict_detection: exclude_conflict" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*.txt\"],\"exclude\":[\"**/temp/**\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test1\"]}]},{\"id\":\"rule-2\",\"events\":[\"create\"],\"patterns\":[\"**/temp/**/*.txt\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"test2\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => assert_eq(cfg.rules.length(), 2)
    Err(_) => assert_true(false)
  }
}

// ============================================================================
// config · 验收门（schema v1.1 · PLAN-gates.md §一）解析与 fail-closed
// ============================================================================

///|
/// acceptance：全字段解析
test "acceptance: full field parse" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"agent-cli\",\"--run\"],\"acceptance\":{\"expect_exit\":0,\"stdout_contains\":[\"DONE\"],\"stdout_not_contains\":[\"ERROR\",\"Traceback\"],\"stderr_not_contains\":[\"panic\"],\"artifact_glob\":\"output/*.json\"}}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) =>
      match cfg.rules[0].actions[0].acceptance {
        Some(acc) => {
          assert_eq(acc.expect_exit, 0)
          assert_eq(acc.stdout_contains, ["DONE"])
          assert_eq(acc.stdout_not_contains, ["ERROR", "Traceback"])
          assert_eq(acc.stderr_not_contains, ["panic"])
          match acc.artifact_glob {
            Some(g) => assert_eq(g, "output/*.json")
            None => assert_true(false)
          }
        }
        None => assert_true(false)
      }
    Err(_) => assert_true(false)
  }
}

///|
/// acceptance：空对象 = 全缺省（expect_exit=0、数组空、无 artifact_glob）
test "acceptance: empty object defaults" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"],\"acceptance\":{}}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) =>
      match cfg.rules[0].actions[0].acceptance {
        Some(acc) => {
          assert_eq(acc.expect_exit, 0)
          assert_eq(acc.stdout_contains.length(), 0)
          assert_eq(acc.stdout_not_contains.length(), 0)
          assert_eq(acc.stderr_not_contains.length(), 0)
          match acc.artifact_glob {
            Some(_) => assert_true(false)
            None => ()
          }
        }
        None => assert_true(false)
      }
    Err(_) => assert_true(false)
  }
}

///|
/// 验收用例5：未知 acceptance 字段 → schema 错（fail-closed）
test "acceptance: unknown field fails closed" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"],\"acceptance\":{\"bogus_field\":1}}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(e) => assert_true(e.contains("acceptance"))
  }
}

///|
/// acceptance：字段类型错 → schema 错（fail-closed）
test "acceptance: wrong type fails closed" {
  let json1 = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"],\"acceptance\":{\"expect_exit\":\"zero\"}}]}]}"
  match @config.Config::from_json(json1) {
    Ok(_) => abort("empty config must fail")
    Err(e) => assert_true(e.contains("acceptance"))
  }
  let json2 = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"],\"acceptance\":{\"stdout_contains\":\"DONE\"}}]}]}"
  match @config.Config::from_json(json2) {
    Ok(_) => abort("empty config must fail")
    Err(e) => assert_true(e.contains("acceptance"))
  }
}

///|
/// 非 command 动作携带 acceptance → 报错（该字段只对 command 有语义）
test "acceptance: non-command action rejected" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"webhook\",\"target\":\"http://x\",\"acceptance\":{\"stdout_contains\":[\"x\"]}}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(e) => assert_true(e.contains("acceptance"))
  }
}

///|
/// 验收用例4：无 acceptance 字段 → 行为与 v1.0 完全一致（向后兼容锁）
test "acceptance: absent field backward compatible" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) =>
      match cfg.rules[0].actions[0].acceptance {
        Some(_) => assert_true(false)
        None => ()
      }
    Err(_) => assert_true(false)
  }
}

// ============================================================================
// config · 守卫门（schema v1.1 · PLAN-gates.md §二）解析与 fail-closed
// ============================================================================

///|
/// guard：全字段解析
test "guard: full field parse" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"guard\":{\"argv\":[\"test\",\"-z\",\"{{workdir}}/.agent.lock\"],\"on_fail\":\"skip\"},\"actions\":[{\"kind\":\"command\",\"argv\":[\"agent-cli\",\"--run\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) =>
      match cfg.rules[0].guard_spec {
        Some(g) => {
          assert_eq(g.argv, ["test", "-z", "{{workdir}}/.agent.lock"])
          assert_eq(g.on_fail, "skip")
        }
        None => assert_true(false)
      }
    Err(_) => assert_true(false)
  }
}

///|
/// guard：on_fail 缺省 → "skip"
test "guard: on_fail defaults to skip" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"guard\":{\"argv\":[\"test\",\"-z\",\"x\"]},\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) =>
      match cfg.rules[0].guard_spec {
        Some(g) => assert_eq(g.on_fail, "skip")
        None => assert_true(false)
      }
    Err(_) => assert_true(false)
  }
}

///|
/// guard：on_fail=stop 解析
test "guard: on_fail stop parses" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"guard\":{\"argv\":[\"test\",\"-z\",\"x\"],\"on_fail\":\"stop\"},\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) =>
      match cfg.rules[0].guard_spec {
        Some(g) => assert_eq(g.on_fail, "stop")
        None => assert_true(false)
      }
    Err(_) => assert_true(false)
  }
}

///|
/// guard：on_fail 非法值 → schema 错（fail-closed）
test "guard: invalid on_fail fails closed" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"guard\":{\"argv\":[\"test\"],\"on_fail\":\"crash\"},\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(e) => assert_true(e.contains("guard"))
  }
}

///|
/// guard：未知字段 → schema 错（fail-closed）
test "guard: unknown field fails closed" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"guard\":{\"argv\":[\"test\"],\"bogus\":1},\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(e) => assert_true(e.contains("guard"))
  }
}

///|
/// guard：空 argv → schema 错（fail-closed）
test "guard: empty argv fails closed" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"guard\":{\"argv\":[]},\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(e) => assert_true(e.contains("guard"))
  }
}

///|
/// 守卫验收用例4：无 guard 字段 → v1.0 行为不变（向后兼容锁）
test "guard: absent field backward compatible" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) =>
      match cfg.rules[0].guard_spec {
        Some(_) => assert_true(false)
        None => ()
      }
    Err(_) => assert_true(false)
  }
}

///|
/// 守卫验收用例3（加载期侧）：guard 程序不在白名单 → 加载成功（警告级，不阻断）
test "guard: program not in whitelist loads with warning" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"allowed_programs\":[],\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"guard\":{\"argv\":[\"agent-cli\",\"--probe\"],\"on_fail\":\"skip\"},\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => assert_eq(cfg.rules.length(), 1)
    Err(_) => assert_true(false)
  }
}

// ============================================================================
// EP-01a · internal 动作解析（op 必选 / message 仅 internal / fail-closed）
// ============================================================================

///|
/// internal 动作：op + message 正常解析
test "internal: op and message parse" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"internal\",\"op\":\"log_event\",\"message\":\"hit {file.name}\"}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => {
      let a = cfg.rules[0].actions[0]
      assert_eq(a.kind, "internal")
      match a.op {
        Some("log_event") => ()
        _ => assert_true(false)
      }
      match a.message {
        Some(m) => assert_eq(m, "hit {file.name}")
        None => assert_true(false)
      }
    }
    Err(_) => assert_true(false) // 忽略错误值
  }
}

///|
/// internal 动作：缺 op → schema 错（fail-closed）
test "internal: missing op is schema error" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"internal\"}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(e) => assert_true(e.contains("op"))
  }
}

///|
/// 非 internal 动作携带 op → schema 错（fail-closed）
test "internal: op on non-internal kind is schema error" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"],\"op\":\"log_event\"}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(e) => assert_true(e.contains("op"))
  }
}

///|
/// 非 internal 动作携带 message → schema 错（fail-closed）
test "internal: message on non-internal kind is schema error" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"],\"message\":\"x\"}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(e) => assert_true(e.contains("message"))
  }
}

///|
/// 向后兼容锁：v1.0 command 动作解析结果 op/message 为 None
test "internal: v1.0 command action unaffected" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-1\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => {
      let a = cfg.rules[0].actions[0]
      match a.op {
        None => ()
        Some(_) => assert_true(false)
      }
      match a.message {
        None => ()
        Some(_) => assert_true(false)
      }
    }
    Err(_) => assert_true(false)
  }
}

///|
/// EP-03b：interval 触发源——"interval:<ms>" 条目解析成功，保留进 rule.events
test "interval_rule: interval 条目解析成功" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-ivl\",\"events\":[\"interval:60000\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"tick\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => {
      let r = cfg.rules[0]
      assert_eq(r.events.length(), 1)
      assert_eq(r.events[0], "interval:60000")
    }
    Err(_) => assert_true(false)
  }
}

///|
/// EP-03b：interval 毫秒数非法应报错
test "interval_invalid_ms: 报错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-ivl\",\"events\":[\"interval:abc\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"tick\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(err) => assert_true(err.contains("interval 毫秒数非法"))
  }
}

///|
/// EP-03b：interval 间隔低于下限应报错
test "interval_too_small: 报错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-ivl\",\"events\":[\"interval:500\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"tick\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(err) => assert_true(err.contains("interval 触发间隔过小"))
  }
}

///|
/// EP-03b：interval-only 规则（无文件事件）豁免 patterns 要求
test "interval_only_rule: 无 patterns 放行" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-ivl\",\"events\":[\"interval:60000\"],\"patterns\":[],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"tick\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => assert_eq(cfg.rules.length(), 1)
    Err(_) => assert_true(false)
  }
}

///|
/// EP-03b：混合规则（interval + 文件事件）仍要求 patterns
test "interval_mixed_rule: 无 patterns 仍报错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"test-1\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"rule-ivl\",\"events\":[\"interval:60000\",\"modify\"],\"patterns\":[],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"tick\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(err) => assert_true(err.contains("缺少 patterns"))
  }
}

///|
/// UTF-8 BOM 容忍：Windows 记事本 / PowerShell 写入的 BOM 不应导致解析失败
test "bom_tolerance: 带 BOM 的配置仍可解析" {
  let json = "\u{FEFF}{\"schema_version\":1,\"watch_id\":\"bom-watch\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"r1\",\"events\":[\"create\"],\"patterns\":[\"**/*.txt\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => assert_eq(cfg.watch_id, "bom-watch")
    Err(_) => assert_true(false)
  }
}

// ============================================================================
// C-01 fail-closed：未知字段 / 未知 kind 一律报 schema 错（三规则链）
// ============================================================================

///|
/// rule 层未知字段（如把 condition 拼成 conditions）必须报错，不得静默忽略
test "fail_closed: rule 未知字段 conditions 报 schema 错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"conditions\":[{\"kind\":\"name_contains\",\"expr\":\".tmp\"}],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(e) =>
      assert_true(e.contains("未知字段") && e.contains("conditions"))
  }
}

///|
/// action 层未知字段必须报错
test "fail_closed: action 未知字段报 schema 错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"],\"bogus_field\":1}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(e) =>
      assert_true(e.contains("未知字段") && e.contains("bogus_field"))
  }
}

///|
/// condition 层未知字段必须报错
test "fail_closed: condition 未知字段报 schema 错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"condition\":{\"kind\":\"name_contains\",\"expr\":\".tmp\",\"bogus\":true},\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(e) => assert_true(e.contains("condition 含未知字段"))
  }
}

///|
/// condition 未知 kind 报 schema 错（文档曾列 age_seconds 等未实现 kind）
test "fail_closed: condition 未知 kind 报 schema 错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"condition\":{\"kind\":\"age_seconds\",\"expr\":\"3600\"},\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(e) =>
      assert_true(e.contains("kind 未知") && e.contains("age_seconds"))
  }
}

///|
/// 组合条件子条件未知 kind 同样报错（递归 fail-closed）
test "fail_closed: 组合条件子条件未知 kind 报 schema 错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"condition\":{\"kind\":\"all\",\"expr\":\"[{\\\"kind\\\":\\\"mime_contains\\\",\\\"expr\\\":\\\"image\\\"}]\"},\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(e) => assert_true(e.contains("子条件 kind 未知"))
  }
}

///|
/// condition 缺 kind 报 schema 错（空对象不再静默恒真）
test "fail_closed: condition 缺 kind 报 schema 错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"condition\":{},\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(e) => assert_true(e.contains("缺少必填字段 kind"))
  }
}

///|
/// CAP-03：index-only 配置（空 rules + index.enabled）合法；纯空配置仍拒绝
test "index_only: 空 rules + index.enabled 通过校验" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[],\"index\":{\"enabled\":true}}"
  match @config.Config::from_json(json) {
    Ok(cfg) => {
      assert_eq(cfg.rules.length(), 0)
      assert_true(cfg.index.enabled)
    }
    Err(_) => abort("index-only should pass")
  }
}

///|
test "index_only: 空 rules 且无 index 仍拒绝" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("empty config must fail")
    Err(e) => assert_true(e.contains("至少需要一条规则"))
  }
}

// ============================================================================
// index 段 fail-closed 回归（本次巡检修复）
//
// 旧实现用 jbool/jstr/jstr_array 宽松取值：「键存在但类型错」与「键缺失」
// 都返回 None / 空数组 → 拼错键（excludes）或漏写方括号（"exclude": "*.log"）
// 会静默变成「无排除规则」，"enabled": "true" 会静默按 false 处理（索引从不
// 启动）。以下用例先红后绿，钉住「畸形 index 段必须报 schema 错」。
// ============================================================================

///|
test "fail_closed: index 未知字段报 schema 错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[],\"index\":{\"enabled\":true,\"excludes\":[\"*.log\"]}}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("index 未知字段必须报错")
    Err(e) =>
      assert_true(e.contains("index 含未知字段") && e.contains("excludes"))
  }
}

///|
test "fail_closed: index.enabled 非布尔值报 schema 错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[],\"index\":{\"enabled\":\"true\"}}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("index.enabled 类型错必须报错")
    Err(e) => assert_true(e.contains("index.enabled 必须是布尔值"))
  }
}

///|
test "fail_closed: index.exclude 非数组报 schema 错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[],\"index\":{\"enabled\":true,\"exclude\":\"*.log\"}}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("index.exclude 类型错必须报错")
    Err(e) => assert_true(e.contains("index.exclude 必须是字符串数组"))
  }
}

///|
test "fail_closed: index.include 元素非字符串报 schema 错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[],\"index\":{\"enabled\":true,\"include\":[\"*.md\",1]}}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("index.include 元素类型错必须报错")
    Err(e) =>
      assert_true(e.contains("index.include 的元素必须是字符串"))
  }
}

///|
test "fail_closed: index.embed 未知字段报 schema 错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[],\"index\":{\"enabled\":true,\"embed\":{\"enabled\":true,\"modle\":\"x\"}}}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("index.embed 未知字段必须报错")
    Err(e) =>
      assert_true(
        e.contains("index.embed 含未知字段") && e.contains("modle"),
      )
  }
}

///|
test "index: 显式 null 段按缺省关闭处理（兼容既有配置，零回归）" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}],\"index\":null}"
  match @config.Config::from_json(json) {
    Ok(cfg) => assert_false(cfg.index.enabled)
    Err(e) => abort("index:null 应被接受，实际报错: " + e)
  }
}

// ============================================================================
// BUG-14 · 配置剩余宽松通道的 fail-closed 收口（本次巡检修复）
//
// index 段已在 BUG-12 收口，但 rule.events/patterns/exclude、顶层
// allowed_programs/extensions、logging 段、以及数值/布尔标量仍走宽松取值：
// 漏方括号、引号包数字、拼错键都会被静默当成「缺省」，配置校验全绿而行为
// 与用户意图相反。以下用例钉住「畸形配置必须报 schema 错」。
// ============================================================================

///|
test "fail_closed: rule.exclude 写成字符串报 schema 错（不再静默变空排除）" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"exclude\":\"*.log\",\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) =>
      abort(
        "exclude 写成字符串必须报错，实际 exclude 长度=" +
        cfg.rules[0].exclude.length().to_string(),
      )
    Err(e) =>
      assert_true(
        e.contains("exclude") && e.contains("必须是字符串数组"),
      )
  }
}

///|
test "fail_closed: rule.events 写成字符串报类型错（而非误导的缺少 events）" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"r\",\"events\":\"create\",\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("events 写成字符串必须报错")
    Err(e) => assert_true(e.contains("events 必须是字符串数组"))
  }
}

///|
test "fail_closed: allowed_programs 写成字符串报 schema 错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"allowed_programs\":\"echo\",\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("allowed_programs 写成字符串必须报错")
    Err(e) =>
      assert_true(e.contains("allowed_programs 必须是字符串数组"))
  }
}

///|
test "fail_closed: logging.enabled 引号包布尔报 schema 错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"logging\":{\"enabled\":\"false\"},\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) =>
      abort(
        "logging.enabled 非布尔值必须报错，实际 enabled=" +
        cfg.logging.enabled.to_string(),
      )
    Err(e) => assert_true(e.contains("logging.enabled 必须是布尔值"))
  }
}

///|
test "fail_closed: logging 未知字段报 schema 错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"logging\":{\"enable\":false},\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("logging 未知字段必须报错")
    Err(e) =>
      assert_true(e.contains("logging 含未知字段") && e.contains("enable"))
  }
}

///|
test "fail_closed: debounce_ms 引号包数字报 schema 错" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"debounce_ms\":\"100\",\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) =>
      abort(
        "debounce_ms 非数字必须报错，实际值=" +
        cfg.debounce_ms.to_string(),
      )
    Err(e) => assert_true(e.contains("debounce_ms 必须是整数"))
  }
}

///|
test "fail_closed: action.ttl 引号包数字报 schema 错（TTL 不再静默不登记）" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"allowed_programs\":[\"echo\"],\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"],\"ttl\":\"30\"}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("ttl 非数字必须报错")
    Err(e) => assert_true(e.contains("动作 ttl 必须是整数"))
  }
}

///|
/// BUG-15：schema 文档把「全部事件」写成 "*"，实现只收 "all"。
/// 现在两者等价（同一语义），文档与实现对齐。
test "events: '*' 与 'all' 等价（schema 文档口径）" {
  let star = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"r\",\"events\":[\"*\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  let all = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"r\",\"events\":[\"all\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match (@config.Config::from_json(star), @config.Config::from_json(all)) {
    (Ok(a), Ok(b)) => {
      // 原始条目按配置原样保留（"*" / "all"），二者语义等价由
      // EventType::from_string / rule.matches_event 统一解释
      assert_eq(a.rules[0].events.length(), 1)
      assert_eq(b.rules[0].events.length(), 1)
      assert_true(a.rules[0].events[0] == "*")
      assert_true(b.rules[0].events[0] == "all")
    }
    (Err(e), _) => abort("events:['*'] 应被接受，实际报错: " + e)
    (_, Err(e)) => abort("events:['all'] 应被接受，实际报错: " + e)
  }
}

// ============================================================================
// BUG-13/14/15 · 权限/验收门与命令参数的 fail-closed 收口（T0r5 巡检）
//
// parse_guard / parse_acceptance 旧实现对「键存在但不是 JSON 对象」落
// `_ => Ok(None)`，与「键缺失」一视同仁：`"guard": "test -f x"`（漏花括号）
// 会把守卫门静默关掉、`"acceptance": "..."` 会把验收门静默关掉——本应被
// 拦下的命令照常执行，配置校验却一路绿灯。action.argv 同理：非字符串元素
// 被静默丢弃、非数组静默当作缺省；顶层 rules 非数组也被静默忽略。以下用例
// 钉住「畸形配置必须报 schema 错」。
// ============================================================================

///|
test "fail_closed: guard 写成字符串报 schema 错（守卫门不得静默关闭）" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"allowed_programs\":[\"echo\",\"test\"],\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"guard\":\"test -f x\",\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) =>
      abort(
        "guard 写成字符串必须报错，实际 guard_spec 是否为空=" +
        (cfg.rules[0].guard_spec is None).to_string(),
      )
    Err(e) => assert_true(e.contains("guard 必须是 JSON 对象"))
  }
}

///|
test "fail_closed: acceptance 写成字符串报 schema 错（验收门不得静默关闭）" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"],\"acceptance\":\"stdout_contains DONE\"}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) =>
      abort(
        "acceptance 写成字符串必须报错，实际 acceptance 是否为空=" +
        (cfg.rules[0].actions[0].acceptance is None).to_string(),
      )
    Err(e) => assert_true(e.contains("acceptance 必须是 JSON 对象"))
  }
}

///|
test "fail_closed: guard/acceptance 显式 null 等价缺省（零回归）" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"allowed_programs\":[\"echo\"],\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"guard\":null,\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"],\"acceptance\":null}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) => {
      assert_true(cfg.rules[0].guard_spec is None)
      assert_true(cfg.rules[0].actions[0].acceptance is None)
    }
    Err(e) =>
      abort("guard/acceptance 显式 null 应等价缺省，实际报错: " + e)
  }
}

///|
test "fail_closed: action.argv 非字符串元素报 schema 错（不再静默丢弃）" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",42]}]}]}"
  match @config.Config::from_json(json) {
    Ok(cfg) =>
      abort(
        "argv 含非字符串元素必须报错，实际 argv 长度=" +
        cfg.rules[0].actions[0].argv.unwrap().length().to_string(),
      )
    Err(e) => assert_true(e.contains("argv") && e.contains("字符串"))
  }
}

///|
test "fail_closed: action.argv 非数组报 schema 错（不再静默当作缺省）" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"command\",\"argv\":\"echo hi\"}]}]}"
  match @config.Config::from_json(json) {
    Ok(_) => abort("argv 非数组必须报错")
    Err(e) => assert_true(e.contains("argv 必须是字符串数组"))
  }
}

///|
/// 构造只带一条规则的最小配置：condition 段由调用方以 JSON 片段注入。
/// 用于把「组合条件 expr 形状/合法性」的 fail-closed 断言写短。
fn cfg_with_condition(condition_json : String) -> String {
  "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"condition\":" +
  condition_json +
  ",\"actions\":[{\"kind\":\"command\",\"argv\":[\"echo\",\"hi\"]}]}]}"
}

///|
/// 组合条件 expr 形状必须与 kind 匹配：all/any 要数组，not 要对象。
///
/// 旧实现把「形状不符」直接放行（validate_condition_expr 的 `_ => Ok(())`），
/// 运行期 compile_condition 把对象当空数组 → all_of([]) 恒真 ⇒ 过滤条件
/// **静默消失**，规则退化为作用于全部文件（fail-open 链的最后一环）。
test "fail_closed: all/any 的 expr 非数组报 schema 错（不得退化为恒真）" {
  let as_object = "{\"kind\":\"all\",\"expr\":\"{\\\"kind\\\":\\\"name_contains\\\",\\\"expr\\\":\\\".tmp\\\"}\"}"
  match @config.Config::from_json(cfg_with_condition(as_object)) {
    Ok(cfg) =>
      abort(
        "all 的 expr 写成对象必须报错，实际条件 kind=" +
        cfg.rules[0].condition.unwrap().kind,
      )
    Err(e) => assert_true(e.contains("all") && e.contains("数组"))
  }
  let any_plain = "{\"kind\":\"any\",\"expr\":\".tmp\"}"
  match @config.Config::from_json(cfg_with_condition(any_plain)) {
    Ok(_) => abort("any 的 expr 写成裸字符串必须报错")
    // 裸字符串不是合法 JSON 数组：报「不是合法 JSON」或「必须是 JSON 数组」均可
    Err(e) => assert_true(e.contains("组合条件 any"))
  }
}

///|
test "fail_closed: not 的 expr 非对象报 schema 错（不得静默全阻断）" {
  let as_array = "{\"kind\":\"not\",\"expr\":\"[{\\\"kind\\\":\\\"name_contains\\\",\\\"expr\\\":\\\".tmp\\\"}]\"}"
  match @config.Config::from_json(cfg_with_condition(as_array)) {
    Ok(_) => abort("not 的 expr 写成数组必须报错")
    Err(e) => assert_true(e.contains("not") && e.contains("对象"))
  }
}

///|
test "fail_closed: 组合条件 expr 非法 JSON 报 schema 错（不再静默空组合）" {
  let bad = "{\"kind\":\"all\",\"expr\":\"not-json\"}"
  match @config.Config::from_json(cfg_with_condition(bad)) {
    Ok(_) => abort("all 的 expr 非法 JSON 必须报错")
    Err(e) => assert_true(e.contains("all") && e.contains("JSON"))
  }
}

///|
test "fail_closed: 嵌套组合条件的 expr 形状同样递归校验" {
  // all 的子条件是 any，而 any 的 expr 写成了对象 → 必须报错（递归 fail-closed）
  let nested = "{\"kind\":\"all\",\"expr\":\"[{\\\"kind\\\":\\\"any\\\",\\\"expr\\\":\\\"{}\\\"}]\"}"
  match @config.Config::from_json(cfg_with_condition(nested)) {
    Ok(_) => abort("嵌套 any 的 expr 形状不符必须报错")
    Err(e) => assert_true(e.contains("any") && e.contains("数组"))
  }
}

///|
test "零回归: 合法组合条件仍通过（all 数组 / not 对象）" {
  let ok_all = "{\"kind\":\"all\",\"expr\":\"[{\\\"kind\\\":\\\"size_gt\\\",\\\"expr\\\":\\\"100\\\"}]\"}"
  match @config.Config::from_json(cfg_with_condition(ok_all)) {
    Ok(cfg) => assert_eq(cfg.rules[0].condition.unwrap().kind, "all")
    Err(e) => abort("合法 all 条件不应报错: " + e)
  }
  let ok_not = "{\"kind\":\"not\",\"expr\":\"{\\\"kind\\\":\\\"name_contains\\\",\\\"expr\\\":\\\".bak\\\"}\"}"
  match @config.Config::from_json(cfg_with_condition(ok_not)) {
    Ok(cfg) => assert_eq(cfg.rules[0].condition.unwrap().kind, "not")
    Err(e) => abort("合法 not 条件不应报错: " + e)
  }
}

///|
test "fail_closed: 顶层 rules 非数组报 schema 错（index-only 下不得静默丢规则）" {
  let json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"index\":{\"enabled\":true},\"rules\":{\"id\":\"r\"}}"
  match @config.Config::from_json(json) {
    Ok(cfg) =>
      abort(
        "rules 非数组必须报错，实际规则数=" +
        cfg.rules.length().to_string(),
      )
    Err(e) => assert_true(e.contains("rules 必须是数组"))
  }
}

///|
/// 回归锁：`validate(cfg)` 对编程构造的空 guard.argv 不得越界崩溃。
///
/// 旧实现白名单校验里直接 `g.argv[0]` —— GuardSpec 是 pub(all) 结构，跳过
/// 文本解析（parse_guard 要求非空）直接构造配置时（测试 / 嵌入方 / 未来
/// API）会让**校验阶段** abort，把一个可报告的配置问题放大成进程崩溃。
test "validate: guard.argv 为空时不崩溃（越界防御）" {
  let g : @config.GuardSpec = { argv: [], on_fail: "skip", }
  let action = @config.ActionSpec::new(
    "command",
    Some(["cmd", "/c", "echo", "x"]),
    None,
    None,
    None,
  )
  let rule = @config.Rule::new(
    "g0",
    ["create"],
    ["*.tmp"],
    [],
    None,
    [action],
    false,
    0,
    Some(g),
  )
  let cfg : @config.Config = {
    schema_version: 1,
    watch_id: "t",
    watch_dir: ".",
    recursive: true,
    debounce_ms: 0,
    rules: [rule],
    allowed_programs: [],
    logging: { enabled: false, log_dir: "", log_file: "mcp-watcher.log", },
    extensions: [],
    index: @config.IndexConfig::new(),
  }
  // 校验照常返回（不 abort）；白名单为空 → 只会是成功 + 警告
  match @config.validate(cfg) {
    Ok(_) => ()
    Err(e) => assert_true(!e.contains("panic"))
  }
}
