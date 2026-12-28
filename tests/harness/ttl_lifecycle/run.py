#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
mcp-watcher TTL 生命周期端到端测试（黑客松复审证据 · 2026-12-01）
================================================================

目的：证明申报书承诺的核心 MVP「TTL 到期自动回收」真实贯通——
全程真实时钟，不注入虚拟时间、不伪造追踪记录：

  create job-*.tmp（trigger，独立进程动作）
    → R1 规则：command 真实执行 python 脚本生成 report.md（非 echo）
    → R2 规则：create report.md 命中，command 执行 + ttl=2 登记 TTL
      （追踪表 .mcp-watch.ttl 出现 1 行，product.created 上日志）
    → 守护进程真实时间 10s 周期清扫：product.expired → trash 物理回收
      → product.destroyed → 追踪表移除该记录
  断言三类证据（缺一即 FAIL）：
    ① fs：report.md 离开原路径 + .mcp-watcher-trash/<纳秒桶>/report.md
       内容一致 + job-1.tmp 仍在（只回收登记过的产物）
    ② log：product.created / product.expired / TTL 清扫 / product.destroyed
    ③ tracker：.mcp-watch.ttl 由 1 行变 0 行
  后置（独立阶段）：从回收桶还原 report.md，内容一致（可恢复语义）。

用法：python tests/harness/ttl_lifecycle/run.py [--bin <main.exe>] [--keep]
退出码：PASS=0，FAIL=1。硬超时 45s（窗口内只读不写 watch_dir）。
"""
import argparse
import json
import shutil
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
PROJ = HERE.parent.parent.parent  # tests/harness/ttl_lifecycle → 仓库根
TTL_SECONDS = 2
SWEEP_INTERVAL_S = 10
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

    wd = HERE / ".ttl-e2e"
    if wd.exists():
        shutil.rmtree(wd)
    wd.mkdir(parents=True)
    log = wd / ".mcp-watch.log"
    tracker = wd / ".mcp-watch.ttl"

    # ── 1. 生成器脚本（R1 的动作真实执行它，产物 = report.md）──
    gen = wd / "gen_report.py"
    gen.write_text(
        "from pathlib import Path\n"
        "(Path(__file__).resolve().parent / 'report.md')"
        ".write_text('REAL ARTIFACT 42\\n', encoding='utf-8')\n",
        encoding="utf-8",
    )

    # ── 2. 两级规则链（R1 生成产物 / R2 对产物挂 TTL）──
    rules = {
        "schema_version": 1,
        "watch_id": "ttl-e2e",
        "watch_dir": str(wd),
        "recursive": True,
        "debounce_ms": 0,
        "allowed_programs": ["python", "cmd"],
        "rules": [
            {
                "id": "gen-report",
                "events": ["create"],
                "patterns": ["job-*.tmp"],
                "exclude": [".mcp-watcher-trash/**"],
                "condition": None,
                "actions": [{"kind": "command", "argv": ["python", str(gen)]}],
                "stop_after": False,
            },
            {
                "id": "ttl-report",
                "events": ["create"],
                "patterns": ["report.md"],
                "exclude": [".mcp-watcher-trash/**"],
                "condition": None,
                "actions": [{
                    "kind": "command",
                    "argv": ["cmd", "/c", "echo", "ttl-registered"],
                    "ttl": TTL_SECONDS,
                    "cleanup": "trash",
                }],
                "stop_after": False,
            },
        ],
        "extensions": [],
        "logging": {"enabled": False, "level": "info", "file": ""},
    }
    rules_file = wd / ".mcp-watch.json"
    rules_file.write_text(json.dumps(rules, ensure_ascii=False, indent=2), encoding="utf-8")

    print(f"[ttl-e2e] bin={bin_path}")
    print(f"[ttl-e2e] watch_dir={wd}")

    def mw(*a, check=True, **kw):
        r = subprocess.run([str(bin_path), *a], capture_output=True, text=True,
                           encoding="utf-8", errors="replace",
                           env=env, cwd=str(PROJ), **kw)
        out = (r.stdout or "") + (r.stderr or "")
        print(f"[mw] {' '.join(a)}\n{out.strip()}")
        if check and r.returncode != 0:
            fail(f"命令退出码 {r.returncode}: {' '.join(a)}")
        return out

    # ── 3. validate 预检 ──
    mw("validate", "--rules", str(rules_file))

    # ── 4. 启动守护（真实 start，stdout → .mcp-watch.log）──
    mw("start", "--rules", str(rules_file), "--watch-dir", str(wd))
    wait_for(lambda: (wd / ".mcp-watch.pid").exists(), 15, desc="pidfile 未出现")
    mw("status", "--watch-dir", str(wd))

    # ── 5. 触发真实文件事件（trigger 角色）──
    (wd / "job-1.tmp").write_text("job payload", encoding="utf-8")

    # 等真实产物生成（R1 python 执行）
    wait_for(lambda: (wd / "report.md").exists() and
             "REAL ARTIFACT 42" in (wd / "report.md").read_text(encoding="utf-8"),
             15, desc="report.md 未被 R1 真实生成")
    print("[ttl-e2e] ✓ R1 真实执行 python 生成 report.md（非 echo）")

    # 等真实 TTL 登记（R2 command 成功 → 追踪表 1 行）
    def tracker_has_report():
        if not tracker.exists():
            return False
        return "report.md" in tracker.read_text(encoding="utf-8") and "product.created" in log.read_text(encoding="utf-8", errors="ignore")
    wait_for(tracker_has_report, 15, desc="追踪表未登记 report.md（ttl 未生效）")
    tracker_before = tracker.read_text(encoding="utf-8")
    print(f"[ttl-e2e] ✓ TTL 已登记：{tracker_before.strip()}")

    # ── 6. 无外部触碰窗口：真实等待 TTL(2s) + 清扫周期(10s) ──
    t0 = time.time()
    wait_for(lambda: "product.destroyed" in log.read_text(encoding="utf-8", errors="ignore"),
             HARD_TIMEOUT_S, 1.0, desc="45s 内未出现 product.destroyed（到期自动回收未贯通）")
    elapsed = time.time() - t0
    print(f"[ttl-e2e] ✓ 真实时间 {elapsed:.1f}s 后观测到 product.destroyed")

    text = log.read_text(encoding="utf-8", errors="ignore")
    for token in ("product.created", "product.expired", "product.destroyed", "TTL 清扫"):
        if token not in text:
            fail(f"日志缺少关键事件链元素: {token}")

    # ① fs 断言
    if (wd / "report.md").exists():
        fail("report.md 仍在原路径（未被回收）")
    trash_root = wd / ".mcp-watcher-trash"
    buckets = list(trash_root.glob("*/report.md"))
    if len(buckets) != 1:
        fail(f"回收桶中 report.md 数量异常: {buckets}")
    if buckets[0].read_text(encoding="utf-8") != "REAL ARTIFACT 42\n":
        fail("回收桶内 report.md 内容与原产物不一致")
    if not (wd / "job-1.tmp").exists():
        fail("job-1.tmp 被误回收（未登记的产物不得进入回收流）")
    print("[ttl-e2e] ✓ fs 断言：原路径消失 / 桶内同名同内容 / 未登记产物未被回收")

    # ③ tracker 断言：登记行被移除
    if "report.md" in tracker.read_text(encoding="utf-8"):
        fail("追踪表仍包含 report.md（清扫后未更新追踪表）")
    print("[ttl-e2e] ✓ tracker 断言：追踪表已移除该记录")

    # ── 7. 后置还原（独立阶段，不破坏"无外部触碰"窗口）──
    bucket_file = buckets[0]
    restored = wd / "report.md"
    shutil.move(str(bucket_file), str(restored))
    if restored.read_text(encoding="utf-8") != "REAL ARTIFACT 42\n":
        fail("还原后的 report.md 内容不一致（可恢复语义失效）")
    print("[ttl-e2e] ✓ 可恢复：从回收桶整体还原，内容一致")

    # ── 8. 优雅停止 ──
    mw("stop", "--watch-dir", str(wd))
    if (wd / ".mcp-watch.pid").exists():
        fail("stop 后 pidfile 残留")

    print("=" * 60)
    print(f"RESULT: PASS —— TTL 到期自动回收全链路贯通（真实时钟 {elapsed:.1f}s）")
    print(f"现场保留于 {wd}" if args.keep else "")
    if not args.keep:
        shutil.rmtree(wd, ignore_errors=True)
    sys.exit(0)


if __name__ == "__main__":
    main()
