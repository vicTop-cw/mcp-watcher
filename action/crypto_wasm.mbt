// action/crypto_wasm.mbt —— 产物加密密码臂（wasm 目标：诚实降级）
//
// RX-MBT 的 AES-256-GCM 实现是 native（rhop/cipher_gcm.mbt）与 js（rhop/rhop_js.mbt）
// 双轨目标门控，wasm 目标没有任何可用密码臂。此处显式返回可诊断 Err：
// 宁可让 encrypt_text / decrypt_text 明确失败，也不伪造密文或把明文当初密文落盘。

///|
/// wasm 密码臂：无实现，返回可诊断错误（诚实降级）
fn cipher_impl(_password : String) -> Result[&@rhop.RhopCipher, String] {
  Err(
    "wasm 目标无 AES-256-GCM 密码臂（RX-MBT 仅提供 native / js 实现）",
  )
}
