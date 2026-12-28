#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
T0r15/16 方案 B 双根 watch 合并 · 验收用例（pytest）
====================================================
验收判据：双目录探针 A/B 事件均到达——
  · 根 A（主监控目录 watch_dir）文件变更 → 事件到达并触发规则；
  · 根 B（规则文件所在目录，位于 watch_dir 之外）文件变更 → 事件同样到达并触发规则。

实现：复用双进程 harness（run.sh multi-root）——server 真实内核监听 +
独立 trigger 进程制造真实文件事件，verify.py 对 results.jsonl 做字段断言。
场景文件：scenarios/multi-root.json（expect 两条，分别锚定根 A / 根 B 探针）。

TEST-04：module 级 fixture——e2e 恰好执行一次，全部断言用例共享结果；
任意用例子集（pytest -k）、乱序运行均自洽（不再依赖文件执行顺序）。

运行：
  python3 -m pytest tests/harness/test_multi_root.py -v
"""
import json
import re
import subprocess
from pathlib import Path

import pytest

SCRIPT_DIR = Path(__file__).resolve().parent
PROJECT_DIR = SCRIPT_DIR.parent.parent
SCENARIO_FILE = SCRIPT_DIR / "scenarios" / "multi-root.json"
RESULTS_FILE = SCRIPT_DIR / ".results.jsonl"
SERVER_OUT = SCRIPT_DIR / ".server.out.txt"

E2E_TIMEOUT_SEC = 300


def _scenario_expects():
    return json.loads(SCENARIO_FILE.read_text(encoding="utf-8"))["expect"]


@pytest.fixture(scope="module")
def multi_root_run():
    """一次 run.sh multi-root 启动，结果文本供全部断言用例共享。"""
    proc = subprocess.run(
        ["bash", str(SCRIPT_DIR / "run.sh"), "multi-root"],
        cwd=str(PROJECT_DIR),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=E2E_TIMEOUT_SEC,
    )
    tail = (proc.stdout + "\n" + proc.stderr)[-4000:]
    assert proc.returncode == 0, f"run.sh multi-root 退出码 {proc.returncode}\n{tail}"
    assert re.search(r"^RESULT: PASS", proc.stdout, re.M), (
        "未见 RESULT: PASS\n" + tail
    )
    return {
        "stdout": proc.stdout,
        "results": RESULTS_FILE.read_text(encoding="utf-8"),
        "server_out": SERVER_OUT.read_text(encoding="utf-8", errors="replace"),
    }


def test_multi_root_scenario_passes(multi_root_run):
    """双进程 e2e：run.sh multi-root 必须输出 RESULT: PASS。"""
    assert multi_root_run is not None  # 断言在 fixture 内完成


def test_root_a_event_arrived(multi_root_run):
    """根 A 探针（watch_dir 内 create）到达：root-a-probe 规则命中。"""
    _assert_probe_hit("root-a-probe", multi_root_run["results"])


def test_root_b_event_arrived(multi_root_run):
    """根 B 探针（规则目录内 create）到达：root-b-probe 规则命中。"""
    _assert_probe_hit("root-b-probe", multi_root_run["results"])


def _assert_probe_hit(rule_id: str, results_text: str) -> None:
    rows = []
    for line in results_text.splitlines():
        line = line.strip()
        if line:
            rows.append(json.loads(line))
    want = [e for e in _scenario_expects() if e["rule_id"] == rule_id][0]
    hits = [r for r in rows if r.get("rule_id") == rule_id]
    assert hits, (
        f"根探针规则 {rule_id} 未命中（事件未到达？）\n实际结果: "
        + json.dumps(rows, ensure_ascii=False)
    )
    hit = hits[0]
    assert hit.get("event") == want["event"], (
        f"{rule_id}: event={hit.get('event')} 期望 {want['event']}"
    )
    actual_base = (
        str(hit.get("path", "")).replace("\\", "/").rsplit("/", 1)[-1]
    )
    assert actual_base == want["path"], (
        f"{rule_id}: path 文件名 {actual_base} 期望 {want['path']}"
    )
    assert hit.get("exit") == want["exit"], (
        f"{rule_id}: exit={hit.get('exit')} 期望 {want['exit']}"
    )
    stdout = str(hit.get("stdout", ""))
    contains = want["stdout"]["$contains"]
    assert contains in stdout, f"{rule_id}: stdout 不含 {contains!r}: {stdout!r}"


def test_daemon_merged_rules_dir_into_roots(multi_root_run):
    """daemon 启动日志应记录规则目录被并入监控根（方案 B 可观测点）。"""
    out = multi_root_run["server_out"]
    assert "已并入监控根" in out, (
        "server 输出未见「规则文件在主监控目录外，已并入监控根」"
        f"—— 双根合并未生效\n{out[-2000:]}"
    )
