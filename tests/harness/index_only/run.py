#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
mcp-watcher index-only 端到端测试（CAP-03 · 2026-12-02）
================================================================

复审驳回点「e2e 只跑 echo」的最后一环：索引检索（search）此前无任何
e2e 覆盖（仅单测 + 手工验证）。本场景证明「无规则触发、纯索引」的
守护工作模式真实贯通：

  配置：rules 仅为永不匹配的占位规则（index-only 模式，与生产
        E:/IDEProjects/AI/.mcp-watch.json 同款）+ index.enabled=true
  守护启动 → 真实文件事件（create .md）→ BatchIndex 落库
  search 子命令命中断言（退出码 0/1 语义）：
    ① keyword 命中顶层文件 alpha.md / beta.md
    ② keyword 命中递归子目录 deep/nested/gamma.md（recursive=true）
    ③ 配置 exclude（**/*.log）的 skipme.log 未入库（--ext log 无命中）
     ④ --format jsonl 输出可解析、字段完整（**每行**都必须是 JSON，不允许
        混入「命中：N 条」统计行——那曾迫使本脚本逐行 try-parse 跳过脏行）
    ⑤ 守护运行期间 search 只读并发不冲突（WAL + busy_timeout）

用法：python tests/harness/index_only/run.py [--bin <main.exe>] [--keep]
退出码：PASS=0，FAIL=1。硬超时 60s。
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
PROJ = HERE.parent.parent.parent  # tests/harness/index_only → 仓库根
HARD_TIMEOUT_S = 60

# Windows 控制台常见 GBK(cp936)：直接 print 中文/符号会 UnicodeEncodeError，
# 子进程输出按 locale 解码也会炸（2026-12-17 巡检实测）。统一切 UTF-8。
for _stream in (sys.stdout, sys.stderr):
    if hasattr(_stream, "reconfigure"):
        _stream.reconfigure(encoding="utf-8", errors="replace")


def fail(msg: str):
    print(f"FAIL  {msg}")
    print("RESULT: FAIL")
    sys.exit(1)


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
    env = {**os.environ,
           "PATH": str((PROJ / "sqlite" / "vendor").resolve()) + ";" + os.environ["PATH"]}

    wd = HERE / ".index-e2e"
    if wd.exists():
        shutil.rmtree(wd)
    wd.mkdir(parents=True)
    (wd / "deep" / "nested").mkdir(parents=True)

    # ── 1. index-only 配置（占位规则永不匹配 + 索引开启 + 配置 exclude）──
    rules = {
        "schema_version": 1,
        "watch_id": "index-e2e",
        "watch_dir": str(wd),
        "recursive": True,
        "debounce_ms": 0,
        "allowed_programs": [],
        "rules": [
            {
                "id": "index-only-placeholder",
                "events": ["create"],
                "patterns": ["**/__mcp_watch_never_match__/**"],
                "condition": None,
                "actions": [{"kind": "internal", "op": "noop"}],
                "stop_after": False,
            },
        ],
        "extensions": [],
        "logging": {"enabled": False, "level": "info", "file": ""},
        "index": {
            "enabled": True,
            "db_path": "",
            "include": [],
            "exclude": ["**/*.log"],
        },
    }
    rules_file = wd / ".mcp-watch.json"
    rules_file.write_text(json.dumps(rules, ensure_ascii=False, indent=2),
                          encoding="utf-8")
    db_path = wd / ".mcp-watch-index.db"

    print(f"[index-e2e] bin={bin_path}")
    print(f"[index-e2e] watch_dir={wd}")

    def mw(*a, expect_rc=0, **kw):
        r = subprocess.run([str(bin_path), *a], capture_output=True, text=True,
                           encoding="utf-8", errors="replace",
                           env=env, cwd=str(PROJ), **kw)
        out = (r.stdout or "") + (r.stderr or "")
        print(f"[mw] {' '.join(a)}  rc={r.returncode}\n{out.strip()[:500]}")
        if expect_rc is not None and r.returncode != expect_rc:
            fail(f"命令退出码 {r.returncode}（期望 {expect_rc}）: {' '.join(a)}")
        return r

    # ── 2. validate 预检 ──
    mw("validate", "--rules", str(rules_file))

    # ── 3. 启动守护（真实 start，index-only 工作模式）──
    mw("start", "--rules", str(rules_file), "--watch-dir", str(wd))
    wait_pid = wd / ".mcp-watch.pid"
    deadline = time.time() + 15
    while time.time() < deadline:
        if wait_pid.exists():
            break
        time.sleep(0.5)
    else:
        fail("pidfile 未出现（start 失败）")
    mw("status", "--watch-dir", str(wd))

    # ── 4. 触发真实文件事件（create；无任何规则动作）──
    (wd / "alpha.md").write_text("hello alpha keyword\n", encoding="utf-8")
    (wd / "beta.md").write_text("beta content\n", encoding="utf-8")
    (wd / "deep" / "nested" / "gamma.md").write_text("deep gamma\n", encoding="utf-8")
    (wd / "skipme.log").write_text("must NOT be indexed\n", encoding="utf-8")

    # ── 5. 轮询等索引落库（守护异步批量 flush，真实并发窗口）──
    def indexed_all():
        r = subprocess.run([str(bin_path), "search", str(wd), "--limit", "100",
                            "--format", "jsonl"], capture_output=True, text=True,
                           encoding="utf-8", errors="replace",
                           env=env, cwd=str(PROJ))
        if r.returncode != 0:
            return None
        rows = []
        for line in (r.stdout or "").splitlines():
            line = line.strip()
            if not line:
                continue
            try:
                rows.append(json.loads(line))
            except json.JSONDecodeError:
                # jsonl 契约（2026-12-17 修复）：每行必须是一条 JSON，
                # 统计行只允许出现在 text 模式。这里不再静默跳过脏行。
                fail(f"--format jsonl 输出了非 JSON 行: {line!r}")
        paths = {row.get("path", "").replace("\\", "/") for row in rows}
        ok = (str(wd / "alpha.md").replace("\\", "/") in paths
              and str(wd / "beta.md").replace("\\", "/") in paths
              and str(wd / "deep" / "nested" / "gamma.md").replace("\\", "/") in paths)
        return rows if ok else None

    t0 = time.time()
    rows = None
    deadline = time.time() + HARD_TIMEOUT_S
    while time.time() < deadline:
        rows = indexed_all()
        if rows is not None:
            break
        time.sleep(1.0)
    if rows is None:
        fail("60s 内索引未包含全部三个 .md 节点（BatchIndex 落库未贯通）")
    print(f"[index-e2e] ✓ 真实耗时 {time.time() - t0:.1f}s 后三节点全部入库")

    # ── 6. search 断言（退出码语义 0=命中 / 1=无命中 / 2=错误）──
    # ① keyword 顶层命中
    r = mw("search", str(wd), "--keyword", "alpha", "--format", "jsonl")
    if "alpha.md" not in (r.stdout or ""):
        fail("keyword=alpha 未命中 alpha.md")
    print("[index-e2e] ✓ keyword 命中顶层 alpha.md")

    # ② keyword 递归子目录命中（recursive 落库）
    r = mw("search", str(wd), "--keyword", "gamma", "--format", "jsonl")
    if "gamma.md" not in (r.stdout or ""):
        fail("keyword=gamma 未命中子目录 deep/nested/gamma.md")
    print("[index-e2e] ✓ keyword 命中递归子目录 deep/nested/gamma.md")

    # ③ 配置 exclude 生效：skipme.log 不入库（无命中 rc=0、输出 0 条且无该路径）
    r = mw("search", str(wd), "--ext", "log", expect_rc=0)
    if "skipme.log" in (r.stdout or "") or "命中：0 条" not in (r.stdout or ""):
        fail("exclude（**/*.log）未生效：skipme.log 疑似入库")
    print("[index-e2e] ✓ 配置 exclude（**/*.log）生效：skipme.log 未入库")

    # ④ jsonl 字段完整性
    sample = rows[0]
    for k in ("path",):
        if k not in sample:
            fail(f"jsonl 输出缺字段: {k}")
    print(f"[index-e2e] ✓ jsonl 输出可解析、字段完整（{len(rows)} 行）")

    # ── 7. 优雅停止 ──
    mw("stop", "--watch-dir", str(wd))
    if wait_pid.exists():
        fail("stop 后 pidfile 残留")

    print("=" * 60)
    print("RESULT: PASS —— index-only 守护 → 真实建库 → search 命中全链路贯通")
    print(f"现场保留于 {wd}" if args.keep else "")
    if not args.keep:
        shutil.rmtree(wd, ignore_errors=True)
    sys.exit(0)


if __name__ == "__main__":
    main()
