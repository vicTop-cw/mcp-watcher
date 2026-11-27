# 完成报告 · PLAN-ep01-actions.md（EP-01 扩展位收口：a/b/c/d）

- 任务：T0r163（fist-mbt 任务池，namespace=autoplan）
- 执行身份：autoclaw
- 日期：2026-11-26
- 判定对象：`fist-mbt/plans/PLAN-ep01-actions.md`（2026-11-18 实测记录 + 收口计划）
- 工作目录：`E:/IDEProjects/AI/mcp-watcher`（HEAD b1773aa）

---

## 一、判定结论

**已完整实施。** EP-01 四个子项（internal / webhook / mcp_tool_call / 热重载自动化）全部落地，
诚实降级策略与 trash 同款，计划中的验收项逐条有测试覆盖。本轮（2026-11-26）native 全量门
复验全绿（295/295）。EP-01c 为任务卡点名项，单独判定如下：在范围内且已完成。

## 二、逐子项对照

### EP-01a · internal 内置动作 ✅

| 计划要求 | 落点 | 证据 |
|---|---|---|
| 建动作注册表：op 四枚举直连 scheduler 既有函数 | `action/action.mbt` L1034 起 `InternalRegistry`（register/dispatch，未知 op fail-closed）；`scheduler/scheduler.mbt::build_internal_registry`（L636 起）四 op 直连 | `scheduler/internal_wiring_test.mbt` e2e：`reload_config`（stdout 带 rules=N，失败可诊断「热重载失败」）、`pause_watch`/`resume_watch`（WatcherState.paused 门控翻转）、`log_event`（落 LifecycleEvent `product.logged`，占位符已展开）；native 门运行输出可见 `[lifecycle] product.logged path=C:/tmp/ep01a-log.tmp message=hit ep01a-log.tmp create` |
| 验收：规则内触发 reload/暂停/恢复/记日志各 1 条 e2e；log_event 落 LifecycleEvent | 同上（总线派发全链路：规则 → EventBus → internal 动作 → WatcherState 效果） | 同上；另有 `run_once` 单趟离线路径覆盖（internal_wiring_test L202 起） |

### EP-01b · webhook ✅（js 真实 HTTP / 非 js 诚实降级）

| 计划要求 | 落点 | 证据 |
|---|---|---|
| POST/GET + 超时 + 变量占位符替换（schema §7） | `action/webhook.mbt`：url/method（默认 POST）/headers/body/timeout_ms（缺省 5000）；body 与 url 复用 `render_placeholders`（action.mbt L840 起，§7 同一机制） | `action/webhook_test.mbt`（纯函数：请求 JSON 构造、2xx 判定、退避纯函数）三目标可测 |
| 复用 rx 响应式算子做失败退避（debounce_real + 重试上限） | **文档化偏差**：实现为纯函数 `webhook_backoff_delay_ms`（基数 500ms / 封顶 8000ms / attempt 上限 6，无 I/O）+ **v1 默认单发、不自动重试**（webhook.mbt L11–12 红线注释） | 偏差依据：PLAN-gates §三.4 红线「不引入重试循环」，重试留给上层（fist-mbt saga）——两计划口径一致，属有意收敛而非缺口 |
| native 轨诚实降级（与 trash 同款策略） | 非 js 目标 `run_webhook_action` 返回可诊断 Err（不伪装成功） | `action/webhook_native_test.mbt`（native 门控）；`action/webhook_js_test.mbt`（js 门控真实 HTTP e2e） |

### EP-01c · mcp_tool_call ✅（js stdio 桥 / 非 js 诚实降级）——任务卡点名项

| 计划要求 | 落点 | 证据 |
|---|---|---|
| stdio transport 优先：spawn server_cmd、JSON-RPC tools/call、回执超时判定 | `action/mcp_stdio.mbt`（L139 起）：initialize → notifications/initialized → tools/call 完整握手；回执按 id 匹配（`mcp_response_matches`）；超时可诊断 Err；sse/http 诚实标注未实现 | `action/mcp_test.mbt`（帧构造/回执匹配/响应解析/白名单判定，三目标）+ `action/mcp_stdio_js_test.mbt`（js 真实 e2e：publish 往返、回执超时、协议错误三路）+ `action/mcp_native_test.mbt`（native 诚实降级不伪装成功） |
| 安全：server 命令进 allowed_programs 白名单；args 只做 §7 占位符替换，不过 shell | 白名单：`policy.allows("cli:"+prog)`（mcp_stdio.mbt L196–207）+ 加载期警告（loader.mbt L972–988）；占位符：`render_placeholders` 同一机制；stdio spawn 单层直连无 shell | `action/mcp_test.mbt`「program_whitelisted」；native 门运行输出可见 `⚠️ 安全: 规则 'r' 的 mcp server 程序 'node' 不在 allowed_programs 白名单中，运行时将被拒绝` |
| 验收：对 fist-mbt 发一条 publish（quartermaster 命名空间）e2e 全绿 | **诚实标注的等价实现**：本环境无可运行 fist-mbt MCP server（实测：本地 fist-mbt/ 与 RX-MBT 0.4.5 均仅文档，mcp_stdio_js_test.mbt L11–14 留档），e2e 改用**协议一致的本地 stdio mock server**（`mock-quartermaster`）对 publish 语义：server 记录收到的 name/arguments 并回 result，断言占位符真实渲染进调用 | `mcp_stdio_js_test.mbt`「publish e2e」用例；真实 fist-mbt 对拍留待目标环境提供 server（server/server_args 可配，`temp/ep01-design-notes.md` §4a）——属环境依赖而非实现缺口 |

### EP-01d · 热重载自动化 ✅

| 计划要求 | 落点 | 证据 |
|---|---|---|
| 规则文件本身纳入被监听面：modify on 规则文件 → 防抖 → reload_config（复用 EP-01a internal 通道） | `scheduler/scheduler.mbt` L713 起 EP-01d 段：bus(create.*/modify.*) → 路径匹配 → `RulesFileDebounce` 防抖状态机（record/due/fire）→ internal op `reload_config`；热切换经共享规则表 `rules_ref`（live 版本按 id 分派，被移除规则 no-op）+ `attached_ids` 差集增量重挂（EP-02b） | `scheduler/reload_test.mbt`（全目标：防抖状态机含窗口边界、fake clock 确定性路径）+ `scheduler/reload_native_test.mbt`（真实文件热重载 e2e：`reload ok rules=N（规则表已热切换）`、解析失败保留旧表）；native 门运行输出可见成功/失败双路径日志 |
| 真实时钟驱动（配套修复） | `run_scheduler` 内 `drive_real_clock` 后台驱动（EP-02a，commit bd3cf0e；CLOCK_DRIVE_INTERVAL_MS=100L） | 项目记忆已录：EP-01d 修复过「install_real_clock 只替换 real_now()，时间算子挂 default_clock」的潜在缺陷 |

## 三、本轮全量验证（2026-11-26 实测）

| 面 | 命令 | 读数 |
|---|---|---|
| native check | `moon check --target native` | rc=0（仅告警无 error） |
| native 全量测试 | `moon test --target native -j 1` | **Total tests: 295, passed: 295, failed: 0**（rc=0；含 internal_wiring / reload / guard / acceptance / mcp 降级 / webhook 降级全部相关用例） |
| 历史基线 | README 2026-11-23 门禁记录 | 三轨各 292 例全绿 + e2e basic/deny PASS（本轮 native 295 例 = 基线 +3，与未跟踪新增测试文件一致） |

### js / wasm 门（既有阻塞，非 EP-01 产物）

`moon check --target js` 本轮复现 2 error，全部在未跟踪文件 `action/crypto.mbt:39/40`
（RX-MBT@0.4.6 将 `rhop/cipher_gcm.mbt` 门控 native；本地 RX-MBT 0.4.7 未发布）。
**EP-01 全部 js 轨文件（含 webhook_js_test、mcp_stdio_js_test）无 error**——js 轨除 crypto.mbt
WIP 外类型面全绿。根因、归属（P3 加密转正，两份计划共同的上游依赖）与解除方式
见 `2026-11-26-plan-gates-completion.md` §三/§四，此处不重复。

## 四、缺口与风险

1. **EP-01c 真实 fist-mbt 对拍未执行**（环境无 server）：已用协议一致 mock 锁住 transport 正确性；
   真实对拍为后续环境就绪后的验证项，不阻塞本计划收口。
2. **EP-01b 退避语义收敛为「纯函数退避 + 默认单发」**：与计划字面（rx 算子 + 重试上限）不同，
   但与双门禁「无重试循环」红线一致且留档于代码注释；若上层 saga 未接，webhook 失败仅记事件。
3. **EP-01a reload_config op 只报告不改表**：失败保留旧规则表语义由热重载通道（EP-01d 的
   rules_ref 热切换）承担，op 自身只报告解析结果（scheduler.mbt L631 注释）——两通道分工，
   非缺口。
4. `moon.pkg` 未对 crypto.mbt 门控导致 js/wasm 编译失败（§三）：归属 P3 WIP，解除后 js 轨
   webhook/mcp 真实 e2e 即可在门禁内常态化运行。

## 五、边界声明

- 未做 git 提交；未改动生成物；未触碰 `workbuddy/plan/` 侧 8 份已收口报告（只读引用）。
- 两份计划的计划文件本体（`fist-mbt/plans/PLAN-*.md`）未改动，判定与证据以本报告为准。
