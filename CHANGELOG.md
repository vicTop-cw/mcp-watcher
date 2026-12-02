# CHANGELOG

版本约定：`moon.mod` / `util/version.mbt`（`APP_VERSION`）/ 本文件三处同步。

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
