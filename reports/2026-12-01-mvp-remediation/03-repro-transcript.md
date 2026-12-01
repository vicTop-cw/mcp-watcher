# 03 · 双根因取证记录（调试时间线还原）

> e2e 首跑「追踪表未登记 report.md」的完整排查路径，含每一步的决定性证据。
> 对应修复见 01 报告 §2。

## 阶段 A：C 侧排查（排除嫌疑）

1. 通读 `watch/watch_native_stubs.c`：独立后台线程持续阻塞式
   `ReadDirectoryChangesW` → 环形缓冲 1024 条 → `SetEvent` 唤醒。
   **C 侧不存在「MoonBit 阻塞期间不监听」的窗口**。
2. 打开 `MW_WATCH_DIAG` 计数复跑 harness：
   ```
   beat raw=4 dropped=0 pushed=4 k1=2 k2=2
   ```
   k1=2 = job-1.tmp ADDED + report.md ADDED。**report.md 的 create 事件已
   进入环形缓冲且 dropped=0** → 丢失点锁定 MoonBit 侧。

## 阶段 B：MoonBit 侧诊断（需要同步落盘）

stdout 重定向文件 + 进程被杀时缓冲丢失 → 常规 println 不可见。
临时给 C stub 加 `mw_diag_text`（每条 fopen/append/fclose 同步落盘），
watch 循环在 accept / reject / publish 三个决策点写诊断行。

**决定性输出（修复前）**：
```
[wl-diag] accept kind=1 job-1.tmp      ← create 进 pending
[wl-diag] accept kind=2 job-1.tmp      ← modify 覆盖同 key！
[wl-diag] publish ev=modify.* job-1.tmp  ← 只发布 modify
```

**根因一确认**：去抖表 path 单键尾沿覆盖，create 被同批 modify 吞掉。

## 阶段 C：修复一验证（前台诊断）

```
[wl-diag] publish ev=create.* job-1.tmp      ← R1 触发
[wl-diag] accept kind=1 report.md
[wl-diag] publish ev=create.* report.md      ← R2 触发！
=== tracker ===
{"path":...,"created_at_ns":"1796097525403000000","ttl_seconds":2}  ← 登记
```

## 阶段 D：第二故障（清扫不动）与根因二

harness 下一断言（45s 内 product.destroyed）失败，但 daemon 日志
（stdout 无缓冲修复后已可见）显示 R1/R2 事件链完整：

```
[sched-diag] fire rule=ttl-report ev=create report.md matched=true
[lifecycle] product.created path=...report.md
```

45s 内无 `product.expired` / `product.destroyed`、无 trash 目录 →
清扫任务零轮次。审查 watch 循环：**循环体无任何 await 让位点**，空闲
等待 `mw_watch_wait` 是 C FFI 内核阻塞——协作式 async 单线程下冻结整个
运行时线程，兄弟任务（TTL 清扫 / 时钟驱动）永久饿死。

**修复**：空闲等待改 `@async.sleep`（协作式让出）。

## 阶段 E：修复二验证

```
[ttl-e2e] ✓ 真实时间 8.0s 后观测到 product.destroyed
RESULT: PASS —— TTL 到期自动回收全链路贯通（真实时钟 8.0s）
（复跑 PASS，二连稳定）
```

## 诊断期间澄清的两个非缺陷

1. **残留 pidfile / daemon「消失」**：harness（bash/python 退出时 job
   object 连坐派生进程）导致 daemon 被连带终止，pidfile 未走优雅清理。
   非 mcp-watcher 缺陷；`stop` 命令的优雅停止路径在 e2e 中独立验证通过。
2. **poll=8 偏少**：诊断 beat 只在 C 线程收到事件时打印，poll 计数是
   事件时刻快照，非异常信号。

## 方法论备注

- 纯代码推理无法定位时，**同步落盘诊断 + 最小复现**是唯一可靠路径。
- C stub 的 `mw_diag_text` 已保留（`MW_WATCH_DIAG` 环境变量驱动），
  未来同类问题可复用。
