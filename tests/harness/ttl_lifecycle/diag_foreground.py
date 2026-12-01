#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""前台诊断：R1(python 生成 report.md) → R2(ttl 登记) 链路事件投递取证。

与 run.py 的区别：不走 start/stop 守护派生，直接前台运行 `run` 子进程，
stdout 实时采集，抓 watch 循环 / scheduler 分发诊断行。45s 后 kill。
"""
import json
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
PROJ = HERE.parent.parent.parent
EXE = Path(r"E:\IDEProjects\AI\_build\native\debug\build\cmd\main\main.exe")

wd = HERE / ".ttl-diag"
import shutil
if wd.exists():
    shutil.rmtree(wd)
wd.mkdir(parents=True)

gen = wd / "gen_report.py"
gen.write_text(
    "from pathlib import Path\n"
    "(Path(__file__).resolve().parent / 'report.md')"
    ".write_text('REAL ARTIFACT 42\\n', encoding='utf-8')\n",
    encoding="utf-8",
)

rules = {
    "schema_version": 1,
    "watch_id": "ttl-diag",
    "watch_dir": str(wd),
    "recursive": True,
    "debounce_ms": 0,
    "allowed_programs": ["python", "cmd"],
    "rules": [
        {"id": "gen-report", "events": ["create"], "patterns": ["job-*.tmp"],
         "exclude": [".mcp-watcher-trash/**"], "condition": None,
         "actions": [{"kind": "command", "argv": ["python", str(gen)]}],
         "stop_after": False},
        {"id": "ttl-report", "events": ["create"], "patterns": ["report.md"],
         "exclude": [".mcp-watcher-trash/**"], "condition": None,
         "actions": [{"kind": "command", "argv": ["cmd", "/c", "echo", "ttl-registered"],
                      "ttl": 2, "cleanup": "trash"}],
         "stop_after": False},
    ],
    "extensions": [],
    "logging": {"enabled": False, "level": "info", "file": ""},
}
rules_file = wd / ".mcp-watch.json"
rules_file.write_text(json.dumps(rules, ensure_ascii=False, indent=2), encoding="utf-8")

import os
env = {**os.environ, "PATH": str((PROJ / "sqlite" / "vendor").resolve()) + ";" + os.environ["PATH"]}
out_log = HERE / ".fg-diag-out.txt"
err_log = HERE / ".fg-diag-err.txt"
print(f"[diag] watch_dir={wd}")
proc = subprocess.Popen(
    [str(EXE), "run", "--rules", str(rules_file), "--watch-dir", str(wd)],
    stdout=open(out_log, "w", encoding="utf-8", errors="replace"),
    stderr=open(err_log, "w", encoding="utf-8", errors="replace"),
    env=env, cwd=str(PROJ),
)
time.sleep(3)
(wd / "job-1.tmp").write_text("job payload", encoding="utf-8")
print("[diag] job-1.tmp created, observing 12s ...")
time.sleep(12)
proc.kill()
proc.wait(timeout=10)
text = out_log.read_text(encoding="utf-8", errors="replace")
print("=== daemon stdout ===")
print(text)
print("=== daemon stderr ===")
print(err_log.read_text(encoding="utf-8", errors="replace"))
print("=== tracker ===")
print((wd / ".mcp-watch.ttl").read_text(encoding="utf-8") if (wd / ".mcp-watch.ttl").exists() else "(absent)")
