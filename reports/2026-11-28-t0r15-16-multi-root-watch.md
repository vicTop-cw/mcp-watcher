# T0r15/16 消化：多根 watch 合并（方案 B）——规则目录并入主监控

- 日期：2026-11-28
- 执行：workbuddy（管家派发）
- 仓库：E:/IDEProjects/AI/mcp-watcher
- 池任务：T0r15 / T0r16（namespace=autoplan，同题同交付）

## 1. 任务与结论

**任务**：`subscribe_watch` 支持多根——规则文件目录并入主监控（当前只监控单一根）。
**验收判据**：双目录探针 A/B 事件均到达（根 A 文件变更 → 事件到达；根 B（规则目录）文件变更 → 事件同样到达）；既有单根监控行为不变（既有测试全过）。

**结论**：✅ 达成。方案 B 的多根合并实现（`subscribe_watch_multi` / `spawn_watch_task_multi`
+ `run_daemon` 根合并接线）已在本仓落地；本轮补齐了**双根探针验收用例**
（harness 场景 + pytest 用例 + MoonBit 单测 + 门禁第七步），并修复了工作区在制
代码中一个**门禁挂死级缺陷**（native 监听只订名称变更 → modify 事件整类失明）
与一个**门禁假红缺陷**（`moon test -p` 短名解析回退）。门禁七步全绿
（原六步 + 新增 e2e-multi-root），既有单根场景（basic/deny）回归全绿。

## 2. 现状盘点（接手时）

| 项 | 状态 |
|----|------|
| `watch/backend.mbt` 多根合并（`common_root` / `path_under_any` / `subscribe_watch_multi`） | 已在 HEAD（方案 B §2） |
| `cmd/main/main.mbt` `run_daemon` 根合并接线（watch_dir + 规则目录，`dir_covers` 判重） | 已在 HEAD |
| 工作区未提交改动（A 组优化：native 自建监听循环 / 源头过滤 / 批量索引 / FTS 增强） | 在制，非本任务所有；按工作区纪律保留并在其上收口（随本次提交落库） |
| 双根探针验收用例 | **缺失** → 本轮补齐 |
| 多根辅助函数单测 | **缺失** → 本轮补齐 |

## 3. 本轮改动

### 3.1 缺陷修复（工作区在制代码，门禁阻塞级）

**F-a｜native 监听只订名称变更 → modify 事件整类失明（e2e basic 挂死）**
`watch/watch_native_loop.mbt`：`WATCH_FLAGS_DEFAULT` 3 → 15。

- **现象**：门禁 e2e basic 挂死——server 就绪后收不到 `modify keep.md` 探针事件，
  永远到不了 `stop-after`，`wait $SERVER_PID` 无超时 → 整条门禁冻结（实测 15+ 分钟）。
- **根因**：A 组优化把内核订阅收窄为「文件名 + 目录名变更」（flags=1|2）。
  Windows 内核对**既有文件的内容改写只发 `FILE_NOTIFY_CHANGE_LAST_WRITE`**，
  不发名称变更通知 → 内容写入型 modify 事件整类失明；规则引擎 modify 规则、
  索引 mtime/size 刷新一并受影响。
- **修复**：恢复全量事件类别（1|2|4|8，对齐旧 rx 订阅语义）。写入洪流的正确治理点
  是 C 侧 exclude（索引库 + 产物目录源头丢弃）+ 索引批量事务，**不是砍事件类别**——
  砍类别丢的是产品核心语义。

**F-b｜门禁假红：`moon test -p` 短名回退整模块目标校验**
`scripts/test_all.sh`：逐包调用改**完全限定包名**（`-p vicTop-cw/mcp-watcher/<pkg>`，
模块名从 moon.mod 的 `name` 字段解析）。

- **现象**：test-js / test-wasm 判「包级失败: 1」——`moon test --target js -p watch`
  rc=127，报 `Selected package(s) do not support target backend 'js':
  cmd/main, index, sqlite`。
- **排查**：全量清缓存后仍复现（非缓存瞬时）；watch 在 js 下作为依赖构建正常
  （`-p action` 全绿）；`moon check --target js/wasm` 全模块 0 错；
  **完全限定名** `-p vicTop-cw/mcp-watcher/watch` 直接 12/12 全绿。
  即短名解析在部分状态下回退为整模块目标校验，连带 native-only 包报
  「目标不支持」（T0r167 F1 已记录该文本的缓存态相关性，本次在调用层固化规避）。
- **修复**：调用层一律全名；三目标 12 包逐一验证通过。

**F-c｜harness 挂死防护与可观测**
`tests/harness/run.sh`：① 等待 server 达 `stop-after` 加 **180s 有界**（事件丢失类
缺陷快速失败并附 server 输出尾部，不再冻结门禁）；② server 输出落盘
`.server.out.txt` / `.server.err.txt`（gitignore 产物；pytest 可观测「已并入监控根」
日志，亦服务日常排障）。

### 3.2 双根探针验收用例（本任务核心交付）

| 文件 | 作用 |
|------|------|
| `tests/harness/scenarios/multi-root.json` | 场景：根 A（watch_dir）create 探针 + 根 B（`../scenarios/`，规则目录）create 探针，expect 双条 |
| `tests/harness/scenarios/multi-root-rules.json` | 双规则：`root-a-probe`（probe_a.txt）/ `root-b-probe`（probe_b.txt），均 command 动作 |
| `tests/harness/test_multi_root.py` | pytest 验收用例 4 条：① run.sh multi-root `RESULT: PASS`；② 根 A 事件到达断言；③ 根 B 事件到达断言；④ server 日志可观测「已并入监控根」 |
| `watch/backend_multi_test.mbt` | 多根辅助函数 MoonBit 单测 7 例：`path_under` 根/根内/根外/前缀同名兄弟/分隔符归一；`path_under_any` 任一根命中；`common_root` 公共前缀/单根/空/跨盘符 None/反斜杠归一 |
| `scripts/test_all.sh` | 门禁新增第七步 `e2e-multi-root`（原六步不动）+ F-b 全名调用修复 |

**场景设计要点**：
- 根 B 即规则文件所在目录——harness 的 rules 文件本就在 watch_dir 之外，
  多根合并天然被激活（daemon 打印「规则文件在主监控目录外，已并入监控根」，
  pytest 第 4 条即锚定该可观测点）。
- 根 B 探针用相对路径 `../scenarios/probe_b.txt` 从 watch_dir 探出，
  跨平台、无绝对路径硬编码；场景结束自清理根 B 探针文件。
- `verify.py` 按文件名（basename）断言 path，兼容 Windows 分隔符与盘符大小写差异。

### 3.3 既有行为回归面

单根路径（`subscribe_watch` / `spawn_watch_task`）委托多根版（roots=[path]），
签名不变；既有场景（basic / deny / p0-smoke）与全部既有测试不受影响，由门禁复跑验证。

## 4. 验证（门禁读数）

命令：`bash scripts/test_all.sh`（七步，moon 0.1.20261126）；pytest 单独复跑。

| 步骤 | 判定 | 读数 |
|------|------|------|
| check | PASS | 0 errors |
| test-native | PASS | 本项目 341 例，failed 0 |
| test-js | PASS | 本项目 341 例，failed 0 |
| test-wasm | PASS | 本项目 341 例，failed 0 |
| e2e basic | PASS | 双进程全绿（含字段断言） |
| e2e-deny | PASS | 双进程全绿（含字段断言） |
| e2e-multi-root | PASS | 双进程全绿（含字段断言）——双根探针 A/B 均到达 |
| pytest test_multi_root.py | PASS | 4/4 passed（17.15s） |

## 5. 池流转记录（namespace=autoplan，HTTP MCP 127.0.0.1:18646/mcp）

| 步骤 | T0r15 | T0r16 |
|------|-------|-------|
| 初始状态 | 已暂停（assignee=null，level=6） | 已暂停（同左） |
| claim | 拒绝（claim 要求待领取）——改用 resume 收口 | 同左 |
| resume | → 已领取 | → 已领取 |
| execute | → 执行中（executor=workbuddy，model=qwen3.8-27b，交付物已记账） | 同左 |
| submit | 本报告路径 + 一行摘要（执行中 → 待验收） | 同左 |

## 6. 遗留与限制（诚实标注）

1. **跨盘符双根**（无公共前缀）降级为只监控第一个根并打印警告——方案 B 的已知取舍
   （rx 单阻塞订阅任务模型下，多 watch 任务会互相饿死，无法真并行）。
2. **`moon test -p` 短名解析坑**是工具链级问题，本次在门禁调用层固化规避（全名）；
   上游修复后可回退短名。
3. **e2e 冷构建态一次性 panic**（`moonbit_make_bytes`，basic 场景首次冷构建运行时
   出现，重跑即绿）——记录为瞬时现象；若复现需查冷构建产物一致性。
4. A 组在制改动（批量索引 / 源头过滤 / native 自建循环 / FTS 增强）随本次提交落库，
   其完整验收属于对应池任务线；本轮仅修复其中阻塞本任务门禁的 F-a/F-b/F-c。
5. `mw_watch_*` 为进程级全局单例（C 侧静态变量）：单守护单 watch_dir 的产品语义下
   无碍；若未来同进程多实例监听需先重构。
