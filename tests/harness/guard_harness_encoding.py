#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""harness 子进程解码门禁（回归锁 · BUG-11）

背景：`subprocess.run(..., text=True)` / `Popen(..., text=True)` 不给
`encoding` 时按**宿主 locale** 解码（Windows 中文机 = cp936/GBK）。本仓
子进程输出一律是 UTF-8 → GBK 控制台下 `capture_output` 的 reader 线程抛
`UnicodeDecodeError`（日志被截断/丢失，断言可能读到空 stdout）。2026-12-17
只修了 index_only/run.py，ttl_lifecycle / invalid_recycle 两个兄弟脚本漏修
（2026-12-18 巡检实测 traceback 复现）——本脚本把这条规则做成可执行门禁，
再漏一个脚本就当场红。

判据（AST，不执行被测脚本）：
  任意 `subprocess.run(...)` / `subprocess.Popen(...)` / `run(...)` /
  `Popen(...)` 调用，若含 `text=True` 或 `universal_newlines=True`，
  且没有 `encoding=` 关键字实参 ⇒ 违规。

用法：python tests/harness/guard_harness_encoding.py
退出码：合规=0，发现违规=1。
"""
import ast
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
SELF = Path(__file__).resolve()

for _stream in (sys.stdout, sys.stderr):
    if hasattr(_stream, "reconfigure"):
        _stream.reconfigure(encoding="utf-8", errors="replace")


def quoted(node: ast.AST, value: bool) -> bool:
    return isinstance(node, ast.Constant) and node.value is value


def subprocess_calls(tree: ast.AST):
    for node in ast.walk(tree):
        if not isinstance(node, ast.Call):
            continue
        fn = node.func
        name = ""
        if isinstance(fn, ast.Attribute):
            name = fn.attr
        elif isinstance(fn, ast.Name):
            name = fn.id
        if name not in ("run", "Popen"):
            continue
        kw = {k.arg: k.value for k in node.keywords if k.arg}
        wants_text = quoted(kw.get("text"), True) or quoted(
            kw.get("universal_newlines"), True
        )
        if not wants_text:
            continue
        if "encoding" not in kw:
            yield node


def main() -> int:
    violations = []
    for path in sorted(HERE.rglob("*.py")):
        if path.resolve() == SELF:
            continue
        try:
            tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
        except SyntaxError as exc:
            violations.append(f"{path}: 语法错误 {exc}")
            continue
        for node in subprocess_calls(tree):
            rel = path.relative_to(HERE)
            violations.append(
                f"{rel}:{node.lineno}: text=True 但缺 encoding= —— "
                "必须 encoding=\"utf-8\", errors=\"replace\""
            )
    if violations:
        print("FAIL harness 子进程解码门禁：")
        for v in violations:
            print(f"  - {v}")
        return 1
    print("PASS harness 子进程解码门禁：所有 text=True 调用均显式 UTF-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
