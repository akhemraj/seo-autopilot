# AEO / LLM-visibility Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make SEO Autopilot optimise for LLM answer engines (ChatGPT, Perplexity, Gemini, Google AI Overviews) without changing its security model.

**Architecture:** The research agent gains Ubersuggest AI-visibility data; a fifth path-locked specialist (`aeo`) creates comparison/audience pages and citability rewrites; three deterministic bash guards reject AEO anti-patterns before the build; the report gains a visibility trend and an off-site human queue; Slack shows the visibility line.

**Tech Stack:** Bash 3.2-compatible shell, jq, the existing mocked test harness (`test/run.sh`).

**Spec:** `docs/superpowers/specs/2026-09-21-aeo-design.md`

## Global Constraints

- No Bash 4 features (macOS stock 3.2).
- Agents never gain new tools; the research role stays MCP-only, edit roles stay network-less.
- Every guard fails closed and prints a `scope_guard:`/`aeo_guard:` prefixed reason on stderr.
- `tests`: `./test/run.sh` must stay at 0 failures.

---

### Task 1: Wire the `aeo` category through the orchestrator

**Files:**
- Modify: `lib/agents.sh:4`, `:23`, `:75-80`, `:300-309`
- Modify: `commands/agents/schemas/plan.json` (category enum)
- Modify: `bin/run.sh:62`
- Test: `test/test_run.sh` (mock gains `seo-implement-aeo`; new assertion)

**Interfaces:**
- Produces: `AGENT_CATEGORIES=(meta schema a11y content aeo)`; audit `summary.tasks_by_category.aeo`; log line `plan: N task(s) · meta · schema · a11y · content · aeo · deferred`.

- [ ] Add to the `setup_site` mock in `test/test_run.sh` an `elif` for `seo-implement-aeo` returning `{"category":"aeo","changed":[],"skipped":[],"blocked":[],"summary":"none"}`; same in the draft-PR scenario mock. Add assertion in the dry-run block: `assert_contains "$(mock_calls claude)" "seo-implement-aeo" "aeo specialist runs as the fifth category"`.
- [ ] Run `./test/run.sh` — expect the new assertion to FAIL.
- [ ] Implement: `AGENT_CATEGORIES=(meta schema a11y content aeo)`; add `aeo:0` and the jq count; extend `run_planning_agent` counts and log line; update `bin/run.sh` log line; enum in `plan.json`.
- [ ] Run `./test/run.sh` — expect PASS.

### Task 2: Research agent — AI-visibility findings and snapshot log

**Files:**
- Modify: `commands/agents/research.md`, `commands/agents/schemas/research.json`
- Modify: `lib/agents.sh` (`run_research_agent`, `_agent_prompt` for report role)
- Test: `test/test_run.sh`

**Interfaces:**
- Research output may contain `"visibility": {visibility_pct, avg_rank, mentions, by_provider:[{provider,visibility_pct,mentions}], top_competitors:[{brand,visibility_pct}]}` and findings with `kind:"aeo"`, optional `prompt`, `winners`, `format`.
- Produces: `logs/<slug>/visibility.jsonl` (mode 600, one JSON object per run: `{run_date, ...visibility}`) via `record_visibility_snapshot`; `visibility_summary_line` prints `AI visibility: 3.3% (▲0.0) · rank 4.0 · 7 mentions` or nothing.

- [ ] Test: research mock returns `"visibility":{"visibility_pct":3.3,"avg_rank":4,"mentions":7}`; assert `logs/demo/visibility.jsonl` exists with one line and `jq .visibility_pct == 3.3`; assert run log contains `AI visibility: 3.3%`; assert report prompt (mock stdin) contains `TRUSTED VISIBILITY HISTORY`.
- [ ] Run — FAIL.
- [ ] Implement `record_visibility_snapshot` and `visibility_summary_line` in `lib/agents.sh`; call from `run_research_agent`; include last 6 history lines in the report role prompt; extend schema and prompt.
- [ ] Run — PASS.

### Task 3: Deterministic AEO guards

**Files:**
- Modify: `lib/git_ops.sh` (new `aeo_guard`, called at end of `scope_guard`)
- Test: `test/test_git_ops.sh`

**Interfaces:**
- `aeo_guard` uses `$REPO_PATH`, `$BASE_BRANCH`, `$GIT`; returns 1 with `aeo_guard: …` on stderr.

- [ ] Tests (each in its own subshell using `mk_repo`): (a) commit `app/robots.js` adding `disallow: '/'` → scope_guard fails; adding `disallow: '/api/'` → passes. (b) commit adding `<meta name="robots" content="noindex">` to `app/x/a.txt` → fails. (c) modify a file so the only change is `dateModified: "2026-09-21"` → fails; same change plus 6 new body lines → passes.
- [ ] Run — FAIL (function missing).
- [ ] Implement `aeo_guard` with the three checks; call it from the end of `scope_guard`.
- [ ] Run — PASS.

### Task 4: Prompts — planner, aeo specialist, reviewer, report

**Files:**
- Modify: `commands/agents/plan.md`, `implement.md`, `review.md`, `report.md`
- Test: `test/test_run.sh` (assert the implement prompt for `aeo` contains "Comparison" remit text; report prompt contains "Off-site actions")

- [ ] Add assertions; run — FAIL.
- [ ] Write the prompt text per spec §4.2–4.6.
- [ ] Run — PASS.

### Task 5: Slack and console visibility line

**Files:**
- Modify: `bin/run.sh` (append `visibility_summary_line` output to `SUMMARY` and to the no-changes message)
- Test: `test/test_run.sh` (full run: `mock_calls curl` contains `AI visibility: 3.3%`)

- [ ] Assertion; run — FAIL. Implement. Run — PASS.

### Task 6: Profiles, template, docs

**Files:**
- Modify: `templates/profile.template` (commented NOTES example), `README.md`, `docs/how-the-agents-work.md`
- Modify (local, gitignored): `sites/beyond10th.conf`, `sites/edusageai.conf` NOTES
- Test: `./test/run.sh` and `bash -n` on every shell file; `( set -e; source sites/beyond10th.conf )` sources cleanly.

- [ ] Update docs and NOTES; run full suite — PASS.
