# mcp-watcher · AI 工作区自治运行时

> 一句话定位：**让 AI 工作区自己照顾自己，而不占用你和 Agent 的每一轮对话。**

mcp-watcher 不是一个"通用的文件监控触发器"。它是面向 AI 工作区的**自治运行时（Autonomous Runtime）**：你（或 AI 自己）用一份声明式规则描述"当什么发生，做什么"，它就在后台常驻、沉默地执行，并在规则改变时不停机热更新。

---

## 为什么不是"通用文件触发器"

通用文件触发器只回答"文件变了 → 跑命令"。而 AI 工作区的真实诉求是**产物的生命周期治理**——临时文件何时清理、敏感产物如何加密、过期文件如何进回收站、Agent 跑出的中间产物如何被安全回收。mcp-watcher 把"事件"当作触发器，把"动作"当作**生命周期语义**而非裸命令。

---

## 四大产品支柱

### 1. 后台常驻、沉默自治（不占用 Agent 的一轮对话）
- 作为独立进程后台运行，启动后与你的对话 / Agent 完全解耦。
- Agent 不必为了"等一个文件生成"而空转一轮对话；规则在守护进程里自行完成。
- 通过 `status` 可观测、`stop` 可终止，但**默认不打扰**。

### 2. 声明式规则系统（非程序员能写、AI 能自己写）
- 规则是 JSON DSL：事件 + glob + 条件 + 动作，可读、可审查、可版本化（见 `workbuddy/plan/config-schema.md`）。
- 非程序员照例能写；AI 在运行期也能**自己生成并热加载**规则（例如"把 >10MB 的日志压缩归档"）。
- 不是脚本、不是 cron 行——是一份机器与人类可共同维护的"工作区宪法"。

### 3. 热重载（规则变了不停机）
- 规则文件变更后，守护进程在**不重启、不丢状态**的前提下加载新规则表（设计见 `workbuddy/plan/design-spec.md` 热重载章节）。
- 新规则立即生效、旧规则平滑退出，保证自治不中断。

### 4. 产物生命周期语义（不是泛泛的"跑命令"）
动作（action）是**有语义的**，而非裸 shell。当前实现状态（诚实标注）：

| 能力 | 状态 | 说明 |
|------|------|------|
| **TTL** | ✅ 已落地 | command 动作成功后按 `ttl` 登记追踪表（JSONL 持久化，重启不丢）；守护进程周期清扫，到期发 `product.expired` → 物理回收 → 发 `product.destroyed`，追踪表移除 |
| **trash**（回收站） | ✅ native 已做实 / 🚧 其他目标降级 | native 用 `moonbitlang/async/fs` 的 `mkdir`/`rename` 真实移入 `<watch_dir>/.mcp-watcher-trash/<时间戳>/<name>`（分桶、可按桶整体还原，零新增 C FFI）；js/wasm 无此 API，诚实返回"不支持" |
| **加密** | ✅ 三目标均可编译（native 真做实） | 复用 rx rhop 的纯 MoonBit AES-256-GCM 密码臂（PBKDF2-HMAC-SHA256 派生密钥），`encrypt_file` / `decrypt_file` 往返恒等；错误密钥经 GCM tag 认证失败并返回可诊断 Err，不写坏产物 |
| command | ✅ 已落地 | argv 数组执行，ExecPolicy **显式白名单**（规则不会自动放行命令）；拒绝事件落结果记录、可 e2e 对拍 |
| internal | ✅ 已落地 | EP-01a 四 op：`reload_config` / `pause_watch` / `resume_watch` / `log_event` |
| mcp_tool_call | ✅ js 落地 / 🚧 其他目标降级 | EP-01c stdio 桥：js 用 `spawnSync` 单层直连 + ExecPolicy 白名单；native/wasm 无同步 stdio 原语，返回可诊断错误 |
| webhook | 🚧 扩展位 EP-01 | 返回可诊断错误 |
| 工作区索引 | ✅ native（FTS5）/ 🚧 向量召回 P1 | SQLite FTS5 存文件/文件夹元数据（路径/类型/大小/mtime/ext），`search` 只读检索；embedding 列 P1 占位、当前恒空，**不是向量数据库** |

> 设计取舍详见 `workbuddy/plan/p3-feasibility.md`（历史定位快照，其中加密结论已过时）。
> trash 侧发现 `moonbitlang/async@0.22.9` 在 native 提供 `mkdir`/`rename` C stub，
> 实测可做实，故升级为"native 已做实"；加密侧进一步发现 rx 0.4.6 的 rhop 密码模块
> 含**纯 MoonBit AES-256-GCM 臂**（非 js-only Fernet），故 native 亦可真做实，
> `encrypt_file`/`decrypt_file` 往返恒等已由 native 门控测试验证。两条路径均以实测为准。

#### 双门禁（schema v1.1 · PLAN-gates.md）

支柱 4 的强化：**动作准入（前）+ 产物有效性（后）**。全部纯函数判定、零新依赖、
不引入重试循环；v1.0 规则（无这两个字段）行为逐位不变。

| 门禁 | 位置 | 判定 | 失败处置 |
|------|------|------|----------|
| **guard**（守卫门） | 动作执行前 | 单命令必须 exit 0（argv 与 command 同走白名单校验，绝不走 shell） | `on_fail=skip`：记 `guard_fail` 事件跳过本次动作（规则存活）；`on_fail=stop`：记事件并停止本规则后续处理 |
| **acceptance**（验收门） | 动作执行后 | `expect_exit` / `stdout_contains`(AND) / `stdout_not_contains` / `stderr_not_contains` / `artifact_glob`（相对 watch_dir 至少命中 1 文件） | `accepted=false`（保留真实 exit 与输出原文），触发 `product.invalid` 进入既有 TTL/trash 回收流，**不做自动重试**（重试留给上层） |

红线：guard 不做组合逻辑（需要 AND/OR 的守卫用条件层组合），防止长成规则里
套规则的策略引擎。字段契约见 `workbuddy/plan/config-schema.md` §5.1 / §5.2。

---

## 自治闭环

```
   声明式规则 (.mcp-watch.json)
            │
            ▼
   ┌──────────────────┐
   │  watch 后端        │  inotify / FSEvents / ReadDirectoryChangesW
   └────────┬─────────┘
            ▼
   ┌──────────────────┐
   │  rule 两层匹配     │  事件类型 + glob → exclude 优先 → 条件(AND)
   └────────┬─────────┘
            ▼
   ┌──────────────────┐
   │  action 生命周期   │  TTL✅ / trash(native✅) / 加密✅ / command✅ / mcp(js✅) / webhook🚧
   └──────────────────┘
            │
            ▼
   ┌──────────────────┐
   │  index 元数据索引   │  native SQLite FTS5：目录/文件元数据 → search 只读检索
   └────────┬─────────┘
            ▼
      自治结果（落盘 / 回写 / 通知），全程无需 Agent 介入
```

---

## 架构（脚手架，详见 `fist-mbt/plans/`）

| 包 | 职责 |
|----|------|
| `config`    | 规则 DSL 模型 + JSON 解析 + 累积式校验 |
| `watch`     | 文件系统事件源（后端扩展点 EP-01） |
| `rule`      | 两层匹配算法（事件+glob、exclude 优先、条件 AND） |
| `action`    | 生命周期动作（TTL✅ / trash native✅·其他🚧 / 加密✅ / command✅…）扩展点 EP-01 |
| `ext`       | 扩展位注册表（EP-01~EP-12） |
| `cron`      | cron 表达式解析与下次触发计算（纯逻辑、可测） |
| `scheduler` | 事件源 + cron 合并的主循环（已接入 rx EventBus；含 guard/acceptance 双门禁与热重载接线） |
| `cmd/main`  | CLI 入口（validate/start/status/stop/run/reload/search/rebuild/version/help，全部子命令已落地） |
| `index`     | 工作区文件/文件夹元数据索引（native 专属，SQLite FTS5；事件驱动增量更新 + 防自噬） |
| `sqlite`    | SQLite 绑定（native C stub + 内置 SQLite 3.54.1 DLL/导入库，不依赖机器全局 sqlite3；js node:sqlite 双实现；`supported_targets=native` 供 index 使用） |

> 事件内核复用兄弟项目 **rx-mbt**（响应式内核：EventBus / 真实时钟 / 原生监控 / 命令 Observable）。索引设计与向量召回扩展位见 `workbuddy/plan/vector-index-design.md`。

---

## 当前状态

- ✅ 产品定位与四大支柱（本文）
- ✅ 详细设计决议 `workbuddy/plan/design-spec.md`、配置契约 `config-schema.md`、rx 依赖决策 `rx-mbt-dependency.md`、复用与测试规划 `reuse-and-test-plan.md`
- ✅ **项目架构已落地**（本仓库包结构）：`config`/`watch`/`rule`/`action`/`ext`/`cron`/`scheduler`/`cmd/main` 核心包 + `index`/`sqlite` 工作区索引包（native 专属）；当前版本 **0.2.7**（`moon.mod` 与 `util/version.mbt::APP_VERSION` 同源），依赖 `vicTop-cw/RX-MBT@0.5.1` + `moonbitlang/async@0.22.11` + `moonbitlang/x@0.5.9`
  - 工具链地板：**moon ≥ 0.1.20261207**（机器可读声明见 `toolchain.json`；本仓在该版本实测通过，含 `moon fmt` 新格式规则）。JS 后端需 Node ≥ 24。
  - 门禁（2026-12-19 本轮实测，moon 0.1.20261207 工具链 + 数值旗标 fail-closed 巡检批次）：`moon check --target native/js/wasm` 三目标 **0 errors / 0 warnings**（--deny-warn）；`moon build --target js` 退出码 0；全量测试三目标均在本批次实测：native **429** / js **290** / wasm **281**，failed 全 0（native 测试需把 `sqlite/vendor` 加入 PATH，否则测试进程找不到 `sqlite3.dll`）；`moon fmt --check` 绿。`moon build --target native cmd/main` 的默认产物路径仍被仓外运行中守护占用（LNK1104），本轮改用仓内 `--target-dir temp/_build` 成功产出 `main.exe` 并跑通 start/status/search/stop + 增量探针 e2e（`temp/` 跑完清理）。e2e 五场景 `RESULT: PASS`（上一批实测；本轮 harness 重建的 `main.exe` 目标仍被占用，未重跑）：basic / deny / multi-root 双进程 harness、TTL 生命周期（`tests/harness/ttl_lifecycle/run.py`，真实时钟、无虚拟时间注入）、index-only 索引检索（`tests/harness/index_only/run.py`，无规则守护 → 真实建库 → search 命中 / 配置 exclude 生效；`--format jsonl` 断言每行均为 JSON，含统计行即红）、验收失败回收（`tests/harness/invalid_recycle/run.py`，product.invalid → trash）；`tests/harness/guard_harness_encoding.py` PASS（harness 子进程 text=True 必须显式 UTF-8，run.sh 首步强制执行）。读数以本次实测为准，历史数字不引述为当前值。
- ✅ 已完成：CLI 子命令（validate/start/status/stop/run/reload/search/rebuild/version/help，`start`/`stop` 为真实 pidfile + 进程存活检测 + 后台派生的完整实现，`rebuild` 带 `.bak` 回滚点，`version` 输出构建时间）、TTL 生命周期动作、trash 物理回收（native，`.mcp-watcher-trash/<时间戳>/<name>` 可恢复）、产物加解密（复用 rx rhop AES-256-GCM，往返可还原）、command + ExecPolicy 白名单、双门禁 guard/acceptance（schema v1.1）、热重载（EP-01d/EP-02b）、internal 四 op（EP-01a）、mcp_tool_call stdio 桥（仅 js，EP-01c）、interval 触发源（EP-03b）、SQLite FTS5 工作区元数据索引 + `search` 只读检索（native）、双进程集成测试物料（`tests/harness/`）
- 🚧 规划中 / 诚实降级：向量召回（embedding 列 P1 占位，当前恒空，见 `workbuddy/plan/vector-index-design.md`）、webhook 扩展位；js/wasm 的 trash 物理回收因无 `@fs.mkdir`/`@fs.rename` 符号，诚实返回"不支持"

---

## 快速开始

```bash
moon build --target native cmd/main   # 只构建最终可执行文件；勿整包 build（库包 link flags 会报缺 main）

# 产物：_build/native/debug/build/cmd/main/main.exe
./_build/native/debug/build/cmd/main/main.exe validate --rules .mcp-watch.json      # 校验规则
./_build/native/debug/build/cmd/main/main.exe start --rules .mcp-watch.json --watch-dir .   # 后台常驻（真实 pidfile）
./_build/native/debug/build/cmd/main/main.exe run --rules .mcp-watch.json --watch-dir .   # 前台运行（Ctrl+C 结束）
./_build/native/debug/build/cmd/main/main.exe status --rules .mcp-watch.json --watch-dir .   # 观测（存活检测）
./_build/native/debug/build/cmd/main/main.exe stop --rules .mcp-watch.json --watch-dir .   # 停止守护进程并清理 pidfile
./_build/native/debug/build/cmd/main/main.exe reload --rules .mcp-watch.json        # 热重载
./_build/native/debug/build/cmd/main/main.exe search . --keyword "report"   # 索引检索（位置参数 watch_dir；需 index.enabled=true 且已建库）
```

> 完整使用说明（规则文件写法、字段说明、双门禁配置、索引配置、FAQ）见 `USAGE.md`。
> 已知限制：规则目录不在 `watch_dir` 内时 `run` 存在监控缺陷（见 `USAGE.md` §6.1）；`search` 仅 native 可用，且索引为 FTS5 元数据检索非向量检索。

---

## 设计文档索引

- `workbuddy/plan/design-spec.md` — 总体设计决议
- `workbuddy/plan/config-schema.md` — 配置契约
- `workbuddy/plan/rx-mbt-dependency.md` — 依赖决策
- `workbuddy/plan/reuse-and-test-plan.md` — 复用与测试规划
- `workbuddy/plan/vector-index-design.md` — 工作区元数据索引（FTS5）与向量召回扩展位设计
- `fist-mbt/plans/PLAN-gates.md` — 双门禁（guard/acceptance）契约
- `tests/harness/README.md` — 双进程集成测试物料
- `fist-mbt/plans/2026-11-12-architecture-proposal.md` — 本项目架构提案（FIST）
- `competition/项目申报书.md` — 入库的正式申报材料（权威版；验收读数见本文"当前状态"及 `USAGE.md` §8）

## 使用文档

- `USAGE.md` — 安装构建 / 规则编写 / CLI 用法 / 双门禁配置 / 常见问题
