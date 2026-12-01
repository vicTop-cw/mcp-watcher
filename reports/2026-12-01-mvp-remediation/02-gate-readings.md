# 02 · 门禁实测读数（2026-12-01，提交 932ab2d）

所有读数为本次会话实际执行输出，非历史引用。复现命令逐条列出。

## 1. 静态检查（--deny-warn，零容忍）

```
$ moon check --target native --deny-warn
Finished. moon: ran 13 tasks, now up to date      → rc=0
$ moon check --target js --deny-warn
Finished. moon: ran 2 tasks, now up to date       → rc=0
$ moon check --target wasm --deny-warn
Finished. moon: ran 2 tasks, now up to date       → rc=0
```

## 2. 测试（三目标全量）

```
$ moon test --target native
Total tests: 344, passed: 344, failed: 0.
$ moon test --target js
Total tests: 234, passed: 234, failed: 0.
$ moon test --target wasm
Total tests: 227, passed: 227, failed: 0.
```

要点：p3_ttl_test（受控墙钟真实推进边界）、p3_lifecycle_native_test（真实
墙钟 + @async.sleep 真实计时 + trash 失败留账/already-gone 幂等/加密往返）、
p3_persist_native_test（纳秒位级往返 1_700_000_000_123_456_789L）全部真实
计时路径，无虚拟时间注入。

## 3. 格式与构建

```
$ moon fmt watch/watch_native_loop.mbt cmd/main/main.mbt scheduler/scheduler.mbt
$ moon fmt --check <同上文件>                       → FMT-CHECK OK（rc=0）
$ moon build --target native cmd/main
Artifacts: .../cmd/main/main.exe                    → rc=0（12:15 构建）
```

## 4. 端到端

```
$ bash tests/harness/run.sh basic        → RESULT: PASS
$ bash tests/harness/run.sh deny         → RESULT: PASS
$ bash tests/harness/run.sh multi-root   → RESULT: PASS
$ python tests/harness/ttl_lifecycle/run.py
[ttl-e2e] ✓ R1 真实执行 python 生成 report.md（非 echo）
[ttl-e2e] ✓ TTL 已登记：{"path":...,"created_at_ns":"1796098070601000000","ttl_seconds":2}
[ttl-e2e] ✓ 真实时间 8.0s 后观测到 product.destroyed
[ttl-e2e] ✓ fs 断言：原路径消失 / 桶内同名同内容 / 未登记产物未被回收
[ttl-e2e] ✓ tracker 断言：追踪表已移除该记录
[ttl-e2e] ✓ 可恢复：从回收桶整体还原，内容一致
RESULT: PASS —— TTL 到期自动回收全链路贯通（真实时钟 8.0s）
（复跑第二遍：RESULT: PASS，二连稳定）
```

## 5. git 状态

```
$ git log --oneline -1
932ab2d fix(P3): TTL 到期自动回收全链路贯通 —— 双根因修复 + 真实计时 e2e
提交体量：15 files changed, 1018 insertions(+), 245 deletions(-)
工作区（提交后）：仅剩 reports/ 与本文档批次
```

## 6. 生产守护

```
ideprojects-ai  E:/IDEProjects/AI   pid=117292  状态：运行中（进程存活）
work-clip       D:/work/clip        pid=25468   状态：运行中（进程存活）
```
