## BUG-1 [2026-12-17T12:10:01Z] [high] FIXED
- summary: search 关键词含 `_`/`%` 被 SQL LIKE 当通配符：搜 `_` 命中全库，与「path 子串匹配」承诺不符
- detail: 位置 index/query.mbt build_sql：LIKE 分支直接把 keyword 拼成 "%"+kw+"%"，未转义 %/_/\，也没有 ESCAPE 子句。复现：索引里只有 with_underscore.md 含字面下划线时，`search --keyword _` 返回全部节点（`_` 通配任意单字符），`--keyword %` 返回全部节点。属检索结果正确性缺陷（非崩溃）。
- reported_by: deveco
## BUG-2 [2026-12-17T12:10:05Z] [high] FIXED
- summary: index.include 白名单连目录一起拒绝，剪掉整棵子树：`include:["**/*.md"]` 下子目录里的 md 静默不入索引
- detail: 位置 index/exclude.mbt should_skip：include 白名单对目录也生效（glob 按完整相对路径分段匹配），因此 `**/*.md` 这类文件型模式不匹配目录 rel（如 "sub"），walk 阶段整棵子目录被剪掉——子目录内的 .md 一个都进不了索引，`search --type dir` 也看不到该目录。USAGE §3.2.1 承诺的是「glob 白名单」筛内容，不应筛容器。
- reported_by: deveco


### FIXED(2026-12-17T12:10:15Z / BUG-1, BUG-2)
- evidence: index/query.mbt 新增 like_pattern（`\`→`\\`、`%`→`\%`、`_`→`\_`）并把两处 LIKE 改为 `LIKE ? ESCAPE '\'`；回归锁：index/fts_query_test.mbt "like_pattern: _ / % / 反斜杠" 3 例 + index/index_native_test.mbt "search: keyword 含 _ / % 按字面匹配" 集成例（修复前该集成例红：搜 `_` 命中 3 条）。index/exclude.mbt 的 include 白名单改为 `!is_dir` 才生效（目录始终入索引并下钻）；回归锁：index/index_native_test.mbt "include: 白名单只筛文件，不剪目录子树"（git stash 掉修复后实测该例红，恢复后绿）。
## BUG-3 [2026-12-17T12:22:15Z] [high] FIXED
- summary: search 结果 depth 恒为 0：read_node 只匹配 SqlValue::Int，SQLite INTEGER 实际按 Int64 返回
- detail: 位置 index/query.mbt read_node：depth 列是 SQLite INTEGER，驱动按 SqlValue::Int64 返回，旧实现只 match SqlValue::Int，其余落 `_ => 0`。复现：tests/harness/index_only e2e 的 jsonl 里 deep/nested/gamma.md 输出 depth:0（应为 3）；任何 search 结果（含 --type dir）的层级都恒为 0，depth 字段失真。
- reported_by: deveco


### FIXED(2026-12-17T12:22:28Z / BUG-3)
- evidence: index/query.mbt 新增 int_col（同时收 SqlValue::Int 与 SqlValue::Int64），read_node 的 depth 改走 int_col；回归锁：index/index_native_test.mbt 「full_walk」补 3 条断言（顶层文件 depth==1、sub/detail.rs depth==2、sub 目录 depth==1）。实测回退 read_node 旧实现后该例红（index_native_test.mbt:125），恢复后 25/25 绿；index_only e2e 复跑 PASS。
## BUG-4 [2026-12-17T14:34:14Z] [high] FIXED
- summary: rename_node 迁移子树后 depth 全部压平：select_under_rows 只匹配 SqlValue::Int（SQLite 按 Int64 返回）
- detail: 位置 index/upsert.mbt select_under_rows：depth 列由驱动按 SqlValue::Int64 返回，旧实现只 match SqlValue::Int，其余落 0。rename_node 用 `new_depth = depth + delta` 回写，于是把整棵子树压成同一层级（delta=1 时全部变成 1）。复现：a/deep/leaf.md（depth 1/2/3）改名为 nest/a 后，三个节点 depth 全为 1（应为 2/3/4）。与 BUG-3 同族，同层改名 delta=0 恰好掩盖。
- reported_by: deveco
## BUG-5 [2026-12-17T14:34:25Z] [medium] FIXED
- summary: search --format jsonl 混入「命中：N 条」统计行，机器消费方必须逐行 try-parse 跳过脏行
- detail: 位置 cmd/main/main.mbt cmd_search：`命中：N 条` 在 jsonl 分支也打印，破坏「每行一条 JSON」契约，jq / while read / 下游脚本会吃到脏行。tests/harness/index_only/run.py 曾为它写 try-parse continue 兜底（注释直书「尾部 命中：N 条 等非 JSON 行」）。复现：search <dir> --format jsonl 的最后一行是中文统计行而非 JSON。
- reported_by: deveco
## BUG-6 [2026-12-17T14:34:36Z] [medium] FIXED
- summary: incremental_rescan 漏掉 BEGIN：COMMIT 恒失败，成批事务从未生效（upsert 逐条自动提交）
- detail: 位置 index/walk.mbt incremental_rescan：函数内每 WALK_BATCH 条调 txn_commit，末尾再调一次，但**从未 BEGIN**（full_walk 有）。无活动事务时 COMMIT 返回 SQLITE_ERROR（"no transaction is active"）且被 `let _ =` 吞掉 → 每条 upsert 落进隐式自动提交，「每 512 条提交一批」是死代码；补扫大目录时逐条 fsync 级写放大。复现：WalkResult 新增 commits 计数后，修复前 r.commits == 0（红），补 BEGIN 后 == 1（绿）。
- reported_by: deveco
## BUG-7 [2026-12-17T14:34:49Z] [medium] FIXED
- summary: index_only e2e 在 GBK 控制台不可跑：子进程 UTF-8 输出按 cp936 解码抛错，脚本 print 中文/✓ 也编码失败
- detail: 位置 tests/harness/index_only/run.py：subprocess.run(text=True) 按 locale(cp936) 解码子进程 UTF-8 输出 → UnicodeDecodeError（'gbk' codec can't decode byte 0x9a），r.stdout 损坏导致第 ③ 步误判「skipme.log 疑似入库」RESULT: FAIL；脚本自身 print('✓') 也触发 UnicodeEncodeError。复现：不设 PYTHONUTF8/PYTHONIOENCODING 的普通 PowerShell 直接跑该脚本必红。AGENTS §7 列它为门禁命令，说明这是可重复性缺陷而非环境意外。
- reported_by: deveco


### FIXED(2026-12-17T14:35:04Z / BUG-4, BUG-5, BUG-6, BUG-7)
- evidence: ① BUG-4：index/upsert.mbt select_under_rows 的 depth 改走同包 int_col（收 Int/Int64，单一真源）；回归锁 index/index_native_test.mbt "rename_node: 改到更深路径时子树 depth 同步迁移（select_under_rows 收 Int64）" —— 实测回退旧 match 后该例红（`Some(1) != Some(2)`），恢复后绿。② BUG-5：cmd/main/main.mbt 抽出纯函数 render_search_lines，jsonl 分支只产 JSON 行、统计行只属 text，并复用 @index.node_to_json（消掉重复实现）；回归锁 cmd/main/search_output_wbtest.mbt 3 例 —— 实测把统计行加回 jsonl 后 2 例红（3 != 2 / 1 != 0），恢复后绿。③ BUG-6：index/walk.mbt incremental_rescan 补 `let _ = txn_begin(db)`，WalkResult 增 commits 字段（full_walk 同步）；回归锁 index_native_test.mbt rescan 例断言 r.commits>=1 与 r2.commits==1 —— 实测去掉 BEGIN 后该例红（commits==0），恢复后绿。④ BUG-7：tests/harness/index_only/run.py 两处 subprocess.run 加 encoding="utf-8", errors="replace"，启动时把 stdout/stderr reconfigure 成 UTF-8，并把 jsonl 兜底跳过改为 fail（脏行即红）；实测不设 PYTHONUTF8 的 GBK 控制台下由 UnicodeDecodeError FAIL 转为 RESULT: PASS。moon test --target native：387/387（383+4 例新锁），js 258/258，wasm 249/249。
## BUG-8 [2026-12-17T17:29:35Z] [high] FIXED
- summary: rebuild --db 覆盖被忽略：备份的是 --db 库，实际重建的却是配置 db_path 库
- detail: 位置 cmd/main/main.mbt cmd_rebuild：db_path 按 args.db 解析并据此做存在性检查与 .bak 备份，但第二步 open_index(watch_dir, cfg.index, true) 仍传配置（cfg.index.db_path），--db 指定的库一字未动，配置库被新建/重建；回滚点与实际写入目标错位。复现：配置 index.db_path=configured.db，`rebuild <dir> --db custom.db` 后 custom.db.bak 生成但 configured.db 被创建并完成 walk（实测 index.db=.../configured.db, nodes=4）。与 USAGE §4.7「--db 显式指定优先于配置 db_path」相反。
- reported_by: deveco
## BUG-9 [2026-12-17T17:29:40Z] [medium] FIXED
- summary: pidfile 读写文法不对称：watch_id 含 = 时解析整行被忽略，运行中守护被判陈旧
- detail: 位置 cmd/main/main.mbt parse_pidfile：按全部 "=" 切分并要求恰好两段；pidfile_content 却把 watch_id 原样拼接（配置校验只要求非空）。watch_id 含 "=" 时整行不进入识别分支 → 返回 Err「pidfile 缺少 watch_id」→ status/stop/start 把真实运行的守护当作陈旧 pidfile（stop 还可能清理 pidfile 造成失联）。复现：pidfile_content("proj=a",4242) 再 parse_pidfile 恒 Err（实测回归锁红：`false is not true`）。
- reported_by: deveco
## BUG-10 [2026-12-17T17:29:43Z] [medium] FIXED
- summary: rename_node 改扩展名后 ext 列不更新：search --ext 按旧扩展名命中/漏命中
- detail: 位置 index/upsert.mbt rename_node：只 UPDATE path/depth，ext 是独立列。a.md 改名为 a.txt 后 ext 仍为 "md" ⇒ `search --ext txt` 漏命中、`--ext md` 命中一个已不存在的文件名（索引元数据与路径事实不一致）。复现：建 a.md → rename_node 到 a.txt → 按 ext=txt 搜 0 条（实测回归锁红：`false is not true`）。
- reported_by: deveco


### FIXED(2026-12-17T17:29:58Z / BUG-8, BUG-9, BUG-10)
- evidence: ① BUG-8：cmd/main/main.mbt cmd_rebuild 构造 idx_cfg = { ..cfg.index, db_path } 并以之 open_index(rebuild=true)，使 --db 覆盖同时作用于备份与重建；回归锁 cmd/main/rebuild_wbtest.mbt「rebuild: --db 覆盖时重建指定库，不触碰配置库」——实测回退为 cfg.index 时该例红（configured.db 被创建，`true is not false`），恢复后绿。② BUG-9：parse_pidfile 改为按首个 '=' 切分（与 pidfile_content 写侧互逆）；回归锁 cmd/main/pidfile_wbtest.mbt「parse_pidfile: watch_id 含 = 时 write→parse 往返不丢」——回退旧实现实测红（`false is not true`），恢复后绿。③ BUG-10：index/upsert.mbt rename_node 的 UPDATE 增补 ext 列（dir 置空、file 按新路径重算），select_under_rows 增返回 type；回归锁 index/index_native_test.mbt「rename_node: 改扩展名后 ext 同步更新」——回退 oldp 重算式实测红（`false is not true`），恢复后绿。全量 moon test --target native 390/390。
## BUG-11 [2026-12-17T19:16:35Z] [medium] FIXED
- summary: harness e2e 子进程 text=True 未显式 encoding，GBK 控制台 reader 线程抛 UnicodeDecodeError
- detail: BUG-7 只修了 tests/harness/index_only/run.py，兄弟脚本 tests/harness/ttl_lifecycle/run.py:136、tests/harness/invalid_recycle/run.py:112（以及 test_multi_root.py:43）仍以 subprocess.run(capture_output=True, text=True) 按宿主 locale(cp936) 解码 UTF-8 输出。2026-12-18 在普通 PowerShell 下实跑 ttl_lifecycle/run.py，Reader 线程连抛 UnicodeDecodeError（0x93/0x80 非法多字节），stdout/stderr 被截断——脚本靠日志断言证据，一旦断言依赖被截断的 stdout 就会误判。修法：三处补 encoding="utf-8", errors="replace" + 启动 reconfigure stdout/stderr；并新增 AST 门禁 tests/harness/guard_harness_encoding.py（扫描 text=True 缺 encoding 的调用），接入 run.sh 作回归锁。
- reported_by: deveco


### FIXED(2026-12-17T19:16:45Z / BUG-11)
- evidence: 修复三处 subprocess text=True：ttl_lifecycle/run.py、invalid_recycle/run.py 补 encoding="utf-8", errors="replace" + stdout/stderr reconfigure；test_multi_root.py:43 补 encoding/errors。回归锁：新增 tests/harness/guard_harness_encoding.py（AST 扫描 text=True 缺 encoding 立即红），已接入 tests/harness/run.sh 首步。红→绿：探针文件 .guard_probe.py 使门禁报 FAIL 退出 1，删除后 PASS 退出 0；实跑 python tests/harness/ttl_lifecycle/run.py 与 invalid_recycle/run.py 均 RESULT: PASS 且输出无 UnicodeDecodeError/Traceback（此前 ttl 必现 4 处 reader 线程 traceback）。
## BUG-12 [2026-12-17T21:17:06Z] [high] FIXED
- summary: index 段配置静默吞掉类型错误与拼错的键（fail-closed 名不副实）
- detail: 位置 config/loader.mbt parse_index_config：用 jbool/jstr/jstr_array 宽松取值，三者对「键存在但类型错」与「键缺失」一视同仁。后果：① "index":{"excludes":["*.log"]}（拼错键）被静默忽略，排除规则整体失效，索引把本该排除的目录整棵吃进来；② "index":{"exclude":"*.log"}（漏方括号）同样静默变成无排除；③ "index":{"enabled":"true"}（引号包布尔）静默按 false，索引从不启动，而配置校验一路绿灯。与同文件 parse_rule/parse_acceptance/parse_guard 的未知字段 fail-closed 承诺相反。修法：严格解析（未知键/类型错/数组元素非字符串一律报 schema 错），"index": null 仍等价缺省（零回归）。
- reported_by: deveco


### FIXED(2026-12-17T21:17:16Z / BUG-12)
- evidence: config/loader.mbt parse_index_config 改为严格解析（新增 strict_str_array + index/embed 未知键与类型检查），from_json 透传 Err；config/loader_test.mbt 新增 6 例回归锁（未知字段 / enabled 非布尔 / exclude 非数组 / include 元素非字符串 / embed 未知字段 / index:null 兼容）。变异验证：把 enabled 类型检查改回宽松 → 「index.enabled 非布尔值报 schema 错」实测红（false is not true）；把 excludes 加进已知键 → 「index 未知字段报 schema 错」实测红（abort）；恢复后 config 包 77 例全绿，全量 native 396 / js 264 / wasm 255 全绿，fmt --check 绿。
## BUG-13 [2026-12-18T01:21:08Z] [high] FIXED
- summary: guard / acceptance 非对象被静默忽略：守卫门与验收门 fail-open 关闭
- detail: 位置 config/loader.mbt parse_guard / parse_acceptance：两函数末尾都是 `_ => Ok(None)`，把「键存在但不是 JSON 对象」与「键缺失」一视同仁。复现：规则写 `"guard": "test -f .agent.lock"`（漏花括号）→ 配置加载成功且 guard_spec=None，规则在未做环境准入的情况下照常执行；`"acceptance": "stdout_contains DONE"` → acceptance=None，本该被验收门拦下的命令直接 accepted。与两函数文档「未知字段 / 类型错一律报 schema 错」的 fail-closed 承诺相反，且属于安全门静默失效。
- reported_by: deveco
## BUG-14 [2026-12-18T01:21:11Z] [medium] FIXED
- summary: action.argv 类型宽松：非字符串元素被静默丢弃、非数组静默当作缺省
- detail: 位置 config/loader.mbt parse_action：argv 解析对 `Some(Array(items))` 内非字符串元素走 `_ => ()` 静默丢弃（`["echo",42]` → `["echo"]`，实际执行的命令与配置文本不一致）；对非数组 argv（`"argv": "echo hi"`）走 `_ => None`，配置期不报错，运行期才在 run_command_action 报「缺少 argv」。应在配置期 fail-closed。
- reported_by: deveco
## BUG-15 [2026-12-18T01:21:14Z] [medium] FIXED
- summary: 顶层 rules 非数组被静默忽略：index-only 配置下全部规则无声消失
- detail: 位置 config/loader.mbt Config::from_json：`match jget(j, "rules") { Some(Array(items)) => ..., _ => () }` 把「rules 不是数组」与「rules 缺失」一视同仁。index-only 配置（rules 空 + index.enabled=true）本就合法，因此 `"rules": {"id":"r"}`（漏方括号）会让全部规则被静默丢弃，守护只建索引不执行任何规则，而配置校验一路绿灯。
- reported_by: deveco


### FIXED(2026-12-18T01:21:27Z / BUG-13, BUG-14, BUG-15)
- evidence: config/loader.mbt：parse_guard / parse_acceptance 改为 None|Some(Null) → 缺省，其余非对象 → Err（BUG-13）；parse_action argv 对非字符串元素/非数组一律 Err（BUG-14）；Config::from_json 的 rules 非数组 → Err（BUG-15）。回归锁 config/loader_test.mbt 新增 6 例（guard 字符串 / acceptance 字符串 / 二者显式 null 零回归 / argv 非字符串元素 / argv 非数组 / 顶层 rules 非数组）。变异对照：把四处修复逐一改回旧行为，`-f` 单测分别红（guard_spec 为空、acceptance 为空、argv 长度=1、规则数=0），恢复后全绿；备份落仓内 temp/loader.mbt.fixed.bak，跑完即删。全量门禁：moon check native/js/wasm --deny-warn 绿，moon test native 413 / js 281 / wasm 272 全绿，moon fmt --check 绿，moon build --target native cmd/main 成功。
## BUG-16 [2026-12-18T03:08:27Z] [high] FIXED
- summary: cron 单值起点 + 步长（a/n）静默丢步长，触发时刻错排
- detail: cron/cron.mbt parse_field 只在 "*" 与 "a-b" 两个分支用 step，单值分支直接 out.push(v)：标准 cron "5/15 * * * *"（5,20,35,50 分）实际只命中 5 分一次/小时，"0/20 * * * *" 只命中整点。配置合法、无任何告警，只是触发时刻整体错位。修法：单值起点 + 步长按标准语义展开到字段上界（has_step 分支）。
- reported_by: deveco

### FIXED(2026-12-18T03:18:31Z / BUG-16)
- evidence: 真源：cron/cron.mbt parse_field 新增 has_step 分支（单值起点 a/n 展开到字段上界）。回归锁：cron/cron_test.mbt 新增 2 例（"5/15"→[5,20,35,50]；"0/20" next_after 10:00→10:20）。变异对照：把 `else if has_step` 改成 `else if false && has_step` 后两例实测红（`[5] != [5, 20, 35, 50]` / `11:00 != 10:20`），恢复后 12/12 绿；备份落仓内 temp/cron.mbt.fixed2.bak，跑完即删。
## BUG-17 [2026-12-18T03:08:40Z] [high] FIXED
- summary: 组合条件 expr 形状/合法性不校验，all 退化为恒真（过滤条件静默消失）
- detail: config/loader.mbt validate_condition_expr 对「非法 JSON」与「形状与 kind 不符」一律 Ok(())，依赖运行期 compile_condition 的空组合容错。而 all_of([]) 恒真 ⇒ {"kind":"all","expr":"{\"kind\":\"name_contains\"...}"}（漏方括号）让规则静默作用于全部文件（过滤条件消失）；any 形状写错静默全阻断、not 写成数组同样全阻断。修法：配置期 fail-closed——expr 必须合法 JSON、all/any 必须非空数组、not 必须对象，且递归校验嵌套组合器 expr。
- reported_by: deveco

### FIXED(2026-12-18T03:19:17Z / BUG-17)
- evidence: 真源：config/loader.mbt validate_condition_expr 改为 fail-closed（expr 必须合法 JSON；all/any 必须非空数组、not 必须对象；递归校验嵌套组合器 expr）。回归锁：config/loader_test.mbt 新增 5 例（all 写对象 / any 写裸串 / not 写数组 / 非法 JSON / 嵌套 any 形状错 / 合法 all+not 零回归）。变异对照：把 loader.mbt 整体回退到修复前版本后 "all/any 的 expr 非数组必须报 schema 错" 实测红（配置被接受，abort 触发），恢复后 96/96 绿；备份落仓内 temp/loader.mbt.pre-bug17.bak + temp/loader.mbt.fixed.bak，跑完即删。
## BUG-18 [2026-12-18T03:08:53Z] [medium] FIXED
- summary: search 的 --type/--format/--ext 未知值静默降级（退出码仍为 0）
- detail: cmd/main/main.mbt cmd_search 把 --type 原样绑进 SQL（--type flie 拼错 ⇒ 静默 0 命中）、--format 非 "jsonl" 一律落 text 分支（--format json ⇒ 机器侧吃到文本表格）、--ext 原样绑（--ext .MD 与索引列小写无点口径不符 ⇒ 恒 0 命中）。三者退出码都是 0，与 cmd_search 文档「参数错误 → 1」相反。修法：新增纯函数 validate_search_args（--type ∈ {file,dir}、--format ∈ {text,jsonl}）与 normalize_search_ext（去前导点+小写，纯点报错），非法一律 ✗ 参数错误 + exit 1。
- reported_by: deveco


### FIXED(2026-12-18T03:19:32Z / BUG-18)
- evidence: 真源：cmd/main/main.mbt 新增纯函数 validate_search_args（--type ∈ {file,dir}、--format ∈ {text,jsonl}）与 normalize_search_ext（去前导点+小写、纯点报错），cmd_search 入口接入并以退出码 1 报参数错误。回归锁：cmd/main/search_output_wbtest.mbt 新增 3 例（拒绝未知 type/format、合法值与缺省放行、ext 归一与纯点报错）。变异对照：把 validate_search_args 的 type 校验改成 `if false && ...` 后该例实测红（abort at "必须报错"），恢复后 cmd/main 18/18 绿；备份落仓内 temp/main.mbt.fixed.bak，跑完即删。
## BUG-19 [2026-12-19T06:19:45Z] [medium] FIXED
- summary: search 数值旗标解析失败静默降级（--limit/--min-size/--max-size/--mtime-* 写错仍 exit 0）
- detail: 位置 cmd/main/main.mbt parse_args：--limit/--min-size/--max-size/--mtime-after/--mtime-before/--stop-after/--debounce-ms 全部是 `parse_xx(v) catch { _ => 原值 }`，把「取值写错」与「没写」一视同仁。后果：`--limit abc` 静默按默认 100 条返回；`--min-size abc` 静默退化成不过滤（把本该过滤掉的行都吐出来）；`--mtime-after abc` 静默退回不限时间；末尾 `--limit`（缺取值）同样静默忽略。四种情形退出码都是 0，与同批 BUG-18 已修的 --type/--format/--ext fail-closed 口径相反：调用方把「参数写错」读成「结果就是这些」。修法：新增纯函数 parse_int64_flag / parse_int32_flag + is_numeric_flag，数值旗标统一入口把「缺取值 / 非整数」记进 CliArgs.arg_errors，main 入口非空即报错退出 1（--limit <=0 不限的文档口径保持不变）。
- reported_by: deveco
## BUG-20 [2026-12-19T06:20:04Z] [low] FIXED
- summary: validate_config 对空 guard.argv 越界崩溃（校验阶段 abort，而非报 schema 错误）
- detail: 位置 config/loader.mbt validate_config 白名单校验：`let prog = g.argv[0]` 直接下标访问，无长度检查。GuardSpec 是 pub(all) 结构，parse_guard 虽要求 argv 非空，但 validate(cfg) 是公开入口、可被编程调用方（测试 / 嵌入方 / 未来 API）传入空 argv 的规则 → 校验阶段越界 abort（0xC0000409），把一个可报告的配置问题放大成进程崩溃。运行期 run_command_action 已有 argv 空判（返回可诊断错误），只有校验这一侧漏了边界。修法：长度 >0 才取 argv[0]，空数组降级为配置警告（「该守卫无法执行」），validate 照常返回。
- reported_by: deveco
## BUG-21 [2026-12-19T06:20:16Z] [low] FIXED
- summary: attach_rules 就地排序调用方 rules 数组（隐式改动 cfg.rules 顺序）
- detail: 位置 scheduler/scheduler.mbt attach_rules 开头：`let sorted_rules = rules; sorted_rules.sort_by(...)`。MoonBit 数组是引用语义，这行按优先级**就地重排了调用方的数组**。daemon 传入的是 cfg.rules，订阅挂载完成后配置对象里的规则顺序已被悄悄改变（与配置文件里的顺序不同），后续对拍 / 诊断 / 热重载增量重挂拿到的顺序都不稳定；这类隐式副作用不会报错，只会让「配置说一套、运行时另一套」。修法：`sorted_rules = rules.copy()` 后再排序（排序语义不变，仅隔离副作用）。
- reported_by: deveco


### FIXED(2026-12-19T06:20:37Z / BUG-19, BUG-20, BUG-21)
- evidence: 真源与回归锁逐条：① BUG-19 真源 cmd/main/main.mbt（新增 is_numeric_flag + parse_int64_flag + parse_int32_flag，数值旗标统一入口把「缺取值 / 非整数」记进 CliArgs.arg_errors，main 入口非空即打印并 exit 1）；回归锁 cmd/main/args_parse_wbtest.mbt 新增 4 例（--limit/-min-size/-max-size/-mtime-after/-mtime-before 取值非整数必记账、末尾缺取值必记账、合法值与 --limit -5 不限口径零回归、纯函数边界含 Int32 越界）。变异对照：把两处 `Err(m) => arg_errors.push(m)` 改回 `Err(_m) => ()` 后 cmd/main 白盒用例实测红（arg_errors[0] 越界 PanicError，退出码 0xC0000409），恢复后 cmd/main 22/22 绿；仓内 temp/main.mbt.fixed.bak 备份，跑完即删。端到端实测（本轮在仓内 temp/_build 新构建的 main.exe）：`search <dir> --limit abc` → 「✗ 参数错误：--limit 取值必须是整数（Int32 范围内），实际: 'abc'」exit 1；`--min-size notanumber` 同样 exit 1；`--limit 20` 正常进到读配置/检索（exit 0，命中 2 条），证明不是一刀切拒绝。② BUG-20 真源 config/loader.mbt validate_config（guard 白名单校验先判 g.argv.length() > 0，空数组降级为警告）；回归锁 config/loader_test.mbt 新增 1 例「validate: guard.argv 为空时不崩溃（越界防御）」（程序化构造空 argv GuardSpec 调 @config.validate）。变异对照：把 `if g.argv.length() > 0` 改成 `if true` 后实测红——config 黑盒测试退出码 0xc0000409，点名 loader_test.mbt:1180 该用例；恢复后 config 97/97 绿。③ BUG-21 真源 scheduler/scheduler.mbt attach_rules（`sorted_rules = rules.copy()`）；回归锁 scheduler/scheduler_test.mbt 新增 1 例「attach_rules：不就地重排调用方 rules 数组（副作用隔离）」（断言调用方数组顺序不变 + 副本内排序仍生效）。变异对照：把 `rules.copy()` 改回 `rules` 后实测红（`scheduler_test.mbt:483 FAILED: 调用方数组被就地重排`，53 例 52 过 1 红），恢复后全绿。全量门禁（本轮实跑）：moon check native/js/wasm --deny-warn 三目标绿；moon test native 429/429、js 290/290、wasm 281/281，failed 全 0；moon fmt --check 绿；moon build --target native --target-dir temp/_build cmd/main 成功产出 main.exe（仓外 _build 被运行中守护占用，本轮改用仓内 target-dir 完成构建并跑通 start/status/search/stop 与增量探针 e2e）。
