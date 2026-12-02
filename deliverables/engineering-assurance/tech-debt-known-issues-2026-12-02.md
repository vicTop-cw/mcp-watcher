# mcp-watcher 技术债与已知问题盘点报告

> **修复状态（2026-12-02 批次 fed08e6 + 0.2.7 批次）**：47 项中 **45 项已修复**。
> 第一批（fed08e6）修复 38 项（P0 文档 10、门禁接线 2、fail-closed 4、可观测性 4、
> 守护安全 4、TTL 生命周期 4、能力补齐 3、测试覆盖 4、架构一致性 4、索引可靠性 1）；
> 第二批（v0.2.7）修复 7 项：ARCH-01（跨目标去抖统一 DebounceBuffer）、ARCH-03
> （flush_budget 分片提交）、ARCH-04（过滤旁路三层拆分）、OPS-05（heartbeat +
> incremental_rescan 停机补扫）、OPS-06（rebuild 子命令 + .bak 回滚点）、OPS-12
> （version/--help 构建时间）、CAP-03 e2e（tests/harness/index_only/run.py）。
> **遗留 2 项**为架构决策待用户拍板：ARCH-08（事件溯源审计）、OPS-10（守护体系
> 合并——判定误判已修，体系合并待做）。
> 门禁实测（0.2.7 批次终态）：check 三目标 --deny-warn 全过；test 377/257/249；
> e2e 五场景全 PASS（basic/deny/multi-root/ttl_lifecycle/index-only）。

**日期**：2026-12-02
**工作流**：工作流 5（技术债评估）
**参与成员**：Cody（代码审查师）/ Archi（架构师）/ Rex（SRE 工程师）/ Tessa（测试专家）/ Docu（技术文档师）
**基线**：P3 TTL 全链路修复后（提交 `932ab2d` + `116444e`，exe 12:15 构建，守护 pid=117292 / 25468）
**方法**：5 位成员独立只读审计 → 主理人交叉去重 → 统一按 `Priority = (Impact + Risk) × (6 − Effort)` 排序

---

## 📌 TL;DR（执行摘要）

- 整体结论：本轮共识别 **47 项真实未修复问题**，其中 🔴严重 5 项 / 🟠高 13 项 / 🟡中 22 项 / 🟢低 7 项。**不阻塞刚完成的 P3 交付**（5 位成员一致确认已修复的 TTL 时钟/去抖/阻塞饿死三项无新引入缺陷），但存在一条「守护可观测性失效 + 规则条件静默 fail-open + 门禁判绿可信度」的链路，使上述问题在发生后不可见。
- 最严重的两类：**对外承诺不存在的能力**（申报书称加密 native 不可做实、README 称加密是 DSL action、`product.invalid` 进入回收流、reload 热重载推守护——实际均未实现），以及 **fail-open 静默失效**（条件 DSL 未知 kind 恒真、e2e verify 未知字段忽略、缓冲区溢出无告警）。
- 本批 P3 修复只覆盖 native：`(path,event_type)` 去抖在 js/wasm 的 `debounce_real` 中仍吞 create；TTL 登记无幂等去重，与多事件类型规则叠加会产生重复 `product.destroyed`。
- 阻塞 / 非阻塞：**全部非阻塞**（不影响当前复审提交），建议分三阶段治理，P0 为文档对外承诺纠偏 + 门禁接线，P1 为可观测性 + fail-closed，P2 为架构一致性。

---

## 🎯 核心结论卡片

| 项目 | 内容 |
|------|------|
| 整体评级 | 🟡 有条件通过（功能交付可复审，工程保障链路需补强） |
| 阻塞项数量 | 0（无非阻塞 P3 交付的问题） |
| 关键行动项 | 5 条（见文末行动清单） |
| 问题总数 | 47 项（严重 5 / 高 13 / 中 22 / 低 7） |
| 最高优先级 | `TECH-01` 申报书加密表述与实现矛盾（P50）、`OBS-01` 日志账本不落盘 + 内存无界（P40）、`COND-01` 条件 DSL fail-open（P40） |
| 建议下一步 | 先做 P0 文档纠偏 + TTL e2e 接入门禁（ Effort 均为 1-2，收益最高），再做 P1 可观测性基线 |

---

## 🔍 债务清单（按严重度分组，组内按 Priority 降序）

> 编号为本报告统一编号；来源列为成员原始编号。`I/R/E` = Impact / Risk / Effort（各 1-5），`P` = (I+R)×(6−E)。

### 🔴 严重（5 项）

| 编号 | P | 类别 | 证据位置 | 问题与影响 | 来源 | 建议修复 |
|------|---|------|---------|-----------|------|---------|
| TECH-01 | 50 | 对外承诺 | 根目录 `项目申报书.md:40`；README:38,45-49 | 申报书 §6 称「加密在 native 不可做实，返回可诊断错误且不写空密文」，与已实现的 native AES-256-GCM 往返恒等直接矛盾。**出现在对外申报材料的项目性质段** | Docu D-04 | 改为「native 已真做实；js/wasm 诚实降级返回 Err」，与 README 对齐 |
| OBS-01 | 40 | 可观测性/内存 | `util/logger.mbt:154-214`；`cmd/main/main.mbt:424-425,689-719`；`scheduler/scheduler.mbt:25,443-448` | ①Logger 的 JSONL 落盘 API 在生产路径**从未调用**（`logging.enabled` 对守护无效），运行期零落盘日志，失败留账全丢；②真正生产路径 `run_daemon()` 的 `log`/`records` 两个累加器**只有写入无轮转**——轮转逻辑只在全仓无调用点的死代码 `run_scheduler()` 中，长驻守护随事件数线性吃内存直至 OOM | Rex OPS-01 + Cody D-01 + Archi A-08 | 复用 `drain()+log_to_json()` 定时落盘；抽公共轮转函数接入 run_daemon；删除死代码或统一有界环形缓冲 |
| COND-01 | 40* | 正确性 fail-open | `rule/condition.mbt:60-73`；`config/loader.mbt:66-81,258-472,524-610`（对照 `:109-116,483-485`）；USAGE:117；config-schema:52-57 | 文档声明 6 种条件 kind，实现仅 `size_gt`/`name_contains`，`compile_atom` 对未知 kind **恒真（fail-open）**；USAGE 写 `conditions` 数组而 loader 只读单数 `condition`。**交叉验证发现更本质根因**：loader 的未知字段拒绝不对称——`parse_acceptance`/`parse_guard` 有 `m.keys()` fail-closed，但 `parse_rule`/`parse_action`/`parse_condition` 三层完全没有该检查。构成完整 fail-open 链：用户照文档写复数 `conditions` 或手误拼错 `condition`，均被静默忽略 + 未知 kind 恒真 → 以为加了「仅 >1h 老文件动作」安全约束，实际对所有命中文件执行（含 command/mcp 等副作用动作） | Cody D-02 + Docu D-07/D-08 + Tessa T-14 | 补齐 kind 实现或改 fail-closed；**同时给 rule/action/condition 三层补 `m.keys()` 未知字段拒绝**（与 acceptance/guard 同款），把 `stop_after`/`priority`/`ttl`/`cleanup` 加入白名单；配套「未知字段报 schema 错」loader 测试。\*P=40 取 Docu 口径 5/5/2；Cody 口径因三层改动微调为 4/4/3→24，取高值以反映对外影响 |
| DOC-01 | 40 | 文档漂移 | USAGE:355-365 | §8 门禁读数停留 2026-11-23（82 warnings / 各 292 例 / 仅 basic+deny），与现行 344/234/227 四场景 PASS 直接冲突 | Docu D-01 | 整表替换为 2026-12-01 读数，补 multi-root 与 ttl_lifecycle 两行 |
| DOC-02 | 40 | 对外承诺 | `competition/项目申报书.md:9`；README:155 | 唯一入库的申报书仍是 0.2.3 且无 TTL MVP 贯通段；根目录版被 .gitignore 排除，README 却声称二者「一致」——对外提交件与现行版脱节 | Docu D-05 | 以根目录现行版覆盖 competition 版；删除「一致」断言或建立同步校验 |

### 🟠 高（13 项）

| 编号 | P | 类别 | 证据位置 | 问题与影响 | 来源 | 建议修复 |
|------|---|------|---------|-----------|------|---------|
| TEST-01 | 36 | 门禁盲区 | `scripts/test_all.sh:287-289`；tests/harness/ttl_lifecycle/run.py | 刚修复的 TTL 全链路 e2e **未接入统一门禁**，仅见报告手工执行记录；后续改动可带病合并而门禁全绿 | Tessa T-04 | test_all.sh 增 `run_ttl_e2e` 步（退出码 + `^RESULT: PASS` 双判），支持 `--skip=ttl-e2e` |
| DOC-03 | 35 | 文档漂移 | AGENTS.md:134-144 | 开发门禁仍写 310/210/203 例，check 未带 `--deny-warn`，与现行读数不符 | Docu D-02 | 更新三目标例数；check 加 `--deny-warn`；补 ttl e2e 复跑命令 |
| OPS-02 | 32 | 破坏性风险 | `cmd/main/main.mbt:823-825,1019-1031,1258-1268` | `pid_alive()` 只判进程存在、不校验镜像身份。PID 被复用时 `start` 永久拒绝拉起，`stop` 可能**误杀无关进程** | Rex OPS-04 | 增加「镜像路径==当前 exe + 命令行含 watch_dir」双校验 + ownership token |
| OPS-03 | 32 | 自启动 | `scripts/autostart.vbs:18-29` | 路径全硬编码；exe 缺失时 `WScript.Quit 0` 静默退出；`sh.Run` 返回码从不检查。开机守护缺失无人知晓 | Rex OPS-07 | 配置驱动目录清单；缺失/失败写事件日志并告警；检查 rc≠0 重试 |
| CAP-01 | 32 | 对外承诺 | `action/action.mbt:1252-1289`；README:59,119；USAGE:297 | 文档称「验收不过 → `product.invalid` → 进入既有 TTL/trash 回收流」，但全仓 `product.invalid` 只有 publish、**无任何订阅者**——失败产物永久滞留 | Cody D-04 + Docu D-16 + Tessa T-13 | 增加 product.invalid 订阅接回收流，或修正文档为「仅发事件不自动回收」 |
| CAP-02 | 32 | 对外承诺 | `action/action.mbt:1252-1289`；`action/crypto.mbt:107-139`；README:38,119 | 加密库函数齐备且有单测，但 `run_action` 的 kind 分派**无 encrypt/decrypt 分支**，用户按文档写不出加密规则 | Cody D-06 + Docu D-15 | 补 action kind 接入，或明确降级为库能力并修正 README/CLI 帮助 |
| TEST-02 | 32 | 门禁可信度 | `tests/harness/verify.py:59-76`；`run.sh:110` | `match()` 对未知 expect key 直接忽略，`run.sh` 未传已实现的 `--strict`。拼写错误的期望恒真，多余触发不会 FAIL | Tessa T-05 | 未知 key 报错/警告 + 非零退出；basic/deny 加 `--strict`；新增负向场景 |
| TEST-03 | 32 | 崩溃恢复 | `action/action.mbt:819`；`p3_persist_native_test.mbt` | `ProductTracker::load` 注释承诺「损坏行跳过不崩溃」，是 daemon 启动恢复唯一入口，但**零畸形行用例**；一处回归即全量 TTL 产物泄漏 | Tessa T-01 | 增混合损坏行、全坏行、save 失败三类用例 |
| TTL-01 | 28 | 正确性 | `action/action.mbt:1299-1310`；tests/harness/ttl_lifecycle/run.py:112-120 | TTL 登记用 `ev.path`（触发事件路径）而非产物路径。e2e 靠 R2 刻意让二者相等才通过；若把 ttl 配在生成产物的规则上，将回收错文件、真产物永不清理 | Cody D-09 | 产物路径显式化：优先 `acceptance.artifact_glob`，新增 `ttl_path`/占位符，最后回退 ev.path |
| ARCH-01 | 27 | 跨目标一致性 | `watch/watch_native_loop.mbt:192-205`；`watch/backend.mbt:288-294` | P3 去抖修复只覆盖 native；js/wasm 的 `debounce_real` 窗口内只发最后一个值，create→modify 仍吞 create。同规则集跨目标行为不同（注：生产守护仅 native，此为一致性债非现症） | Archi A-01 | 把 `(path,event_type)` 去抖下沉为三目标共用纯算子；补跨目标对拍测试 |
| OPS-04 | 27 | 索引维护 | `index/index.mbt:48-53`；`cmd/main/main.mbt:410-422,1080-1094` | pidfile 在 run_daemon 开头即写，而 67 万节点 `full_walk` 约 30 分钟同步发生在写 pidfile 之后、watch 订阅挂载之前；`start` 只等 5 秒 pidfile 即报成功——**30 分钟内变更全丢** | Rex OPS-02 | pidfile 就绪登记推迟到 watch 订阅后；重建期间只读降级 + 状态标记 |
| DEPS-01 | 25 | 依赖债 | USAGE:16；`action/action.mbt:29-34,225-232`；moon.mod:12-14 | USAGE 写 RX-MBT@0.4.6 而实为 0.5.1；`parse_exit_error` 硬编码 0.4.4 错误文本契约，0.5.1 声称「API 面不变」但未验证。文案变化会让验收门退出码静默降为 -1 且门禁全绿 | Cody D-03 + Docu D-03 | 更新版本；把错误文本契约改成常量 + 版本锁定测试；推动 rx 提供结构化退出码 |
| COND-02 | 21 | 正确性 | `watch/backend.mbt:148-157`；`watch/watch_native_loop.mbt:191`；`index/batch.mbt:64-67` | FsEvent 的 `is_dir=false, mtime=0, size=0` 全硬编码——唯一实现的 `size_gt` 条件**永远不可能命中**；目录 modify 恒走 upsert_path 造成写放大 | Cody D-05 | 事件源构造时 stat（复用 index_stat FFI）或 matcher 处实时 stat；至少 fail-closed 并标注 |

### 🟡 中（22 项）

| 编号 | P | 类别 | 证据位置 | 问题摘要 | 来源 |
|------|---|------|---------|---------|------|
| ARCH-02 | 24 | 事件丢失 | `watch/watch_native_stubs.c:35,113-134,364-384` | 环形缓冲 1024 满则丢最旧，`mw_watch_poll` 输出 8192B 满则 break 丢剩余；`mw_watch_overflow()` 导出但全仓无调用者，洪峰丢事件后索引永久缺失无告警 | Archi A-04 + Cody D-08 + Rex |
| TTL-02 | 24 | 生命周期一致性 | `action/action.mbt:515-526,681-731` | `register_at` 按 path 无幂等去重；`(path,type)` 去抖后若规则订阅 `create+modify`，同一产物登记两条 → 两条 `product.destroyed` 且第二个桶不存在 | Archi A-06 |
| OPS-05 | 24 | 数据一致性 | AGENTS.md:127；`index/index.mbt:48-53` | 停机期间变更不补扫：`walk_state=done` 时跳过全量，系统不感知「错过一批事件」，索引与文件系统永久静默不一致 | Rex OPS-11 |
| OPS-06 | 24 | 数据恢复 | AGENTS.md:101；`cmd/main/main.mbt:1380-1386` | 库损坏唯一手段是删库重建（30 分钟），无 integrity_check / 备份 / 在线 rebuild / busy_timeout | Rex OPS-03 |
| OPS-07 | 24 | 守护竞态 | `cmd/main/main.mbt:1012-1094` | start 的 pidfile check-then-act 无文件锁，且不核对登记 pid == spawn 的 child_pid；并发两次 start 可产生两个竞争写库的孤儿实例 | Rex OPS-05 |
| OPS-08 | 24 | 可观测性 | `cmd/main/main.mbt:1071-1072,1152-1224` | status 只读 pidfile + pid_alive，不检查 watch 循环卡死/索引停滞/error_count；watch 启动失败只 println 不重试不告警——「进程存活但零增量」不可见 | Rex OPS-10 |
| OPS-09 | 24 | 日志 | `cmd/main/main.mbt:1071-1072`；scripts/ | stdout/stderr 以 append=true 无限追加无轮转；watch_daemon.ps1 用覆盖写重启即丢历史 | Rex OPS-09 |
| DOC-04 | 24 | 文档缺失 | USAGE §3.4/§6；AGENTS §6 | TTL/trash 是核心 MVP，但使用手册 9 条 FAQ 与字段表**均无** ttl/cleanup 配置、追踪表格式、清扫周期、桶结构、还原命令——运维者不可达 | Docu D-11 |
| TEST-04 | 24 | 测试可靠性 | `tests/harness/test_multi_root.py:27-58` | 三个断言用例直接读 `.results.jsonl`，无 fixture/setup；单独跑或乱序执行会假红/假绿 | Tessa T-06 |
| TEST-05 | 24 | 覆盖缺口 | `action/crypto_js.mbt`；`crypto_wasm.mbt` | js/wasm 零加密测试；js 实际在跑加密却无往返/错误密钥验证；`fallback:encrypt-error` 可能被当成功落盘 | Tessa T-03 |
| TEST-06 | 24 | 覆盖缺口 | `rule/condition_test.mbt`；`loader_test.mbt:196` | 条件 DSL 未知 kind 恒真无断言；`conditions` 复数数组与 6 种文档 kind 零测试 | Tessa T-14 |
| TEST-07 | 24 | 覆盖缺口 | `scheduler/reload_test.mbt:239,266,289` | `on_rules_swapped` hook 参数在三处测试中均未传，「新增规则免重启生效」承诺完全无测试 | Tessa T-09 |
| TEST-08 | 24 | 覆盖缺口 | `config/loader_test.mbt` | index 配置段零测试；db_path 受保护目录防御、未知键 fail-closed 无回归网 | Tessa T-10 |
| TEST-09 | 24 | 覆盖缺口 | `action/crypto.mbt:78-90,110` | 解密三级校验只有 tag 分支被测；缺前缀、env 覆盖、源文件丢失分支无测试 | Tessa T-08 |
| ARCH-03 | 21 | 调度契约 | `cmd/main/main.mbt:605-671`；`index/batch.mbt:96-131` | P3 只移除 watch 空闲分支一处 FFI 阻塞；同任务组仍有批量 SQLite COMMIT、product.created 的 fs_write_atomic、sweep fs 操作三处同步阻塞触点，无时序预算，易复发同类饿死 | Archi A-05 |
| TEST-10 | 21 | 测试 flaky | `action/p3_lifecycle_native_test.mbt:9-17,84` | 全局时钟 install/uninstall 跨用例交错；`ttl=1s + sleep=1100ms` 仅 100ms 裕度，慢速 CI 易偶红 | Tessa T-07 |
| CAP-03 | 21 | 能力缺失 | `config/loader.mbt:948` | `validate_config` 强制 `rules.length()>0`，纯 index-only（无规则）配置被拒绝——若要做「仅搜索守护」需先解除 | Tessa 补充 |
| ARCH-04 | 20 | 架构边界 | AGENTS.md:99 硬约束；`watch/source_filter.mbt:53-117`；`watch/backend.mbt:442` | A 组优化把 index.exclude 前移到事件源，事件未经总线即丢弃 → 用户规则**永远无法订阅**这些路径，违背「索引旁路不改变规则语义」硬约束；非 native 侧忽略过滤器导致跨端事件集不同 | Archi A-02 |
| DOC-05 | 20 | 契约失真 | `workbuddy/plan/config-schema.md:3,61-72,140-221` | 自称「唯一权威契约」，但示例用 `type`/`cmd`/`args`（loader 实读 `kind`/`argv`，`type` 仅兼容 fallback）——照抄在 `action/action.mbt:342-348` 得到**显式** `command 动作缺少 argv` 错误（非静默通过）；`ttl`/`cleanup`/`index` 是**文档漏记**（loader 已解析，缺省见 `config/model.mbt:15/19`），非功能缺失 | Docu D-06（最终修订） |
| OPS-10 | 18 | 守护体系 | `scripts/daemon/watch_daemon.ps1:28-43` | 自愈脚本针对 node js 守护（pidfile `temp/wt-daemon.pid`），与生产 native 守护是两套体系；且存活判定只比进程名 `node`，任何 node 进程都被当存活 | Rex OPS-06 |
| ARCH-05 | 18 | 热重载 | `scheduler/scheduler.mbt:140-156,200-222,967-981` | 热重载只切 live 表不重挂订阅：规则 events 从 create 改 modify 时旧订阅仍在、新订阅从未挂；`attached_ids` 只增不删，删后同 id 重建永不生效 | Archi A-03 + Cody D-13 |
| OPS-11 | 18 | 可靠性 | `index/schema.mbt:19-21` | WAL + synchronous=NORMAL 且 PRAGMA 失败不致命，无 busy_timeout；掉电可能丢最近事务，回退 journal 后并发互锁 | Rex OPS-12 |

### 🟢 低（7 项）

| 编号 | P | 类别 | 证据位置 | 问题摘要 | 来源 |
|------|---|------|---------|---------|------|
| OPS-12 | 16 | 灰度回滚 | `util/version.mbt:10`；moon.mod:2 | 单一 exe 路径无版本/commit 后缀，构建须手动停机（LNK1104），同版本不同构建无法区分 | Rex OPS-13 |
| DOC-06 | 9 | 文档单位 | USAGE:255；`index/fs_stub.c:157-163` | USAGE 写 mtime「毫秒」，实际 FILETIME 换算为 Unix **秒**（AGENTS 正确） | Docu D-09 |
| DOC-07 | 9 | 失效链接 | README:151-152；USAGE:268 | 交叉引用 `PLAN-gates.md`、`rx-mbt/PLAN-mcp-watcher-apis.md` 在仓库中不存在 | Docu D-10 |
| DOC-08 | 9 | 变更记录 | CHANGELOG.md:1-62 | 无 932ab2d/116444e 条目；最新 v0.2.5 Verified 仍是 310/210/203 | Docu D-13 |
| ARCH-06 | 8 | 时钟口径 | `watch/watch_util_stubs.c:29-33`；`action/action.mbt:69-71` | 三套时钟并存（GetTickCount64 / @async.now / now_ns），注释「同源」误导——delta 运算不受影响但排障口径不一 | Archi A-09 |
| CODE-01 | 8 | 性能 | `cmd/main/main.mbt:776-782` | `append_file` 读全文+拼接+覆盖实现追加，N 条结果 O(N²) 写盘 | Cody D-12 |
| CODE-02 | 4 | 参数解析 | `cmd/main/main.mbt:103-114` | parse_args 扫描整个 argv 找子命令，旗标值恰为子命令名时误判（如 `--rules run`） | Cody D-17 |

---

## 🏗️ 架构影响评估

1. **P3 修复的语义边界**：`(path,event_type)` 去抖只在 native 自建循环落地。js/wasm 的 `subscribe_watch_multi → debounce_real` 仍保留「窗口内只发最后值」语义——设计文档 `vector-index-design.md:84,97` 承诺的「索引与规则去抖语义一致」已不成立。
2. **解耦硬约束泄漏**：`index.exclude` 前移到 C 侧事件源后，索引配置变更会静默改变规则触发面；非 native 侧又显式忽略过滤器（`let _ = (source_filter, on_tick)`），同一配置跨端事件集不同。性能收益真实，但代价是把「索引旁路消费」的边界打破。
3. **协作式 async 契约未制度化**：P3 只修了一个 FFI 阻塞触点。`on_tick` 批量 COMMIT、`product.created` 的 fs_write_atomic、sweep 的 fs 操作仍在共享单线程内同步执行；建议定义「async 任务内禁止无界阻塞 FFI」契约并静态检查。
4. **能力矩阵分裂**：守护/索引仅 native 可交付（`supported_targets="native"`），js/wasm 是库级测试目标；README 首屏「三目标均可编译」易被误读为部署对等。

## 🧪 测试覆盖评估

- 已确认覆盖（**不列为缺口**）：白名单拒绝（e2e deny + 两层单测）、TTL 边界纯逻辑 9 例三目标、trash 失败留账/already-gone 幂等、热重载防抖门控与坏文件保留旧表。
- 最关键的门禁盲区：**TTL 生命周期 e2e 未接入 `test_all.sh`**——恰是最依赖真实时钟 + 真实 FFI + 持久化的路径，却靠手工执行记录背书。
- 判绿可信度：`verify.py` 未知 key 静默忽略 + 未用 `--strict`，拼写错误的期望恒真，多触发不会 FAIL。
- 崩溃恢复盲区：`ProductTracker::load` 是唯一启动恢复入口，零畸形行用例。
- 归属澄清：`reload` CLI 不推守护属**能力缺口**；守护热切换由 EP-01d 文件监听 + internal 通道覆盖（`reload_native_test.mbt:30`），两者不混记。

## 🚀 分阶段修复计划与投入产出预估

| 阶段 | 目标 | 包含项 | 预估 Effort | 预期收益 |
|------|------|--------|------------|---------|
| **P0（1-2 天）** | 对外承诺纠偏 + 门禁可信度 | TECH-01/DOC-01/DOC-02/DOC-03（文档 4 项）+ TEST-01/TEST-02（门禁接线 2 项） | 低（I/R 高、E=1-2） | 消除申报/文档与实现的矛盾；TTL 核心链路纳入 CI；门禁不再假绿 |
| **P1（1-2 周）** | 可观测性 + fail-closed | OBS-01/OPS-02/OPS-08/COND-01/COND-02/TEST-03/TTL-01/CAP-01/CAP-02 | 中 | 日志账本落盘、内存有界；条件 DSL 不再静默失效；守护身份校验消除误杀风险 |
| **P2（后续迭代）** | 架构一致性 + 数据韧性 | ARCH-01/ARCH-02/ARCH-04/ARCH-05/OPS-04/05/06/11/TTL-02/ARCH-03 | 高 | 跨目标语义统一；事件丢失可发现；停机补扫；热重载订阅真重挂 |

> 按公式排序的 **Top 5**：① TECH-01 (50) ② OBS-01 (40) ③ COND-01 (40) ④ DOC-01 (40) ⑤ DOC-02 (40)；紧随其后 TEST-01 (36) 与 DOC-03 (35) 是性价比最高的工程动作。

---

## ✅ 行动清单（按优先级排序）

| # | 行动 | 负责角色 | 紧急度 | 预期完成 |
|---|------|---------|--------|---------|
| 1 | 修正根目录申报书 §6 加密表述，并以现行版覆盖 `competition/项目申报书.md`（0.2.3 → 0.2.5 + TTL 贯通段）；同步 USAGE §8 与 AGENTS §7 门禁读数至 344/234/227 | Docu | **P0** | 复审提交前 |
| 2 | 把 `tests/harness/ttl_lifecycle/run.py` 接入 `scripts/test_all.sh`（退出码 + `RESULT: PASS` 双判），并为 `verify.py` 未知 expect key 加报错、basic/deny 场景启用 `--strict` | Tessa | **P0** | 复审提交前 |
| 3 | 在 `run_daemon` 接入现有 `drain()+log_to_json()` 定时落盘 + `log`/`records` 有界轮转，删除死代码 `run_scheduler()`；同时为守护增加身份校验（镜像路径 + 命令行） | Rex + Cody | P1 | 下一迭代首周 |
| 4 | 条件 DSL 改为 fail-closed：补齐 `size_gt`/`name_contains` 之外的 kind（含 `all`/`any`/`not` 组合器文档）或对未知 kind 配置期报错；**给 rule/action/condition 三层补 `m.keys()` 未知字段拒绝**（与 acceptance/guard 同款）；统一单数 `condition` 字段形态；FsEvent 构造补 stat，或明确标注 `size_gt` 不可用 | Cody | P1 | 下一迭代首周 |
| 5 | 修正 TTL 路径口径（`ev.path` → artifact_glob/ttl_path 优先）+ `register_at` 按 (path, cleanup) 幂等；为 js/wasm 下沉 `(path,event_type)` 去抖算子；补多事件类型 TTL e2e | Archi + Tessa | P2 | 下一迭代末 |

---

## ⚠️ 待完善 / 已知局限

- 本报告仅覆盖**当前可证真、未修复**的问题；历史快照报告（`known-issues-2026-11-23.md`、`doc-alignment-20261123.md`、标注「已过时」的 `p3-feasibility.md`）按历史记录处理，不计为当前债项。
- `DEPS-01` 中「RX-MBT 0.5.1 是否改变了 exec_error_text 文案」未能验证（本机无依赖源码），需 CI 拉取依赖后断言；成员只标记风险与复现路径，未断言已破坏。
- 部分问题存在跨成员重叠（如日志无界、条件 DSL fail-open、`product.invalid` 无订阅者），本报告已合并去重并保留来源编号，不重复计数。
- 成员间经主理人中转完成了交叉核验与定性修订：Tech Writer 最终修订将 `DOC-05` 收窄为「照抄得到显式错误、`ttl`/`cleanup`/`index` 属文档漏记」（非功能缺失）；Code Reviewer 补充使 `COND-01` 升级为含 loader 三层无未知字段拒绝的完整 fail-open 链；Testing Expert 澄清 `reload` 属能力缺口而非测试债。均已并入本报告对应条目。
- 生产守护仅 native 可交付；js/wasm 相关项（`ARCH-01`、加密跨目标测试）属一致性债而非当前生产事故。

---

## 📚 数据来源 & 成员产出索引

- **Cody（代码审查师）**：17 项代码/依赖债，Top 1 为生产 daemon 的 log/records 无界增长（原始编号 D-01）；已交叉同步 Tech Writer 与 Testing Expert。
- **Archi（架构师）**：11 项架构债，Top 1 为跨目标去抖语义分裂（原始编号 A-01）；标注 P3 修复只覆盖 native 的边界。
- **Rex（SRE 工程师）**：15 项运维债，Top 1 为日志账本不落盘（原始编号 OPS-01）；结论为「最大短板是可观测性与失败可发现性」。
- **Tessa（测试专家）**：15 项测试债（含 2 次补充），Top 1 为 TTL e2e 未接入门禁（原始编号 T-04）；主动澄清 reload 属能力缺口而非测试债。
- **Docu（技术文档师）**：17 项文档债（含补充），Top 1 为申报书加密表述矛盾（原始编号 D-04）；交叉核验 USAGE/loader.mbt 确定性错误。
- **代码与文档证据**：全部行号基于工作区当前文件；门禁读数来自 `reports/2026-12-01-mvp-remediation/02-gate-readings.md` 与本次实测（提交 932ab2d / 116444e）。

---

> 本报告由工程保障团队 AI 协作生成，关键决策请由人类工程负责人复核。
