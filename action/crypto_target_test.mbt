// ============================================================================
// TEST-05：三目标加密覆盖对等化——js 真加密往返 / wasm 诚实降级锁定
//
// 原缺口：全仓唯一加密测试在 native 门控文件里，js（实际运行目标）零加密
// 用例、wasm 降级口径无回归网。本文件按目标门控补齐：
//   js   — 真实 Aes256GcmCipher 往返 + 错误口令 tag 失败 + 降级哨兵映射
//   wasm — encrypt/decrypt 一律 Err（可诊断，不写密文）
// ============================================================================

///|
/// js 目标：真实加密往返恒等（node:crypto AES-256-GCM）
#cfg(target="js")
test "js crypto：encrypt→decrypt 往返恒等" {
  let plain = "js roundtrip payload"
  let ct = match @action.encrypt_text(plain, Some("js-key")) {
    Ok(t) => t
    Err(e) => abort("js encrypt failed: " + e)
  }
  assert_true(ct.has_prefix(@action.CRYPT_PREFIX))
  match @action.decrypt_text(ct, Some("js-key")) {
    Ok(p) => assert_eq(p, plain)
    Err(e) => abort("js decrypt failed: " + e)
  }
}

///|
/// js 目标：错误口令 → tag 校验不过 → Err（不假成功）
#cfg(target="js")
test "js crypto：错误口令 tag 校验不过" {
  let ct = match @action.encrypt_text("secret", Some("right")) {
    Ok(t) => t
    Err(_) => abort("setup encrypt failed")
  }
  match @action.decrypt_text(ct, Some("wrong")) {
    Err(e) => assert_true(e.contains("tag 校验不过"))
    Ok(_) => abort("wrong-key decrypt must fail")
  }
}

///|
/// js 目标：缺前缀文本拒绝（与 native 同一三级校验契约）
#cfg(target="js")
test "js crypto：缺 MBPWCRYPT1 前缀返回 Err" {
  match @action.decrypt_text("plain text", Some("k")) {
    Err(e) => assert_true(e.contains("缺少 MBPWCRYPT1 前缀"))
    Ok(_) => abort("plain decrypt must fail")
  }
}

///|
/// wasm 目标：诚实降级——encrypt/decrypt 一律 Err 且不产生任何密文
#cfg(target="wasm")
test "wasm crypto：encrypt 诚实降级 Err" {
  match @action.encrypt_text("payload", Some("k")) {
    Err(e) => assert_true(e.contains("密码臂") || e.contains("失败"))
    Ok(_) => abort("wasm must not produce ciphertext")
  }
}

///|
#cfg(target="wasm")
test "wasm crypto：decrypt 诚实降级 Err" {
  match @action.decrypt_text(@action.CRYPT_PREFIX + "a:b:c", Some("k")) {
    Err(_) => ()
    Ok(_) => abort("wasm must not decrypt")
  }
}

///|
/// 三目标通用：is_encrypted_text 前缀判定 + 降级哨兵映射 Err 契约
/// （js/wasm 的 fallback 臂失败哨兵串在 run_crypto_action 必须映射为 Err）
test "crypto 通用：降级哨兵串映射契约" {
  assert_true(@action.is_crypto_failure_for_test("fallback:encrypt-error"))
  assert_false(@action.is_crypto_failure_for_test("MBPWCRYPT1 normal"))
}
