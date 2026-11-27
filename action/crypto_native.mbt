// action/crypto_native.mbt —— 产物加密密码臂（native 目标实现）
//
// RX-MBT 的纯 MoonBit AES-256-GCM 实现（rhop/cipher_gcm.mbt，FIPS-197 / NIST SP 800-38D
// 向量验证）仅在 native 目标参与编译，故本文件与 crypto_js.mbt / crypto_wasm.mbt
// 三选一参与构建（targets 门控见 action/moon.pkg）。
//
// 公开口径与 crypto.mbt 的注释保持一致：
//   KDF   : PBKDF2-HMAC-SHA256(password, salt="rx-mbt-rhop-salt-v1", 100000, 32B)
//   GCM   : AES-256-GCM，IV 12B + tag 16B，无 AAD
//   token : base64(iv) : base64(tag) : base64(ct)

///|
/// native 密码臂：`RhopCipherAesGcmNative`（纯 MoonBit 实现，无 OpenSSL / node:crypto）
fn cipher_impl(password : String) -> Result[&@rhop.RhopCipher, String] {
  Ok(@rhop.RhopCipherAesGcmNative::new(password))
}
