# mcp-watcher 配置 Schema 权威定义（v1.1）

> 配套 `design-spec.md`。本文件是 `.mcp-watch.json` 的**唯一权威契约**：字段、类型、约束、校验规则、示例。
> 实现以本文件为准；`design-spec.md` 描述算法与模块，本文件描述数据结构本身。
>
> **v1.1 增量（2026-11-19，PLAN-gates.md 双门禁）**：
> - `action` 可选字段 `acceptance`（验收门，堵「假绿」，§5.1）
> - `rule` 可选字段 `guard`（守卫门，执行前环境准入，§5.2）
> - 均为纯增量可选字段，schema v1.0 规则完全兼容（无该字段行为逐位不变）。

## 1. 顶层对象

| 字段 | 类型 | 必填 | 默认 | 约束 |
|------|------|------|------|------|
| `schema_version` | `integer` | 是 | `1` | 当前仅接受 `1`；非 1 走 `schema_migration`（EP-09，v1.0 暂仅 v1） |
| `watch_id` | `string` | 是 | — | 非空；本机运行实例间需唯一 |
| `watch_dir` | `string` | 是 | — | 相对配置文件所在目录；目录须存在 |
| `recursive` | `boolean` | 否 | `true` | 是否递归监听子目录 |
| `debounce_ms` | `integer` | 否 | `0` | ≥ 0；全局去重窗口（实测：loader 默认 0，非早期草案的 300） |
| `allowed_programs` | `array<string>` | 否 | `[]` | **命令执行显式白名单**（如 `["cmd","git"]`）。默认空 = 不执行任何命令；规则含 command 但程序不在表内 → 运行时 ExecPolicy 拒绝，加载时给警告。**不从 argv 自动收集** |
| `extensions` | `array<ExtensionDecl>` | 否 | `[]` | 扩展声明（EP-07）；v1.0 仅解析校验、占位 |
| `rules` | `array<Rule>` | 是 | — | 至少一条；按数组顺序匹配与执行 |

> 安全模型（2026-11-17 修正）：白名单必须显式声明。早期"从规则 argv[0] 自动收集"
> 的语义等于"规则写什么就放行什么"，已废弃，理由见 `p3-feasibility.md` 之外的
> 安全决策说明（本次提升方向第 ④ 项）。

## 2. Rule 对象

| 字段 | 类型 | 必填 | 默认 | 约束 |
|------|------|------|------|------|
| `id` | `string` | 是 | — | 非空；同配置文件内唯一 |
| `events` | `array<EventType>` | 是 | — | 非空；元素见 §3 |
| `patterns` | `array<string>` | 是 | — | 非空；glob，支持 `**` |
| `exclude` | `array<string>` | 否 | `[]` | glob；优先级高于 `patterns` |
| `condition` | `Condition` | 否 | 恒真 | 见 §4；多个条件间为 AND |
| `actions` | `array<Action>` | 是 | — | 非空；顺序执行 |
| `stop_after` | `boolean` | 否 | `false` | EP-06 预留字段，v1.0 忽略 |
| `guard` | `Guard` | 否 | 无（v1.0 行为不变） | v1.1 守卫门（执行前环境准入），见 §5.2 |

## 3. EventType（枚举）

取值：`"create"` / `"modify"` / `"delete"` / `"rename"` / `"attrib"` / `"*"`（全部）。
`events` 数组可含多个值；命中任一即视为事件类型匹配。

## 4. Condition 对象（fail-closed）

> 本文件为历史 v1.0 草案；**现行权威契约见 `USAGE.md` §3.3 与 `config/loader.mbt`**。
> 下表已按当前实现校正（2026-12-02）。

`condition` 为**单数对象**（不是 `conditions` 数组），含 `kind` / `expr` 两字段。

| 原子 kind | expr | 语义 |
|-----------|------|------|
| `name_contains` | string | 路径包含子串（可用） |
| `size_gt` | integer 串 | 文件大小 > N；⚠️ 事件不携带 size，当前恒不匹配 |

| 组合 kind | expr | 语义 |
|-----------|------|------|
| `all` | 子条件 JSON 数组串 | 全部子条件满足 |
| `any` | 子条件 JSON 数组串 | 任一子条件满足 |
| `not` | 单个子条件 JSON 对象串 | 取反 |

**校验规则（fail-closed）**：未知字段（含复数 `conditions`）、未知 kind、缺 kind 一律报 schema 错，不静默忽略。早期草案列的 `age_seconds` / `file_size_gt` / `file_size_lt` / `mime_contains` / `not_modified_for` / `custom_script` **未实现**，写了会报错。

## 5. Action 对象

`action` 为对象，必含 `kind`（`type` 仅作 v1.0 兼容别名，不推荐）；其余字段按 `kind` 区分。

| `kind` | 用途 | 关键字段 |
|--------|------|----------|
| `command` | 执行外部命令 | `argv: array<string>`（必，绝不走 shell；`argv[0]` 须在 `allowed_programs` 白名单内）、`ttl: integer`（到期自动回收秒数）、`cleanup: "trash"`、`acceptance: object`（验收门） |
| `mcp_tool_call` | 调用 MCP 工具 | `server: string`、`tool: string`、`args: object`、`transport: "stdio"\|"sse"\|"http"`（默认 `stdio`）、`timeout_ms: integer` |
| `webhook` | HTTP 通知 | `url: string`（必）、`method: "GET"\|"POST"`（默认 `POST`）、`headers: object`、`body: string`（支持变量占位符） |
| `internal` | 内置动作 | `op: "reload_config"\|"pause_watch"\|"resume_watch"\|"log_event"`（必）、`message: string`（仅 `log_event` 用） |

**校验规则（fail-closed）**：`kind` 必须为上表之一；未知字段（action 层、rule 层、condition 层）一律报 schema 错；各 `kind` 的必填字段缺失即报错。

### 5.1 Acceptance 对象（v1.1，验收门，仅 `command` 有效）

| 字段 | 类型 | 默认 | 判定 |
|------|------|------|------|
| `expect_exit` | `integer` | `0` | exit_code == expect_exit |
| `stdout_contains` | `array<string>` | `[]` | stdout 包含每一项（AND） |
| `stdout_not_contains` | `array<string>` | `[]` | stdout 不含任何一项 |
| `stderr_not_contains` | `array<string>` | `[]` | stderr 不含任何一项 |
| `artifact_glob` | `string` | 无 | 相对 `watch_dir` 的 glob 至少命中 1 个文件 |

**语义**：验收不过 ⇒ `accepted=false`（保留真实 exit_code 与输出原文），触发
`product.invalid` 生命周期事件，进入既有 TTL/trash 回收流；**不做自动重试**
（重试留给上层，如 fist-mbt saga）。无 `acceptance` 字段 ⇒ 行为与 v1.0 完全一致（向后兼容锁）。

**校验规则（fail-closed）**：未知字段 / 类型错 / 非 `command` 动作携带 `acceptance` 一律 schema 错。

### 5.2 Guard 对象（v1.1，守卫门，规则级执行前准入）

| 字段 | 类型 | 默认 | 说明 |
|------|------|------|------|
| `argv` | `array<string>` | 必，非空 | 守卫命令 argv（白名单校验同 `command` 动作；绝不走 shell 拼接） |
| `on_fail` | `"skip"` \| `"stop"` | `"skip"` | 守卫不通过：`skip` = 记 `guard_fail` 事件并跳过本次动作（规则存活）；`stop` = 记事件并停止本规则后续处理（规则退场） |

**语义**：guard 是一条**必须 exit 0** 的单命令（复用 `run_command` + ExecPolicy 白名单，
argv 同样进白名单校验）；通过才执行 `actions`，不通过按 `on_fail` 处置。
变量占位符沿用 §7（当前与 v1.0 `command` 动作一致：占位符展开未实现，argv 按字面量执行）。
无 `guard` 字段 ⇒ 行为与 v1.0 完全一致（向后兼容锁）。

**红线**：不做组合逻辑——需要 AND/OR 的守卫用条件层（§4）组合，guard 保持单命令，
防止长成规则里套规则的策略引擎。

**校验规则（fail-closed）**：未知字段 / 空 argv / 空字符串元素 / 非法 `on_fail` 一律 schema 错；
guard 程序不在 `allowed_programs` → 加载期警告 + 运行期 ExecPolicy 拒绝（与 `command` 同策略）。

**命名注**：JSON 键为 `guard`；MoonBit 侧结构体字段名为 `guard_spec`（`guard` 为 MoonBit 保留字）。

## 6. ExtensionDecl 对象（EP-07，v1.0 占位）

| 字段 | 类型 | 必填 | 说明 |
|------|------|------|------|
| `kind` | `string` | 是 | 取值 `action` / `condition` / `context` / `backend` / `transport` |
| `name` | `string` | 是 | 扩展名（预留，v1.0 不加载） |
| `path` | `string` | 否 | 扩展模块路径（预留，v1.0 忽略） |

**校验规则**：v1.0 仅校验 `kind` 枚举合法，不实际加载；解析后存入 `Config.extensions` 供未来使用（诚实标注：动态加载不可达，理论下限为编译期注册）。

## 7. 变量占位符

动作字段（`args` / `body` / `message` / `cmd` 的拼接）执行时按上下文替换：

| 变量 | 来源 |
|------|------|
| `{file.path}` | 触发文件的绝对路径 |
| `{file.name}` | 文件名 |
| `{file.dir}` | 文件所在目录 |
| `{file.ext}` | 扩展名（无扩展名时替换为空串 + warning） |
| `{file.size}` | 大小（字节） |
| `{file.mtime}` | 修改时间（Unix 秒） |
| `{event.type}` | 事件类型 |
| `{watch_dir}` | 监控根目录 |
| `{watch_id}` | 实例 ID |

解析失败（如 `{file.ext}` 对无扩展名文件）替换为空串并记 warning，不中断动作链（除非动作显式要求非空）。

## 8. 完整示例

### 示例 A — 清理（Demo 1）

```json
{
  "schema_version": 1,
  "watch_id": "cleanup-demo",
  "watch_dir": ".",
  "debounce_ms": 300,
  "rules": [
    {
      "id": "archive-stale-tmp",
      "events": ["modify", "create"],
      "patterns": ["**/*.tmp"],
      "condition": { "kind": "name_contains", "expr": ".tmp" },
      "actions": [
        { "kind": "command", "argv": ["mv", "{file.path}", "archive/{file.name}"] }
      ]
    }
  ]
}
```

### 示例 B — 安全（Demo 2）

```json
{
  "schema_version": 1,
  "watch_id": "secret-guard",
  "watch_dir": ".",
  "rules": [
    {
      "id": "encrypt-dotenv",
      "events": ["create", "modify"],
      "patterns": [".env", "config.json"],
      "condition": { "custom_script": "./check_password.sh {file.path}" },
      "actions": [
        { "kind": "command", "argv": ["age", "--encrypt", "-o", "{file.path}.age", "{file.path}"] },
        { "kind": "internal", "op": "log_event", "message": "encrypted secret: {file.path}" }
      ]
    }
  ]
}
```

### 示例 C — 自举热重载（Demo 3）

```json
{
  "schema_version": 1,
  "watch_id": "self-reload",
  "watch_dir": ".",
  "rules": [
    {
      "id": "reload-on-config-change",
      "events": ["modify"],
      "patterns": [".mcp-watch.json"],
      "actions": [ { "kind": "internal", "op": "reload_config" } ]
    }
  ]
}
```

### 示例 D — dry-run 安全预览（EP-12）

```json
{
  "schema_version": 1,
  "watch_id": "dryrun-preview",
  "watch_dir": ".",
  "rules": [
    {
      "id": "preview-delete",
      "events": ["create"],
      "patterns": ["**/*.log"],
      "actions": [
        { "kind": "command", "argv": ["rm", "{file.path}"] }
      ],
      "simulate": true
    }
  ]
}
```

> `simulate: true`（规则级 dry-run，EP-12）开启时，动作只 log 不执行副作用。

## 9. 校验失败处理总览

- **语法错**（`from_json` 失败）→ `ConfigError::Parse`，拒绝加载。
- **语义错**（累积式）→ 返回错误列表，用户一次修完；`validate` 命令直接打印。
- **热重载时非法** → 保留旧规则表，记 error，进程不退出（设计哲学"永不因配置错崩溃"）。
- **变量解析失败** → 空串替换 + warning，不中断。
