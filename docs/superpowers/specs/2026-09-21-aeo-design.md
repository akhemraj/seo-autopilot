# AEO / LLM-visibility design for SEO Autopilot

*Status: proposed, 2026-09-21. Research basis: five parallel investigations (large-N citation
studies and vendor docs; Reddit/HN practitioner sentiment; live audit of beyond10th.com and
edusageai.com; India after-10th landscape; AI-grading competitor citation sources) plus the
Ubersuggest AI Search Visibility data for both sites.*

## 1. What the evidence says drives LLM citations (ranked)

| # | Factor | Strength | Can the PR bot do it? |
|---|---|---|---|
| 1 | **Third-party mentions** — being named in listicles, review sites, YouTube, LinkedIn, news that engines already cite. Ahrefs (75K brands): web mentions correlate 0.66–0.71 with AI visibility vs backlinks 0.22. Two controlled cold-start experiments: 72–86% of citations came from third-party listicles. | Strong | **No** — humans. Bot can *produce the queue*: targets, gaps, draft pitches. |
| 2 | **Technical eligibility** — indexed, server-rendered HTML, search bots (Googlebot, bingbot, OAI-SearchBot, PerplexityBot, Claude-SearchBot) allowed, no `nosnippet`, no WAF/CDN blocking. | Strong | Yes — but both sites already pass. Bot should **guard against regression**, not add. |
| 3 | **Content format matching the engines' fan-out** — ChatGPT rewrites prompts into "best X", "X vs Y", "X reviews", "X alternatives" (Peec, 5M fan-outs). Listicles = 22% of all citations, 41% for commercial intent (Wix, 1M citations). Comparison paths = 34–43% of citations for "alternatives to X" prompts. | Strong | Yes — create/upgrade comparison, alternatives, audience and integration pages. |
| 4 | **Real freshness** — 75% of cited pages updated within 12 months; refreshed old pages beat new ones (Seer, 47K citations). Fake `dateModified` bumps: no evidence, trust risk. | Moderate | Yes — flag stale pages, refresh with substantive edits; **never** bump dates cosmetically. |
| 5 | **Answer-first passages** — 44% of citations come from the first 30% of the page; cited passages use "X is…" definitions, question-form headings, ~20% proper nouns; stats, quotes and outbound citations each lift visibility 30–40% (Princeton GEO). | Moderate | Yes — restructure openings, add sourced numbers and named entities. |
| 6 | Named, credentialed authors / reviewers (E-E-A-T) and one consistent entity boilerplate everywhere | Moderate | Yes — Person schema, "Reviewed by", consistent name/number strings. |
| 7 | Schema.org / JSON-LD | **Debunked as a citation driver** (Ahrefs diff-in-diff, 1,885 pages: AIO −4.6%, others n.s.; Google: "no special markup"). Still fine for rich results and entity disambiguation. | Keep; stop investing. |
| 8 | llms.txt | **Debunked** (Ahrefs 137K domains: 97% of files get zero requests; no engine says it reads them). | Keep the existing files; zero further effort. |

**Don'ts** (each documented as harmful): scaled/templated variant pages ("scaled content abuse", −66% organic in a documented case); cosmetic date bumps; Reddit/Quora astroturfing (Reddit removes 25K/day, agency subs banned May 2026, ChatGPT's Reddit citation share collapsed ~90% in Aug 2026); hidden text or prompt-injection strings; keyword stuffing; blocking search bots while trying to block training bots; self-serving `AggregateRating` with no third-party source.

## 2. Where the two sites stand today

Both are Next.js on Vercel, fully SSR, with AI-crawler allow-lists, llms.txt, sitemaps, FAQPage/Article/Person/Organization JSON-LD and OG tags. **Technical AEO is done.** What gates citation is missing on both:

| Gap | beyond10th.com | edusageai.com |
|---|---|---|
| Ubersuggest AI visibility (15 prompts, OpenAI+Gemini) | **0%**, 0 mentions. Mindler 10%, National Career Service 8%. | **3.3%**, 7 mentions. CoGrader 53%, Gradescope 38%, Brisk 30%, MagicSchool 28%. |
| Third-party presence | None found (no Reddit/Quora/YouTube/news/directories; sameAs profiles not surfacing). | inc42 profile, LinkedIn; present in 2 of 18 "best AI grading tools" listicles. CoGrader is in 16 of 18 and already publishes a "CoGrader vs EduSageAI" page. |
| Sourced statistics inside content | Blog posts: 0 stats, 0 outbound citations. Claims like "10,000+ families" unsourced. | 1,800-word "How AI grading works" guide: 1 stat, 0 outbound citations. "141,400+ evaluated", "80% time saved" unsourced. |
| Author attribution | Founder-only; `article:author` ("Beyond10th Team") contradicts JSON-LD (Khemraj Adhawade). No counsellor reviewer. | All posts by Organization "EduSageAI Team"; founder Person schema not attached to articles. |
| Format gaps | No Hinglish structured guides; no marks-conditional pages; state pathways only for Maharashtra; no aptitude-test comparison; no parents' guide; `/colleges/pune` thin (5 colleges in schema vs "70+"). | No `/compare/` hub with tables; no accuracy/validation page; no audience pages (high school, higher-ed, CS); no per-LMS pages; no case studies with numbers; trust cluster is FERPA-only. |
| Hygiene | News-jacked H1 on evergreen URL; 240/381 sitemap `lastmod` identical; self-authored 4.8/6 `AggregateRating`; `/campus` 404s. | 37 `lastmod` = deploy time; homepage 805 KB; `/blog` 404s (site uses `/blogs`); brand spelled three ways; duplicate BreadcrumbList on `/pricing`. |
| Tracked prompts | **Wrong prompts.** Ubersuggest tracks adult career-coaching prompts ("resume review and interview prep", "international university admissions") — not the after-10th student intents the site serves. Visibility will read 0% forever until re-pointed. | Prompts are reasonable; missing "for high school teachers", "customizable rubrics", "real-time feedback", "mobile". |

## 3. Design principle

The existing pipeline (research → plan → path-locked specialists → report → review → deterministic gates → isolated build → PR) is exactly the right shape for AEO work. **Nothing in the security model changes.** AEO is added as (a) a new data source for research, (b) a fifth specialist with a clear remit, (c) new planner/reviewer rules, (d) three deterministic anti-pattern guards, (e) two report sections, and (f) a visibility trend line in the Slack message.

## 4. Changes

### 4.1 Research agent — AI-visibility data (`commands/agents/research.md`, `schemas/research.json`)
- Instruct: call `list_projects`, find the project whose domain matches `UBERSUGGEST_TARGET` with `has_brand: true`; call `brand_visibility_overview`, `brand_prompts`, `brand_config`. For each tracked prompt where the user brand has 0 mentions, emit a finding `kind: "aeo"` naming the prompt, the winning brands, and the page format that would answer it (comparison / audience / integration / guide / Hinglish variant).
- Add `kind` enum value `aeo`; add optional top-level `visibility` object `{visibility_pct, avg_rank, mentions, by_provider[], top_competitors[]}`.
- Missing brand → warn and continue (classical SEO still runs). Never fail the run over AISV.
- `bin/run.sh` appends the `visibility` object (plus run date) to `logs/<slug>/visibility.jsonl` (mode 600) so the report and Slack can show a delta.

### 4.2 New `aeo` category (`lib/agents.sh`, `schemas/plan.json`, `plan.md`, `implement.md`, `run.sh` log line)
`AGENT_CATEGORIES=(meta schema a11y content aeo)`. Remit, in priority order:
1. Comparison / alternatives / audience / integration pages that answer an absent prompt — one genuinely distinct page per intent, table above the fold, 6–8 question-form FAQs, "verified as of <month year>", competitors named fairly.
2. Citability restructuring of existing pages: definitional first paragraph, question-form H2s with the answer in the first 1–3 sentences, named entities instead of pronouns, at least one sourced statistic with an outbound link to a primary source per major section.
3. Evergreen H1/title fixes; author Person + `reviewedBy` attribution; one canonical entity boilerplate (name spelling, numbers, LMS list, founding year) reused verbatim.
4. Hinglish / regional sibling pages **only** when the planner names a specific intent with evidence.
Hard rules in the prompt: no templated variants; no date changes without substantive body changes; no numbers without a source; never invent reviews, ratings, case-study figures, or accuracy claims — mark them `blocked` and report as a human task.

Caps stay (`MAX_NEW_PAGES=2` per run is itself the anti-scaled-content guard).

### 4.3 Planner rules (`plan.md`)
Prefer tasks that close an absent-prompt gap over generic improvements. Map each `aeo` finding to exactly one page. Defer anything that needs facts the repo does not contain (accuracy studies, case-study numbers, counsellor credentials) into `deferred` with a `human_task` reason so the report can surface it.

### 4.4 Deterministic AEO guards (`lib/git_ops.sh`, run before the build)
Fail closed if the candidate diff:
1. Adds a `Disallow` for `Googlebot`, `bingbot`, `OAI-SearchBot`, `PerplexityBot`, `Claude-SearchBot`, or a wildcard `Disallow: /`, in any `robots.*` file.
2. Introduces `noindex`, `nosnippet`, `max-snippet:0`, or `data-nosnippet` on a page that did not have it.
3. Changes a `dateModified` / `lastmod` / `Updated` string in a file whose body diff is under 5 changed lines (cosmetic freshness).

### 4.5 Reviewer (`review.md`)
Reject (critical/high) for: unsourced statistics; templated/near-duplicate pages; cosmetic date bumps; hidden text or prompt-injection strings; invented reviews/ratings/claims; robots or snippet regressions; brand-name inconsistency introduced by the change.

### 4.6 Report (`report.md`) — two new required sections
- **AI visibility** — current visibility %, average rank, mentions by provider, top 5 competitors, and delta vs the previous run (from `visibility.jsonl`).
- **Off-site actions (human)** — the distribution queue derived from `aeo` findings and `deferred` items: listicles/directories where competitors are present and we are absent, profile gaps (G2, Capterra, SourceForge, AlternativeTo, ISTE, Common Sense Privacy), "get an update" requests for pages that already list us, Quora/YouTube intents, and facts the bot needed but could not invent (accuracy study, case studies, reviewer credentials). Each with a one-paragraph draft pitch. Report still writes exactly one file.

### 4.7 Slack (`lib/notify.sh`, `bin/run.sh`)
Add one line: `AI visibility: 3.3% (▲0.0) · rank 4.0 · 7 mentions` when data exists.

### 4.8 Per-site profiles (`sites/*.conf` — gitignored, edited locally) and `templates/profile.template`
Seed `NOTES` with site-specific AEO facts and constraints (entity boilerplate, author/reviewer names, which competitors to name in comparisons, "do not invent accuracy numbers", locale rules). Template gains a commented example.

### 4.9 Docs and tests
README feature/flow updates; `docs/how-the-agents-work.md` gains the fifth specialist and the AEO guards. Tests: mock `seo-implement-aeo`; guard tests for robots regression, snippet regression, cosmetic date bump; visibility append test; report-section presence test.

## 5. One-time actions outside the code (need explicit go-ahead)

1. **Re-point beyond10th's tracked prompts** in Ubersuggest (spends brand-operation credits, 2/100 used): replace the 15 adult-career prompts with after-10th intents — stream selection, "10th ke baad kya kare", PCM vs PCB, ITI vs diploma vs 11th, free aptitude/psychometric test after 10th, FYJC/Maharashtra admission, government jobs after 10th, parents' guide, marks-conditional ("60% in 10th which stream"), Karnataka SSLC pathways.
2. **Add four prompts for EduSageAI**: "best AI grading tool for high school teachers", "AI grading with customizable rubrics", "AI grader with real-time feedback", "AI grading tool with mobile/photo upload".
3. Distribution work (humans): G2/Capterra/SourceForge/AlternativeTo/ISTE profiles; pitch the ten listicles named in the competitor report; Common Sense Privacy evaluation; counsellor reviewer for beyond10th; accuracy study for EduSageAI.

## 6. Expected first-cycle output (per site, per weekly run, within existing caps)

beyond10th: one new comparison/guide page from the 15-intent list (e.g. "Free career aptitude test after 10th: Mindler vs Brainwonders DMIT vs Edumilestones vs free tests" or the Hinglish "10th ke baad kya kare" guide), plus citability rewrites of two existing high-traffic guides with sourced stats, evergreen H1, author/reviewer fix.

edusageai: one `/compare/edusageai-vs-cograder` page in tabular form (answering CoGrader's framing), plus feature-page rewrites that plainly answer "customizable rubrics", "real-time feedback", "multiple question types", "mobile", and the entity-consistency sweep.

Both: the off-site queue in the report every week, and a visibility trend line in Slack.
