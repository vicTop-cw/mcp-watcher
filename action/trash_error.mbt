// action/trash_error.mbt —— trash 回收错误的类型化契约（三目标共用）
//
// 背景（T0r 复审口径）：sweep 需要区分「源已不存在」（崩溃窗口幂等：
// 上次回收成功但持久化前宕机，重启后记录仍在但文件已入桶）与「真实失败」
// （Io / 不支持等，保留记录下轮重试）。禁止解析错误字符串——字符串是
// 诊断层契约，不是控制流契约。
//
// 语义：
//   NotFound  - 源文件已不在原路径。sweep 按"已回收"幂等收口：
//               移除记录 + 发 product.destroyed（message=already-gone）。
//   Failed(m) - 真实失败。sweep 保留追踪记录与原文件，记
//               `[lifecycle] product.trash_failed`，下一轮重试。

///|
#derive(Eq, Debug)
pub(all) enum TrashError {
  /// 源文件已不在原路径（崩溃窗口幂等口径）
  NotFound
  /// 真实失败（Io / 目标不支持 / 路径异常等），携带可诊断文本
  Failed(String)
}

///|
pub extend TrashError with @moonbitlang/core/debug.Debug::{to_repr}
