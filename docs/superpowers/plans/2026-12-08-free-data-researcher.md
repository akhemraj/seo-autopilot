# Free-Data Researcher Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the Ubersuggest-only research step with plain-code collectors (crawl, Search Console, PageSpeed, a Claude prompt panel) feeding a tool-less research agent, keeping `findings.json` and everything downstream unchanged.

**Architecture:** `lib/collect.sh` runs four independent collectors that each write a fragment under `$AGENT_OUTPUTS/raw/` and a status; `collect_raw_data` merges them into `$AGENT_OUTPUTS/raw-data.json`. A new `research-free` agent role (no tools, `--safe-mode`) turns that into findings. `lib/visibility.sh` computes AI-visibility numbers in code from panel results and records source-tagged snapshots. `RESEARCH_SOURCE=ubersuggest` keeps today's path byte-for-byte.

**Tech Stack:** bash 3.2+/5, jq, curl, openssl, python3 stdlib (`-I`), `claude -p`, the repo's own test harness (`test/lib.sh`, `make_mock`).

**Spec:** `docs/superpowers/specs/2026-12-08-free-data-researcher-design.md`

## Global Constraints

- Branch: fresh from `main` after `feat/aeo` is merged. First commit on it adds the spec and this plan.
- Every external binary is overridable by env var: `CURL=${CURL:-curl}`, `OPENSSL=${OPENSSL:-openssl}`, `PYTHON=${PYTHON:-python3}`, `CLAUDE`, `SLEEP`, `DATE`.
- Python is invoked only as `"$PYTHON" -I "$SEO_AUTOPILOT_HOME/lib/extract_page.py" <args>`; fetched files are passed as path arguments.
- `raw-data.json` and anything handed to an agent contains no raw HTML, no response bodies, no tokens.
- Secrets `GSC_SERVICE_ACCOUNT_FILE`, `PAGESPEED_API_KEY`, the GSC access token and the PageSpeed key never appear on any command line (`curl --config -` via stdin) and never reach an agent's environment.
- Crawl User-Agent: `seo-autopilot (+https://$DOMAIN)`; 10 s timeout per request; one request at a time; max body 2 MB.
- Defaults: `RESEARCH_SOURCE=free`, `BRAND_NAMES=$DOMAIN`, `CRAWL_MAX_PAGES=50`, `PANEL_MAX_PROMPTS=30`.
- GSC scope `https://www.googleapis.com/auth/webmasters.readonly`; windows: 28 days ending 3 days before `SEO_RUN_DATE`, and the 28 days before that.
- PageSpeed: mobile strategy; homepage + top 4 GSC pages by clicks (else first 4 sitemap URLs).
- Panel provider string: `claude`. Snapshot source strings: `claude-panel`, `ubersuggest` (missing source ⇒ `ubersuggest`).
- Research step fails only if **both** `crawl` and `gsc` are not `ok`.
- Run `bash test/run.sh` before every commit; it must end `0 failed`.

## Review Focus

1. **Apex → www redirect** (edusageai.com canonicalises to www): crawl follows the redirect, treats both hosts as internal, and brand matching counts `www.edusageai.com` cited hosts. Test in Task 3 and Task 7.
2. **Sitemap index / foreign-host sitemap entries**: one level of index is followed; URLs on other hosts are ignored, not crawled. Test in Task 3.
3. **Hand-edited `.prompts` file** with CRLF endings, blank lines, `#` comments, a brand-naming line, and more than `PANEL_MAX_PROMPTS` lines. Test in Task 6.
4. **New site with no Search Console rows**: `gsc` status is `ok` with empty arrays and empty signals, not `failed`. Test in Task 4.
5. **Every panel prompt fails** (rate limit, outage): `visibility` is omitted (no 0 % snapshot), the run continues, the summary line says no data. Test in Task 7.

---

## File structure

| File | Responsibility |
|---|---|
| `lib/profile.sh` (modify) | new keys, defaults, validation |
| `lib/extract_page.py` (create) | one HTML page → facts JSON |
| `lib/collect.sh` (create) | collectors, status bookkeeping, merge |
| `lib/visibility.sh` (create) | snapshot log, trend line, `compute_visibility` (moved out of `agents.sh`) |
| `lib/agents.sh` (modify) | `panel` and `research-free` roles, free/ubersuggest branch, env/deny hardening |
| `commands/agents/panel.md`, `schemas/panel.json` (create) | panel agent prompt + schema |
| `commands/agents/research-free.md`, `schemas/research-free.json` (create) | free researcher prompt + schema |
| `commands/agents/report.md` (modify) | provenance + no-panel wording |
| `bin/run.sh`, `bin/add-site.sh`, `templates/*.template` (modify) | source lib files, banner, new prompts |
| `test/test_collect.sh`, `test/test_visibility.sh`, `test/test_extract_page.sh` (create) | unit tests |
| `test/test_profile.sh`, `test/test_run.sh`, `test/test_add_site.sh` (modify) | integration |
| `README.md`, `docs/how-the-agents-work.md`, `.gitignore` (modify) | docs, ignore `sites/*.prompts` |

## Pinned `raw-data.json` layout (all tasks rely on it)

```json
{
  "sources":  [{"name":"crawl|gsc|pagespeed|panel","status":"ok|skipped|failed","detail":"..."}],
  "crawl":    {"site":{"robots_ai":{"GPTBot":"allowed|blocked|unspecified", "...":"..."},
                       "llms_txt":{"present":true,"bytes":0},
                       "sitemap":{"url":"...","count":0,"non_200":["url"]},
                       "duplicate_titles":[["url","url"]],"duplicate_descriptions":[["url"]],
                       "orphans":["url"]},
               "pages":[ /* extract_page.py objects */ ]},
  "gsc":      {"current":{"start":"YYYY-MM-DD","end":"..."},"previous":{...},
               "queries":[{"query":"","clicks":0,"impressions":0,"ctr":0,"position":0,"prev_clicks":0}],
               "pages":[{"page":"","clicks":0,"impressions":0,"ctr":0,"position":0,"prev_clicks":0}],
               "signals":{"striking_distance":[],"low_ctr":[],"declining":[],"cannibalisation":[{"query":"","pages":[]}]}},
  "pagespeed":[{"url":"","score":0,"lcp_ms":0,"inp_ms":null,"cls":0,"field":false,"failing_audits":[""]}],
  "panel":    {"results":[{"provider":"claude","prompt":"","status":"ok|failed",
                           "answer_summary":"","brands_in_order":[""],"cited_hosts":[""]}],
               "dropped_prompts":[""]}
}
```

A section is present only when its collector produced it.

---

### Task 1: Profile keys, secrets isolation, ignore prompts

**Files:**
- Modify: `lib/profile.sh:51-121`, `lib/agents.sh` (`_write_agent_runtime_config`, the `env -u` line in `_invoke_agent`), `.gitignore`, `templates/secrets.template`
- Test: `test/test_profile.sh`, `test/test_run.sh` (`setup_site`)

**Interfaces:**
- Produces: exported `RESEARCH_SOURCE BRAND_NAMES GSC_PROPERTY CRAWL_MAX_PAGES PANEL_MAX_PROMPTS GSC_SERVICE_ACCOUNT_FILE PAGESPEED_API_KEY`.

- [ ] **Step 1: Pin legacy integration tests to Ubersuggest.** In `test/test_run.sh` `setup_site`, add `RESEARCH_SOURCE="ubersuggest"` to the generated `demo.conf` so every existing scenario keeps its current path. Run `bash test/run.sh` → still `0 failed`.
- [ ] **Step 2: Write failing profile tests** in `test/test_profile.sh`:
  - `defaults RESEARCH_SOURCE to free` — `assert_eq "$RESEARCH_SOURCE" "free"`; `BRAND_NAMES` = `demo.com`; `CRAWL_MAX_PAGES` = `50`; `PANEL_MAX_PROMPTS` = `30`.
  - `UBERSUGGEST_TARGET optional in free mode` — conf without it loads.
  - `UBERSUGGEST_TARGET required in ubersuggest mode` — `RESEARCH_SOURCE="ubersuggest"` without it fails with `missing required: UBERSUGGEST_TARGET`.
  - `rejects unknown RESEARCH_SOURCE` — `"semrush"` fails.
  - `rejects non-integer CRAWL_MAX_PAGES` — `"lots"` fails.
  - `reads GSC/PageSpeed secrets` — secrets file with both keys populates them; a second profile without them gets empty values (no cross-profile leak).
- [ ] **Step 3: Run** `bash test/run.sh` → the new assertions FAIL.
- [ ] **Step 4: Implement in `lib/profile.sh`:** reset the five conf keys and two secret keys with the others; add them to the `_load_assignments` key lists; apply the Global Constraints defaults; require `UBERSUGGEST_TARGET` only when `RESEARCH_SOURCE == ubersuggest`; validate `RESEARCH_SOURCE ∈ {free, ubersuggest}` and both counts as non-negative integers; export all seven.
- [ ] **Step 5: Write failing agent-isolation tests** in `test/test_run.sh`: with `PAGESPEED_API_KEY="psk"` and `GSC_SERVICE_ACCOUNT_FILE="$keydir/sa.json"` in `demo.secrets`, the claude mock touches `agent-secret-leak` if either is set in its env (extend the existing leak lines); assert the file is absent. Assert `agent-settings.json` deny list contains `Read(/$keydir/**)` (one leading slash added by the `//` absolute form — match the existing `"Read(/" + $home + "/sites/**)"` style).
- [ ] **Step 6: Implement:** add `-u PAGESPEED_API_KEY -u GSC_SERVICE_ACCOUNT_FILE` to the `env` call in `_invoke_agent`; in `_write_agent_runtime_config` pass `--arg keydir "$(dirname "$GSC_SERVICE_ACCOUNT_FILE")"` and append the deny rule only when the variable is non-empty. Add commented `GSC_SERVICE_ACCOUNT_FILE=""` and `PAGESPEED_API_KEY=""` lines to `templates/secrets.template`. Add `sites/*.prompts` to `.gitignore`.
- [ ] **Step 7: Run** `bash test/run.sh` → `0 failed`.
- [ ] **Step 8: Commit** `feat(profile): research source, brand names, GSC/PageSpeed secrets kept from agents`.

### Task 2: Page extractor

**Files:**
- Create: `lib/extract_page.py`
- Test: `test/test_extract_page.sh`, fixtures written inline by the test

**Interfaces:**
- Produces: `python3 -I lib/extract_page.py <body_file> <final_url> <headers_file> <status> <redirects>` → one JSON object on stdout:
  `{url, status, redirects, content_type, title, title_len, description, description_len, canonical, meta_robots, x_robots_tag, h1:[..], h2:[..≤10], jsonld_types:[..], jsonld_invalid:int, word_count, internal_links:[absolute urls, deduped], images_missing_alt:int, lang, has_og:bool, last_modified}`. Non-HTML content type ⇒ same object with text fields `null` and empty lists. Exit 0 always for a readable file; exit 2 on unreadable input.

- [ ] **Step 1: Write failing tests** (`assert_eq` on `jq -r` of the output) using a fixture page containing: title "Hello", meta description, canonical, `<meta name="robots" content="noindex">`, two H1s, a valid JSON-LD `@graph` with `Organization` + `WebSite`, one broken JSON-LD block, three links (`/a`, `https://www.demo.com/b`, `https://other.com/c`), one `<img>` without alt, `lang="en"`. Final URL `https://www.demo.com/`, internal hosts = `demo.com` and `www.demo.com`.
  - `title_len` = `5`; `h1|length` = `2`; `jsonld_types` = `["Organization","WebSite"]`; `jsonld_invalid` = `1`; `internal_links` = `["https://www.demo.com/a","https://www.demo.com/b"]`; `images_missing_alt` = `1`; `meta_robots` = `noindex`.
  - `x_robots_tag` read from a headers file line `X-Robots-Tag: noai`.
  - `non-HTML content type yields empty facts` — headers `Content-Type: application/pdf` ⇒ `.title == null` and `.word_count == 0`.
- [ ] **Step 2: Run** `bash test/run.sh` → FAIL (file missing).
- [ ] **Step 3: Implement** with `html.parser.HTMLParser` and `json`, `urllib.parse` only. Internal = same registrable host ignoring a leading `www.`. Word count = whitespace tokens of visible text outside `script/style/noscript`.
- [ ] **Step 4: Run** → `0 failed`.
- [ ] **Step 5: Commit** `feat(collect): stdlib page fact extractor`.

### Task 3: Collector framework + crawl

**Files:**
- Create: `lib/collect.sh`
- Test: `test/test_collect.sh`

**Interfaces:**
- Consumes: `extract_page.py` (Task 2).
- Produces:
  - `collect_raw_data <out_json>` — runs `collect_crawl collect_gsc collect_pagespeed collect_panel` in that order, each as `collect_<name> "$AGENT_OUTPUTS/raw/<name>.json"` (later collectors may read earlier fragments by that path); merges fragments as `{sources:[...], <name>: fragment}`; returns 1 iff neither `crawl` nor `gsc` is `ok`.
  - Collector contract: return `0` = ok, `3` = skipped, anything else = failed; the last line the collector writes to stderr becomes `detail`. Each status is logged via `log_info`/`log_skip`/`log_warn`.
  - `_collect_fetch <url> <body_file> <headers_file>` → prints `status final_url num_redirects content_type` (curl `-w`), honours UA/timeout/2 MB cap.
  - `collect_crawl <fragment>` — writes the `crawl` section.
  - Later collectors (Tasks 4–6) are added to the same file; until then they are stubs returning 3.

- [ ] **Step 1: Write failing tests** with a `curl` mock that serves fixtures by URL from `$FIXTURES/<host><path>` (headers + body, mock writes `-D`/`-o` targets and prints the `-w` line):
  - `apex redirects to www and both count as internal` — `https://demo.com/` 301 → `https://www.demo.com/`; `pages[0].url` is the www URL; links on `www` are not orphans.
  - `follows one level of sitemap index` — robots names `/sitemap-index.xml` → two child sitemaps → 3 URLs crawled.
  - `ignores sitemap URLs on other hosts` — `https://other.com/x` in sitemap ⇒ never requested (`mock_calls curl` lacks it).
  - `caps at CRAWL_MAX_PAGES` — 5 URLs, `CRAWL_MAX_PAGES=2` ⇒ `pages|length == 2`, homepage first.
  - `records robots rules for AI crawlers` — `User-agent: GPTBot\nDisallow: /` ⇒ `robots_ai.GPTBot == "blocked"`, `ClaudeBot == "unspecified"`.
  - `skips non-HTML pages` — a PDF URL produces a page entry with `content_type` pdf and no extraction failure.
  - `flags duplicate titles, non-200 sitemap URLs and orphans` — exact arrays.
  - `crawl fails when homepage unreachable` — curl mock exits 6 ⇒ status `failed`.
  - `merge: run fails only when crawl and gsc both not ok` — stub crawl failed + gsc skipped ⇒ `collect_raw_data` returns 1; crawl ok + rest skipped ⇒ returns 0 and `sources` has four entries.
  - `raw-data contains no HTML` — `grep -c '<html' raw-data.json` = `0`.
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement** per the interfaces. Sitemap parsing: extract `<loc>` values with `grep -o`/`sed` (XML is regular enough here); robots parsing: group-based, case-insensitive user-agent match, `Disallow: /` ⇒ blocked. AI crawlers: `GPTBot ClaudeBot PerplexityBot Google-Extended CCBot`. Orphans = sitemap URLs never present in any crawled page's `internal_links` (homepage excluded). Work files go in `$AGENT_OUTPUTS/raw/tmp/` and are deleted after extraction.
- [ ] **Step 4: Run** → `0 failed`.
- [ ] **Step 5: Commit** `feat(collect): collector framework and site crawl`.

### Task 4: Search Console collector

**Files:**
- Modify: `lib/collect.sh`
- Test: `test/test_collect.sh`

**Interfaces:**
- Produces: `_gsc_access_token` (stdout token; key file read via `jq -r .client_email/.private_key`; JWT signed with `"$OPENSSL" dgst -sha256 -sign <(…)`), `_date_minus <yyyy-mm-dd> <days>` (BSD `date -j -v` with GNU `date -d` fallback), `collect_gsc <fragment>`, constants block `GSC_STRIKING_MIN_POS=4 GSC_STRIKING_MAX_POS=20 GSC_DECLINE_PCT=30` and an expected-CTR-by-position table, all in one place at the top of the GSC section.

- [ ] **Step 1: Write failing tests** (real `openssl` with a key generated by `openssl genrsa 2048` in the test; `curl` mock answers the token endpoint and the `searchAnalytics/query` endpoint from fixtures keyed by the request body's `dimensions` and `startDate`):
  - `skipped without GSC_PROPERTY or key file` — status `skipped`, curl never called.
  - `token never on argv` — `mock_calls curl` lacks `Bearer` and the token value; `mock_stdin curl` contains `Authorization: Bearer`.
  - `JWT claims` — decode the `assertion` captured from the token request: `scope` and `aud` exact strings, `exp - iat == 3600`.
  - `date windows` — `SEO_RUN_DATE=2026-12-08` ⇒ current `2026-11-08..2026-12-05`, previous `2026-10-11..2026-11-07`.
  - `property is URL-encoded` — `sc-domain:demo.com` ⇒ path contains `sc-domain%3Ademo.com`.
  - `signals` — fixture rows produce exactly one striking-distance query, one low-CTR query, one declining page, one cannibalised query with 2 pages.
  - `no rows is ok, not failed` *(Review Focus 4)* — empty `rows` ⇒ status `ok`, `queries == []`, every signal `[]`.
  - `token error ⇒ failed with readable detail` — 401 from token endpoint ⇒ status `failed`, detail mentions `token`.
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement** per interfaces. Requests: queries (`dimensions:["query"]`, rowLimit 100), pages (`["page"]`, 50), query×page (`["query","page"]`, 200), each for both windows; join previous-window clicks by key. Retry 429/5xx up to 3× with `"${SLEEP:-sleep}" $((attempt*5))`.
- [ ] **Step 4: Run** → `0 failed`.
- [ ] **Step 5: Commit** `feat(collect): Search Console queries, pages and signals`.

### Task 5: PageSpeed collector

**Files:**
- Modify: `lib/collect.sh`
- Test: `test/test_collect.sh`

**Interfaces:**
- Consumes: `$AGENT_OUTPUTS/raw/gsc.json` and `raw/crawl.json` if present (for URL choice).
- Produces: `collect_pagespeed <fragment>`.

- [ ] **Step 1: Write failing tests:**
  - `uses top GSC pages when present` — requested URLs = homepage + 4 highest-click GSC pages.
  - `falls back to sitemap order` — no gsc fragment ⇒ homepage + first 4 crawled URLs.
  - `key never on argv` — with `PAGESPEED_API_KEY=psk`, `mock_calls curl` lacks `psk`, `mock_stdin curl` contains `key=psk`.
  - `prefers field data` — fixture with `loadingExperience.metrics` ⇒ `field == true`, `lcp_ms` from field; without ⇒ lab values, `field == false`.
  - `429 retried then partial ok` — first URL 429 ×3 ⇒ omitted; others present; status `ok` with detail `1 of 5 URLs failed`.
  - `all fail ⇒ failed`.
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement.** Endpoint `https://www.googleapis.com/pagespeedonline/v5/runPagespeed?url=<enc>&strategy=mobile[&key=…]`, passed as `url = "…"` through `--config -`. Keep score ×100, LCP/INP ms, CLS, and the titles of the 5 lowest-scoring audits with score < 0.9.
- [ ] **Step 4: Run** → `0 failed`.
- [ ] **Step 5: Commit** `feat(collect): PageSpeed Insights (mobile)`.

### Task 6: Panel agent and collector

**Files:**
- Create: `commands/agents/panel.md`, `commands/agents/schemas/panel.json`
- Modify: `lib/agents.sh` (`_agent_prompt`, `_invoke_agent`), `lib/collect.sh`
- Test: `test/test_collect.sh`, `test/test_run.sh`

**Interfaces:**
- Produces:
  - Role `panel`: `PANEL_QUESTION="…" _invoke_agent panel WebSearch <out_json> <index>` ⇒ agent name `seo-panel-<index>`; schema `{"answer_summary": string ≤600, "brands_in_order": [string], "cited_urls": [string]}`, all required, `additionalProperties:false`.
  - `_panel_prompts` → stdout: cleaned prompt lines (CR stripped, trimmed, blanks and `#` lines removed, brand-naming lines removed, first `PANEL_MAX_PROMPTS` kept); writes dropped brand lines to `$AGENT_OUTPUTS/raw/panel-dropped.txt`.
  - `collect_panel <fragment>` — writes the `panel` section; `skipped` if no `sites/$SLUG.prompts`; `failed` if every prompt failed; else `ok` with detail `n/N answered`.
- `panel.md` content (exact intent): you are answering a user's question as a helpful assistant would; use web search; give a concise answer; then list every product, company or service you recommended in the order you recommended them, and the URLs you relied on. Nothing about SEO, the operator, or any brand.

- [ ] **Step 1: Write failing tests:**
  - `panel prompt carries no run config` — the prompt file captured by the claude mock for `seo-panel-*` contains the question and lacks `DOMAIN=`, `NOTES=`, `TRUSTED RUN CONFIG`, and every `BRAND_NAMES` entry.
  - `panel may search, nothing else` — panel invocation args contain `--tools WebSearch`, `--allowedTools WebSearch`, `--safe-mode`, `--strict-mcp-config`, and the `--disallowedTools` value lacks `WebSearch`; every other role's `--disallowedTools` still contains `WebSearch`.
  - `prompt file hygiene` *(Review Focus 3)* — a CRLF file with blanks, comments, `Is EduSageAI good?` (with `BRAND_NAMES="EduSageAI|edusageai.com"`), and 35 questions with `PANEL_MAX_PROMPTS=30` ⇒ 30 prompts asked, brand line in `dropped_prompts`, no `\r` in any prompt.
  - `cited urls become hosts` — `https://www.a.com/x?y` ⇒ `cited_hosts == ["www.a.com"]`.
  - `one failed prompt recorded, others kept` — mock fails prompt 2 ⇒ result 2 `status == "failed"`, collector `ok`, detail `2/3 answered`.
  - `skipped without prompts file`.
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement.** In `_agent_prompt`, for role `panel` emit only the template plus `\n\nQUESTION: $PANEL_QUESTION\n` and return. In `_invoke_agent`, compute the disallow list per role (`panel` drops `WebSearch`), add `--allowedTools WebSearch` for `panel`. Prompts run sequentially; progress via `log_info "panel $i/$n"`.
- [ ] **Step 4: Run** → `0 failed`.
- [ ] **Step 5: Commit** `feat(collect): Claude prompt panel for AI visibility`.

### Task 7: Visibility in code, source-aware history

**Files:**
- Create: `lib/visibility.sh` (move `_visibility_log`, `record_visibility_snapshot`, `visibility_summary_line` from `lib/agents.sh:88-123`)
- Modify: `lib/agents.sh` (report history block), `bin/run.sh` (source the new file)
- Test: `test/test_visibility.sh`

**Interfaces:**
- Produces:
  - `compute_visibility <raw_data_json>` → stdout the `visibility` object (`visibility_pct`, `avg_rank`, `mentions`, `by_provider`, `top_competitors`) or nothing when zero `ok` panel results.
  - `record_visibility_snapshot <findings_json> <source>` — line gains `"source"`.
  - `visibility_summary_line` — compares only with the previous snapshot of the last line's source.
  - `visibility_history_for_report <source>` — last 6 lines of that source (missing source ⇒ `ubersuggest`).

- [ ] **Step 1: Write failing tests** with a raw-data fixture of 4 ok + 1 failed panel results, `BRAND_NAMES="EduSageAI|edusageai.com"`:
  - brand named 2nd in one answer, cited only as host `www.edusageai.com` in another *(Review Focus 1)*, absent in two ⇒ `mentions == 2`, `visibility_pct == 50`, `avg_rank` = mean of ranks where it appears in `brands_in_order` (host-only mention has no rank ⇒ `avg_rank == 2`).
  - matching is case-insensitive (`edusageai` in summary counts).
  - `top_competitors` — `CoGrader` in 3 of 4 ⇒ `{"brand":"CoGrader","visibility_pct":75}` first; brand itself never listed; at most 10.
  - `by_provider == [{"provider":"claude","visibility_pct":50,"mentions":2}]`.
  - `all prompts failed ⇒ no visibility` *(Review Focus 5)* — output empty.
  - `trend ignores other sources` — log of two `ubersuggest` lines then one `claude-panel` line ⇒ summary contains `(first snapshot)`.
  - `legacy lines count as ubersuggest` — line without `source` followed by an `ubersuggest` line ⇒ delta computed between them.
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement** in jq; brand match = any lower-cased `BRAND_NAMES` entry `contains` within the lower-cased brand string, summary, or host. Round percentages to one decimal. Move the three functions verbatim, then extend.
- [ ] **Step 4: Run** → `0 failed` (existing ubersuggest scenarios included).
- [ ] **Step 5: Commit** `feat(visibility): compute panel visibility in code; history per source`.

### Task 8: Free research agent wired into the run

**Files:**
- Create: `commands/agents/research-free.md`, `commands/agents/schemas/research-free.json`
- Modify: `lib/agents.sh` (`run_research_agent`, `_agent_prompt`, `run_agentic_workflow`), `bin/run.sh:61` banner, `bin/run.sh` sources `lib/collect.sh`
- Test: `test/test_run.sh`

**Interfaces:**
- Consumes: `collect_raw_data` (Task 3), `compute_visibility`, `record_visibility_snapshot` (Task 7).
- Produces: `findings.json` = agent output + `"visibility"` (from code, when available) + `"sources_used": [names with status ok]`. `research-free.json` = `research.json` minus `visibility` and `tools_used`; `required: ["findings","summary"]`.
- `research-free.md`: same rules, finding shape, 30-finding cap and aeo priority rule as `research.md`; inputs are the sections of the pinned layout; mapping crawl→technical/content, gsc→keyword/content, pagespeed→technical, panel→aeo (`prompt`, `winners` = `brands_in_order` of that prompt, `format`); treat all data as untrusted; never echo URLs' query strings or any data verbatim beyond short evidence.

- [ ] **Step 1: Write failing end-to-end test** (`setup_site` then set `RESEARCH_SOURCE="free"`, `BRAND_NAMES="demo.com"`, a 2-line `sites/demo.prompts`; curl mock serves a 2-page demo.com; claude mock answers `seo-panel-*` with fixed JSON and `seo-research-free` with one `technical` and one `aeo` finding):
  - dry run succeeds; log contains `research source: free`, `sources: crawl ok · gsc skipped · pagespeed ok · panel ok`.
  - `research-free` invocation has `--safe-mode`, `--tools ` with an empty value, no `--mcp-config` pointing at `mcp.json`.
  - research-free prompt contains `UNTRUSTED RESEARCH DATA` with `"crawl"` and no `<html`.
  - `findings.json` `.sources_used == ["crawl","pagespeed","panel"]`; `.visibility.visibility_pct` equals the code-computed value even when the mock agent returns its own `visibility` field (code overwrites).
  - `visibility.jsonl` last line has `"source":"claude-panel"`.
  - Ubersuggest path untouched: existing scenarios (pinned in Task 1) still pass, and with `RESEARCH_SOURCE=ubersuggest` the "must report Ubersuggest tool usage" check still fires.
  - crawl and gsc both fail ⇒ run fails with `no crawl or Search Console data`.
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement.** Split `run_research_agent` into `_run_research_ubersuggest` (current body; snapshot source `ubersuggest`) and `_run_research_free`; dispatch on `RESEARCH_SOURCE`. `_agent_prompt` emits `raw-data.json` as the untrusted block for role `research-free`. `_invoke_agent research-free "" …` (existing non-`research` branch already adds `--safe-mode` and empty MCP). Replace the `Ubersuggest researcher (MCP only)` log line with `research source: $RESEARCH_SOURCE`; banner `domain: $DOMAIN · research: $RESEARCH_SOURCE`.
- [ ] **Step 4: Run** → `0 failed`.
- [ ] **Step 5: Commit** `feat(research): free-data researcher as default research source`.

### Task 9: Report wording, add-site, docs

**Files:**
- Modify: `commands/agents/report.md`, `bin/add-site.sh`, `templates/profile.template`, `README.md`, `docs/how-the-agents-work.md`
- Test: `test/test_add_site.sh`

- [ ] **Step 1: Write failing add-site tests:** `AS_RESEARCH_SOURCE`, `AS_BRAND_NAMES`, `AS_GSC_PROPERTY` land quoted in the conf; with defaults the conf has `RESEARCH_SOURCE="free"` and no prompt for Ubersuggest target; `sites/<slug>.prompts` is created with only `#` comment lines (an example, not live questions) and is not overwritten if present; `UBERSUGGEST_TARGET` asked only when source is `ubersuggest`.
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement** add-site and template changes (escape new values with `_shq`, validate source ∈ {free, ubersuggest}).
- [ ] **Step 4: Update `report.md`:** section 3 fallback sentence → "If no history exists, say that no AI-visibility panel is configured for this site (no prompts file) or, for Ubersuggest, no brand is configured." Section 8 → "Data provenance — the data sources that supplied the evidence: `sources_used` (free mode) or the Ubersuggest tools in `tools_used`. Note that panel visibility is measured on Claude only, asked once per prompt per week, so single-week changes are noisy."
- [ ] **Step 5: Update docs:** README setup section (service account, restricted Search Console user, PageSpeed key, `.prompts` file, `BRAND_NAMES`, switching back to Ubersuggest); in `docs/how-the-agents-work.md` replace the researcher box and the "one that talks to the internet" text with: collectors (code, network) → researcher (no tools) and the panel agent (WebSearch only, sees one question).
- [ ] **Step 6: Run** `bash test/run.sh` → `0 failed`.
- [ ] **Step 7: Live smoke (manual, owner present):** `bin/run.sh edusageai --dry-run`; confirm log shows all four sources, `logs/edusageai/visibility.jsonl` gains a `claude-panel` line, and `findings.json` has aeo findings for absent prompts.
- [ ] **Step 8: Commit** `docs: free-data research setup; report provenance`.
