// action/trash_native.mbt —— trash 物理回收真实现（native 专属）
//
// 路径：moonbitlang/async 的 @fs 在 native 提供 mkdir/rename（有 C stub），
// 实测可用。js 目标无此 API，故由 trash_stub.mbt 门控降级；wasm fs 为
// unimplemented，一并 stub。
//
// P3 生命周期语义（T0r74）：回收目录由平铺 `.trash/<name>.<ts>` 改为
// **分桶可恢复**结构 `<watch_dir>/.mcp-watcher-trash/<时间戳>/<name>`——
// 每次回收独占一个以纳秒时间戳命名的子目录，据此可按桶整体还原
// （restore），避免多次同名回收互相覆盖、也便于按时间点回滚。

///|
/// 回收站根目录名（`<watch_dir>/.mcp-watcher-trash`；与 index 内置排除一致）
pub const TRASH_DIR_NAME = ".mcp-watcher-trash"

///|
/// trash 物理回收失败错误前缀（诊断输出契约）
const TRASH_FAIL_PREFIX = "trash 物理回收失败: "

///|
/// 类型化物理回收（native 真做实）：
/// 成功返回相对桶路径 `TRASH_DIR_NAME/<时间戳桶>`（单一数据源——事件消息
/// 必须复用该返回值拼桶路径，禁止调用方再自行取时钟拼桶名）；
/// 源文件不存在返回 `TrashError::NotFound`（崩溃窗口幂等口径）；
/// 其它失败返回 `TrashError::Failed(可诊断文本)`。
///
/// 桶名统一用 `now_ns()`（纳秒）——与"纳秒时间戳桶"文档口径一致，
/// 也与 sweep 事件消息同源。
pub async fn trash_file_typed(
  path : String,
  watch_dir : String,
) -> Result[String, TrashError] {
  if !@fs.exists(path) {
    return Err(TrashError::NotFound)
  }
  let trash_root = watch_dir + "/" + TRASH_DIR_NAME
  let bucket = Int64::to_string(now_ns())
  let file_name = base_name(path)
  try {
    @fs.mkdir(trash_root, recursive=true, allow_exist=true)
    @fs.mkdir(trash_root + "/" + bucket, recursive=true, allow_exist=true)
    @fs.rename(path, trash_root + "/" + bucket + "/" + file_name, replace=true)
    Ok(TRASH_DIR_NAME + "/" + bucket)
  } catch {
    e => Err(TrashError::Failed(TRASH_FAIL_PREFIX + e.to_string()))
  }
}

///|
/// 将文件移入 `<watch_dir>/<TRASH_DIR_NAME>/<时间戳>/<basename>`（native 真做实）。
///
/// - 每次回收生成独立的纳秒时间戳桶目录（幂等创建，允许已存在）；
/// - 桶内保留原文件名，因此同一文件的多次回收互不覆盖，可按桶还原；
/// - `trash_file_typed` 的字符串包装（老契约 `Result[Unit, String]` 保留，
///   现有调用与测试零改动）；桶路径证据请改用 typed 变体。
pub async fn trash_file(
  path : String,
  watch_dir : String,
) -> Result[Unit, String] {
  match trash_file_typed(path, watch_dir) {
    Ok(_) => Ok(())
    Err(TrashError::NotFound) =>
      Err(TRASH_FAIL_PREFIX + "源文件不存在（可能已被回收）")
    Err(TrashError::Failed(m)) => Err(m)
  }
}

///|
/// 取路径的文件名部分（兼容 \ 与 / 分隔符）。
fn base_name(path : String) -> String {
  let normalized = path.replace(old="\\", new="/")
  let parts = normalized.split("/")
  match parts.last() {
    Some(s) => s.to_owned()
    None => path
  }
}
