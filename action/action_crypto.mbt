// ============================================================================
// CAP-02：加密作为可配置 DSL 动作（encrypt / decrypt）
//
// 库函数 encrypt_file / decrypt_file 已在 action/crypto.mbt 实现并有
// native 单测；本文件把它们接入 run_action 的 kind 分派，让用户规则
// 可以配置加密 / 解密动作（README 四大支柱动作的真实落地）。
//
// 字段契约（与 parse_action 白名单同步）：
//   target  — 目标文件路径，支持 §7 占位符（{file.path} {file.name}…）；
//             缺省 = 触发事件路径 ev.path
//   body    — 加密口令（明文存配置；None = 走 MCP_WATCHER_CRYPT_KEY
//             环境变量 / 内置缺省口令，与 crypto.mbt resolve_password 一致）
//
// 降级语义（CAP-02 收口）：native 真做实 AES-256-GCM；js/wasm 的
// fallback 臂失败时以哨兵串返回（如 "fallback:encrypt-error"），此处
// 统一映射为 Err，绝不静默把失败当成功（防假成功落盘）。
// ============================================================================

///|
/// encrypt/decrypt 哨兵串前缀（crypto_js/crypto_wasm 降级臂约定）
const CRYPTO_FAIL_PREFIX : String = "fallback:"

///|
/// 判断结果串是否为降级哨兵（js/wasm crypto 臂失败标记）
fn is_crypto_failure(sentinel : String) -> Bool {
  sentinel.has_prefix(CRYPTO_FAIL_PREFIX)
}

///|
/// 测试可见包装（TEST-05 锁定降级哨兵映射契约）
pub fn is_crypto_failure_for_test(sentinel : String) -> Bool {
  is_crypto_failure(sentinel)
}

///|
/// 执行加密 / 解密动作（kind = "encrypt" / "decrypt"）
///
/// 返回 ActionOutcome：ok=文件操作成功；stderr=可诊断错误原文；
/// stdout=操作字节数文本。不产生退出码语义（exit_code 恒 0/-1）。
fn run_crypto_action(
  spec : @config.ActionSpec,
  ev : @watch.FsEvent,
  watch_dir : String,
  watch_id : String,
) -> ActionOutcome {
  // 目标路径：占位符展开，缺省触发事件路径
  let target_path = match spec.target {
    Some(tpl) if tpl != "" => {
      let (rendered, _warnings) = render_placeholders(
        tpl, ev, watch_dir, watch_id,
      )
      rendered
    }
    _ => ev.path
  }
  let key = match spec.body {
    Some(k) if k != "" => Some(k)
    _ => None
  }
  let file_result = if spec.kind == "encrypt" {
    encrypt_file(target_path, key)
  } else {
    decrypt_file(target_path, key)
  }
  match file_result {
    Ok(bytes) =>
      ActionOutcome::{
        kind: spec.kind,
        ok: true,
        exit_code: 0,
        stdout: target_path + " " + bytes.to_string() + " bytes",
        stderr: "",
        accepted: true,
        acceptance_reason: "",
      }
    Err(e) =>
      // 哨兵串映射：js/wasm 降级失败必须以 Err 呈现，不静默成功
      if is_crypto_failure(e) {
        ActionOutcome::{
          kind: spec.kind,
          ok: false,
          exit_code: -1,
          stdout: "",
          stderr: "产物加密失败：" +
          e +
          "（当前目标无 crypto 臂，动作拒绝执行）",
          accepted: false,
          acceptance_reason: e,
        }
      } else {
        ActionOutcome::{
          kind: spec.kind,
          ok: false,
          exit_code: -1,
          stdout: "",
          stderr: e,
          accepted: false,
          acceptance_reason: e,
        }
      }
  }
}
