# CHANGELOG

版本约定：`moon.mod` / `util/version.mbt`（`APP_VERSION`）/ 本文件三处同步。

## Unreleased — 2026-12-19（巡检第四轮：数值旗标 fail-closed / 校验越界 / 排序副作用）

### Fixed

- **`search` 数值旗标解析失败静默降级**（BUG-19）：`--limit` / `--min-size` /
  `--max-size` / `--mtime-after` / `--mtime-before`（含 `--stop-after` /
  `--debounce-ms`）全部是 `parse_xx(v) catch { _ => 原值 }`，把「取值写错」与
  「没写」一视同仁：`--limit abc` 静默按默认 100 条返回、`--min-size abc`
  静默退化成**不过滤**（把本该过滤掉的行都吐出来）、`--mtime-after abc`
  静默退回不限时间，末尾缺取值同样静默忽略——四种情形退出码都是 0，与
  BUG-18 已修的 `--type`/`--format`/`--ext` fail-closed 口径相反。改为：
  新增 `is_numeric_flag` + `parse_int64_flag` + `parse_int32_flag`，数值旗标
  统一入口把「缺取值 / 非整数」记进 `CliArgs.arg_errors`，`main` 入口非空即
  `✗ 参数错误：…` 并退出 1（`--limit <=0 不限` 的文档口径保持不变）。
  回归锁：`cmd/main/args_parse_wbtest.mbt` 新增 4 例。
- **`validate_config` 对空 `guard.argv` 越界崩溃**（BUG-20）：白名单校验里
  直接 `g.argv[0]`，`GuardSpec` 是 `pub(all)` 结构，编程调用方（测试 / 嵌入方）
  传入空 argv 时**校验阶段** abort（0xC0000409），把可报告的配置问题放大成
  进程崩溃（运行期 `run_command_action` 本就有空判）。改为先判
  `g.argv.length() > 0`，空数组降级为配置警告「该守卫无法执行」。
  回归锁：`config/loader_test.mbt` 新增 1 例。
- **`attach_rules` 就地重排调用方规则数组**（BUG-21）：`let sorted_rules =
  rules; sorted_rules.sort_by(...)` —— 数组是引用语义，daemon 传入的
  `cfg.rules` 被按优先级**原地重排**（订阅挂载后配置顺序已不是配置文件里的
  那份，对拍/诊断/热重载增量重挂拿到的顺序都不稳定）。改为 `rules.copy()`
  后再排序（排序语义不变，仅隔离副作用）。回归锁：
  `scheduler/scheduler_test.mbt` 新增 1 例（调用方顺序不变 + 副本内排序仍生效）。

### Verified（2026-12-19 本轮实测，moon 0.1.20261207）

- `moon fmt --check`：exit 0。
- `moon check --target native/js/wasm --deny-warn`：三目标 0 errors / 0 warnings。
- `moon test --target native`：**429 / 429 passed**（423 + 本轮 6 例）；
  `--target js`：290 / 290（288 + 2）；`--target wasm`：281 / 281（279 + 2）。
  failed 全 0。
- `moon build --target js`：exit 0。
- `moon build --target native cmd/main`：默认产物路径仍被仓外运行中守护占用
  （`LNK1104`），按纪律未去 stop 仓外守护；改用**仓内**
  `moon build --target native --target-dir temp/_build cmd/main` 成功产出
  `main.exe`，并用它跑通 `start → status → search → stop` 与增量探针
  （新建/删除文件 3s 内入库/出库），另验证 `--limit abc` / `--min-size notanumber`
  实测 `✗ 参数错误` + exit 1（`--limit 20` 正常检索），`temp/` 跑完清理。
- 变异对照（三处逐一回退旧实现，均实测红后恢复绿）：数值旗标错误路径改
  `Err(_m) => ()` → cmd/main 白盒 PanicError（0xC0000409）；`g.argv.length() > 0`
  改 `if true` → config 黑盒 0xc0000409 且点名 `loader_test.mbt:1180`；`rules.copy()`
  改回 `rules` → `scheduler_test.mbt:483 FAILED: 调用方数组被就地重排`。
  备份落仓内 `temp/main.mbt.fixed.bak` 等，跑完即删（全程未触碰 %TEMP% / AppData）。

## Unreleased — 2026-12-18（巡检第三轮：cron 步长 / 组合条件 / search 参数 fail-closed）

### Fixed

- **cron `a/n` 单值起点丢步长，静默错排程**（BUG-16）：`cron/cron.mbt
  parse_field` 只在 `*` 与 `a-b` 两个分支用 `step`，单值分支直接 `out.push(v)`
  ——`"5/15 * * * *"`（标准 cron = 5,20,35,50 分）实际只命中 **5 分一次/小时**，
  `"0/20 * * * *"` 只命中整点；配置合法、无任何告警，只是触发时刻整体错位。
  改为单值起点 + 步长按标准语义展开到字段上界。回归锁：`cron/cron_test.mbt`
  新增 2 例（`5/15`→[5,20,35,50]、`0/20` next_after 10:00→10:20）——
  修前实测红（`[5] != [5, 20, 35, 50]` / `11:00 != 10:20`），修后绿。
- **组合条件 `expr` 形状/合法性不校验，`all` 退化为恒真（过滤条件静默消失）**
  （BUG-17）：`config/loader.mbt validate_condition_expr` 对「非法 JSON」与
  「形状与 kind 不符」一律 `Ok(())`，依赖运行期 `compile_condition` 的空组合
  容错。而 `all_of([])` **恒真** ⇒ `{"kind":"all","expr":"{\"kind\":\"name_contains\"...}"}`
  （漏方括号）让规则静默作用于**全部文件**；`any`/`not` 形状写错则静默全阻断。
  改为配置期 fail-closed：expr 必须合法 JSON、`all`/`any` 必须是数组、
  `not` 必须是对象、数组不得为空，且**递归**校验嵌套组合器的 expr。
  回归锁：`config/loader_test.mbt` 新增 5 例（all 写对象 / any 写裸串 /
  not 写数组 / 非法 JSON / 嵌套 any 形状错 + 合法 all/not 零回归）——
  修前实测红（`false is not true`，配置被接受），修后绿。
- **`search` 的 `--type` / `--format` / `--ext` 未知值静默降级**（BUG-18）：
  `--type flie`（拼错）原样绑进 `type = ?` ⇒ 静默 **0 命中**；
  `--format json` 因非 `"jsonl"` 落 text 分支 ⇒ 机器侧吃到文本表格；
  `--ext .MD`（带点/大写）与索引列口径不符 ⇒ 恒 0 命中。三者退出码都是 0，
  与 cmd_search 文档「参数错误 → 1」相反。改为：`--type`/`--format` 白名单
  校验、`--ext` 归一（去前导点 + 小写，纯点报错），非法一律 `✗ 参数错误`
  + 退出码 1。回归锁：`cmd/main/search_output_wbtest.mbt` 新增 3 例
  （validate_search_args 拒绝/放行、normalize_search_ext 归一与纯点报错）。

### Verified（2026-12-18 本轮实测，moon 0.1.20261207）

- `moon fmt --check`：exit 0。
- `moon check --target native/js/wasm --deny-warn`：三目标 0 errors / 0 warnings。
- `moon test --target native`：**423 / 423 passed**（413 + 本轮新增 10 例）；
  `--target js`：288 / 288（281 + 7）；`--target wasm`：279 / 279（272 + 7）。
  failed 全 0。
- `moon build --target js`：exit 0。
- `moon build --target native cmd/main`：本轮**未过**——链接阶段报
  `LNK1104: 无法打开 main.exe`，该文件被一个正在运行的守护进程（pid 59740）
  占用；按纪律「只在本仓内操作」未去 stop 仓外 watch_dir 的守护，故本轮不
  停守护、不产出新 native 可执行文件（测试与 fmt 门禁不受影响）。
- 变异对照备份落仓内 `temp/loader.mbt.pre-bug17.bak` / `temp/cron.mbt.fixed.bak`，
  跑完即删（全程未触碰 %TEMP% / AppData）。

## Unreleased — 2026-12-18（巡检：权限/验收门与命令参数 fail-closed 收口 · T0r5）

### Fixed

- **`guard` / `acceptance` 非对象被静默忽略，安全门 fail-open**（BUG-13）：
  `config/loader.mbt parse_guard` / `parse_acceptance` 末尾均为 `_ => Ok(None)`，
  把「键存在但不是 JSON 对象」与「键缺失」一视同仁。`"guard": "test -f x"`
  （漏花括号）会让守卫门静默关闭、规则在未做环境准入时照常执行；
  `"acceptance": "stdout_contains DONE"` 会让验收门静默关闭、本该被拦下的
  命令直接 accepted。改为非对象一律报 schema 错，显式 `null` 仍等价缺省。
  回归锁：`config/loader_test.mbt` 新增 3 例（guard 字符串 / acceptance 字符串 /
  二者 null 兼容）——变异验证：改回 `_ => Ok(None)` 后对应单测分别红
  （guard_spec / acceptance 为空），恢复后绿。
- **`action.argv` 类型宽松：非字符串元素静默丢弃、非数组静默当缺省**（BUG-14）：
  `["echo", 42]` 被静默解析成 `["echo"]`，实际执行的命令与配置文本不一致；
  `"argv": "echo hi"` 配置期不报错、运行期才报「缺少 argv」。改为配置期
  fail-closed（非字符串元素 / 非数组一律 schema 错）。
  回归锁：`config/loader_test.mbt` 2 例——变异回旧实现后实测红（`argv 长度=1`），
  恢复后绿。
- **顶层 `rules` 非数组被静默忽略，index-only 配置下规则全部消失**（BUG-15）：
  `Config::from_json` 把「rules 不是数组」与「rules 缺失」一视同仁；而
  rules 空 + index.enabled=true 的纯索引守护本就合法，于是
  `"rules": {"id":"r"}`（漏方括号）会让全部规则无声消失。改为非数组报
  `rules 必须是数组`。回归锁：`config/loader_test.mbt` 1 例——变异回旧实现后
  实测红（`规则数=0`），恢复后绿。

### Verified（2026-12-18 T0r5 实测，moon 0.1.20261207）

- `moon check --target native/js/wasm --deny-warn`：三目标 0 errors / 0 warnings。
- `moon test --target native`：**413 / 413 passed**（407 + 本次新增 6 例）；
  `--target js`：281 / 281；`--target wasm`：272 / 272。failed 全 0。
- `moon fmt --check`：绿。
- `moon build --target native cmd/main`：成功。
- 变异对照备份一律落仓内 `temp/loader.mbt.fixed.bak`，跑完即删（不触碰 %TEMP%）。

## Unreleased — 2026-12-18（巡检复跑：index 段 fail-closed）

### Fixed

- **`index` 段配置静默吞掉类型错误与拼错的键（fail-closed 名不副实）**：
  `config/loader.mbt parse_index_config` 用 `jbool/jstr/jstr_array` 宽松取值，
  这三者对「键存在但类型错」与「键缺失」一视同仁，于是
  `"index": {"excludes": ["*.log"]}`（拼错键）、
  `"index": {"exclude": "*.log"}`（漏方括号）、
  `"index": {"enabled": "true"}`（引号包布尔）都被静默接受：前两者让排除
  规则整体失效（索引把本该排除的目录整棵吃进来），后者把索引静默关掉，
  而配置校验一路绿灯。改为严格解析（未知键 / 类型错 / 数组元素非字符串
  一律报 schema 错），`"index": null` 仍等价于缺省（不启用，零回归）。
  回归锁：`config/loader_test.mbt` 新增 6 例（未知字段、enabled 非布尔、
  exclude 非数组、include 元素非字符串、embed 未知字段、null 兼容）——
  变异验证：把 enabled 类型检查改回宽松实测红（`false is not true`），
  把 `excludes` 加进已知键实测红（abort）；恢复后 6 例全绿。

### Changed

- **`cmd/main/moon.pkg` 的 `warnings: "-0029"` 补上抑制理由**：该包新增
  `moonbitlang/async/fs` 仅被 white-box 测试（`rebuild_wbtest.mbt` 建临时
  目录夹具）使用，而工具链的 `unused_package` 不统计 `_wbtest.mbt` 里的
  引用 → 系统性误报。此前是裸抑制（无注释），现与 action/index/scheduler/
  util/watch/tests-probe 同款注明原因，避免被误读为「为过门禁掩盖真实
  未使用导入」。
- `index/walk.mbt incremental_rescan` 内重复的一行注释删除（无行为变化）。

### Verified（2026-12-18 复跑实测，moon 0.1.20261207）

- `moon check --target native/js/wasm --deny-warn`：三目标 0 errors / 0 warnings。
- `moon test --target native`：**396 / 396 passed**（390 + 本次新增 6 例）；
  `--target js`：264 / 264；`--target wasm`：255 / 255。failed 全 0。
- `moon fmt --check`：绿。
- `python tests/harness/guard_harness_encoding.py`：PASS。

## Unreleased — 2026-12-18（巡检：rebuild --db 目标 / pidfile 文法 / rename ext）

### Fixed

- **`rebuild --db` 覆盖被忽略，重建写到了配置库**（BUG-8）：`cmd_rebuild` 用
  `args.db` 做存在性检查与 `.bak` 备份，`open_index(rebuild=true)` 却仍传
  `cfg.index` → `--db X` 时备份的是 X、实际重建的是配置 `index.db_path` 库
  （X 一字未动，配置库被新建；回滚点与写入目标错位）。改为构造
  `idx_cfg = { ..cfg.index, db_path }` 后传 `open_index`，使备份与重建同目标。
  回归锁：`cmd/main/rebuild_wbtest.mbt`「rebuild: --db 覆盖时重建指定库，
  不触碰配置库」——回退旧实现实测红（配置库被创建，`true is not false`）。
- **pidfile 读写文法不对称：`watch_id` 含 `=` 时解析失败**（BUG-9）：
  `parse_pidfile` 按全部 `=` 切分并要求恰好两段，而 `pidfile_content` 原样
  拼接 `watch_id`（校验只要求非空）→ 含 `=` 的 watch_id 使整行被忽略，
  返回「缺少 watch_id」，`status`/`stop`/`start` 把运行中的守护判成陈旧。
  改为按**首个** `=` 切分，与写侧互逆。
  回归锁：`cmd/main/pidfile_wbtest.mbt`「watch_id 含 = 时 write→parse 往返
  不丢」——回退旧实现实测红（`false is not true`）。
- **`rename_node` 改扩展名后 `ext` 列不更新**（BUG-10）：只 UPDATE
  `path`/`depth`，`ext` 是独立列 → `a.md` 改名为 `a.txt` 后仍按 `md` 检索，
  `search --ext txt` 漏命中、`--ext md` 命中已不存在的名字。`select_under_rows`
  增返回 `type`，UPDATE 同步 `ext`（dir 置空、file 按新路径重算）。
  回归锁：`index/index_native_test.mbt`「rename_node: 改扩展名后 ext 同步
  更新」——回退旧重算式实测红（`false is not true`）。
- **harness e2e 子进程按 GBK 解码 UTF-8 输出，reader 线程抛
  `UnicodeDecodeError`**（BUG-11）：2026-12-17 的 BUG-7 只修了
  `tests/harness/index_only/run.py`，兄弟脚本 `ttl_lifecycle/run.py`、
  `invalid_recycle/run.py` 与 `test_multi_root.py` 仍是
  `subprocess.run(capture_output=True, text=True)`（无 `encoding`）→ 普通
  PowerShell（cp936）下实跑 ttl e2e 连抛解码异常、stdout/stderr 被截断，
  而脚本又靠日志断言证据。三处统一补
  `encoding="utf-8", errors="replace"` + 启动 reconfigure stdout/stderr。
  回归锁：新增 `tests/harness/guard_harness_encoding.py`（AST 扫描
  `text=True` 缺 `encoding` 的调用，命中即红），并接入
  `tests/harness/run.sh` 首步——探针文件实测 FAIL（退出 1），删除后 PASS。

### Verified（2026-12-18 实测，moon 0.1.20261207）

- `moon check --target native/js/wasm --deny-warn`：三目标 0 errors / 0 warnings。
- `moon test --target native`：**390 / 390 passed**（387 + 本次新增 3 例回归锁）；
  `--target js`：258 / 258；`--target wasm`：249 / 249。failed 全 0。
- `moon fmt --check`：绿。
- e2e：`index_only` / `ttl_lifecycle` / `invalid_recycle` 均 `RESULT: PASS`；
  `tests/harness/guard_harness_encoding.py` PASS（GBK 控制台原样跑，无
  `UnicodeDecodeError`/`Traceback`）。

## Unreleased — 2026-12-17（巡检续：rename 层级 / jsonl 契约 / 补扫事务 / e2e 可移植）

### Fixed

- **rename 迁移子树后 depth 被压平**（BUG-4）：`index/upsert.mbt select_under_rows`
  只匹配 `SqlValue::Int`，SQLite INTEGER 实际按 `Int64` 返回 → 每行 depth 恒 0，
  `rename_node` 的 `new_depth = depth + delta` 把整棵子树压成同一层（同 BUG-3 家族；
  同层改名的既有用例 delta=0 恰好掩盖）。改为复用同包 `int_col`（收 `Int`/`Int64`）。
  回归锁：`index/index_native_test.mbt`「rename_node: 改到更深路径时子树 depth
  同步迁移」——回退旧实现实测红（`Some(1) != Some(2)`），恢复后绿。
- **`search --format jsonl` 混入统计行**（BUG-5）：`cmd_search` 在 jsonl 分支之后
  仍打印 `命中：N 条`，违反「每行一条 JSON」契约（e2e 曾为此写 try-parse 兜底）。
  输出改为纯函数 `render_search_lines`：jsonl 只产 JSON 行，统计行只属 text；
  jsonl 复用 `@index.node_to_json`（删除重复实现）。
  回归锁：`cmd/main/search_output_wbtest.mbt` 3 例（把统计行加回 jsonl 实测 2 例红）。
- **`incremental_rescan` 漏 BEGIN，成批事务从未生效**（BUG-6）：每 512 条调
  `txn_commit` 却从未 `BEGIN`，COMMIT 返回「no transaction is active」并被
  `let _ =` 吞掉，upsert 实际逐条隐式自动提交。补 `txn_begin`，`WalkResult`
  增 `commits` 计数（`full_walk` 同步）。
  回归锁：rescan 用例断言 `r.commits >= 1` / `r2.commits == 1`（去掉 BEGIN 实测红）。
- **index_only e2e 在 GBK 控制台必红**（BUG-7）：`subprocess.run(text=True)` 按
  locale(cp936) 解码子进程 UTF-8 输出抛 `UnicodeDecodeError`（stdout 损坏 →
  误判 skipme.log 入库），脚本自身 `print` 中文/`✓` 也编码失败。改为显式
  `encoding="utf-8", errors="replace"` + 启动时 reconfigure stdout/stderr；
  同时把 jsonl 脏行从「静默跳过」改成 fail（BUG-5 的守护）。
  验证：不设 `PYTHONUTF8` 的普通 PowerShell 下由 FAIL 转为 `RESULT: PASS`。

### Verified（2026-12-17 第二轮实测，moon 0.1.20261207）

- `moon check --target native/js/wasm --deny-warn`：三目标 0 errors / 0 warnings。
- `moon build --target js`：退出码 0；`moon build --target native cmd/main`：退出码 0。
- `moon test --target native`：**387 / 387 passed**（383 + 本次新增 4 例回归锁）；
  `--target js`：258 / 258；`--target wasm`：249 / 249。failed 全 0。
- `moon fmt --check`：绿。
- `python tests/harness/index_only/run.py`：`RESULT: PASS`（jsonl 严格 JSON 断言生效）。

## Unreleased — 2026-12-17（巡检：检索正确性三处缺陷 + 回归锁）

### Fixed

- **search 关键词通配符注入**（BUG-1）：`index/query.mbt` 的 LIKE 分支把 keyword 直接拼成
  `'%' + kw + '%'`，`%` / `_` 被 SQL 当通配符——搜 `_` 命中全库、搜 `%` 命中全库，与
  「path/rel_path 子串匹配」的承诺不符。新增 `like_pattern`：`\` 先转义、随后 `%` / `_`
  转义，两处 LIKE 统一改 `LIKE ? ESCAPE '\'`。
  回归锁：`index/fts_query_test.mbt` 3 例纯函数 + `index/index_native_test.mbt`
  「keyword 含 _ / % 按字面匹配」集成例（修复前实测红）。
- **index.include 白名单剪掉目录子树**（BUG-2）：`index/exclude.mbt should_skip` 对目录也套
  用 include 白名单，`include: ["**/*.md"]` 这类文件型模式不匹配目录 rel（如 `sub`），
  walk 阶段整棵子目录被剪掉——子目录里的 md 静默不入索引，`search --type dir` 也恒空。
  白名单改为只对文件生效，目录始终入索引并下钻（白名单筛内容、不筛容器）。
  回归锁：`index/index_native_test.mbt`「include: 白名单只筛文件，不剪目录子树」
  （stash 掉修复实测红，恢复后绿）。

- **search 结果 depth 恒为 0**（BUG-3）：`index/query.mbt read_node` 只匹配
  `SqlValue::Int`，而 SQLite INTEGER 列由驱动按 `Int64` 返回 → 所有节点 depth 落到
  兜底 0（jsonl 的 depth 字段、`--type dir` 的层级全部失真；index_only e2e 实测
  `deep/nested/gamma.md` 输出 `depth:0`，应为 3）。新增 `int_col` 同时收
  `Int` / `Int64`。
  回归锁：`index/index_native_test.mbt`「full_walk」补顶层文件 depth==1 /
  `sub/detail.rs` depth==2 / `sub` 目录 depth==1 三条断言（回退实现实测红）。

### Verified（2026-12-17 实测，moon 0.1.20261207）

- `moon check --target native/js/wasm --deny-warn`：三目标 0 errors / 0 warnings。
- `moon build --target js`：退出码 0。
- `moon test --target native`：**383 / 383 passed**（含本次新增 6 例回归锁）；
  `--target js`：258 / 258；`--target wasm`：249 / 249。failed 全 0。
- `moon fmt --check`：绿。

## v0.2.7 — 2026-12-02（技术债第二批治理：并发/架构/运维收口）

### Fixed

- **ARCH-03 分片提交**：`BatchIndex::flush_budget(budget)` 把单次事件批量
  flush 的同步阻塞上界压到预算值（守护 tick 预算 128 / push 超限 512），
  剩余事件保持 BEGIN 状态在后续 tick 续跑——协作式单线程 async 下大批量
  upsert+COMMIT 不再长时间独占事件循环（TTL 清扫/热重载不再被拖延）。
- **ARCH-04 过滤旁路拆分**：watch 源头仅保留防自噬（`rejects_self`：
  db/-wal/-shm）；索引语义排除（配置 exclude）移至 `BatchIndex::push` 入口
  （`BatchIndex::with_filter`）；C 侧 native_excludes 显式化为全局事件门禁。
  三层职责各自可测，`SourceFilter::rejects` 标注仅索引旁路使用。
- **OPS-05 停机水位补扫**：meta.heartbeat（60s 周期写 Unix 秒）+
  `incremental_rescan(since)`（全树 stat 遍历，仅 upsert mtime > 水位节点；
  NTFS 不做目录 mtime 剪枝；删除事件不可恢复，诚实标注）——守护停机窗口
  内的文件变更重启后自动补索引。
- **OPS-06 rebuild 子命令**：`mw_copy_file` 二进制备份（含 wal/shm）→
  `open_index(rebuild=true)` 全量重建 → `.bak` 回滚点；守护运行中拒绝
  （pid 身份校验）；失败时提示恢复命令。
- **ARCH-01 跨目标去抖统一**：js/wasm 弃用 RX-MBT `debounce_real`（值流
  去抖会吞 create），改 `DebounceBuffer` 纯逻辑状态机——(path, event_type)
  复合键 + 逐事件一次性 `@rx.timer` 重武装 + due 判定，与 native 循环、
  EP-01d 防抖语义一致。
- **OPS-12 构建时间可见**：`version` 子命令与 `--help` 头部输出可执行文件
  mtime（UTC 格式化，Hinnant civil-from-days），区分同版本号的不同构建。
- **OPS-11**：`init_schema` 加 `PRAGMA busy_timeout=5000`（search 只读并发
  与守护写事务共存）。

### Added

- `DebounceBuffer` 纯逻辑去抖状态机 + 5 条回归测试（复合键隔离 / 尾沿发布 /
  一次性消费 / 未登记键作废 / 分隔符防碰撞）。
- `tests/harness/index_only/run.py`：index-only e2e（CAP-03 收口）——无规则
  占位守护 → 真实建库（0.9s 三节点）→ search keyword/ext/递归命中 + 配置
  exclude 生效断言；纳入 `scripts/test_all.sh` 门禁（共五场景）。

### Verified（2026-12-02 实测，全门禁 9 步 PASS）

- `moon check --target native/js/wasm --deny-warn`：三目标全 0 errors / 0 warnings。
- `moon test --target native/js/wasm`：**377 / 257 / 249 例，failed 0**。
- e2e 五场景 `RESULT: PASS`：basic / deny / multi-root / ttl_lifecycle（真实
  时钟 17.6s）/ index-only（8.0s）。
- `moon fmt` 仅对本批次变更包（watch / cmd/main）执行；三目标 check 复跑
  确认 fmt 后代码 0 errors。

## v0.2.6 — 2026-12-01（TTL 到期自动回收全链路贯通）

### Fixed

- **TTL 时间口径**：`now_ns()` 单源（`@rx.real_now()` 毫秒 × 1e6 具名常量），
  追踪表纳秒以十进制字符串无损序列化（Double 精度防截断），`load` 兼容旧
  Number 格式；调用 `register_at` 显式时刻登记。
- **去抖吞 create**：native watch 去抖键由 path 单键改为 `(path, event_type)`
  复合键——同 path 的 `create→modify` 连发不再互相覆盖，规则按
  `events=["create"]` 订阅时不再整类失明。
- **兄弟任务饿死**：watch 循环空闲等待由 `mw_watch_wait`（C FFI 内核阻塞）
  改 `@async.sleep` 协作式让出——TTL 清扫 / 时钟驱动 / 热重载定时器不再被
  饿死（修复前 e2e 实测 45s 清扫零轮次）。
- **daemon 日志不可见**：`mw_stdout_unbuffered()` 在 main 入口最早处调用
  （`setvbuf(stdout, NULL, _IONBF, 0)`），孤儿进程日志重定向后实时落盘，
  生命周期事件可作 e2e 断言证据源。
- **失败留账 / 幂等 / 并发**：`sweep_expired_to_trash_inplace` 原地 remove、
  失败留账重试、NotFound 幂等、count 语义「不再需要追踪数」；
  `trash_file_typed` 桶路径单一数据源；登记即落盘。

### Added

- `tests/harness/ttl_lifecycle/run.py`：TTL 生命周期双进程 e2e——两级规则链
  R1 真实执行 python 生成产物 → R2 登记 TTL(2s) → 真实时间清扫物理回收 →
  追踪表移除 → 回收桶整体还原。全程真实时钟，无虚拟时间注入。
- `action/p3_ttl_test.mbt` / `p3_lifecycle_native_test.mbt` /
  `p3_persist_native_test.mbt`：真实计时 + 位级持久化往返测试。

### Verified（2026-12-01 实测，提交 932ab2d / 116444e）

- `moon check --target native/js/wasm --deny-warn`：三目标全 0 errors / 0 warnings。
- `moon test --target native/js/wasm`：**344 / 234 / 227 例，failed 0**。
- e2e：basic / deny / multi-root / ttl_lifecycle 四场景 `RESULT: PASS`
  （ttl_lifecycle 真实时钟 8.0s 观测 product.destroyed，二连稳定）。
- 完整佐证：`reports/2026-12-01-mvp-remediation/`。

## v0.2.5 — 2026-11-27（MoonBit 1.0rc 工具链适配发布）

### Changed

- **依赖升级（1.0rc 工具链适配）**：`moonbitlang/async@0.22.9 → 0.22.11`
  （当日发布的 1.0rc 适配版；`moonbitlang/async/fs` 子包仍供 native 的
  mkdir/rename 用）、`moonbitlang/x@0.5.5 → 0.5.9`、
  `vicTop-cw/RX-MBT@0.4.6 → 0.5.1`（其 1.0rc 适配：envelope 深度契约显式
  自守 + async 依赖迁 core，API 面不变）。
- **源码零改动**：全门禁在 1.0rc 工具链下复跑全绿（具体读数以本版末
  「Verified」小节 2026-11-27 实测为准）。

### Added

- **CLI `start` / `stop` 真实实现（P1 收口）**：新增平台桥
  `cmd/main/win_sys.c`（`mw_exe_path` / `mw_getpid` / `mw_pid_alive` /
  `mw_pid_kill`）与 `main.mbt` 桥接函数。
  - `start`：由 `@process.spawn_orphan` 派生真实后台守护进程（脱离控制台），
    等待其自行登记 pidfile（最多 5 秒），已有存活实例时拒绝重复启动。
  - `status`：改为 pid **真实存活判定**——运行中 / 陈旧残留 / 未运行。
  - `stop`：解析 pidfile → 存活校验 → `TerminateProcess` → 轮询确认退出
    （≤3 秒）→ 清理 pidfile；pid 已失效时只清状态、不误杀。
  - `run_daemon`：启动自登记真实 pid，退出按 pid 归属自清理 pidfile。
  - `start` 接通退出码（0 = 成功 / 1 = 失败，含「已在运行」）。

### Fixed

- **`start` 在管道 / 重定向场景挂起**：守护子进程原继承父进程控制台句柄，
  `main.exe start` 的 stdout 被 `|` 或 `>` 捕获时父 shell 读不到 EOF，实测
  阻塞至 600s 超时。现将子进程 stdout/stderr 重定向到
  `<watch_dir>/.mcp-watch.log` 与 `.mcp-watch.err.log`，`start` 自身立即返回。
- **Known 收口**：v0.2.4 `Known` 中「`stop` 子命令待实现」已在本版落地。
- **`run` 的 stop-after 退出路径未清理 pidfile**：`--stop-after` 达标后走
  进程级 `exit_process()`，绕过了退出前的清理段，导致 test-mode 下
  `<watch_dir>/.mcp-watch.pid` 残留（下次 `status` 报「陈旧残留」、`start`
  需额外自愈）。现将清理抽为 `cleanup_self_state()`，两条退出路径共用；
  删除前用 `pidfile_owned_by()` 做防误删判定（仅当 pid 仍指向本进程才删，
  避免误删交替启动时新实例的登记）。新增 `cmd/main/pidfile_wbtest.mbt`
  4 例回归（归属本进程 / 指向他进程 / 缺 pid 字段 / 空与畸形）。
- **`status` / `stop` 仅给 `--watch-dir` 时失效**：两者原都先加载 `--rules`
  指向的规则文件再取 `watch_dir`，而 `--rules` 默认值是相对当前工作目录的
  `.mcp-watch.json` → 在 watch_dir 之外执行 `stop --watch-dir <DIR>` 会直接
  报「无法读取规则文件」退出，**守护进程停不掉**（实测复现：残留 1 个 main
  进程）。现改为 `--watch-dir` 优先、仅在其缺省时才读规则文件（pidfile 位于
  `<watch_dir>/.mcp-watch.pid`，定位它本就不需要规则文件），并抽出
  `load_config()` 统一加载/报错。

### Verified（2026-11-27 实测）

- `moon check --target native` / `js` / `wasm`：三目标均 EXIT=0，**0 errors / 0 warnings**。
- `moon test --target native`：**310 例 / failed 0**；`--target js`：**210 例 / failed 0**；
  `--target wasm`：**203 例 / failed 0**。
- `moon build --target native`：EXIT=0；`moon fmt`：EXIT=0。
- e2e 双进程 harness（`tests/harness`，basic / deny 两场景）：均 `RESULT: PASS`，
  退出后 pidfile 与就绪哨兵自动清理、无残留进程。
- CLI 端到端：`start`(EXIT=0，pidfile 记录真实 pid) → 重复 `start`(EXIT=1，拒绝)
  → `search`(EXIT=0，命中索引记录) → `stop`(EXIT=0，进程消失 + pidfile 清理)
  → `status`(未运行)。

## v0.2.4 — 2026-11-27（bug 修复发布 · T0r167 源码审计）

### Fixed

- **gate（假绿根治，三层根因）**：`scripts/test_all.sh` 逐包判绿的包级构建
  失败从未被捕获，js / wasm 轨在多数包退出非零、0 例真跑的情况下仍报 "PASS"。
  实测确认三层根因并逐层修复：
  ① **rc 捕获失效（真凶）**：原代码 `local rc` 位于 moon 命令**之后**，
  `rc=$?` 读到的是 `local` 自身的退出状态（恒 0）——包级 `rc≠0` 从未进入判定；
  现将 `local rc` 移至命令前。
  ② **判定口径**：包级失败（`rc≠0` 或 `failed≠0`）计入判定并判 FAIL；预期
  跳过以**包自身 moon.pkg 声明** `supported_targets="native"`（sqlite / index /
  cmd/main）或无测试源（own=0）为权威——不按 moon 的 "do not support target
  backend" 输出文本判（实测该文本与构建缓存状态相关：部分状态下
  `moon test -p` 对整个模块做目标校验、连带跨目标包报"目标不支持"，按文本判
  会把 action / cron 等 js 构建失败误当预期跳过）。
  ③ **计数口径**：修正 grep 漏计 `async test "..."` 形态的测试声明（原口径只
  匹配行首 `test "`）。
  回归证据：修复前逐包实测 `moon test --target js -p {action,cron,rule,
  scheduler}` 均 rc=1（crypto 构建错）而门禁判 PASS；修复后 js / wasm 轨如实判
  FAIL（包级失败: 4，根因见 Known），native 全量门保持全绿。
- **gate（--skip 对 test 步无效）**：`run_tests` 此前未接入 `is_skipped`，
  `--skip=js` / `--skip=wasm` 静默无效（实测：带 skip 参数 test-js 仍完整
  执行 ~43s）——"native 全量门"口径无法按文档口径单独执行。现 test 步支持
  `--skip=js` / `--skip=test-js` 双口径跳过。
- **index（FTS5 畸形表达式 / 静默假阴性）**：`fts_query` 两处缺陷——
  ① token 清洗用 `String::replace`（仅替换首个匹配），token 内含多个引号时
  残留引号 → 非配平 FTS5 表达式（"unterminated string"，整条检索静默 0 命中）；
  ② 清洗后为空的 keyword（纯引号 / 纯空白）走 fallback 把**原始** keyword
  重新包裹，奇数引号同样产出畸形表达式。修复：清洗改 `replace_all` 全量；
  fallback 直接返回合法空短语（FTS5 匹配零行，原始 keyword 的字面匹配由
  `build_sql` 的 `LIKE '%kw%'` 兜底承担）。新增 `index/fts_query_test.mbt`
  5 例纯函数回归（含 1/2/3/5 引号、空白+引号、注入形态）。
- **cli（validate 退出码）**：`validate` 子命令此前丢弃 `cmd_validate`
  返回值，进程恒 rc=0，与文档口径「0=通过 / 1=失败」不符。现已接通
  `@env.exit`（与 `search` 分支同模式）。回归：非法配置 rc=1、合法配置 rc=0。
- **cli（search 位置参数）**：文档口径 `mcp-watch search <watch_dir>`
  的位置参数被 `parse_args` 静默丢弃，恒报「缺少 watch_dir 位置参数」。
  现 search 命令下首个非旗标 token 作为 watch_dir（不吞未知旗标，
  `--watch-dir` 旗标口径向后兼容）。新增 `cmd/main/cli_args_test.mbt`
  5 例回归（位置参数、旗标混排、旗标兼容、未知旗标不吞、他命令不受影响）。

### Toolchain

- moon 0.1.20261104 适配：`String::replace` 签名改为具名参数
  （`old~` / `new~`），仓内调用点同步迁移（本工具链下旧位置参数形态
  不可编译，属发布前置条件）。

### Absorbed（工作区在制改动随本次发布落库）

本 release 提交吸收工作区既有的在制实现（门禁全量验证通过，属同一
绿色状态；如需拆分独立提交可由 owner 指示后 reset 重切）：

- P3 产物生命周期：TTL 追踪表（JSONL 持久化）、分桶可恢复回收站、
  生命周期事件总线（`product.created/expired/destroyed/invalid/logged`）。
- P3 产物加密：AES-256-GCM（`MBPWCRYPT1` 自描述格式，native 真做实）。
- index 包转正与 sqlite 链接修正（vendor 化 sqlite3，link flags 逐包声明）。
- 门禁 / e2e harness 增强（逐包计数口径、双进程 harness、native PATH 修正）。
- 文档对齐（README / USAGE / workbuddy/plan 计划文档）。

### Known

- **js / wasm 门禁如实 FAIL（既有外部阻塞）**：`action/crypto.mbt` 依赖的
  `@rhop.RhopCipherAesGcmNative` 在 RX-MBT@0.4.6 中仅 native 目标门控，
  导致 js / wasm 轨涉及 action 依赖链的包构建失败。本地 RX-MBT 0.4.7 已
  放开门控但未发布。验收口径为 **native 全量门**（check + native 测试 +
  e2e basic/deny），与 T0r163 口径一致。
- `stop` 子命令待实现（pidfile 以时间戳占位 pid，无法定位存活进程）——
  已列台账，属 P1 设计项。
