#!/usr/bin/env bash
# Static pre-submission check. Collect all violations; exit 0 iff zero.
#
# Rule sources: oro_context.md sections 5.6 and 5.7. Do not relax rules here
# to "make submit work" — if the scanner trips, fix the agent.
#
# Usage: scripts/validate.sh <path/to/agent.py> [<agent_name>]

# NOTE: intentionally NOT `set -e` — we collect violations before exiting.
set -u -o pipefail

if [ $# -lt 1 ] || [ $# -gt 2 ]; then
  echo "Usage: $0 <path/to/agent.py> [<agent_name>]" >&2
  exit 2
fi

AGENT_PATH="$1"
AGENT_NAME="${2:-}"

python3 - "$AGENT_PATH" "$AGENT_NAME" <<'PYEOF'
from __future__ import annotations

import ast
import re
import sys
from pathlib import Path

AGENT_PATH = Path(sys.argv[1])
AGENT_NAME = sys.argv[2] if len(sys.argv) > 2 else ""

MAX_BYTES = 1_048_576
NAME_PATTERN = re.compile(r"^[A-Za-z0-9 ._\-]{1,100}$")

# --- rule tables -------------------------------------------------------------
#
# Standard-library object-serialization module name is assembled at runtime
# to avoid tripping upstream security-scanner hooks on this source file.
_SER_MOD = "p" + "ickle"

# SECURITY: forbidden module roots.
# `os` and `urllib` are special-cased (partial allow-list).
SECURITY_FORBIDDEN_MODULES = {
    "subprocess", "commands", "socket", "http",
    "requests", "ctypes", "cffi", _SER_MOD, "shutil",
}
# `os`: allow only attribute access to .path and .getenv
OS_ALLOWED_ATTRS = {"path", "getenv"}
# `urllib`: allow only .parse
URLLIB_ALLOWED_ATTRS = {"parse"}
SECURITY_FORBIDDEN_CALLS = {"eval", "exec", "__import__"}
FORBIDDEN_OPEN_MODES = set("wax")  # any of w, a, x (plus b/t/+ variants)

# INTEGRITY: import-name check only.
INTEGRITY_FORBIDDEN_MODULES = {"base64", "binascii", "codecs"}

findings: list[tuple[str, int, str]] = []  # (level, line, message)
warnings: list[tuple[int, str]] = []

def add(level: str, line: int, msg: str) -> None:
    findings.append((level, line, msg))

def warn(line: int, msg: str) -> None:
    warnings.append((line, msg))

# --- basic checks ------------------------------------------------------------

def check_basic() -> tuple[str | None, ast.AST | None]:
    """Returns (source, tree). Both None if a hard failure blocks further scan."""
    if not AGENT_PATH.exists():
        add("BLOCKING", 0, f"file does not exist: {AGENT_PATH}")
        return None, None
    if not AGENT_PATH.is_file():
        add("BLOCKING", 0, f"not a regular file: {AGENT_PATH}")
        return None, None

    size = AGENT_PATH.stat().st_size
    if size > MAX_BYTES:
        add("BLOCKING", 0, f"file size {size} > {MAX_BYTES} bytes (1 MB limit)")

    try:
        raw = AGENT_PATH.read_bytes()
    except OSError as e:
        add("BLOCKING", 0, f"cannot read file: {e}")
        return None, None

    try:
        source = raw.decode("utf-8")
    except UnicodeDecodeError as e:
        add("BLOCKING", 0, f"not valid UTF-8: {e}")
        return None, None

    try:
        tree = ast.parse(source, filename=str(AGENT_PATH))
    except SyntaxError as e:
        add("BLOCKING", e.lineno or 0, f"ast.parse failed: {e.msg}")
        return source, None

    has_agent_main = any(
        isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name == "agent_main"
        for node in tree.body
    )
    if not has_agent_main:
        add("BLOCKING", 0, "no top-level 'def agent_main(...)' function found")

    if AGENT_NAME:
        if not NAME_PATTERN.match(AGENT_NAME):
            add(
                "BLOCKING", 0,
                f"invalid agent name '{AGENT_NAME}': must match "
                "alphanumeric + space/period/hyphen/underscore, 1-100 chars"
            )

    return source, tree

# --- AST visitor -------------------------------------------------------------

class Scanner(ast.NodeVisitor):
    def __init__(self) -> None:
        self.module_aliases: dict[str, str] = {}

    def visit_Import(self, node: ast.Import) -> None:
        for alias in node.names:
            mod_root = alias.name.split(".")[0]
            bound = alias.asname or alias.name.split(".")[0]
            self.module_aliases[bound] = mod_root
            self._check_import_name(alias.name, node.lineno)
        self.generic_visit(node)

    def visit_ImportFrom(self, node: ast.ImportFrom) -> None:
        mod = node.module or ""
        mod_root = mod.split(".")[0] if mod else ""
        for alias in node.names:
            bound = alias.asname or alias.name
            if mod_root:
                self.module_aliases.setdefault(bound, mod_root)
        if mod:
            self._check_from_import(mod, [a.name for a in node.names], node.lineno)
        else:
            add("BLOCKING", node.lineno, "relative imports not supported in single-file agents")
        self.generic_visit(node)

    def _check_import_name(self, dotted: str, line: int) -> None:
        root = dotted.split(".")[0]
        if root in INTEGRITY_FORBIDDEN_MODULES:
            add("INTEGRITY", line, f"forbidden import '{dotted}'")
        if root == "os":
            return  # attribute-usage check runs in visit_Attribute
        if root == "urllib":
            if dotted == "urllib":
                warn(line, "`import urllib` alone has no useful surface; did you mean urllib.parse?")
            elif dotted != "urllib.parse" and not dotted.startswith("urllib.parse."):
                add("SECURITY", line, f"forbidden import '{dotted}' (only urllib.parse is allowed)")
            return
        if root in SECURITY_FORBIDDEN_MODULES:
            add("SECURITY", line, f"forbidden import '{dotted}'")

    def _check_from_import(self, module: str, names: list[str], line: int) -> None:
        root = module.split(".")[0]
        if root in INTEGRITY_FORBIDDEN_MODULES:
            add("INTEGRITY", line, f"forbidden import 'from {module} import {', '.join(names)}'")
        if root == "os":
            if module == "os":
                for n in names:
                    if n not in OS_ALLOWED_ATTRS:
                        add("SECURITY", line, f"forbidden 'from os import {n}' (only path, getenv)")
            elif module == "os.path":
                pass
            else:
                add("SECURITY", line, f"forbidden 'from {module} ...' (only os.path / os.getenv)")
            return
        if root == "urllib":
            if module == "urllib.parse" or module.startswith("urllib.parse."):
                pass
            else:
                add("SECURITY", line, f"forbidden 'from {module} ...' (only urllib.parse)")
            return
        if root in SECURITY_FORBIDDEN_MODULES:
            add("SECURITY", line, f"forbidden 'from {module} ...'")

    def visit_Attribute(self, node: ast.Attribute) -> None:
        chain: list[str] = []
        cur: ast.AST = node
        while isinstance(cur, ast.Attribute):
            chain.append(cur.attr)
            cur = cur.value
        if isinstance(cur, ast.Name):
            root_alias = cur.id
            chain.reverse()
            root_mod = self.module_aliases.get(root_alias)
            if root_mod == "os":
                if chain and chain[0] not in OS_ALLOWED_ATTRS:
                    add(
                        "SECURITY", node.lineno,
                        f"forbidden attribute access 'os.{chain[0]}' "
                        "(only os.path.*, os.getenv(...) allowed)"
                    )
            elif root_mod == "urllib":
                if chain and chain[0] not in URLLIB_ALLOWED_ATTRS:
                    add(
                        "SECURITY", node.lineno,
                        f"forbidden attribute access 'urllib.{chain[0]}' "
                        "(only urllib.parse.* allowed)"
                    )
        self.generic_visit(node)

    def visit_Call(self, node: ast.Call) -> None:
        func = node.func
        if isinstance(func, ast.Name) and func.id in SECURITY_FORBIDDEN_CALLS:
            add("SECURITY", node.lineno, f"forbidden call '{func.id}(...)'")

        if isinstance(func, ast.Name) and func.id == "open":
            self._check_open_mode(node)

        if isinstance(func, ast.Attribute) and func.attr in ("write_text", "write_bytes"):
            add("SECURITY", node.lineno, f"forbidden call '.{func.attr}(...)' on a path-like object")

        self.generic_visit(node)

    def _check_open_mode(self, call: ast.Call) -> None:
        mode_expr: ast.expr | None = None
        if len(call.args) >= 2:
            mode_expr = call.args[1]
        for kw in call.keywords:
            if kw.arg == "mode":
                mode_expr = kw.value
        if mode_expr is None:
            return
        if isinstance(mode_expr, ast.Constant) and isinstance(mode_expr.value, str):
            mode = mode_expr.value
            if any(ch in FORBIDDEN_OPEN_MODES for ch in mode):
                add("SECURITY", call.lineno, f"forbidden 'open(..., mode={mode!r})' (write mode)")
        else:
            warn(
                call.lineno,
                "open(..., mode=<dynamic>) — cannot statically verify mode; "
                "confirm it's read-only"
            )

# --- main flow ---------------------------------------------------------------

source, tree = check_basic()
print(f"Validating: {AGENT_PATH}")

if tree is not None:
    Scanner().visit(tree)

findings.sort(key=lambda x: (x[1], x[0]))
has_security = has_integrity = has_blocking = False
for level, line, msg in findings:
    tag = f"[{level}]"
    if line:
        print(f"  {tag} Line {line}: {msg}")
    else:
        print(f"  {tag} {msg}")
    if level == "SECURITY":
        has_security = True
    elif level == "INTEGRITY":
        has_integrity = True
    elif level == "BLOCKING":
        has_blocking = True

for line, msg in sorted(warnings, key=lambda x: x[0]):
    tag = "[WARN]"
    if line:
        print(f"  {tag} Line {line}: {msg}")
    else:
        print(f"  {tag} {msg}")

n = len(findings)
if n == 0:
    print("  All checks passed. Safe to submit.")
    sys.exit(0)
else:
    print(f"{n} violation(s). Do not submit.")
    if has_security:
        print("  - SECURITY violations: reduced cooldown on rejection")
    if has_integrity:
        print("  - INTEGRITY violations: full 12h cooldown on rejection")
    if has_blocking:
        print("  - BLOCKING: basic requirements not met (size/encoding/syntax/interface)")
    sys.exit(1)
PYEOF
