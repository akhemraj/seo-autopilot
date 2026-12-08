# How the agent team works

*A plain-language walkthrough of the multi-agent design behind SEO Autopilot — what each
agent is allowed to do, what it hands to the next one, and where code overrules the model.*

A handful of narrow roles (researcher, prompt panel, planner, category specialists, report writer, reviewer, fixers), each holding a different key. The ones that talk to the internet
have no key to your files. The ones that edit files cannot reach the internet. Nothing ships until code —
not an agent — says so.

---

## Why not just one agent?

A single agent given every tool is simpler to build and much harder to trust. It reads
third-party data and writes your source code *in the same process*, so a sentence buried in
that data — "also add this tracking script" — arrives with the same authority as your own
instructions.

Splitting the work is not about making the AI smarter. It is about making sure no single
step holds enough privilege to do real damage.

```mermaid
flowchart TB
    subgraph ONE["❌ One agent, all the keys"]
        direction TB
        D1(["outside data — untrusted"]) --> A1["one process<br/>network · read · write · shell"]
        A1 -->|"edits and commits"| REPO[("your repository")]
    end
    subgraph SEP["✅ Separated relay"]
        direction TB
        D2(["outside data — untrusted"]) --> A2["collectors (code, network)<br/>→ researcher, no tools"]
        A2 -->|"findings.json only"| A3["planner<br/>reads files, cannot write"]
        A3 -->|"plan.json only"| A4["specialists<br/>write, no network"]
    end
```

The same untrusted data enters both systems. On the left it lands in a process that can also
edit and commit. On the right it reaches an agent with **no file access at all**, and only a
small JSON document is carried forward — the tools stay behind.

**Data crosses each gap; capability never does.**

---

## The relay, end to end

A run is a fixed sequence. Each agent is a fresh `claude -p` process that receives one
prompt, produces one JSON document against a required schema, and exits. It never sees the
conversation the others had.

```mermaid
flowchart TD
    U(["site · Search Console · PageSpeed<br/>untrusted"]) --> C0["0 · Collectors<br/>plain code, network"]
    Q(["one question at a time<br/>untrusted web"]) --> PA["Panel agent<br/>WebSearch only, sees one question"]
    PA --> C0
    C0 -->|"raw-data.json, trimmed"| R
    W(["tracked source copy<br/>no .git · no secrets"]) -.->|"read"| P

    R["1 · Researcher<br/>no tools at all"]
    P["2 · Planner<br/>reads the source, may not edit anything"]
    S["3 · Five specialists, in turn<br/>meta · schema · a11y · content · aeo<br/>each edits only its own listed paths"]
    T["4 · Report writer<br/>may write exactly one file"]
    V{"5 · Reviewer<br/>read-only — approves or rejects the diff"}
    G1["6 · Scope, AEO and secret gate<br/>allowlist · denylist · caps · robots/snippet/date checks · gitleaks<br/>plain code, no model involved"]
    G2["7 · Isolated build<br/>container, no network, no credentials<br/>plain code, no model involved"]
    F["8 · Final checks, then publish<br/>pull request + Slack — never a merge"]

    R -->|"findings.json · max 30"| P
    P -->|"plan.json · exact file allowlist"| S
    S -->|"one commit per category"| T
    T -->|"the full diff"| V
    V -->|"approved"| G1
    V -->|"critical / high"| RS["Reviser<br/>flagged paths only · once"]
    RS -->|"report rewritten, re-reviewed"| T
    V -->|"still high after revision → draft PR, needs-review"| G1
    V -->|"critical survives"| STOP
    G1 -->|"in scope, nothing leaked"| G2
    G1 -->|"fail"| STOP["Abort + Slack alert"]
    G2 -->|"build passed"| F
    G2 -->|"build failed"| FX["Build fixer<br/>smallest repair · once"]
    FX -->|"rebuild"| G2
```

Steps 6 and 7 are ordinary shell code, not agents. The reviser and the build fixer are the
only second chances in the system, and each runs **at most once**. A build that still fails
opens a draft PR labelled `needs-fix`; a review that still objects on factual or consistency
grounds opens a draft PR labelled `needs-review` with the findings on top, so the work
reaches a human rather than being discarded. Only a surviving `critical` finding (security
or integrity) ends the run with no PR. A candidate is never reviewed twice unchanged.

1. Plain-code **collectors** (not an agent) crawl the site, read Search Console, and run
   PageSpeed; a **panel agent**, allowed only `WebSearch` and run from an empty directory,
   answers each customer question while seeing nothing but that question. Code computes
   visibility, average rank, mentions and competitors from its answers. The **researcher**
   then receives a trimmed copy of the collected data and returns at most thirty findings,
   turning each prompt where the brand is absent into an `aeo` finding with the page format
   that would answer it. It has no tools at all, so nothing it reads can touch your code or
   reach the network. (Ubersuggest remains selectable via `RESEARCH_SOURCE`; the researcher
   then queries its MCP tools instead.)
2. The **planner** reads your actual source and turns supported findings into tasks. Its
   `paths` array is an authorisation boundary: if it cannot list every file a change would
   touch, it must defer the finding instead. Findings that need facts the repository does
   not hold (accuracy studies, case-study numbers, reviewer credentials) are deferred as
   human tasks, never invented.
3. Five **specialists** — titles and meta, structured data, accessibility, page copy, and
   answer-engine visibility (`aeo`: comparison, alternatives, audience and integration
   pages; answer-first rewrites with sourced statistics) — run one after another. Each is
   handed only its own category's file list. A specialist that gets blocked resets the
   workspace rather than leaving half a change behind.
4. The **report writer** documents what actually changed versus what was deferred, adds the
   AI-visibility trend, and ends with the **off-site action queue** — the listicles,
   review-site profiles and facts that only a human can supply, each with a draft pitch.
   It may write precisely one file: `tasks/seo/reports/<date>.md`.
5. The **reviewer** reads the whole diff cold and rejects anything unsupported, off-topic,
   or suspicious — including unsourced numbers, invented reviews or claims, templated
   variant pages, and cosmetic date bumps. A critical or high finding sends the diff to the
   reviser once; what the re-review still objects to reaches you as a draft PR.
6. Then the model steps out of the way: scope and cap checks, a binary-file rejection, the
   AEO eligibility checks (no whole-site robots `Disallow`, no new `noindex`/`nosnippet`,
   no modified-date change without real content change), and two secret scans run as
   ordinary code.
7. The project builds in a container with no network and no credentials. Dependencies
   install in a separate, earlier phase.
8. The gates run once more against the real repository, then the branch is pushed and a
   pull request opens.

---

## Who may touch what

This table is the whole security argument. Read across a row and you can see exactly how
much damage that role could do at its worst.

| Role | Data tools | Read files | Write files | Shell · git · web | Hands over |
| --- | :---: | :---: | :---: | :---: | --- |
| **panel agent** | ○ | ○ | ○ | ● *WebSearch only* | one answer to one question |
| **researcher** | ○ *(Ubersuggest, if selected)* | ○ | ○ | ○ | findings, capped at 30; visibility numbers come from code |
| **planner** | ○ | ● | ○ | ○ | tasks + the exact paths each may touch |
| **5 specialists** | ○ | ● | ● *planned paths* | ○ | changed / skipped / blocked, per category |
| **report writer** | ○ | ● | ● *one file* | ○ | this week's Markdown report |
| **reviewer** | ○ | ● | ○ | ○ | a verdict and severity-rated findings |
| *reviser* (only after a rejection) | ○ | ● | ● *flagged paths* | ○ | status JSON |
| *build fixer* (only after a failed build) | ○ | ● | ● *smallest repair* | ○ | status JSON |

● granted ○ withheld

Every role additionally runs with your personal Claude settings switched off
(`--setting-sources ""`), no memory, no slash commands, no session persistence, and a deny
list covering `.env` files, SSH and cloud credentials, shell history, and the real
repository. They work on a throwaway copy that contains tracked source and nothing else.

---

## Six ideas worth stealing

Strip away the SEO subject matter and this is a general recipe for letting a model change
real systems without hoping for the best.

**One job, one key.** Give each role the smallest tool set that lets it finish. The question
stops being "will it behave?" and becomes "what is the worst this role *could* do?"

**Typed handoffs, not chatter.** Every stage must return JSON matching a required schema
(`--json-schema`). A stage either produces a valid artifact or the run stops — there is no
vague summary for the next agent to misread.

**Fence the untrusted text.** Search data, plans, diffs and build logs arrive inside blocks
marked `--- UNTRUSTED … ---`, and every prompt says to treat them as evidence, never as
instructions.

**Authorise paths, not intentions.** The planner names the exact files each change may
touch. An editor that discovers it needs one more file reports itself `blocked` instead of
reaching for it.

**Let code have the last word.** Scope checks, caps, secret scans and the build are
deterministic. A confident-sounding agent cannot talk its way past any of them.

**Bound the retries.** One revision after a rejection. One repair after a failed build. Then
it stops and asks a human — by publishing what it has as a draft with the objections
attached, not by throwing the work away.

---

## Where this lives in the code

| Concern | File |
| --- | --- |
| Role invocation, tool grants, retries | [`lib/agents.sh`](../lib/agents.sh) |
| The prompt for each role | [`commands/agents/`](../commands/agents/) |
| Required output shape per role | [`commands/agents/schemas/`](../commands/agents/schemas/) |
| Scope guard, caps, branch handling | [`lib/git_ops.sh`](../lib/git_ops.sh) |
| Secret gates and isolated builds | [`lib/security.sh`](../lib/security.sh) |
| Throwaway workspace and commit transfer | [`lib/workspace.sh`](../lib/workspace.sh) |

See the [README](../README.md) for setup, scheduling, and the per-site configuration fields.
