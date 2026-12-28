---
AIGC:
    Label: "1"
    ContentProducer: 001191440300708461136T1XGW3
    ProduceID: 9f2a11add43fbf12a546606fb2b962ab_3ea9588eead911f1961f525400f8a581
    ReservedCode1: IS+gzJ1JHpL23PbnnpyxUy+25aznxd8Za+5tNxlvFNKKkos6lDlAKRHxN5yVe2r4C64NIdoRge4C5bj00zAk5Kdi0wQfky+EH2m9EcCThM+pFUJTucQmjYM0/tMoE2lWsIvDTOlJPYNvQkfxjyGUfLyx0o1AmWCQ6OSYUl2NOhlpIpNdZFvCZb1j7yY=
    ContentPropagator: 001191440300708461136T1XGW3
    PropagateID: 9f2a11add43fbf12a546606fb2b962ab_3ea9588eead911f1961f525400f8a581
    ReservedCode2: IS+gzJ1JHpL23PbnnpyxUy+25aznxd8Za+5tNxlvFNKKkos6lDlAKRHxN5yVe2r4C64NIdoRge4C5bj00zAk5Kdi0wQfky+EH2m9EcCThM+pFUJTucQmjYM0/tMoE2lWsIvDTOlJPYNvQkfxjyGUfLyx0o1AmWCQ6OSYUl2NOhlpIpNdZFvCZb1j7yY=
---

# AGENTS.md — mcp-watcher

> 面向 AI 助手与维护者的操作手册。定位与设计动机见 `README.md`，规则 DSL 见 `workbuddy/plan/config-schema.md`。
> 本文档只讲**怎么用**：搜文件、守护管理、索引维护、自启动、排障、开发门禁。

---

## 1. 本机现状（可直接用）

| 项 | 值 |
|----|----|
| 可执行文件 | `E:\IDEProjects\AI\_build\native\debug\build\cmd\main\main.exe`（源码版本 v0.2.7，产物需重新构建才刷新） |
| 已建索引目录 | `E:\IDEProjects\AI`（约 669,000 节点）、`D:\work\clip`（约 9,600 节点） |
| 索引库 | `<watch_dir>\.mcp-watch-index.db`（配置里 `index.db_path` 可直接指定） |
| 配置 | `<watch_dir>\.mcp-watch.json`（`watch_id` / `exclude` / `index` / `rules`） |
| pidfile | `<watch_dir>\.mcp-watch.pid` |
| 守护进程 | 登录自启（计划任务 `McpWatcher-Autostart`），两目录各一个 |

**搜文件不要再用 `dir /s`、`Get-ChildItem -Recurse`、`find`、`grep -r` 全盘遍历** —— 先查索引，秒级出结果。

---

## 2. 核心用法：搜文件

```powershell
$mw = 'E:\IDEProjects\AI\_build\native\debug\build\cmd\main\main.exe'

# 按关键词（匹配 path / rel_path 子串，大小写不敏感）
& $mw search 'E:\IDEProjects\AI' --keyword 'AGENTS.md'

# 只找某类扩展名
& $mw search 'E:\IDEProjects\AI' --ext mbt --limit 20

# 只要文件 / 只要目录
& $mw search 'D:\work\clip' --type dir --limit 10

# 条件组合：近 1 天内修改过的 json（mtime 为秒级 epoch）
& $mw search 'D:\work\clip' --ext json --mtime-after 1795790000

# 机器可读：每行一条 JSON
& $mw search 'E:\IDEProjects\AI' --keyword 'mcp' --format jsonl
```

参数全表（`search <watch_dir>` 之后全部可选）：

| 参数 | 含义 |
|------|------|
| `--keyword <kw>` | 匹配 `path` / `rel_path` 子串；空格分隔的多词在 FTS 可用时按 AND 短语处理；`%` / `_` / `\` 按字面匹配（不作文本通配符） |
| `--type file\|dir` | 节点类型 |
| `--ext <ext>` | 扩展名，小写、不含点（`mbt`、`json`、`md`） |
| `--min-size` / `--max-size` | 字节数区间；取值必须是整数，写错即参数错误退出 1 |
| `--mtime-after` / `--mtime-before` | 修改时间，**秒级 Unix 时间戳**；取值必须是整数，写错即参数错误退出 1 |
| `--limit <n>` | 返回条数上限（`<=0` 不限）；取值必须是整数，写错即参数错误退出 1 |
| `--format text\|jsonl` | 默认 `text`（`path \| type \| size \| mtime \| ext` + `命中：N 条`）；`jsonl` 每行一条 JSON，**不含统计行**（可直接管道给 `jq`） |
| `--db <path>` | 显式指定索引库，覆盖配置 |

退出码：`0` 成功 / `1` 参数或配置错误 / `2` 索引未启用或库不存在。

> 参数口径整体 fail-closed：`--type` / `--format` 白名单校验，`--ext` 归一（去前导点 + 小写），数值类旗标（`--min-size` / `--max-size` / `--mtime-*` / `--limit`，含守护侧 `--stop-after` / `--debounce-ms`）取值非整数或末尾缺值一律 `✗ 参数错误` 退出 1——不再静默退回默认值（旧行为：`--limit abc` 按 100 条返回、`--min-size abc` 退化成不过滤）。

实测耗时（67 万节点缩放）：`D:\work\clip` 关键词检索约 250 ms；`E:\IDEProjects\AI` 约 2.5 s（关键词走 LIKE 全表扫描，`--ext` / `--type` 等过滤更快）。

---

## 3. 守护进程管理

```powershell
& $mw status  --watch-dir 'D:\work\clip'          # 看 pid / watch_id / 存活
& $mw start   --rules 'D:\work\clip\.mcp-watch.json' --watch-dir 'D:\work\clip'
& $mw stop    --watch-dir 'D:\work\clip'          # 停止并清理 pidfile
& $mw reload  --rules 'D:\work\clip\.mcp-watch.json'   # 规则热重载，不停机
& $mw validate --rules 'D:\work\clip\.mcp-watch.json'  # 只校验不启动
& $mw run     --rules <cfg> --watch-dir <dir>     # 前台运行（排障用）
& $mw rebuild 'D:\work\clip'                      # 索引全量重建（旧库含 wal/shm 备份为 .bak，守护运行中拒绝）
& $mw version                                     # 版本 + 构建时间（区分同版本不同构建）
```

- `start` 会派生**无控制台**的孤儿进程常驻，父进程轮询 pidfile 后退出；pidfile 已存在且进程存活时拒绝重复启动（幂等）。
- 规则文件改动后无需重启，`reload` 或守护自身的文件监听会热加载；`index` 段变更需重启。

---

## 4. 索引机制（增量如何生效）

```
文件系统事件 → watch/watch_native_loop.mbt（native 自建 async 拉取循环 + 包内去抖）
            → bus.publish("<Event>.*")  →  index/events.mbt apply_event
            → fs_nodes upsert / delete（Create、Modify 落行；Delete 删行；Rename 视为 delete+create，幂等）
```

- 表结构：`fs_nodes(rowid, path, rel_path, parent, depth, type, size, mtime, ctime, ext, embedding)` + `meta(walk_state, node_count, schema_version, fts_mode)`。
- **索引更新与用户规则 DSL 完全解耦**：规则只配 `index-only-placeholder`（永不命中的 glob），索引照样增量同步。这是硬约束，不要为了"让索引动起来"去写假规则。
- 去抖默认 `debounce_ms = 200`；native 目标不再依赖 rx 真实时钟驱动（旧实现在阻塞轮询下会被饿死，导致 `apply_event` 永不触发）。
- 全量重建：优先用 `& $mw rebuild 'E:\IDEProjects\AI'`（旧库含 `-wal`/`-shm` 先备份为 `.bak` 再重建，失败可回滚；守护运行中会拒绝）。手工兜底：`stop` 后删除 `.mcp-watch-index.db`（含 `-wal` / `-shm`），再 `start`，`walk_state != done` 会触发 `full_walk`（AI 目录约 30 分钟，clip 数秒）。

验证增量是否工作：

```powershell
# 新建探针文件 → 等 3 秒 → 搜到即正常
Set-Content 'D:\work\clip\__probe.txt' 'x'; Start-Sleep 3
& $mw search 'D:\work\clip' --keyword '__probe'
Remove-Item 'D:\work\clip\__probe.txt'   # 删除后应命中 0 条
```

---

## 5. 开机自启动

- 计划任务：`McpWatcher-Autostart`（登录后延迟 30 秒触发，直接 `schtasks /run /tn McpWatcher-Autostart` 可手动验证）。
- 脚本：`E:\IDEProjects\AI\mcp-watcher\scripts\autostart.vbs`，内部对每个目录执行 `main.exe start`，窗口全隐藏、幂等（已在运行则跳过）。
- 新增受管目录：编辑该 VBS 的 `dirs` 数组，并确保目录内有 `.mcp-watch.json`（`index.enabled=true`）。
- 停用：`schtasks /delete /tn McpWatcher-Autostart /f`。

---

## 6. 已知限制（诚实标注）

1. **关键词检索无倒排**：本机 sqlite 运行期 FTS5 不可用（`meta.fts_mode = like-only`），关键词走 `path`/`rel_path` 的 LIKE 全表扫描 —— 结果正确，但在 60 万级节点上约 2.5 s。
2. **只索引元数据**：不存文件内容，`embedding` 列恒空（P1 占位），不支持语义检索。
3. **停机窗口的「删除」不补扫**：OPS-05 心跳水位补扫（`incremental_rescan`，以 `meta.heartbeat` 为界 stat 全树、仅 upsert mtime 更新的节点）会让停机期间的新增/修改在下次启动后自动入库；但**删除事件不可恢复**（文件已不存在，无从索引移除的依据），需要时用 `rebuild` 全量重建。
4. **`home` / 网络路径**：索引库路径禁止指向 `C:\Windows`、`C:\Program Files` 等系统目录（配置校验会拦）。
5. **单次启动只服务一个 watch_dir**：多目录 = 多守护 + 多库。
6. **`meta.node_count` 是建库快照**：增量入库只写 `fs_nodes`，不回写该计数（67 万行 `count(*)` 约 84 ms，不宜每事件刷新）。判断同步是否生效请看探针或 `select count(*) from fs_nodes`，别看 `meta.node_count`。

---

## 7. 开发门禁（改代码后必须过）

> 工具链地板：**moon ≥ 0.1.20261207**（机器可读声明 `toolchain.json`，JS 后端 Node ≥ 24）。低于该版本的 `moon fmt` 会按旧格式改写文件、`moon fmt --check` 必红。

```powershell
cd E:\IDEProjects\AI\mcp-watcher
moon check --target native --deny-warn;  moon check --target js --deny-warn;  moon check --target wasm --deny-warn   # 三个 0 error 0 warning
moon test  --target native   # 429 例（需先把 sqlite\vendor 加入 PATH，否则测试进程报 0xc0000135 找不到 sqlite3.dll）
moon test  --target js       # 290 例（0.1.20261207 实测）
moon test  --target wasm     # 281 例
moon fmt --check
moon build --target native cmd/main   # 产物 _build/native/debug/build/cmd/main/main.exe
# 仓外 _build 被运行中守护占用（LNK1104）时，改用仓内 target-dir 完成构建与 e2e：
# moon build --target native --target-dir temp/_build cmd/main   （temp/ 跑完即清）
bash tests/harness/run.sh basic;  bash tests/harness/run.sh deny;  bash tests/harness/run.sh multi-root
python tests/harness/guard_harness_encoding.py   # harness 子进程 text=True 必须显式 UTF-8（run.sh 已内置为第一步）
python tests/harness/ttl_lifecycle/run.py   # TTL 到期自动回收 e2e（真实时钟）
python tests/harness/index_only/run.py      # index-only 守护 → 建库 → search 命中 e2e
python tests/harness/invalid_recycle/run.py # 验收失败产物 → product.invalid → trash 回收 e2e
```

- 重新构建前先 `stop` 两个守护，否则 `LNK1104: 无法打开 main.exe`（文件被运行中的进程占用）。
- 索引包单测：`moon test --target native -p vicTop-cw/mcp-watcher/index`。
- 改动涉及 `index/fts.mbt` 的 FTS 能力判定时，务必保留"运行期 MATCH prepare 探测"：只查 `sqlite_master` 的建表 SQL 不足以证明运行期 fts5 模块可用，`prepare` 失败会让整条检索语句恒返回空且无报错（已踩过，勿回退）。
*（内容由AI生成，仅供参考）*
