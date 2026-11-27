# T0r167 源码审计报告 — mcp-watcher（hunt --source-code 轨）

- 日期：2026-11-27 ｜ 执行身份：workbuddy ｜ 方法：hunt --source-code 轨（逐面过 + RED→GREEN）
- 范围：自有项目 owner 授权，只审仓内代码面
- 红线遵守：未碰 `_build/`、生成物、`data/` 凭据；`.fist-mbt/`（含 API key）与
  `fist-mbt/reports/` 未入库；对他人 WIP（action/crypto.mbt 等）只读引用、未改动其
  内容（其变更随 release 提交整体落库，见 §6 提交策略）
- hunt 纪律：可复现才立项；每条发现含 文件:行 / 类别 / 可复现最小例 / 严重度；
  不夸大不误报

## 1. 发现清单（5 项，全部当场修复 + 回归用例）

### F1（高）门禁假绿：包级构建失败从未被捕获 — `scripts/test_all.sh`

- 类别：gate 正确性（假绿 = 最高危门禁缺陷，直接使验收失真）
- 三层根因（逐层实测确认）：
  1. **rc 捕获失效（真凶）**：run_tests 中 `local rc` 声明位于
     `moon test …` 命令**之后**，`rc=$?` 读到的是 `local` 自身的退出状态（恒 0）
     —— 任何包的构建失败 rc 从未进入判定
  2. **判定口径缺失**：原判定只看 `failed` 计数 + src_total，0 例真跑（无
     "Total tests" 行）也判 PASS
  3. **计数口径漏计**：`grep -rhoE '^\s*test\s+"'` 漏计 `async test "..."` 形态
     （index 包 WIP 测试全为此形态，own 恒 0）
- 可复现最小例：`moon test --target js -p action` 实测 rc=1（crypto 构建错，
  无 Total 行），而修复前门禁 js 步判 "PASS 298 例"
- 修复：① `local rc` 移至命令前；② 包级失败（rc≠0 或 failed≠0）计入 `pkg_failed`
  并判 FAIL，预期跳过以**包自身 moon.pkg 声明** `supported_targets="native"`
  （sqlite/index/cmd/main）或 own=0 为权威——**不按** moon 的 "do not support
  target backend" 输出文本判（实测该文本与构建缓存状态相关：部分状态下
  `moon test -p` 对整个模块做目标校验、连带跨目标包报"目标不支持"，按文本判
  仍是假绿——本缺陷的第一版修复正是踩了这个坑，第二轮实测推翻）
- 回归证据：修复后全量门禁 `test-js`/`test-wasm` 如实判
  FAIL "包级失败: 4（cron/rule/action/scheduler rc=1）"；native 步 322 例全绿不受影响

### F2（中）检索静默假阴性：FTS5 畸形表达式 — `index/query.mbt` fts_query

- 类别：功能正确性（静默 0 命中，用户无感知）
- 根因（两处）：
  1. token 清洗用 `String::replace`（实测 moon 0.1.20261104 语义：仅替换**首个**
     匹配）——token 含多引号时残留引号 → 非配平 FTS5 表达式
  2. 清洗后为空的 keyword（纯引号/纯空白）走 fallback 把**原始** keyword 重新
     包裹，奇数引号 → "unterminated string"
- 可复现最小例（python sqlite 3.50.4 实测 FTS5 语义；vendored 3.54.1 同核心）：
  keyword=`"`（1/3/5 个引号）→ 生成 `"\""`/`"\"\"\""` 等 → `MATCH` 报
  "unterminated string" → `search_db` 静默 0 命中；keyword=`""` → 经 first-only
  replace 后 token 残留 1 个引号 → 畸形短语
- 修复：清洗改 `replace_all`（全量引号→空格）；fallback 直接返回合法空短语
  `""`（FTS5 匹配零行，实测合法；原始 keyword 的字面匹配由 `build_sql` 的
  `LIKE '%kw%'` 兜底承担——fts_query 与 build_sql 的 LIKE 双路互补）
- 回归：`index/fts_query_test.mbt` 5 例纯函数单测（1/2/3/5 引号、空白+引号、
  注入形态）；RED：修复前 3 例失败 → GREEN：index 包 9/9 全过

### F3（低）CLI 契约：validate 退出码恒 0 — `cmd/main/main.mbt` main()

- 类别：CLI 契约（脚本化使用方无法区分校验成败）
- 根因：`"validate"` 分支 `let _ = cmd_validate(args)` 丢弃返回码
- 可复现最小例：`main.exe validate --rules <非法配置>` 输出
  "✗ 规则校验失败" 但进程 rc=0（文档口径 0=通过 / 1=失败）
- 修复：`let code = cmd_validate(args); if code != EXIT_SUCCESS { @env.exit(code) }`
  （与 search 分支既有同模式一致）
- 回归：RED（修复前二进制）bad.json rc=0 → GREEN：非法配置 rc=1、合法配置 rc=0
  （含 "至少需要一条规则"、"规则缺少 actions" 两类真实校验路径）

### F4（中）CLI 契约：search 位置参数被静默丢弃 — `cmd/main/main.mbt` parse_args

- 类别：CLI 契约（文档口径 `mcp-watch search <watch_dir>` 根本不可用）
- 根因：parse_args 只有旗标循环，位置 token 无分支 → watch_dir 恒 "" → 恒报
  "✗ search 缺少 watch_dir 位置参数"
- 可复现最小例：`main.exe search <合法目录> --keyword x` → 恒报缺少位置参数
- 修复：search 命令下首个非旗标 token 作为 watch_dir（不吞未知旗标——
  防 `search --bogus` 把 `--bogus` 当目录；`--watch-dir` 旗标口径向后兼容）
- 回归：`cmd/main/cli_args_test.mbt` 5 例（位置参数、旗标混排、旗标兼容、
  未知旗标不吞、他命令不受影响）；RED：修复前 2 例失败 → GREEN 5/5；
  CLI 复验：位置参数生效后正确进入配置加载（无索引时 rc=2 = EXIT_INDEX_DISABLED，
  文档化设计码）

### F5（低）门禁：--skip 对 test 步静默无效 — `scripts/test_all.sh` run_tests

- 类别：gate 可用性（"native 全量门"无法按文档口径单独执行）
- 根因：run_tests 未接入 `is_skipped`（run_step/run_e2e 都接了）；且步名口径
  （`test-js` vs `js`）不匹配
- 可复现最小例：`bash scripts/test_all.sh --skip=js --skip=wasm` → test-js 仍
  完整执行 ~21-49s（实测日志为证）
- 修复：run_tests 接入 `is_skipped "test-$target" || is_skipped "$target"`（双口径）
- 回归：修复后 skip 轮 test-js/test-wasm 显示 SKIP，native 全量门干净执行

## 2. 不可当场修台账（4 项）

| # | 位置 | 问题 | 处置 |
|---|------|------|------|
| L1 | `cmd/main/main.mbt` stop 分支 + pidfile 约定 | stop 子命令未实现；pidfile 以**时间戳**占位 pid，无法定位存活进程 | 属 P1 设计项（进程生命周期），需 owner 定方案（真实 pid + 守护化） |
| L2 | `action/crypto.mbt` + moon.mod | js/wasm 轨结构性阻塞：`@rhop.RhopCipherAesGcmNative` 在 RX-MBT@0.4.6 仅 native 门控 → action/cron/rule/scheduler 的 js/wasm 构建必败（门禁已如实判 FAIL） | 外部阻塞（T0r163 已登记）：本地 RX-MBT 0.4.7 已放开门控**未发布**；或 crypto.mbt 按 trash_native/trash_stub 既有模式做 native 门控 + js/wasm stub |
| L3 | `action/action.mbt` `ActionSpec.cleanup` | schema 注释提及 `cleanup="rm"`，loader 不校验 cleanup 取值、无 rm 实现——静默退化为 trash | 设计未闭环（rm 是不可逆高危动作，需显式确认/二次校验设计）；列 owner 决策 |
| L4 | `scheduler/scheduler.mbt:395-441` run_scheduler | 死代码：无调用方（grep 证实仅定义），`while true` 后不可达 Ok 分支 | 待 owner 定去留（EP-02 事件驱动的预留骨架或移除） |

## 3. 门禁读数（前后对照）

| 轮次 | check | test-native | test-js | test-wasm | e2e | e2e-deny | RESULT |
|------|-------|-------------|---------|-----------|-----|----------|--------|
| 基线（修复前） | PASS 0 err | PASS 298 例（async 漏计） | **假绿** PASS（rc 从未捕获） | **假绿** PASS | PASS | PASS | PASS（失真） |
| 终验·全量 | PASS 0 err | **PASS 322 例**（计数修正 +10 新例 +14 async） | FAIL 包级失败:4（如实） | FAIL 包级失败:4（如实） | PASS | PASS | FAIL（如实，根因 L2 外部阻塞） |
| 终验·native 全量门（`--skip=js --skip=wasm`，验收口径） | PASS | PASS 322/0 | SKIP | SKIP | PASS | PASS | **PASS ✓** |

- 测试总数 298 → 322：+10（本次新增 fts_query 5 + cli_args 5）+14（async test
  计数修正找回的既有例）
- native 逐包真跑证据：util 9 / config 62 / cron 164（含依赖链）/ rule 67 /
  watch 305 / action 93 / sqlite 47 / index 9 / scheduler 48 / cmd/main 5 /
  tests/probe 4，failed 全 0
- e2e：双进程 basic（含字段断言 + 路径粘连回归）与 deny（ExecPolicy 拒绝可
  观测）全绿

## 4. 修复明细（文件级）

| 文件 | 变更 |
|------|------|
| `scripts/test_all.sh` | F1 三层修复（rc 捕获 / 包级失败判定+moon.pkg 权威预期跳过 / async 计数）+ F5（run_tests 接 --skip） |
| `index/query.mbt` | F2（fts_query：replace_all + 空短语 fallback；函数提升为 pub 供包内测试） |
| `cmd/main/main.mbt` | F3（validate 接通 @env.exit）+ F4（parse_args search 位置参数分支） |
| `index/fts_query_test.mbt` | 新增（F2 回归，5 例纯函数） |
| `cmd/main/cli_args_test.mbt` | 新增（F4 回归，5 例纯函数） |
| `moon.mod` / `util/version.mbt` / `USAGE.md` | 版本 0.2.3 → 0.2.4 三处同步 |
| `CHANGELOG.md` | 新建，v0.2.4 release notes 段 |

## 5. 审计面覆盖声明

已逐面过：exec/RCE（exec_policy 白名单 + 无 shell 注入面：argv 直传、
allowed_programs 强校验）、路径（watch_dir 递归边界、trash 分桶、pidfile）、
config（loader fail-closed 全字段校验、schema_version、重复规则/actions 检测）、
webhook/mcp（URL/字段 fail-closed 按 kind 分路）、index/db（FTS5 构造 F2、
embed、walk 排除规则、upsert）、scheduler（reload、guard、deadlock 面）、
crypto（只读：P3 加密格式自描述校验 fail-closed，native 真做实）、
cli（F3/F4/F5）、gate（F1）。
未立项的观察（不构成缺陷，记录备查）：`moon test -p` 连带依赖链测试的计数
语义（门禁已用 own 口径规避）；watch 包 0 自身测试（行为由 e2e 覆盖）。

## 6. 提交策略改判声明（重要）

release 提交**包含整工作树**（而非仅本次修复 hunks），原因：moon 0.1.20261104
要求 `String::replace` 具名参数，HEAD 树仍为旧位置参数形态 → **HEAD + 仅本次
hunks 的组合在当前工具链下不可构建**，tag 会指向坏状态。tag 必须等于实测全绿
的构建态，故将工作区在制实现（P3 生命周期 / P3 加密 / index 转正 / sqlite
vendor 化 / 工具链迁移 / 文档对齐）一并落库。提交内容、排除项（`.fist-mbt/`
凭据、`fist-mbt/reports/` 任务池交付物）与 WIP 范围已全量写入 commit message
（8f6ad96）。如需把 WIP 拆分为独立提交，可指示后 reset 重切（本地提交可逆，
未 push）。

## 7. 发布状态

- 本地：commit `8f6ad96`（main）+ tag `v0.2.4`（lightweight，与历史 tag 同类型）
- 远端：无环境变量 token → **未 push**，留待 owner（gitcode 远端 origin/main
  在 4641921，本地领先 b1773aa + 8f6ad96 两提交）

## 8. 边界与残余风险

- 审计为单仓内静态+运行时（e2e/单测）面；跨仓（RX-MBT）仅确认门控事实，未改
- L2 解除前 js/wasm 轨持续如实 FAIL——这是门禁诚实性的体现，勿"修绿"
- 回归面：本次改动全部带 RED→GREEN 证据；native 全量门 322 例 + e2e 双场景
  终验全绿
