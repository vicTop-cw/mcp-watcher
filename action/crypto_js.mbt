// action/crypto_js.mbt —— 产物加密密码臂（js 目标实现）
//
// js 目标使用 RX-MBT 的 `Aes256GcmCipher`（rhop/rhop_js.mbt，走 node:crypto 的
// PBKDF2-SHA256 + AES-256-GCM），token 形态与 native 实现逐字节同构：
//   base64(iv) : base64(tag) : base64(ct)
// 因此 `MBPWCRYPT1 aes-256-gcm <token>` 的落盘格式在 js / native 之间可互解。
//
// 注意：js 实现在 node crypto 失败时返回 "fallback:encrypt-error" 而非空串，
// crypto.mbt 的 encrypt_text 只有空 token 才判失败；此差异属上游既有行为，
// 调用方以 decrypt 能否还原作为最终判定（tag 校验不过即 Err）。

///|
/// js 密码臂：`Aes256GcmCipher`（node:crypto）
fn cipher_impl(password : String) -> Result[&@rhop.RhopCipher, String] {
  Ok(@rhop.Aes256GcmCipher::new(password))
}
