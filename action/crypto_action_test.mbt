// ============================================================================
// CAP-02：encrypt / decrypt 作为 DSL action 的接入测试（native 门控——
// crypto 真做实臂仅在 native 可用；js/wasm 走降级哨兵映射 Err 契约）
// ============================================================================

///|
/// 加密动作：对真实文件执行，文件内容变为 MBPWCRYPT1 密文
#cfg(target="native")
async test "encrypt action：真实加密文件内容（占位符路径）" {
  let dir = ".p3-crypto-action"
  let _ = @fs.mkdir(dir, recursive=true, allow_exist=true)
  let f = dir + "/secret.txt"
  let _ = @mon.fs_write_atomic(f, "hello mcp-watcher")
  let spec = @config.ActionSpec::new(
    "encrypt",
    None,
    Some("{file.path}"),
    Some("unit-test-key"),
    None,
  )
  let ev = @watch.FsEvent::new(@config.EventType::Create, f, false, 0, 0)
  let policy = @action.build_policy([])
  let result = @action.run_action(
    spec,
    ev,
    policy,
    { enabled: false, log_dir: "", log_file: "mcp-watcher.log", },
    "/tmp",
  )
  match result {
    Ok(o) => {
      if !o.ok {
        abort("ENC-FAIL: " + o.stderr)
      }
      match @mon.fs_read_text(f) {
        Ok(ct) => assert_true(ct.has_prefix(@action.CRYPT_PREFIX))
        Err(_) => abort("read-back failed")
      }
    }
    Err(e) => abort("ENC-ERR: " + e)
  }
  let _ = @mon.fs_remove(f)
  let _ = @mon.fs_remove(dir)
}

///|
/// 解密动作：密文文件还原为明文（与加密动作构成往返）
#cfg(target="native")
async test "decrypt action：真实解密还原明文（往返恒等）" {
  let dir = ".p3-crypto-action2"
  let _ = @fs.mkdir(dir, recursive=true, allow_exist=true)
  let f = dir + "/roundtrip.txt"
  let enc_spec = @config.ActionSpec::new(
    "encrypt",
    None,
    Some("{file.path}"),
    Some("unit-test-key"),
    None,
  )
  let dec_spec = @config.ActionSpec::new(
    "decrypt",
    None,
    Some("{file.path}"),
    Some("unit-test-key"),
    None,
  )
  let _ = @mon.fs_write_atomic(f, "roundtrip payload")
  let ev = @watch.FsEvent::new(@config.EventType::Create, f, false, 0, 0)
  let policy = @action.build_policy([])
  let r1 = @action.run_action(
    enc_spec,
    ev,
    policy,
    { enabled: false, log_dir: "", log_file: "mcp-watcher.log", },
    "/tmp",
  )
  assert_true(
    match r1 {
      Ok(o) => o.ok
      Err(_) => false
    },
  )
  let r2 = @action.run_action(
    dec_spec,
    ev,
    policy,
    { enabled: false, log_dir: "", log_file: "mcp-watcher.log", },
    "/tmp",
  )
  assert_true(
    match r2 {
      Ok(o) => o.ok
      Err(_) => false
    },
  )
  match @mon.fs_read_text(f) {
    Ok(plain) => assert_eq(plain, "roundtrip payload")
    Err(_) => abort("read-back failed")
  }
  let _ = @mon.fs_remove(f)
  let _ = @mon.fs_remove(dir)
}

///|
/// 错误口令：加密成功但解密 tag 校验不过 → 动作 Err（可诊断，不假成功）
#cfg(target="native")
async test "decrypt action：错误口令返回 Err（tag 校验不过）" {
  let dir = ".p3-crypto-action3"
  let _ = @fs.mkdir(dir, recursive=true, allow_exist=true)
  let f = dir + "/wrong-key.txt"
  let enc_spec = @config.ActionSpec::new(
    "encrypt",
    None,
    Some("{file.path}"),
    Some("right-key"),
    None,
  )
  let dec_spec = @config.ActionSpec::new(
    "decrypt",
    None,
    Some("{file.path}"),
    Some("wrong-key"),
    None,
  )
  let _ = @mon.fs_write_atomic(f, "payload")
  let ev = @watch.FsEvent::new(@config.EventType::Create, f, false, 0, 0)
  let policy = @action.build_policy([])
  let r1 = @action.run_action(
    enc_spec,
    ev,
    policy,
    { enabled: false, log_dir: "", log_file: "mcp-watcher.log", },
    "/tmp",
  )
  assert_true(
    match r1 {
      Ok(o) => o.ok
      Err(_) => false
    },
  )
  let r2 = @action.run_action(
    dec_spec,
    ev,
    policy,
    { enabled: false, log_dir: "", log_file: "mcp-watcher.log", },
    "/tmp",
  )
  match r2 {
    Err(e) => assert_true(e.contains("tag 校验不过"))
    Ok(_) => abort("wrong-key decrypt must not succeed")
  }
  let _ = @mon.fs_remove(f)
  let _ = @mon.fs_remove(dir)
}

///|
/// loader：未知 kind 配置期即拒绝（fail-closed，含 encrypt/decrypt 放行）
test "loader：kind 全集白名单（encrypt 放行 / 未知拒绝）" {
  let ok_json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"encrypt\",\"target\":\"{file.path}\",\"body\":\"k\"}]}]}"
  match @config.Config::from_json(ok_json) {
    Ok(cfg) => assert_eq(cfg.rules[0].actions[0].kind, "encrypt")
    Err(_) => abort("encrypt should pass")
  }
  let bad_json = "{\"schema_version\":1,\"watch_id\":\"t\",\"watch_dir\":\".\",\"rules\":[{\"id\":\"r\",\"events\":[\"create\"],\"patterns\":[\"**/*\"],\"actions\":[{\"kind\":\"bogus_kind\"}]}]}"
  match @config.Config::from_json(bad_json) {
    Ok(_) => abort("unknown kind must fail")
    Err(e) => assert_true(e.contains("kind 未知"))
  }
}

///|
/// TEST-09：decrypt 对非密文（缺 MBPWCRYPT1 前缀）返回可诊断 Err，不改文件
/// （@mon fs_* 是 native C FFI；js/wasm 无文件实现，文件级测试仅 native）
#cfg(target="native")
async test "decrypt 错误路径：缺前缀明文返回 Err（文件不被覆盖）" {
  let dir = ".p3-crypto-action4"
  let _ = @fs.mkdir(dir, recursive=true, allow_exist=true)
  let f = dir + "/plain.txt"
  let _ = @mon.fs_write_atomic(f, "plain text not ciphertext")
  let spec = @config.ActionSpec::new(
    "decrypt",
    None,
    Some("{file.path}"),
    Some("k"),
    None,
  )
  let ev = @watch.FsEvent::new(@config.EventType::Create, f, false, 0, 0)
  let r = @action.run_action(
    spec,
    ev,
    @action.build_policy([]),
    { enabled: false, log_dir: "", log_file: "m.log", },
    "/tmp",
  )
  match r {
    Err(e) => assert_true(e.contains("缺少 MBPWCRYPT1 前缀"))
    Ok(_) => abort("plain text decrypt must fail")
  }
  // 文件内容未被动作覆盖（错误路径零副作用）
  match @mon.fs_read_text(f) {
    Ok(plain) => assert_eq(plain, "plain text not ciphertext")
    Err(_) => abort("file must be intact")
  }
  let _ = @mon.fs_remove(f)
  let _ = @mon.fs_remove(dir)
}

///|
/// TEST-09：encrypt/decrypt 对不存在文件返回 Err（可诊断，不 panic）
#cfg(target="native")
async test "crypto 错误路径：目标文件不存在返回 Err" {
  let spec = @config.ActionSpec::new(
    "encrypt",
    None,
    Some(".p3-crypto-missing/no-such-file.txt"),
    Some("k"),
    None,
  )
  let ev = @watch.FsEvent::new(
    @config.EventType::Create,
    ".p3-crypto-missing/no-such-file.txt",
    false,
    0,
    0,
  )
  let r = @action.run_action(
    spec,
    ev,
    @action.build_policy([]),
    { enabled: false, log_dir: "", log_file: "m.log", },
    "/tmp",
  )
  match r {
    Err(e) => assert_true(e.contains("读取失败"))
    Ok(_) => abort("missing file must fail")
  }
}
