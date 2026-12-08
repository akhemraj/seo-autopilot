# Free-data researcher — design

*2026-12-08 · status: draft, awaiting approval · build on a fresh branch from `main` after `feat/aeo` merges*

## Intent

seo-autopilot's research step today depends entirely on Ubersuggest (an MCP
server, paid account). Access has lapsed, and the owner does not want the weekly
runs for beyond10th.com and edusageai.com to depend on a third-party SEO tool.
The research step should instead run on **free data the owner controls**, and
everything downstream (planner, five specialists, report, review, gates, PR)
should keep working unchanged.

## Goals

- A weekly run completes with no Ubersuggest account.
- Findings cover the same four kinds the planner already understands:
  `technical`, `keyword`, `content`, `aeo`.
- AI-visibility tracking continues, measured by the pipeline itself.
- The security model gets **stronger, not weaker**: the agent that reads outside
  data has no tools at all.
- Ubersuggest stays usable as an option if access returns.

## Non-goals

- Search volume or difficulty for keywords the site does not rank for yet.
- Backlink analysis.
- Measuring engines other than Claude in this version (ChatGPT, Perplexity,
  Gemini). The design leaves a slot for them; nothing is built for them now.
- Comparing new visibility numbers with the old Ubersuggest history.

## Anti-goals (failure even if it "works")

- Raw HTML, page text, or Search Console rows reaching any agent that can edit
  files or reach the network beyond its one job.
- Visibility numbers computed by a model rather than by code.
- One unconfigured or failing data source aborting the whole run.
- New paid accounts, or keys for services outside Google Search Console /
  PageSpeed (both free, same Google Cloud project).
- Credentials (the Google service-account key) readable by any agent.

## Constraints

- Pure bash + jq, matching the rest of the repo; `curl`, `openssl` and
  `python3` (stdlib only) are already on the machine.
- Every agent stays a fresh `claude -p` with a JSON schema; output shape of
  `findings.json` stays compatible with `plan.md`.
- Runs headless under launchd with the claude.ai subscription credential; no
  Anthropic API key exists, so the AI panel must run through `claude -p`.
- Site config (`sites/*.conf`, `*.secrets`) is gitignored and local.
- Tests use the existing mock harness (`test/lib.sh`, `make_mock`); every
  external binary is overridable by env var (`CURL`, `CLAUDE`, `PYTHON`).

## Approaches considered

1. **Code collectors → tool-less research agent** *(chosen)*. Plain scripts
   fetch all data and write one `raw-data.json`; the research agent receives it
   as an untrusted block and has no tools. Safest; visibility math is in code;
   each collector fails independently. Cost: the crawler is new code.
2. **Local MCP server of free-data tools, agent picks calls.** Closest to today's
   shape, but adds a server to maintain, makes runs less repeatable, and puts
   raw web content back in front of an agent.
3. **Run the `geo-audit` skill as researcher.** Least code, but needs Bash and
   web in one process (breaks the separation) and doesn't emit `findings.json`.
   Rejected.

AI-visibility engines: owner chose **Claude only, via the existing
subscription**, with a slot to add Perplexity/OpenAI later.

## Design

### Run flow (research step only; everything after is unchanged)

```
run.sh
 └ run_research_agent
    ├ RESEARCH_SOURCE=ubersuggest → today's path, untouched
    └ RESEARCH_SOURCE=free (default)
        1. collect_raw_data          lib/collect.sh — plain code, network, no model
             ├ collect_crawl         sitemap + pages → per-page facts
             ├ collect_gsc           Search Console API (skipped if unconfigured)
             ├ collect_pagespeed     PageSpeed Insights API
             └ collect_panel         per prompt: one locked-down claude -p (WebSearch only)
           → $AGENT_OUTPUTS/raw-data.json   (+ .sources status per collector)
        2. compute_visibility        code turns panel results into the `visibility` object
        3. research agent            no tools, --safe-mode; reads raw-data.json
           → findings.json (same shape as today)
        4. code writes .visibility and .sources_used into findings.json
        5. record_visibility_snapshot (now tagged with source)
```

### New file: `lib/collect.sh`

Each collector writes its own section of `raw-data.json` and a status entry
`{"name":..., "status":"ok|skipped|failed", "detail":"..."}`. A collector
failing logs a warning and continues. **The step fails only if both `crawl`
and `gsc` produced nothing** (no basis for classical findings).

All fetched content is size-capped and reduced to facts by code before it is
written; `raw-data.json` holds no raw HTML.

#### `collect_crawl`
- Fetch `https://$DOMAIN/robots.txt`, `/llms.txt`, and the sitemap(s) named in
  robots.txt (fallback `/sitemap.xml`; follow one level of sitemap index).
- Crawl up to `CRAWL_MAX_PAGES` (default 50) URLs from the sitemap, homepage
  first, 1 request at a time, 10 s timeout, identifying User-Agent
  `seo-autopilot (+https://$DOMAIN)`.
- Per page, a stdlib-only Python extractor (`lib/extract_page.py`, run with
  `python3 -I`) records: final URL, status, redirect chain length, `<title>`
  and length, meta description and length, canonical, meta robots,
  `X-Robots-Tag`, H1 count and text, H2 list (first 10), JSON-LD `@type`s and
  whether each parses, word count, internal links out, images missing `alt`,
  `lang`, Open Graph presence, last-modified date if shown.
- Site-level: robots.txt rules for AI crawlers (GPTBot, ClaudeBot,
  PerplexityBot, Google-Extended, CCBot), llms.txt present/valid,
  sitemap URLs returning non-200, pages in sitemap with no internal links in
  (orphans), duplicate titles/descriptions.

#### `collect_gsc`
- Skipped (status `skipped`) unless `GSC_PROPERTY` (conf) and
  `GSC_SERVICE_ACCOUNT_FILE` (secrets) are set.
- Auth: service-account JWT signed with `openssl dgst -sha256 -sign`,
  exchanged at Google's token endpoint for a read-only token
  (`webmasters.readonly`). The token is held in a shell variable and passed to
  curl through `--config -` (stdin), never on the command line.
- Queries (Search Analytics, last 28 days ending 3 days ago, and the 28 days
  before that): top 100 queries and top 50 pages by impressions, with clicks,
  CTR, position; top 200 query×page rows.
- Code pre-computes the signals the agent will reason about:
  *striking distance* (position 4–20, impressions above the site median),
  *low CTR* (CTR well below what its position typically earns),
  *declining* (clicks down >30 % period-on-period),
  *cannibalisation* (one query, ≥2 pages with impressions).

#### `collect_pagespeed`
- PageSpeed Insights API, mobile strategy, for the homepage and the top 4 GSC
  pages by clicks (or the first 4 sitemap URLs without GSC). Optional
  `PAGESPEED_API_KEY` in secrets, recommended (free, created in the same
  Google Cloud project as the Search Console service account). Without one the
  shared anonymous quota often returns 429, so the collector retries with
  backoff and is best-effort either way.
- Keep: performance score, LCP, INP, CLS (field data when present, lab
  otherwise), and the titles of the top 5 failing audits.

#### `collect_panel` (AI visibility, Claude only)
- Prompts come from `sites/<slug>.prompts`: one question per line, `#`
  comments allowed, at most `PANEL_MAX_PROMPTS` (default 30). Missing file →
  `skipped`. Drafts for both sites already exist (written 2026-12-08: the 15
  prompts Ubersuggest tracked per site, plus 5–7 from the NOTES priority
  intents; the owner reviews them before merge).
- **A prompt containing any `BRAND_NAMES` entry is dropped** with a warning:
  the brand is always "found" in such answers, which would inflate the score.
  Brand-vs-competitor pages still come from findings on the unbranded prompts.
- For each prompt, one new agent role **`panel`**:
  `claude -p --safe-mode --tools WebSearch` with no file tools, no MCP, the
  same sandboxed settings as the other agents, and schema
  `commands/agents/schemas/panel.json`:
  `{"answer_summary": str (≤600 chars), "brands_in_order": [str], "cited_urls": [str]}`.
  Its prompt (`commands/agents/panel.md`) tells it to answer the question as a
  normal user-facing assistant would, using web search, and then list the
  brands/products it recommended in the order it recommended them.
  It is **not** told which brand is being measured (avoids bias).
- Verified 2026-12-08: a headless `claude -p --safe-mode --tools WebSearch
  --allowedTools WebSearch --setting-sources "" --strict-mcp-config` run on the
  subscription credential performs web searches and returns ranked brands with
  no permission denials. `_invoke_agent` must lift the WebSearch disallow for
  the `panel` role only.
- Prompts run sequentially (subscription rate limits); a failed prompt is
  recorded as failed and excluded from the denominator. Expect about 1–2
  minutes per prompt, so roughly 20–40 minutes per site per week; the run's
  progress ticker should show `panel n/N`.
- Provider is recorded as `"claude"`. Adding Perplexity/OpenAI later means a
  second implementation of the same per-prompt function writing the same
  per-prompt record with a different `provider`; nothing else changes.

### Visibility computed in code: `compute_visibility`

Brand matching uses `BRAND_NAMES` from the conf: a `|`-separated list, case
insensitive, e.g. `EduSageAI|edusageai.com`. A prompt "mentions" the brand if
any name appears in `brands_in_order`, `answer_summary`, or the host of any
`cited_urls` entry.

- `visibility_pct` = prompts mentioning the brand ÷ prompts answered × 100
- `avg_rank` = mean 1-based position of the brand in `brands_in_order` over
  prompts that mention it; `null` if none
- `mentions` = count of prompts mentioning the brand
- `by_provider` = the same three figures per provider (just `claude` for now)
- `top_competitors` = other entries of `brands_in_order` across all prompts,
  counted, top 10, as `visibility_pct` of answered prompts
- Per-prompt results (prompt, mentioned, rank, brands, cited hosts) are kept in
  `raw-data.json` so the agent can write `aeo` findings for prompts where the
  brand is absent.

`findings.json.visibility` is overwritten with this object after the agent
returns, so the agent cannot alter the numbers.

### Research agent in free mode

- New prompt `commands/agents/research-free.md`; same output contract as today
  minus `tools_used`. It receives `raw-data.json` in an
  `UNTRUSTED RESEARCH DATA` block and the usual trusted run config.
- Invoked with `--safe-mode`, `--tools ""`, empty MCP config — the same
  lock-down the planner gets, minus even read access.
- New schema `commands/agents/schemas/research-free.json`: today's schema with
  `tools_used` removed and `visibility` removed (code writes it).
- It maps signals to findings: crawl → `technical`/`content`; GSC → `keyword`
  and `content`; PageSpeed → `technical`; panel → `aeo` with `prompt`,
  `winners`, `format` exactly as today (priority `high` when ≥3 competitors
  appear and the brand is absent). Limit 30 findings, as today.
- After it returns, code adds `sources_used` (collectors with status `ok`).
  `run_research_agent`'s "must have used an Ubersuggest tool" check becomes
  "must have at least one source" in free mode; the Ubersuggest check stays for
  `RESEARCH_SOURCE=ubersuggest`.

### Visibility history

- Snapshots gain `"source": "claude-panel"` (Ubersuggest snapshots written from
  now on get `"source": "ubersuggest"`; old lines without a source are treated
  as `ubersuggest`).
- `visibility_summary_line` compares only with the previous snapshot **of the
  same source**, so the first free run reads "(first snapshot)" instead of a
  fake drop.
- The report agent's history block passes only same-source snapshots.

### Configuration

`sites/<slug>.conf` (all optional except where noted):

| Key | Default | Notes |
|---|---|---|
| `RESEARCH_SOURCE` | `free` | `free` or `ubersuggest` |
| `BRAND_NAMES` | `$DOMAIN` | required in practice for the panel |
| `GSC_PROPERTY` | — | e.g. `sc-domain:edusageai.com` |
| `CRAWL_MAX_PAGES` | `50` | |
| `PANEL_MAX_PROMPTS` | `30` | |
| `UBERSUGGEST_TARGET` | — | now required only when source is `ubersuggest` |

`sites/<slug>.secrets` adds optional `GSC_SERVICE_ACCOUNT_FILE` (absolute
path, file chmod 600) and `PAGESPEED_API_KEY`. The key file's directory is
added to every agent's `Read` deny list; both vars are unset in the agent
environment alongside `GH_TOKEN`.

`sites/<slug>.prompts` is new and gitignored like the conf.

### Other touched files

- `lib/profile.sh` — new keys, defaults, conditional `UBERSUGGEST_TARGET`.
- `lib/agents.sh` — branch in `run_research_agent`; `panel` role in
  `_invoke_agent` (tools `WebSearch`, not in the disallow list for that role
  only); source-aware visibility functions; deny-list entry.
- `bin/run.sh` — banner line shows the research source.
- `bin/add-site.sh` — asks for source, brand names, GSC property; writes an
  example `.prompts` file seeded from the NOTES-style priority intents.
- `commands/agents/report.md` — "Data provenance" lists `sources_used`;
  the "no Ubersuggest brand" sentence becomes "no prompt panel configured".
- `README.md`, `docs/how-the-agents-work.md` — the relay diagram's first box.
- `.gitignore` — `sites/*.prompts`.
- Tests: `test/test_collect.sh` (each collector with mocked `curl`/`claude`,
  including failure and skip paths), visibility math, source-aware trend line,
  profile defaults, and a `test_run.sh` case for a full free-mode run.

### Setup the owner does once (documented in README)

1. Google Cloud: create a project, enable the Search Console API, create a
   service account, download its JSON key to e.g. `~/.config/seo-autopilot/`.
2. In Search Console, add the service account's email as a **restricted** user
   on each property.
3. Fill `GSC_PROPERTY`, `BRAND_NAMES`, and the `.prompts` file for each site.

## Decisions made by Claude (owner may override)

- Crawl extraction uses stdlib Python rather than bash/grep, because parsing
  HTML with regex is fragile; it is invoked with `python3 -I` and takes the
  fetched file path as an argument.
- Each panel prompt is asked once per run; LLM answers vary, so the weekly
  number is noisy and the report should describe trends over several weeks.
- The panel agent is not told which brand is measured.
- `PAGESPEED_API_KEY` is allowed and recommended; it is unset in the agent
  environment like the GSC variables.
- Prompts that name the brand are dropped automatically rather than rejected,
  so one bad line never stops a run.
- Free mode is the default for new and existing sites; existing confs keep
  working because `UBERSUGGEST_TARGET` becomes optional.

## Left to the builder

- Exact thresholds for "low CTR" and the median rule, as long as they are
  constants in one place and covered by tests.
- Internal helper names and the precise `raw-data.json` layout.
- Retry/backoff details for Google APIs (follow `_invoke_agent`'s pattern).
