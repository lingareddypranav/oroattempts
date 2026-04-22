#!/usr/bin/env bash
# Bootstrap a fresh macOS laptop for the ORO iteration harness.
#
# One-shot command. Idempotent — safe to re-run. Blocks only on genuinely
# required steps (see exit criteria at the bottom of the script).
#
# Usage: scripts/setup.sh [--no-smoke]

set -euo pipefail

HARNESS_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$HARNESS_ROOT"

RUN_SMOKE=1
while [ $# -gt 0 ]; do
  case "$1" in
    --no-smoke) RUN_SMOKE=0; shift ;;
    -h|--help)
      echo "Usage: $0 [--no-smoke]" >&2
      exit 0
      ;;
    *) echo "setup: unknown arg: $1" >&2; exit 2 ;;
  esac
done

pass() { printf "  [OK]   %s\n" "$*"; }
warn() { printf "  [WARN] %s\n" "$*" >&2; }
fail() { printf "  [FAIL] %s\n" "$*" >&2; }

SECTION() { printf "\n== %s ==\n" "$*"; }

# ---- 1. prereqs -------------------------------------------------------------

SECTION "Prerequisites"

missing_hard=0

if command -v docker >/dev/null 2>&1; then
  if docker info >/dev/null 2>&1; then
    pass "docker daemon running"
  else
    fail "docker installed but daemon is not running — start Docker Desktop"
    missing_hard=1
  fi
else
  fail "docker not on PATH — install Docker Desktop"
  missing_hard=1
fi

if command -v python3 >/dev/null 2>&1; then
  PY_VER="$(python3 -c 'import sys; print("{}.{}".format(sys.version_info[0], sys.version_info[1]))')"
  if python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)'; then
    pass "python3 $PY_VER"
  else
    fail "python3 $PY_VER (need >=3.10)"
    missing_hard=1
  fi
else
  fail "python3 not on PATH"
  missing_hard=1
fi

for cmd in git jq curl; do
  if command -v "$cmd" >/dev/null 2>&1; then
    pass "$cmd on PATH"
  else
    fail "$cmd not on PATH"
    if [ "$cmd" = "jq" ]; then
      echo "         install: brew install jq" >&2
    fi
    missing_hard=1
  fi
done

if [ $missing_hard -ne 0 ]; then
  fail "fix the prerequisites above and re-run."
  exit 1
fi

# ---- 2. oro-sdk (warn-and-continue) ----------------------------------------

SECTION "oro-sdk"

if python3 -m pip install -U "oro-sdk[bittensor]" >/tmp/oro_sdk_install.log 2>&1; then
  pass "installed/updated oro-sdk[bittensor]"
else
  warn "pip install oro-sdk[bittensor] failed — continuing (see /tmp/oro_sdk_install.log)"
fi

# ---- 3. clone oro -----------------------------------------------------------

SECTION "ORO repo"

ORO_DIR="$HARNESS_ROOT/oro"
ORO_REPO="https://github.com/ORO-AI/oro"

if [ -d "$ORO_DIR/.git" ]; then
  actual_remote="$(cd "$ORO_DIR" && git config --get remote.origin.url 2>/dev/null || true)"
  if [ "$actual_remote" = "$ORO_REPO" ] || [ "$actual_remote" = "${ORO_REPO}.git" ]; then
    pass "existing clone at oro/ (remote matches)"
  else
    fail "oro/ exists but origin remote is '$actual_remote' (expected $ORO_REPO)"
    echo "       remove or re-point it before continuing." >&2
    exit 1
  fi
else
  if [ -e "$ORO_DIR" ]; then
    fail "oro/ exists but is not a git checkout; remove it before continuing"
    exit 1
  fi
  echo "  cloning $ORO_REPO ..."
  if git clone --depth 1 "$ORO_REPO" "$ORO_DIR"; then
    pass "cloned oro/"
  else
    fail "git clone failed"
    exit 1
  fi
fi

# ---- 4. copy baseline agent -------------------------------------------------

SECTION "Baseline agent"

BASELINE_SRC="$ORO_DIR/src/agent/agent.py"
BASELINE_DST="$HARNESS_ROOT/agents/baseline.py"
mkdir -p "$HARNESS_ROOT/agents"

if [ ! -f "$BASELINE_SRC" ]; then
  fail "expected baseline at $BASELINE_SRC — ORO repo layout may have shifted."
  echo "       update the BASELINE_SRC path in scripts/setup.sh (Phase 0 step 4 in HARNESS_PROMPT.md)." >&2
  exit 1
fi

if [ -f "$BASELINE_DST" ]; then
  pass "agents/baseline.py already exists (not overwriting)"
else
  cp "$BASELINE_SRC" "$BASELINE_DST"
  pass "copied baseline to agents/baseline.py"
fi

# ---- 5. directories + templates --------------------------------------------

SECTION "Directories & templates"

for d in agents suites results submission scripts; do
  mkdir -p "$HARNESS_ROOT/$d"
done
pass "agents/ suites/ results/ submission/ scripts/ present"

if [ ! -f "$HARNESS_ROOT/.env.example" ]; then
  cat > "$HARNESS_ROOT/.env.example" <<'EOF'
CHUTES_API_KEY=your_chutes_api_key_here
WALLET_NAME=default
WALLET_HOTKEY=default
SANDBOX_MODEL=deepseek-ai/DeepSeek-V3.2-TEE
EOF
  pass "created .env.example"
else
  pass ".env.example present"
fi

if [ ! -f "$HARNESS_ROOT/.gitignore" ]; then
  cat > "$HARNESS_ROOT/.gitignore" <<'EOF'
.env
oro/
results/*/raw.jsonl
submission/agent.py
__pycache__/
*.pyc
.DS_Store
EOF
  pass "created .gitignore"
else
  pass ".gitignore present"
fi

# ---- 6. .env ---------------------------------------------------------------

SECTION ".env"

if [ ! -f "$HARNESS_ROOT/.env" ]; then
  cp "$HARNESS_ROOT/.env.example" "$HARNESS_ROOT/.env"
  warn "copied .env.example -> .env; edit .env and set CHUTES_API_KEY before submitting"
else
  pass ".env present"
fi

# Load .env and check placeholder
set -a
# shellcheck disable=SC1091
. "$HARNESS_ROOT/.env"
set +a

if [ "${CHUTES_API_KEY:-}" = "your_chutes_api_key_here" ] || [ -z "${CHUTES_API_KEY:-}" ]; then
  warn "CHUTES_API_KEY is still the placeholder — iteration will work, but submit.sh will refuse"
fi

# ---- 7. chmod ---------------------------------------------------------------

SECTION "Permissions"

chmod +x "$HARNESS_ROOT"/scripts/*.sh 2>/dev/null || true
chmod +x "$HARNESS_ROOT"/scripts/*.py 2>/dev/null || true
pass "scripts/ chmod +x"

# ---- 8. sync suite ----------------------------------------------------------

SECTION "Suite sync"

if bash "$HARNESS_ROOT/scripts/sync_suite.sh"; then
  pass "suites/ populated"
else
  fail "sync_suite.sh failed"
  exit 1
fi

# ---- 9. smoke run -----------------------------------------------------------

SECTION "Smoke run"

if [ "$RUN_SMOKE" -eq 1 ]; then
  echo "  running baseline on 1 problem (--skip-reasoning, ~\$0.10 estimate)..."
  if bash "$HARNESS_ROOT/scripts/run.sh" baseline mini --skip-reasoning --smoke; then
    pass "smoke test completed — Docker volume mounting works"
  else
    fail "smoke test failed — see output above"
    echo "       if Docker volume paths are the issue, see the UNCERTAIN note in HARNESS_PROMPT.md §3." >&2
    exit 1
  fi
else
  warn "--no-smoke: skipped (run it manually with: scripts/run.sh baseline mini --skip-reasoning --smoke)"
fi

# ---- 10. summary ------------------------------------------------------------

SECTION "Ready"

cat <<EOF
Harness is set up. Next:

  scripts/new_agent.sh <name>              copy baseline to agents/<name>.py
  scripts/run.sh <name> mini --skip-reasoning   fast iteration loop (cheap)
  scripts/run.sh <name> train              pre-submit train run
  scripts/run.sh <name> holdout            generalization check
  scripts/validate.sh agents/<name>.py     static safety scan
  scripts/status.sh                        current race / cooldown
  scripts/submit.sh <name>                 gated submission

Docs: HARNESS_PROMPT.md  |  Rules: oro_context.md
EOF
