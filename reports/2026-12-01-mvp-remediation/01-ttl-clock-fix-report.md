# 01 · TTL 时钟口径与到期自动回收全链路修复报告

> 日期：2026-12-01 ｜ 提交：`932ab2d` ｜ 批次：初审驳回修复（复审佐证）

## 1. 初审驳回三项与对应修复

| # | 驳回理由 | 修复 | 证据 |
|---|---------|------|------|
| 1 | 毫秒时钟与纳秒 TTL 计算不一致，阻断到期自动回收 | `now_ns()` 单一时间口径（`@rx.real_now()` 毫秒 × `NS_PER_MILLISECOND=1_000_000L` 具名常量）；`register_at` 显式时刻登记；追踪表纳秒以**十进制字符串**无损序列化（Double 精度防截断，epoch ns ≈ 1.7e18 > 2^53），`load` 双格式兼容旧 Number 格式 | `action/action.mbt`、`action/p3_persist_native_test.mbt` 位级往返断言 `1_700_000_000_123_456_789L` |
| 2 | 测试绕过真实计时 | `p3_ttl_test` 受控墙钟真实推进（1999ms 不到期 / 2000ms 到期边界）；`p3_lifecycle_native_test` 真实墙钟 + `@async.sleep(1100)` 真实计时；`p3_persist_native_test` 重启后真实时间到期判定 | native 344/344 全绿 |
| 3 | 集成样例仅执行 echo，不能证明核心 MVP 贯通 | 新增 `tests/harness/ttl_lifecycle/run.py`：两级规则链 **R1 真实执行 python 子进程生成 report.md → R2 登记 TTL（ttl=2s, cleanup=trash）→ 守护进程真实时间清扫物理回收**，fs/log/tracker 三类断言 + 回收桶还原断言 | 本报告 §4 |

## 2. 本轮新发现的两个深层缺陷（调试取证）

e2e 首跑暴露规则链事件丢失，经 C 侧诊断计数（`MW_WATCH_DIAG`：raw/pushed/kind 计数）+ MoonBit 侧同步落盘诊断行定位：

### 2.1 根因一：去抖合并吞掉 create 事件

- **现象**：python `write_text` 生成 report.md 的 create 事件未触发 R2（C 侧 k1=2 证明 ADDED 已入环形缓冲）。
- **定位**：watch 循环去抖表按 **path 单键合并、尾沿覆盖**。同 path 的 `create→modify` 连发（python 写文件必然成对，且同一 poll batch 到达）在 pending 中互相覆盖，发布时只剩 `modify.*`——规则按 `events=["create"]` 订阅时 create 整类丢失。
- **修复**：去抖 key 改为 `(path, event_type)`（`p + "\u{1f}" + event_name(fe)`）。同类型多次事件仍尾沿去抖；不同类型独立投递，事件语义与规则订阅解耦。
- **位置**：`watch/watch_native_loop.mbt`（pending 逻辑）。

### 2.2 根因二：C FFI 阻塞饿死兄弟任务

- **现象**：R1→R2 登记贯通后，TTL 清扫任务 45s 内零轮次（无 `product.expired` / `product.destroyed`、无回收目录）。
- **定位**：`watch_loop_native` 空闲等待用 `mw_watch_wait`（**C FFI 内核等待，永不 yield**）。MoonBit 协作式 async 单线程下 FFI 阻塞冻结整个运行时线程；watch 循环体无任何 await 让位点 → 同任务组的 TTL 清扫、时钟驱动、热重载定时器全部永久饿死。R1/R2 能触发是因为全在 watch 任务内同步闭环。
- **修复**：空闲等待改 `@async.sleep`（协作式让出），保留 50ms 活跃 / 200ms 空闲退避节奏。CPU 影响可忽略（poll 为 μs 级；原 CPU 洪流真实来源是 rx 订阅 LAST_WRITE 的写自激，非循环节奏）。C 侧 `mw_watch_wait` 实现保留（诊断与可选低延迟唤醒），MoonBit 侧解除绑定。
- **位置**：`watch/watch_native_loop.mbt`（循环空闲分支）。

### 2.3 附带修复：daemon 日志不可见

- 孤儿进程 stdout 重定向到 `.mcp-watch.log` 后走 C stdio 全缓冲，长驻进程不退出 → 日志长期停留缓冲区，生命周期事件无法作为 e2e 证据源。
- **修复**：`win_sys.c` 新增 `mw_stdout_unbuffered()`（`setvbuf(stdout, NULL, _IONBF, 0)`），main 入口最早处调用。
- **位置**：`cmd/main/win_sys.c`、`cmd/main/main.mbt`。

## 3. 门禁读数（2026-12-01 实测，详见 02-gate-readings.md）

| 门禁 | 读数 | 结果 |
|------|------|------|
| `moon check --target native/js/wasm --deny-warn` | 0 errors / 0 warnings ×3 | ✅ rc=0 |
| `moon test --target native` | 344/344 | ✅ |
| `moon test --target js` | 234/234 | ✅ |
| `moon test --target wasm` | 227/227 | ✅ |
| `moon fmt --check`（本批变更文件） | rc=0 | ✅ |
| `moon build --target native cmd/main` | rc=0 | ✅ |
| e2e basic / deny / multi-root | RESULT: PASS ×3 | ✅ |
| e2e ttl_lifecycle | RESULT: PASS（真实时钟 8.0s，二连稳定） | ✅ |

## 4. TTL e2e 全链路（真实时钟，无虚拟时间注入）

```
create job-1.tmp（trigger，独立进程动作）
  → R1 gen-report：command 真实执行 python 生成 report.md（非 echo）
  → R2 ttl-report：create report.md 命中，登记 ttl=2s / cleanup=trash
    → 追踪表 .mcp-watch.ttl 登记（{"path":...,"created_at_ns":"1796...","ttl_seconds":2}）
  → 守护进程真实时间周期清扫（登记后 8.0s 观测）
    → product.expired → trash 物理回收（.mcp-watcher-trash/<纳秒桶>/report.md）
    → product.destroyed → 追踪表移除
断言：原路径消失 / 桶内同名同内容 / 未登记的 job-1.tmp 未被误回收 /
追踪表 1 行变 0 行 / 日志事件链四元素齐全 / 回收桶整体还原内容一致
```

## 5. 生产守护重启验证

新 exe（12:15 构建）重启两个生产守护并 `status` 确认存活：

| watch_id | watch_dir | pid |
|----------|-----------|-----|
| ideprojects-ai | E:/IDEProjects/AI | 117292 |
| work-clip | D:/work/clip | 25468 |
