# 完成报告 · PLAN-gates.md（双门禁：守卫门 + 验收门）

- 任务：T0r163（fist-mbt 任务池，namespace=autoplan）
- 执行身份：autoclaw
- 日期：2026-11-26
- 判定对象：`fist-mbt/plans/PLAN-gates.md`（owner 2026-11-19 落盘计划态）
- 工作目录：`E:/IDEProjects/AI/mcp-watcher`（HEAD b1773aa）

---

## 一、判定结论

**已完整实施。** schema v1.1 双门禁（acceptance 验收门 + guard 守卫门）的解析、运行时判定、
生命周期事件接线、文档面（config-schema v1.1 + README + USAGE）全部在位，
计划 §一/§二 最少集验收用例逐条有测试覆盖，§三 红线（纯函数、零新依赖、无重试循环、
无策略引擎）逐条满足。本轮（2026-11-26）native 全量门复验全绿。

## 二、验收标准逐条对照（计划 §一 用例 1–5、§二 用例 1–4）

| # | 计划验收标准 | 实现落点 | 测试证据 |
|---|---|---|---|
| A1 | exit 0 + stdout_contains 命中 → accepted=true | `action/action.mbt::acceptance_check`（纯函数，AND 语义）+ `run_command_action` 接线（L299–413） | `action/acceptance_test.mbt`「exit0 + stdout_contains hit => accepted」及「stdout_contains requires all items」 |
| A2 | exit 0 + stdout_not_contains 命中 → accepted=false 且 product.invalid 事件在位 | `action/action.mbt::run_action`（L1152–1166：验收不过发 `product.invalid`，保留真实 exit_code 与输出原文，**不做自动重试**） | `action/acceptance_test.mbt`「stdout_not_contains hit => rejected」；native 门运行输出可见 `[lifecycle] product.invalid path=C:/tmp/combo-acc.tmp msg=stdout 缺少应含内容: DONE` |
| A3 | exit 0 + artifact_glob 无命中 → accepted=false | `artifact_glob_hit`（相对 watch_dir glob 存在性） | `action/acceptance_test.mbt`（artifact_hit=false 注入）+ `action/acceptance_native_test.mbt`「artifact_glob_hit: hits real file / no hit when file absent」真实目录枚举 |
| A4 | 无 acceptance 字段 → v1.0 行为完全一致（向后兼容锁） | `ActionOutcome::new` 缺省 `accepted = ok`（action.mbt L81–90）；loader 无字段 → None | `action/acceptance_native_test.mbt`「无 acceptance 字段 → v1.0 行为不变」 |
| A5 | validate 对未知 acceptance 字段报 schema 错（fail-closed） | `config/loader.mbt::parse_acceptance`（L105–150：未知字段/类型错一律 Err） | `config/loader_test.mbt`「acceptance: unknown field fails closed」「wrong type fails closed」；本轮 validate CLI 反例实测（见 §三） |
| G1 | guard exit 0 → actions 正常执行 | `action.mbt::run_guard`（复用 run_command + ExecPolicy）；`scheduler/scheduler.mbt` attach_rules/run_once 双路径接线（L154–215、L480–493） | `action/guard_native_test.mbt`「exit 0 => passed」+ scheduler 组合用例（native 门 295 例内） |
| G2 | guard 非 0 + on_fail=skip → actions 零执行、guard_fail 事件在位 | `scheduler.mbt::guard_fail_decision`（L334–340：skip=跳过/stop=退场，纯函数）；guard_fail 记 log + ExecRecord(kind="guard") | `action/guard_native_test.mbt`「nonzero exit => not passed」（reason 携带真实退出码）；scheduler guard 组合测试（`scheduler/guard_native_test.mbt`） |
| G3 | guard 程序不在 allowed_programs → 加载期警告 + 运行期拒绝 | 加载期：`config/loader.mbt` L989–1000 警告；运行期：`run_guard` 走同一 ExecPolicy（空白名单=拒绝一切） | `action/guard_test.mbt`「run_guard: policy denial => not passed」（reason 含「策略拒绝」）；native 门运行输出可见 `⚠️ 安全: 规则 'rule-1' 的 guard 程序 'test' 不在 allowed_programs 白名单中` |
| G4 | 无 guard 字段 → v1.0 行为不变（向后兼容锁） | loader 无字段 → None（`parse_guard` L468–506）；scheduler `match rule.guard_spec { None => 直接执行 }` | 既有 scheduler 全量测试（295 例）无 guard 规则路径回归 |
| D1 | 文档面：config-schema.md 升 v1.1 并登记字段 | `workbuddy/plan/config-schema.md` 抬头已为 **v1.1**，§5.1 acceptance / §5.2 guard 全字段登记（含缺省值与约束） | 文件抬头 L1–9 增量说明 |
| D2 | 文档面：README 四大支柱补「双门禁」一节 | `README.md` L51–62「双门禁（schema v1.1 · PLAN-gates.md）」节：门禁表 + 红线 | 同上 |
| R1 | 红线：纯函数判定、零新依赖、无重试循环、无策略引擎 | acceptance/guard 判定全部纯函数（字符串包含 + glob 存在性）；moon.mod 依赖未变（RX-MBT@0.4.6 / async / x）；验收不过只发事件不重试；guard 单命令无组合逻辑 | moon.mod 与 HEAD 版本一致；`guard_fail_decision` 纯函数 |

## 三、本轮全量验证（2026-11-26 实测）

| 面 | 命令 | 读数 |
|---|---|---|
| native check | `moon check --target native` | rc=0（仅告警，无 error；`&&` 链续跑为证） |
| native 全量测试 | `moon test --target native -j 1` | **Total tests: 295, passed: 295, failed: 0**（rc=0） |
| validate 正例 | `moon run --target native cmd/main validate --rules .fist-mbt/tmp/validate_gates_pos.json`（含 acceptance+guard 全字段） | `✓ 规则校验通过`，POS_RC=0 |
| validate 反例 | 同上，`validate_gates_neg.json`（`acceptance.bogus_field`） | `✗ 规则校验失败：规则 r1: acceptance 含未知字段: bogus_field`（fail-closed 生效） |

> 对拍物料：`.fist-mbt/tmp/validate_gates_pos.json` / `validate_gates_neg.json`（本轮新增，
> 与既有 `test_valid.json`/`test_invalid.json` 同目录约定）。

### js / wasm 门（既有阻塞，非本计划产物）

`moon check --target js` 本轮复现 **2 个 error，全部集中在未跟踪文件 `action/crypto.mbt:39/40`**
（`@rhop.RhopCipherAesGcmNative` 在 js 目标未定义），其余 js 轨文件（含双门禁全部测试）无 error。
根因（已核实）：固定依赖 **RX-MBT@0.4.6** 的 `rhop/moon.pkg` 将 `cipher_gcm.mbt` 门控为
`["native"]`；本地 RX-MBT 工作树（0.4.7，未发布）已去掉该门控。该破损属 **P3 加密转正
（他人未跟踪 WIP）**，两份计划均将其列为上游依赖（「加密转正：等 rx-mbt R1」），不在本计划
范围。此状态与 `workbuddy/plan/p1-kernel-t0r72-report-2026-11-25.md` §四.1 记录一致，
故按该报告口径**以 native 门为验收通道**。

## 四、缺口与风险

1. **validate CLI 退出码未接线**（既有小缺陷，非本计划验收标准）：`cmd_validate` 文档注释
   声称「0-通过 / 1-失败」，但 `cmd/main/main.mbt` L654 `let _ = cmd_validate(args)` 丢弃返回值，
   反例场景进程 rc 仍为 0。计划标准「validate 子命令对未知字段**报错**」已满足（错误已如实打印）；
   退出码接线为建议后续项（一行改动，但 cmd/main/main.mbt 含他人未提交 WIP，本轮未越界触碰）。
2. **js / wasm 门被 crypto.mbt WIP 阻塞**（§三）：解除方式二选一——RX-MBT 发布 0.4.7 后
   提升 moon.mod 固定版本；或过渡期将 `crypto.mbt` 按 trash 同款模式门控 native + stub。
   归属 P3 加密转正任务，非本任务处置。
3. `acceptance_check` 的 artifact 命中由调用方注入（`run_command_action` 内用
   `artifact_glob_hit` 真实枚举），纯函数面与 I/O 面分离清晰，无新增风险。

## 五、边界声明

- 未做 git 提交；未改动生成物（_build 等）；未触碰 `workbuddy/plan/` 侧 8 份已收口报告
  （仅只读引用 T0r72 报告作破损归属证据）。
- 本报告为 T0r163 交付物之一（另一份见 `2026-11-26-plan-ep01-actions-completion.md`）。
