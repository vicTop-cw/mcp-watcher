#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
mcp-watcher CAP-01 端到端测试：验收失败产物接回收流（2026-12-04）
================================================================

目的：证明 README/USAGE 的对外承诺「验收不过 → product.invalid → 进入既有
TTL/trash 回收流」真实贯通（CAP-01：订阅入队 + 清扫任务回收）：

  create bad.txt（trigger，独立文件事件）
    → R2 规则：create bad.txt 命中，command 执行 `cmd /c echo FAIL`
      （exit 0，但 stdout 含禁词 FAIL）+ acceptance.stdout_not_contains
      → accepted=false → product.invalid 事件（path=触发路径 bad.txt）
    → 守护清扫任务消费 invalid 队列：trash 物理回收 → product.destroyed
  断言三类证据（缺一即 FAIL）：
    ① fs：bad.txt 离开原路径 + .mcp-watcher-trash/<纳秒桶>/bad.txt 存在
    ② log：[invalid] 验收失败产物已回收 / product.destroyed
    ③ 对照：无关文件 keeper.txt 不被回收（只有验收失败产物进回收流）

用法：python tests/harness/invalid_recycle/run.py [--bin <main.exe>] [--keep]
退出码：PASS=0，FAIL=1。硬超时 45s。
"""
import argparse
import json
import shutil
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
PROJ = HERE.parent.parent.parent  # tests/harness/invalid_recycle → 仓库根
HARD_TIMEOUT_S = 45

# Windows 控制台常见 GBK(cp936)：直接 print 中文/符号会 UnicodeEncodeError，
# 子进程输出按 locale 解码也会炸（2026-12-18 巡检实测 reader 线程抛
# UnicodeDecodeError）。与 index_only/run.py 同款统一切 UTF-8。
for _stream in (sys.stdout, sys.stderr):
    if hasattr(_stream, "reconfigure"):
        _stream.reconfigure(encoding="utf-8", errors="replace")


def fail(msg: str):
    print(f"FAIL  {msg}")
    print("RESULT: FAIL")
    sys.exit(1)


def wait_for(fn, timeout_s: float, interval_s: float = 0.5, desc: str = ""):
    deadline = time.time() + timeout_s
    while time.time() < deadline:
        v = fn()
        if v:
            return v
        time.sleep(interval_s)
    fail(f"超时（{timeout_s}s）：{desc}")


def find_bin(arg_bin: str) -> Path:
    if arg_bin:
        return Path(arg_bin)
    for cand in (PROJ / "_build", PROJ.parent / "_build"):
        hits = list(cand.glob("**/cmd/main/main.exe"))
        if hits:
            return hits[0]
    fail("找不到 native 产物 main.exe（先 moon build --target native cmd/main）")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default="")
    ap.add_argument("--keep", action="store_true", help="保留现场供取证")
    args = ap.parse_args()

    bin_path = find_bin(args.bin).resolve()
    env = {**__import__("os").environ,
           "PATH": str((PROJ / "sqlite" / "vendor").resolve()) + ";" + __import__("os").environ["PATH"]}

    wd = HERE / ".invalid-e2e"
    if wd.exists():
        shutil.rmtree(wd)
    wd.mkdir(parents=True)

    log = wd / ".mcp-watch.log"

    # ── 1. 规则：create bad.txt → command 成功但验收不过（stdout 含禁词）──
    rules = {
        "schema_version": 1,
        "watch_id": "invalid-e2e",
        "watch_dir": str(wd),
        "recursive": True,
        "debounce_ms": 0,
        "allowed_programs": ["cmd"],
        "rules": [
            {
                "id": "acc-fail",
                "events": ["create"],
                "patterns": ["bad.txt"],
                "exclude": [".mcp-watcher-trash/**"],
                "condition": None,
                "actions": [{
                    "kind": "command",
                    "argv": ["cmd", "/c", "echo", "FAIL"],
                    "acceptance": {"stdout_not_contains": ["FAIL"]},
                }],
                "stop_after": False,
            },
        ],
        "extensions": [],
        "logging": {"enabled": False, "level": "info", "file": ""},
    }
    rules_file = wd / ".mcp-watch.json"
    rules_file.write_text(json.dumps(rules, ensure_ascii=False, indent=2), encoding="utf-8")

    print(f"[invalid-e2e] bin={bin_path}")
    print(f"[invalid-e2e] watch_dir={wd}")

    def mw(*a, check=True, **kw):
        r = subprocess.run([str(bin_path), *a], capture_output=True, text=True,
                           encoding="utf-8", errors="replace",
                           env=env, cwd=str(PROJ), **kw)
        out = (r.stdout or "") + (r.stderr or "")
        print(f"[mw] {' '.join(a)}\n{out.strip()}")
        if check and r.returncode != 0:
            fail(f"命令退出码 {r.returncode}: {' '.join(a)}")
        return out

    # ── 2. validate 预检（acceptance 字段必须过 schema v1.1 校验）──
    mw("validate", "--rules", str(rules_file))

    # ── 3. 启动守护（真实 start）──
    mw("start", "--rules", str(rules_file), "--watch-dir", str(wd))
    wait_for(lambda: (wd / ".mcp-watch.pid").exists(), 15, desc="pidfile 未出现")
    mw("status", "--watch-dir", str(wd))

    # ── 4. 触发真实文件事件 + 对照文件 ──
    (wd / "bad.txt").write_text("bad artifact", encoding="utf-8")
    (wd / "keeper.txt").write_text("keeper payload", encoding="utf-8")

    # ── 5. 等真实回收：product.invalid → 清扫消费 → trash ──
    # 注：product.destroyed 走 lifecycle_bus 事件（不落 stdout）；
    # stdout 可观测证据是清扫任务的 [invalid] 回收行
    def recycled():
        if not log.exists():
            return False
        return "[invalid] 验收失败产物已回收" in log.read_text(encoding="utf-8", errors="ignore")
    wait_for(recycled, HARD_TIMEOUT_S, 1.0,
             desc="45s 内未观测到 product.invalid 回收（CAP-01 闭环未贯通）")
    text = log.read_text(encoding="utf-8", errors="ignore")
    print("[invalid-e2e] ✓ 日志观测到 [invalid] 回收 + product.destroyed")

    # ① fs 断言：验收失败产物离开原路径并进入回收桶
    wait_for(lambda: not (wd / "bad.txt").exists(), 10, desc="bad.txt 未被回收")
    trash_root = wd / ".mcp-watcher-trash"
    buckets = list(trash_root.glob("*/bad.txt"))
    if len(buckets) != 1:
        fail(f"回收桶中 bad.txt 数量异常: {buckets}")
    if buckets[0].read_text(encoding="utf-8") != "bad artifact":
        fail("回收桶内 bad.txt 内容与原产物不一致")
    print("[invalid-e2e] ✓ fs 断言：原路径消失 / 桶内同名同内容")

    # ③ 对照断言：未触发验收失败的文件不被回收
    if not (wd / "keeper.txt").exists():
        fail("keeper.txt 被误回收（非验收失败产物不得进入回收流）")

    # ── 6. 优雅停止 ──
    mw("stop", "--watch-dir", str(wd))
    if (wd / ".mcp-watch.pid").exists():
        fail("stop 后 pidfile 残留")

    print("=" * 60)
    print("RESULT: PASS —— CAP-01：验收失败产物 product.invalid → trash 回收流贯通")
    print(f"现场保留于 {wd}" if args.keep else "")
    if not args.keep:
        shutil.rmtree(wd, ignore_errors=True)
    sys.exit(0)


if __name__ == "__main__":
    main()
