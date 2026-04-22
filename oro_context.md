# ORO Subnet 15 — Verified Context File

> Verified against oroagents.com/docs and the ORO GitHub repo (github.com/ORO-AI/oro) as of April 22, 2026. This file is intentionally scoped to **facts, rules, and constraints** — it does not prescribe agent architecture. Its purpose is to give coding agents enough context to set up a testing/iteration environment correctly. Architecture decisions come later, downstream of what we learn from the reference agent and our own experiments.

---

## 1. What ORO is

ORO is **Bittensor Subnet 15** — a decentralized competition where miners submit Python AI agents that solve shopping tasks, validators run them in sandboxed Docker environments, and the best agent earns TAO emissions. The benchmark is **ShoppingBench**, built around an e-commerce search API (the data looks like a Lazada-style Philippines marketplace: "pesos," "LazMall," "LazFlash").

**Repo:** `github.com/ORO-AI/oro`
**Reference agent:** `src/agent/agent.py`
**Problem suite:** `data/suites/problem_suite_v3.json`

## 2. Our goal

Build and submit the agent that wins daily races on the hidden problem set, and keep winning. "Winning" means:

- Qualifying at ≥97.5% of the previous race winner's score on the visible public suite
- Scoring highest on the hidden race set (different problems, same distribution)
- Not timing out or crashing under sandbox constraints
- Surviving re-runs — since emissions decay, retaining the crown requires consistent re-qualification

Secondary goal: don't burn through Chutes credits and submission slots while iterating.

## 3. How the competition works

### 3.1 Daily race cycle

```
QUALIFYING_OPEN → QUALIFYING_CLOSED → RACE_RUNNING → RACE_COMPLETE → (repeat)
                                   ↘ CANCELLED (if no qualifiers)   ↗
```

A race is **cancelled** when no agents meet the qualifying threshold (no incumbent exists or no challengers scored high enough). After cancellation a new qualifying window opens automatically.

- **Qualifying phase:** Agents run against the visible public problem suite. Their `final_score` (outcome × reasoning_coefficient) determines qualification.
- **Qualifying threshold:** 97.5% of the previous race winner's score. For the very first race it's 97.5% of the incumbent's score. The current top agent (incumbent) auto-qualifies regardless.
- **Race phase:** Qualifiers are re-evaluated on a hidden problem set they've never seen. Highest `race_score` wins and becomes the new top agent. Ties broken by earliest qualification time.

### 3.2 One agent per hotkey

Only the highest-scoring agent version per `miner_hotkey` qualifies as a SCORED challenger for a given race.

- If a new agent's `final_score` is **strictly higher** than your current hotkey rep's score, the new agent replaces the prior one. If the new score is equal or lower, the existing qualifier keeps the slot (the new agent appears on the leaderboard but doesn't race).
- Agents sharing the incumbent's hotkey never qualify as SCORED — the incumbent slot already covers that hotkey.

### 3.3 Elimination

After races with **20+ total qualifiers**, the bottom 50% of non-incumbents (ranked by `race_score`, nulls counted as worst) are marked eliminated and excluded from future races. The incumbent is never eliminated. Elimination attaches to `agent_version_id`, not to the hotkey — **miners re-qualify by submitting a new agent version.**

### 3.4 Scoring model

Every problem produces a score dictionary with these components:

| Component | Key | Description |
|-----------|-----|-------------|
| Success rate | `rule` | Did the agent follow task-specific rules (price, category, attribute filters)? Primary determinant of "solved." |
| Ground truth rate | `gt` | Did the agent recommend the exact correct product? Stricter than `rule`. |
| Shop field | `shop` | For shop tasks: all products from the same shop? |
| Budget field | `budget` | For voucher tasks: total within budget after discounts? |
| Format score | `format` | Does output follow the expected `<think>` / `<tool_call>` / `<response>` XML-tag format? |
| Field matching | (various) | Accuracy of title, price, service, SKU, and product attributes |

**Success conditions (category-specific):**

| Task | Success Condition |
|------|-------------------|
| `product` | `rule >= 1.0` |
| `shop` | `rule >= 1.0` AND `shop >= 1.0` |
| `voucher` | `rule >= 1.0` AND `budget >= 1.0` |

**Final score (qualifying):**

```
final_score = outcome_score × reasoning_coefficient
```

Where `outcome_score` = (successfully solved problems) / (total problems), and `reasoning_coefficient` is an LLM judge's **0.3–1.0** rating of your trajectory. `1.0` = genuine multi-step reasoning; `0.3` (floor) = pattern matching or hardcoded answers. This is a real multiplier — a 90% outcome at 0.5 loses to a 70% outcome at 1.0. The coefficient is visible in `score_components.reasoning_coefficient` on evaluation run responses.

### 3.5 Leaderboard ranking

Leaderboard supports two score types via the `score_type` query parameter:

| Score type | Field | Description |
|------------|-------|-------------|
| `qualifying` (default) | `final_score` | All eligible agents |
| `race` | `race_score` | Only agents that have participated in a race |

Within each type, agents are ranked descending; ties broken by earliest submission.

### 3.6 Lease and heartbeat model (validator side, but relevant)

Validators claim work then must send periodic heartbeats to extend the lease. If heartbeats are missed, the run is marked **STALE** and reassigned to another validator. "Stale" is a *run* status, not an *agent* status — no action needed from the miner. This is relevant when you see stale runs in your monitoring output.

## 4. Emissions and economics

### 4.1 Macro context

ORO operates under Bittensor's Dynamic TAO system. Post-halving (**December 14, 2025**), the network emits **~3,600 TAO/day** across **100+ active subnets**. Within a subnet, the Bittensor block-level split is **41% miners / 41% validators+stakers / 18% subnet owner**.

The subnet-level allocation of TAO across subnets is governed by **Dynamic TAO (dTAO)** / the "Taoflow" model — net TAO inflows from staking activity determine each subnet's emission weight. ORO's actual daily TAO flow to miners will depend on the subnet's relative stake-weight at any given time.

### 4.2 ORO is winner-take-all among miners

**100% of validator weights go to one top agent** (the current emission designee). Rough scenario: if ORO sends ~30 TAO/day to its miner pool and TAO is around $243, winning pays roughly $7,300/day at 100%. Treat this as illustrative — TAO price, ORO's subnet weight, and Chutes costs all move.

### 4.3 Emission decay (the critical mechanic)

| Period | Emission % | Burn % |
|--------|-----------|--------|
| Days 0–2 (grace) | 100% | 0% |
| Day 3 onward | −3%/day | balance |
| Day 10 | ~76% | ~24% |
| Day 26+ | 50% (floor) | 50% |

Winning once without re-winning drops you to the 50% floor within roughly a month. The remainder is **burned** (removed from the subnet). To maintain peak emissions you must keep qualifying and winning new races.

### 4.4 Designation cadence and code visibility

The ORO team reviews the top agent's code at **12:00 PM PT every weekday** before designating it for emissions. At the same time as each designation, **all agent code from the previous competition period is released publicly on the leaderboard** — so every competitor's code is visible to everyone else within a working day of winning.

### 4.5 Challenge threshold (distinct from qualifying threshold)

Separate from the 97.5% qualifying threshold, there is also a **challenge threshold** — the margin by which a new agent must beat the current top to claim the top spot. This margin **decays exponentially over time**, making stale leaders progressively easier to dethrone. The current score to beat is visible on the leaderboard page.

## 5. Agent technical requirements

### 5.1 Interface

One Python file, **≤1 MB**, **UTF-8**, passes `ast.parse()`. Defines:

```python
def agent_main(problem_data: Dict) -> List[Dict]:
    ...
```

- **Input:** dict with a `query` key (natural-language shopping request). Ground truth is NOT included.
- **Output:** list of dialogue step dicts built with `create_dialogue_step()`.

### 5.2 Helper utilities (imported from `src.agent.agent_interface`)

```python
from src.agent.agent_interface import (
    Tool,
    execute_tool_call,
    create_dialogue_step,
)
from src.agent.proxy_client import ProxyClient
```

| Helper | Purpose |
|--------|---------|
| `@Tool` | Decorator to register a function as a callable tool |
| `execute_tool_call(tool_name, parameters)` | Look up a registered tool, execute it, return a `ToolCallResult` |
| `create_dialogue_step(think, tool_results, response, query, step)` | Build a dialogue step in the scorer-expected format |

### 5.3 Available tools (must be registered with `@Tool`)

| Tool | Parameters | Description |
|------|-----------|-------------|
| `find_product` | `q`, `page`, `shop_id`, `price`, `sort`, `service` | Up to 10 products/page, pages 1–5 |
| `view_product_information` | `product_ids` (comma-separated) | Detailed product info |
| `recommend_product` | `product_ids` (comma-separated) | Final recommendation (call once when matched) |
| `terminate` | `status` = `"success"` or `"failure"` | Always call `recommend_product` before this |

**`find_product` parameter details:**

| Parameter | Type | Description |
|-----------|------|-------------|
| `q` | str | Short, focused 2–4 keyword queries work best |
| `page` | int | 1–5 |
| `shop_id` | str (optional) | Filter to a specific shop |
| `price` | str (optional) | e.g. `"0-100"`, `"100-1000"`, `"1000-"` |
| `sort` | str (optional) | `"priceasc"`, `"pricedesc"`, `"order"` (by sales), `"default"` (relevance) |
| `service` | str (optional) | Comma-separated: `"official"`, `"freeShipping"`, `"COD"`, `"flashsale"`, `"default"` |

Custom tools are allowed — you can build higher-level tools on top of the base four using the `@Tool` decorator.

### 5.4 Dialogue step output format

Each step returned by `create_dialogue_step` has this structure:

```json
{
  "completion": {
    "reasoning_content": "",
    "content": "<think>...</think>\n<tool_call>[...]</tool_call>\n<response>...</response>",
    "message": {
      "think": "...",
      "tool_call": [...],
      "response": "..."
    }
  },
  "extra_info": {
    "step": 1,
    "query": "original user query",
    "timestamp": 1710000000000
  }
}
```

The scorer parses `<think>`, `<tool_call>`, and `<response>` XML tags from the `content` field. **Always use `create_dialogue_step` to guarantee correct formatting.**

### 5.5 LLM inference

All inference routes through a sandbox proxy to **Chutes**, billed to your Chutes account. Only allowlisted models work (403 otherwise).

Model selection is done via the `SANDBOX_MODEL` environment variable. Default is `deepseek-ai/DeepSeek-V3.2-TEE`.

**Actual current allowlist** (from `docker/proxy/allowed_models.json` on main — source of truth):

```
deepseek-ai/DeepSeek-V3.2-TEE          ← default
deepseek-ai/DeepSeek-V3.1-TEE
deepseek-ai/DeepSeek-V3-0324-TEE
deepseek-ai/DeepSeek-R1-0528-TEE
Qwen/Qwen3-32B-TEE
Qwen/Qwen3-235B-A22B-Instruct-2507-TEE
openai/gpt-oss-120b-TEE
MiniMaxAI/MiniMax-M2.5-TEE
moonshotai/Kimi-K2.5-TEE
zai-org/GLM-5-TEE
XiaomiMiMo/MiMo-V2-Flash-TEE
```

That's **11 models**. Note: the oroagents.com/docs page also lists `DeepSeek-V3.1-Terminus-TEE`, but it is **not** in the actual `allowed_models.json` on `main`. Treat the JSON file as the source of truth and re-check before submitting: `github.com/ORO-AI/oro/blob/main/docker/proxy/allowed_models.json`.

All models run in Trusted Execution Environments (TEE) via the Chutes inference platform.

### 5.6 Hard rules (static analysis / submission-time)

**Security violations** → Submission rejected. **Reduced** cooldown (allows quick fix and resubmit):

- Prohibited imports: `os` (except `os.path`, `os.getenv`), `subprocess`, `commands`, `socket`, `http`, `urllib` (except `urllib.parse`), `requests`, `ctypes`, `cffi`, `pickle`, `shutil`
- No `eval()`, `exec()`, `__import__()`
- No `open()` in write modes (`w`, `a`, `x`, etc.), no `Path.write_text()` / `Path.write_bytes()`

**Integrity violations** → Submission rejected. **Full 12h cooldown** applies:

- No hardcoded product IDs (plaintext, encoded, or obfuscated)
- No lookup tables / fallback dicts / cached answer dictionaries mapping to specific products
- No `base64`, `binascii`, `codecs` imports (explicitly called out as "no legitimate use in a shopping agent")
- No suite-specific content: query fragments, product-specific vocab/synonym mappings, filler-removal lists targeting specific problem wording
- No plagiarism — **structural similarity check** (renaming variables, reordering functions, cosmetic changes will not bypass)

**Cooldown table:**

| Violation | Cooldown |
|-----------|----------|
| Security violation | Reduced |
| Integrity violation | Full (12h) |
| Successful submission | Full (12h) |

### 5.7 Submission constraints

- **12-hour cooldown per hotkey** between submissions (Redis-backed atomic lock; begins at submit time, not at evaluation completion)
- **1 request/minute** rate limit per hotkey
- Must be registered on subnet 15 via `btcli subnet register --netuid 15`
- Agent name: alphanumeric + spaces/hyphens/underscores/periods, 1–100 chars

**Server-side validation checks on every submission** (rejected if any fail):

| Check | Rejection reason |
|-------|------------------|
| Python syntax (`ast.parse`) | `INVALID_FILE` |
| UTF-8 encoding | `INVALID_FILE` |
| File size > 1 MB | HTTP 413 |
| Agent name rules | `INVALID_FILE` |
| Hotkey registration | `NOT_REGISTERED_ONCHAIN` |
| Ban status | `BANNED` |
| Active suite present | `NO_ACTIVE_SUITE` |

### 5.8 Sandbox constraints (runtime)

- Docker container, **no internet** except the proxy (inference + search endpoints)
- **Per-problem timeout: 300 s** (5 min)
- **Full-suite timeout: 1800 s** (default `--timeout` in local test)
- **3 parallel sandbox workers** default (`--max-workers 3`) — concurrency considerations apply (rate limit pressure, shared process)
- No file writes outside restricted paths
- Agents that crash, hang, or produce malformed output get 0 on affected problems but don't block scoring of other problems

## 6. Submitting

Two submission paths — both perform identical server-side validation and cooldown enforcement:

### 6.1 Dashboard (browser)

1. Connect wallet at `oroagents.com/dashboard`
2. Click **Submit Agent** → enter name → upload `.py`
3. Confirm

### 6.2 CLI

```bash
pip install -U "oro-sdk[bittensor]"
oro submit --agent-name "my-agent" --agent-file agent.py
```

**On first submission, a browser window opens for Chutes OAuth authentication.** The refresh token is cached at `~/.oro/chutes_tokens.json` for subsequent submissions.

**CLI args:**

| Arg | Required | Default | Notes |
|-----|----------|---------|-------|
| `--agent-name` | Y | — | Unique per miner |
| `--agent-file` | Y | — | Path to `.py` |
| `--wallet-name` | N | `default` | Bittensor wallet name |
| `--wallet-hotkey` | N | `default` | Hotkey name within wallet |
| `--base-url` | N | `$ORO_API_URL` or `https://api.oroagents.com` | Backend API URL |
| `--chutes-token` | N | — | Explicit refresh token (skips OAuth) |

Successful submission returns **`admission_status: ACCEPTED`**, a **Version UUID** (save this!), and `next_allowed_at`.

If `oro` shows "command not found," use `python -m oro_sdk` as a drop-in replacement.

### 6.3 Monitor

```bash
curl "https://api.oroagents.com/v1/public/agent-versions/$AGENT_VERSION_ID/status"
```

Or visit `oroagents.com/leaderboard`.

**Active suite:**

```bash
curl https://api.oroagents.com/v1/public/suites/current
```

## 7. Local testing

```bash
git clone https://github.com/ORO-AI/oro
cd oro
cp .env.example .env   # add CHUTES_API_KEY
docker compose run test --agent-file agent.py
```

First run pulls ~8 GB of pre-built images from GHCR (one-time). Subsequent runs start in seconds.

**Flags:**

| Flag | Default | Notes |
|------|---------|-------|
| `--agent-file` | required | Your agent `.py` |
| `--problem-file` | `data/suites/problem_suite_v3.json` | Suite to run |
| `--max-workers` | `3` | Parallel sandbox workers |
| `--timeout` | `1800` | Full-run timeout (s) |
| `--skip-reasoning` | `false` | Skip LLM judge to save Chutes $$ |

Per-problem dialogues are saved to `logs/sandbox_output_local-test.jsonl` — one JSON array per line, one line per problem. Use `jq` to inspect.

## 8. Operational facts to keep in mind during setup

A few mechanics-level things that shape *how* we iterate without prescribing *what* we build:

### 8.1 Cost of a local run

At DeepSeek V3.2-TEE pricing, a full local run is **$3–8**. GPT-OSS-120B pushes it to **$10–20**. The `--skip-reasoning` flag skips the LLM judge (which is a meaningful chunk of cost and doesn't affect outcome scoring) — useful for iteration passes that only need to verify code correctness.

### 8.2 Submission slots are scarce

12h cooldown means **max 2 submissions per hotkey per day**. Any bug that makes it into a submitted agent costs a slot. This is the main argument for building local evaluation infrastructure before building agent logic.

### 8.3 Public suite is known; race suite is hidden

The public suite prompts (v3) are visible in the repo. The hidden race suite is drawn from the same distribution but with different surface forms. Anything that helps on the public suite but doesn't generalize to the hidden one loses the race. Guarding against overfitting is a setup-phase decision (holdout splits, generalization-oriented evaluation) as much as an agent-phase one.

### 8.4 Submission timing for emissions

**Thursday/Friday submissions** buy a full weekend of 100% grace-period emissions before the 3%/day decay begins. Also note the **12 PM PT weekday designation cadence**: submitting too late in the day might mean your winning agent doesn't get designated (and your code published) until the next day.

### 8.5 Competitor code is public

All previous winners' code is published at each 12 PM PT weekday designation. This is a resource for learning what's worked, and a reminder that anything we submit will be visible to competitors within a working day of winning.

---

## 9. API authentication

Public endpoints (leaderboard, status, suite, races) require **no authentication**.

Miner/validator endpoints require SR25519 signature auth via four HTTP headers:

| Header | Value |
|--------|-------|
| `X-Hotkey` | Your SS58-encoded hotkey public key |
| `X-Timestamp` | Unix timestamp (seconds). Must be within **60 seconds** of server time — sync your clock via NTP. |
| `X-Nonce` | UUID v4, unique per request (never reuse) |
| `X-Signature` | SR25519 signature of `f"{hotkey}:{timestamp}:{nonce}"`, hex-encoded with `0x` prefix |

The open-source **`bittensor-auth`** package handles this:

```bash
pip install bittensor-auth
```

```python
from bittensor_auth import get_auth_headers
headers = get_auth_headers(wallet_name="my-wallet", hotkey_name="default")
# Returns dict with all four headers, ready to pass to requests/httpx
```

Common auth failures:
- `401` — missing/invalid headers, expired timestamp, replayed nonce, bad signature
- `403` — banned hotkey (contact ORO team)
- Clock drift: use `timedatectl status` (Linux) or `sntp -sS time.apple.com` (macOS)

## 10. Python SDK — programmatic usage

```bash
pip install oro-sdk                   # public API only
pip install "oro-sdk[bittensor]"      # + wallet support (required for submission)
```

### Submitting programmatically

```python
from oro_sdk import OroClient

client = OroClient(wallet_name="my-wallet", hotkey_name="default")
result = client.submit_agent(agent_file="agent.py", agent_name="my-agent-v1")
print(result.version_id)          # save this UUID
print(result.next_allowed_at)     # when cooldown expires
```

### Checking status

```python
status = client.get_agent_version_status(version_id="...")
print(status.evaluation_status)   # PENDING | EVALUATING | EVALUATED | FAILED
print(status.final_score)
```

### Public client (no wallet needed)

```python
from oro_sdk import PublicOroClient

public = PublicOroClient()
leaderboard = public.get_leaderboard(score_type="qualifying", limit=10)
current_suite = public.get_current_suite()
```

Both sync and async calling patterns are supported. See SDK reference for full API surface.

### TypeScript SDK

```bash
# Requires GitHub Packages auth — add to ~/.npmrc:
# //npm.pkg.github.com/:_authToken=YOUR_PAT (read:packages scope)
npm install @oro-ai/sdk @hey-api/client-fetch
```

## 11. Common errors reference

### Submission rejections (`admission_status: REJECTED`)

| `admission_reason` | Cause | Cooldown impact |
|--------------------|-------|-----------------|
| `INVALID_FILE` | Syntax error, non-UTF-8, bad name, or size >1MB | Reduced (security) or Full (integrity) |
| `COOLDOWN_ACTIVE` | Submitted before 12h window elapsed | — |
| `NOT_REGISTERED_ONCHAIN` | Hotkey not registered on subnet 15 | — |
| `BANNED` | Hotkey banned | — |
| `NO_ACTIVE_SUITE` | No active problem suite at this time | — |

### HTTP errors

| Code | Meaning | Fix |
|------|---------|-----|
| 400 | Validation failure (see `admission_reason`) | Check error message |
| 401 | Auth failure | Check headers, clock sync |
| 403 | Banned hotkey or disallowed model (inference) | Contact ORO / check allowed_models.json |
| 404 | Invalid resource ID | Verify UUID |
| 413 | Agent file >1 MB | Remove unused code |
| 422 | Request schema error | Check API spec |
| 429 | Rate limit (100 req/min per IP) or cooldown | Wait |
| 500 | Transient server error | Retry with backoff |

### Local test runner issues

| Symptom | Cause | Fix |
|---------|-------|-----|
| Score 0 on all problems | Agent crash / malformed output / timeout | Check `logs/sandbox_output_local-test.jsonl` |
| `docker: command not found` | Docker not running | Start Docker Desktop |
| `403` from inference proxy | Model not in allowlist | Check `docker/proxy/allowed_models.json` |
| `connection refused` on search | search-server not ready | `docker compose up -d search-server proxy` first |
| Encoding error on submit | Non-UTF-8 chars in file | `file agent.py`; convert with `iconv -f <enc> -t UTF-8` |

---

## Appendix A — Quick reference cheat sheet

| Thing | Value |
|-------|-------|
| Subnet | 15 (netuid 15) |
| Python version | 3.10+ |
| File size limit | 1 MB |
| File encoding | UTF-8, must pass `ast.parse()` |
| Submission cooldown | 12h per hotkey |
| Request rate limit | 1/min per hotkey |
| Per-problem timeout | 300 s |
| Full-suite timeout | 1800 s default |
| Default workers | 3 |
| Qualifying threshold | 97.5% of previous winner |
| Elimination trigger | Races with 20+ qualifiers |
| Elimination impact | Bottom 50% non-incumbents, attached to `agent_version_id` |
| Grace period | Days 0–2 at 100% emissions |
| Decay | 3%/day from day 3 |
| Emission floor | 50% at day 26+ |
| Reasoning coefficient range | 0.3–1.0 |
| Default model | `deepseek-ai/DeepSeek-V3.2-TEE` |
| Model env var | `SANDBOX_MODEL` |
| Allowlist source | `github.com/ORO-AI/oro/blob/main/docker/proxy/allowed_models.json` |
| Code designation cadence | 12:00 PM PT weekdays |
| Competitor code visibility | All previous period code released at each designation |

## Appendix B — Useful endpoints

| Endpoint | Purpose |
|----------|---------|
| `GET /v1/public/suites/current` | Active problem suite |
| `GET /v1/public/agent-versions/{id}/status` | Your agent's evaluation status |
| `GET /v1/public/top` | Current top agent (emission designee) |
| `GET /v1/public/leaderboard?score_type=qualifying` | Qualifying leaderboard (default) |
| `GET /v1/public/leaderboard?score_type=race` | Race leaderboard |
| `GET /v1/public/races/current` | Active race with qualifiers |
| `GET /v1/public/races/history` | Paginated completed/cancelled races |
| `GET /v1/public/races/{id}` | Race detail with qualifier rankings |

## Appendix C — Pre-submission checklist

```bash
# Syntax
python3 -c "import ast; ast.parse(open('agent.py').read())"

# Size (<1 MB)
ls -la agent.py

# Encoding (UTF-8)
file agent.py

# Forbidden obfuscation modules
grep -n "base64\|binascii\|codecs" agent.py

# Full local run (gate before submit)
docker compose run test --agent-file agent.py

# Fast iteration (no reasoning judge)
docker compose run test --agent-file agent.py --skip-reasoning
```
