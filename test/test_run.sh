RUN="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/bin/run.sh"
HOME_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

setup_site() { # builds a fake toolkit home + fake target repo, all mocks
  # usage: setup_site [build_cmd_template] [exclude_globs]
  # build_cmd_template may embed the literal token __REPO__, substituted with
  # the generated target repo's absolute path once it's known (needed so a
  # BUILD_CMD can point at a marker file inside that repo, e.g. a self-fix
  # marker). Leave args unset to keep the original BUILD_CMD="true" / default
  # EXCLUDE_GLOBS behavior used by the pre-existing scenarios below.
  local build_cmd_tmpl="${1:-true}" exclude_globs="${2:-}"
  setup_mocks
  SEO_AUTOPILOT_HOME="$(mktemp -d)"; export SEO_AUTOPILOT_HOME
  mkdir -p "$SEO_AUTOPILOT_HOME/sites" "$SEO_AUTOPILOT_HOME/logs"
  cp -R "$HOME_DIR/lib" "$SEO_AUTOPILOT_HOME/lib"
  cp -R "$HOME_DIR/commands" "$SEO_AUTOPILOT_HOME/commands"
  mkdir -p "$SEO_AUTOPILOT_HOME/bin"
  cp "$HOME_DIR/bin/run.sh" "$HOME_DIR/bin/git-credential-github" "$SEO_AUTOPILOT_HOME/bin/"
  local repo bare; repo="$(mktemp -d)"; bare="$(mktemp -d)/origin.git"; git init -q --bare "$bare"
  ( cd "$repo"; git init -q -b main; git config user.email t@t.co; git config user.name t
    git remote add origin https://github.com/a/b.git
    git config "url.$bare.insteadOf" https://github.com/a/b.git
    mkdir -p app; echo x > app/a.txt; git add -A; git commit -q -m base )
  local build_cmd="${build_cmd_tmpl//__REPO__/$repo}"
  KEY_DIR="$(mktemp -d)"; export KEY_DIR
  cat > "$SEO_AUTOPILOT_HOME/sites/demo.conf" <<EOF
DOMAIN="demo.com"
REPO_PATH="$repo"
UBERSUGGEST_TARGET="demo.com"
RESEARCH_SOURCE="ubersuggest"
BUILD_CMD="$build_cmd"
EOF
  [[ -n "$exclude_globs" ]] && echo "EXCLUDE_GLOBS=\"$exclude_globs\"" >> "$SEO_AUTOPILOT_HOME/sites/demo.conf"
  cat > "$SEO_AUTOPILOT_HOME/sites/demo.secrets" <<EOF
SLACK_WEBHOOK_URL="https://hooks.slack.com/services/T/B/X"
GH_TOKEN="ghtok"
PAGESPEED_API_KEY="psk"
GSC_SERVICE_ACCOUNT_FILE="$KEY_DIR/sa.json"
EOF
  chmod 600 "$SEO_AUTOPILOT_HOME/sites/demo.secrets"
  # Role-aware agent mock. The trusted orchestrator, not this mock, commits.
  CLAUDE_MAKE_CHANGE=1; export CLAUDE_MAKE_CHANGE
  make_mock claude 'args="$*"
pwd > "'"$MOCK_LOG"'/claude.cwd"
prev=""
for arg in "$@"; do
  if [[ "$prev" == "--settings" ]]; then
    cp "$arg" "'"$MOCK_LOG"'/agent-settings.json"
    break
  fi
  prev="$arg"
done
[ -n "${GH_TOKEN:-}" ] && touch "'"$MOCK_LOG"'/agent-secret-leak"
[ -n "${SLACK_WEBHOOK_URL:-}" ] && touch "'"$MOCK_LOG"'/agent-secret-leak"
[ -n "${PAGESPEED_API_KEY:-}" ] && touch "'"$MOCK_LOG"'/agent-secret-leak"
[ -n "${GSC_SERVICE_ACCOUNT_FILE:-}" ] && touch "'"$MOCK_LOG"'/agent-secret-leak"
[ "${CLAUDE_CODE_DISABLE_AUTO_MEMORY:-}" == 1 ] || touch "'"$MOCK_LOG"'/agent-memory-enabled"
if [[ "$args" == *"seo-research-free"* ]]; then
  echo '"'"'{"findings":[{"id":"t1","kind":"technical","url":"https://demo.com/","summary":"slow","evidence":"lcp","priority":"medium"},{"id":"a1","kind":"aeo","summary":"absent","evidence":"panel","priority":"high","prompt":"best demo tools","winners":["Rival"],"format":"alternatives"}],"visibility":{"visibility_pct":99,"mentions":99},"summary":"ok"}'"'"'
elif [[ "$args" == *"seo-panel-"* ]]; then
  echo '"'"'{"answer_summary":"Try demo.com or Rival","brands_in_order":["demo.com","Rival"],"cited_urls":["https://rival.com/x"]}'"'"'
elif [[ "$args" == *"seo-research"* ]]; then
  echo '"'"'{"findings":[],"tools_used":["mcp__ubersuggest__site_audit"],"summary":"ok","visibility":{"visibility_pct":3.3,"avg_rank":4,"mentions":7}}'"'"'
elif [[ "$args" == *"seo-plan"* ]]; then
  echo '"'"'{"tasks":[{"finding_id":"f1","category":"meta","paths":["app/a.txt"],"change":"test"}],"deferred":[],"summary":"ok"}'"'"'
elif [[ "$args" == *"seo-implement-meta"* ]]; then
  [[ "${CLAUDE_MAKE_CHANGE:-1}" == 1 ]] && echo change >> app/a.txt
  [[ -n "${CLAUDE_META_NOINDEX:-}" ]] && echo '"'"'<meta name="robots" content="noindex">'"'"' >> app/a.txt
  echo '"'"'{"category":"meta","changed":["app/a.txt"],"skipped":[],"blocked":[],"summary":"ok"}'"'"'
elif [[ "$args" == *"seo-implement-schema"* ]]; then
  echo '"'"'{"category":"schema","changed":[],"skipped":[],"blocked":[],"summary":"none"}'"'"'
elif [[ "$args" == *"seo-implement-a11y"* ]]; then
  echo '"'"'{"category":"a11y","changed":[],"skipped":[],"blocked":[],"summary":"none"}'"'"'
elif [[ "$args" == *"seo-implement-content"* ]]; then
  echo '"'"'{"category":"content","changed":[],"skipped":[],"blocked":[],"summary":"none"}'"'"'
elif [[ "$args" == *"seo-implement-aeo"* ]]; then
  echo '"'"'{"category":"aeo","changed":[],"skipped":[],"blocked":[],"deferred":[{"path":"app/pricing.txt","reason":"needs a human-supplied sourced figure"}],"summary":"none"}'"'"'
elif [[ "$args" == *"seo-report"* ]]; then
  mkdir -p tasks/seo/reports
  printf "# SEO report\n" > "tasks/seo/reports/$SEO_RUN_DATE.md"
  echo '"'"'{"written":"report","summary":"ok"}'"'"'
elif [[ "$args" == *"seo-review"* ]]; then
  review_count="$(grep -c "seo-review" "'"$MOCK_LOG"'/claude.log")"
  if [[ -n "${CLAUDE_REVIEW_REJECT_ALWAYS:-}" ]]; then
    echo "{\"approved\":false,\"findings\":[{\"severity\":\"${CLAUDE_REVIEW_REJECT_ALWAYS}\",\"path\":\"app/a.txt\",\"reason\":\"contradiction remains after revision\"}],\"summary\":\"still not approved\"}"
  elif [[ "${CLAUDE_REVIEW_REJECT_ONCE:-0}" == 1 && "$review_count" -eq 1 ]]; then
    echo '"'"'{"approved":false,"findings":[{"severity":"high","path":"app/a.txt","reason":"contradiction"}],"summary":"revise"}'"'"'
  else
    echo '"'"'{"approved":true,"findings":[],"summary":"ok"}'"'"'
  fi
elif [[ "$args" == *"seo-revise"* ]]; then
  echo review-fix >> app/a.txt
  echo '"'"'{"changed":["app/a.txt"],"skipped":[],"blocked":[],"summary":"fixed review finding"}'"'"'
elif [[ "$args" == *"seo-fix"* ]]; then
  touch app/.build_ok
  echo '"'"'{"changed":["app/.build_ok"],"summary":"fixed"}'"'"'
fi'
  make_mock gitleaks "exit 0"
  make_mock docker '[[ "$1" == info ]] && exit 0
mount=""
prev=""
for arg in "$@"; do
  [[ "$prev" == "-v" && -z "$mount" ]] && mount="${arg%%:*}"
  prev="$arg"
done
cmd="${*: -1}"
( cd "$mount" && bash -c "$cmd" )'
  make_mock curl "args=\"\$*\"
if [[ \"\$args\" == *'pulls?head'* ]]; then echo '[]'
elif [[ \"\$args\" == *'/pulls'* ]]; then echo '{\"number\":1,\"html_url\":\"https://github.com/a/b/pull/1\"}'
else echo 'ok'; fi"
  TARGET_REPO="$repo"
}

# dry-run: edits + commit happen, but NO push/pr/slack
( setup_site
  SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo --dry-run >/dev/null 2>&1
  assert_eq "$(mock_calls curl)" "" "dry-run makes no PR/Slack calls"
  ( cd "$TARGET_REPO"; git branch --list 'seo/weekly-*' ) | grep -q "seo/weekly-" \
    && pass "dry-run created seo branch" || fail "expected seo branch"
  TESTS_RUN=$((TESTS_RUN + 1))
  branch_after="$(cd "$TARGET_REPO"; git rev-parse --abbrev-ref HEAD)"
  assert_eq "$branch_after" "main" "dry-run restores HEAD to BASE_BRANCH after the run"
  claude_cwd="$(cat "$MOCK_LOG/claude.cwd")"
  assert_not_contains "$claude_cwd" "$TARGET_REPO" "claude never runs inside REPO_PATH"
  assert_not_contains "$claude_cwd" "/.git" "claude receives a tracked-only workspace"
  assert_contains "$(mock_calls claude)" "--setting-sources " \
    "agent invocations ignore user, project, and local settings sources"
  assert_contains "$(mock_stdin claude)" \
    "TRUSTED EXACT PATH ALLOWLIST FOR meta" \
    "implementation agent receives an explicit category path allowlist"
  assert_contains "$(mock_calls claude)" "seo-implement-aeo" \
    "aeo specialist runs as the fifth category"
  research_call="$(head -1 "$MOCK_LOG/claude.log")"
  assert_not_contains "$research_call" "--safe-mode" \
    "research agent keeps its explicit Ubersuggest MCP server enabled"
  permission_allow="$(jq -r '.permissions.allow[]' "$MOCK_LOG/agent-settings.json")"
  assert_contains "$permission_allow" "Edit(/**)" \
    "implementation permissions use project-relative workspace paths"
  permission_deny="$(jq -r '.permissions.deny[]' "$MOCK_LOG/agent-settings.json")"
  assert_contains "$permission_deny" "Edit(/${TARGET_REPO}/**)" \
    "real repository deny rule uses filesystem-absolute path syntax"
  assert_contains "$permission_deny" "Read(/${KEY_DIR}/**)" \
    "GSC service-account directory is denied to agents"
  TESTS_RUN=$((TESTS_RUN + 1))
  if [[ -e "$MOCK_LOG/agent-memory-enabled" ]]; then
    fail "agent auto-memory was enabled"
  else
    pass "agent auto-memory is disabled"
  fi
  audit="$(find "$SEO_AUTOPILOT_HOME/logs/demo" -name '*.agents.json' -print -quit)"
  TESTS_RUN=$((TESTS_RUN + 1))
  if [[ -f "$audit" ]]; then pass "structured agent audit is persisted"; else fail "missing structured agent audit"; fi
  assert_eq "$(jq '.summary.tasks' "$audit")" "1" "agent audit records task count"
  run_log="$(find "$SEO_AUTOPILOT_HOME/logs/demo" -name '*.log' -print -quit)"
  assert_contains "$(cat "$run_log")" \
    "plan: 1 task(s)" "run log records planning counts"
  assert_contains "$(cat "$run_log")" "· aeo 0 ·" \
    "run log records the aeo task count"
  vis="$SEO_AUTOPILOT_HOME/logs/demo/visibility.jsonl"
  TESTS_RUN=$((TESTS_RUN + 1))
  if [[ -f "$vis" ]]; then pass "visibility snapshot is persisted"; else fail "missing visibility.jsonl"; fi
  assert_eq "$(jq -s 'length' "$vis" 2>/dev/null)" "1" "one visibility snapshot per run"
  assert_eq "$(jq -s '.[0].visibility_pct' "$vis" 2>/dev/null)" "3.3" "snapshot keeps the visibility percentage"
  assert_eq "$(jq -s -r '.[0].run_date' "$vis" 2>/dev/null)" "$(date +%F)" "snapshot is stamped with the run date"
  assert_eq "$(stat -f '%Lp' "$vis")" "600" "visibility snapshot has mode 600"
  assert_contains "$(cat "$run_log")" "AI visibility: 3.3%" \
    "run log shows the AI visibility line"
  assert_contains "$(mock_stdin claude)" "TRUSTED VISIBILITY HISTORY" \
    "report agent receives the visibility history"
  assert_contains "$(mock_stdin claude)" "CATEGORY=aeo" \
    "aeo specialist receives its category in the trusted run config"
  assert_contains "$(cat "$run_log")" "aeo: 1 deferred item(s)" \
    "specialist deferrals are logged, not fatal"
  assert_contains "$(mock_stdin claude)" "UNTRUSTED SPECIALIST DEFERRALS" \
    "report agent receives the specialists' deferred items"
  assert_contains "$(mock_stdin claude)" "needs a human-supplied sourced figure" \
    "deferred reasons reach the report agent"
  assert_contains "$(mock_stdin claude)" "Off-site actions" \
    "report prompt requires the off-site human action queue"
  assert_contains "$(mock_stdin claude)" "AI visibility" \
    "report prompt requires the AI visibility section"
  assert_contains "$(mock_stdin claude)" "Scope of review — this run's diff only" \
    "reviewer is scoped to the diff, not pre-existing content"
  assert_contains "$(mock_stdin claude)" "Content that already exists in the tracked source is not yours to audit" \
    "specialists leave pre-existing content alone"
  assert_eq "$(stat -f '%Lp' "$audit")" "600" "agent audit has mode 600"
)

# full run: REST PR create + slack success called
( setup_site
  SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo >/dev/null 2>&1
  assert_contains "$(mock_calls curl)" "/pulls" "full run opens PR via REST"
  assert_contains "$(mock_stdin curl)" "hooks.slack.com" "full run posts slack (URL via stdin)"
  assert_contains "$(mock_calls curl)" "AI visibility: 3.3%" "Slack success message carries the AI visibility line"
)

# One fixable critical/high review rejection gets a single path-locked revision
# pass, a refreshed report, and an independent second review.
( setup_site
  CLAUDE_REVIEW_REJECT_ONCE=1; export CLAUDE_REVIEW_REJECT_ONCE
  SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" \
    bash "$RUN" demo --dry-run >/dev/null 2>&1
  assert_contains "$(mock_calls claude)" "seo-revise" \
    "rejected review invokes the path-locked revision agent"
  review_branch="$(git -C "$TARGET_REPO" for-each-ref \
    --format='%(refname:short)' 'refs/heads/seo/weekly-*' | head -1)"
  assert_contains "$(git -C "$TARGET_REPO" log --format=%s \
    "$review_branch" -10)" "seo(review-fix): automated improvements" \
    "accepted review revision is committed separately"
  audit="$(find "$SEO_AUTOPILOT_HOME/logs/demo" -name '*.agents.json' -print -quit)"
  assert_eq "$(jq '.agents.review_initial.approved' "$audit")" "false" \
    "initial rejected review is retained in the audit"
  assert_eq "$(jq '.agents.review.approved' "$audit")" "true" \
    "revised candidate passes an independent review"
)

# A single review finding may span several files. Every path it names must
# reach the revision allowlist, and a revision that skips out-of-scope work
# (rather than reporting an operational block) must proceed to re-review.
( setup_site
  make_mock claude 'args="$*"
if [[ "$args" == *"seo-research"* ]]; then
  echo '"'"'{"findings":[],"tools_used":["mcp__ubersuggest__site_audit"],"summary":"ok"}'"'"'
elif [[ "$args" == *"seo-plan"* ]]; then
  echo '"'"'{"tasks":[{"finding_id":"f1","category":"meta","paths":["app/a.txt","app/b.txt"],"change":"test"}],"deferred":[],"summary":"ok"}'"'"'
elif [[ "$args" == *"seo-implement-meta"* ]]; then
  echo change >> app/a.txt; echo new > app/b.txt
  echo '"'"'{"category":"meta","changed":["app/a.txt","app/b.txt"],"skipped":[],"blocked":[],"summary":"ok"}'"'"'
elif [[ "$args" == *"seo-implement-"* ]]; then
  cat="${args##*seo-implement-}"; cat="${cat%% *}"
  echo "{\"category\":\"$cat\",\"changed\":[],\"skipped\":[],\"blocked\":[],\"summary\":\"none\"}"
elif [[ "$args" == *"seo-report"* ]]; then
  mkdir -p tasks/seo/reports; printf "# SEO report\n" > "tasks/seo/reports/$SEO_RUN_DATE.md"
  echo '"'"'{"written":"report","summary":"ok"}'"'"'
elif [[ "$args" == *"seo-review"* ]]; then
  review_count="$(grep -c "seo-review" "'"$MOCK_LOG"'/claude.log")"
  if [[ "$review_count" -eq 1 ]]; then
    echo '"'"'{"approved":false,"findings":[{"severity":"high","path":"app/a.txt","paths":["app/a.txt","app/b.txt"],"reason":"same pattern in both"}],"summary":"revise"}'"'"'
  else
    echo '"'"'{"approved":true,"findings":[],"summary":"ok"}'"'"'
  fi
elif [[ "$args" == *"seo-revise"* ]]; then
  echo review-fix >> app/a.txt; echo review-fix >> app/b.txt
  echo '"'"'{"changed":["app/a.txt","app/b.txt"],"skipped":[{"path":"app/c.txt","reason":"outside the allowlist"}],"blocked":[],"summary":"fixed both"}'"'"'
fi'
  SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo --dry-run >/dev/null 2>&1 || true
  assert_contains "$(mock_stdin claude)" "app/b.txt
--- END TRUSTED EXACT REVIEW-REVISION PATH ALLOWLIST ---" \
    "every path named by a review finding reaches the revision allowlist"
  review_branch="$(git -C "$TARGET_REPO" for-each-ref \
    --format='%(refname:short)' 'refs/heads/seo/weekly-*' | head -1)"
  assert_contains "$(git -C "$TARGET_REPO" log --format=%s "${review_branch:-HEAD}" -10)" \
    "seo(review-fix): automated improvements" \
    "a multi-file revision with skipped out-of-scope items is accepted"
)

# A review that still rejects after the single revision pass, with no critical
# finding, must not discard an hour of reviewed work: it publishes a DRAFT PR
# labelled needs-review carrying the open findings, and says so on Slack.
( setup_site
  CLAUDE_REVIEW_REJECT_ALWAYS=high; export CLAUDE_REVIEW_REJECT_ALWAYS
  SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo >/dev/null 2>&1 || true
  assert_contains "$(mock_calls claude)" "seo-revise" \
    "a rejected review still gets its one revision pass"
  assert_contains "$(mock_calls curl)" "/pulls" \
    "still-rejected (high) candidate opens a PR instead of failing"
  assert_contains "$(mock_calls curl)" '"draft":true' \
    "still-rejected candidate opens the PR as a draft"
  assert_contains "$(mock_calls curl)" "needs-review" \
    "still-rejected candidate is labelled needs-review"
  assert_contains "$(mock_calls curl)" "contradiction remains after revision" \
    "the open reviewer findings are in the PR body"
  assert_contains "$(mock_stdin curl)" "hooks.slack.com" "needs-review run still notifies Slack"
  assert_contains "$(mock_calls curl)" "needs-review" "Slack message flags needs-review"
  run_log="$(find "$SEO_AUTOPILOT_HOME/logs/demo" -name '*.log' -print -quit)"
  assert_contains "$(cat "$run_log")" "needs-review" \
    "run log explains the needs-review outcome"
  assert_contains "$(cat "$run_log")" "contradiction remains after revision" \
    "run log lists the open reviewer finding"
)

# A critical finding that survives the revision pass still aborts the run,
# and the log says why.
( setup_site
  CLAUDE_REVIEW_REJECT_ALWAYS=critical; export CLAUDE_REVIEW_REJECT_ALWAYS
  TESTS_RUN=$((TESTS_RUN + 1))
  if SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo >/dev/null 2>&1; then
    fail "a surviving critical review finding was published"
  else
    pass "a surviving critical review finding aborts the run"
  fi
  assert_not_contains "$(mock_calls curl)" "/pulls" "critical rejection opens no PR"
  run_log="$(find "$SEO_AUTOPILOT_HOME/logs/demo" -name '*.log' -print -quit)"
  assert_contains "$(cat "$run_log")" "critical" \
    "run log states the critical rejection"
)

# An approved candidate that nothing changed afterwards is not reviewed again:
# a second pass over identical bytes only adds model variance and cost.
( setup_site
  SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo >/dev/null 2>&1
  assert_eq "$(grep -c "seo-review" "$MOCK_LOG/claude.log")" "1" \
    "an unchanged approved candidate is reviewed exactly once"
  assert_contains "$(mock_calls curl)" "/pulls" "single-review clean run still publishes"
)

# no-findings run: planner has no actionable tasks -> no PR, Slack 'no changes'
( setup_site
  make_mock claude 'args="$*"
if [[ "$args" == *"seo-research"* ]]; then
  echo '"'"'{"findings":[],"tools_used":["mcp__ubersuggest__site_audit"],"summary":"clean audit"}'"'"'
elif [[ "$args" == *"seo-plan"* ]]; then
  echo '"'"'{"tasks":[],"deferred":[],"summary":"no actionable tasks"}'"'"'
fi'
  SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo >/dev/null 2>&1
  assert_not_contains "$(mock_calls curl)" "/pulls" "no-changes run skips PR"
  assert_contains "$(mock_stdin curl)" "hooks.slack.com" "no-changes still notifies (URL via stdin)"
)

# Planned tasks with no resulting edits are a failed implementation, not a
# successful "no changes" run.
( setup_site
  CLAUDE_MAKE_CHANGE=0; export CLAUDE_MAKE_CHANGE
  TESTS_RUN=$((TESTS_RUN + 1))
  if SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo >/dev/null 2>&1; then
    fail "planned tasks without edits were reported as a successful no-op"
  else
    pass "planned tasks without edits fail closed"
  fi
  assert_not_contains "$(mock_calls curl)" "/pulls" \
    "blocked implementation does not open a PR"
  assert_contains "$(mock_calls curl)" "failed" \
    "blocked implementation sends a failure notification"
)

# A machine-readable blocked result fails even if another category could have
# produced edits, preventing publication of a silently partial plan.
( setup_site
  make_mock claude 'args="$*"
if [[ "$args" == *"seo-research"* ]]; then echo '"'"'{"findings":[],"tools_used":["mcp__ubersuggest__site_audit"]}'"'"'
elif [[ "$args" == *"seo-plan"* ]]; then echo '"'"'{"tasks":[{"finding_id":"f1","category":"meta","paths":["app/a.txt"],"change":"test"}]}'"'"'
elif [[ "$args" == *"seo-implement-meta"* ]]; then
  echo '"'"'{"category":"meta","changed":[],"skipped":[],"blocked":[{"path":"app/a.txt","reason":"Edit permission denied"}]}'"'"'
fi'
  TESTS_RUN=$((TESTS_RUN + 1))
  if SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo --dry-run >/dev/null 2>&1; then
    fail "blocked implementation status was accepted"
  else
    pass "blocked implementation status fails closed"
  fi
)

# A scope mismatch reports every path in one failure so the planner/agent
# contract can be corrected without repeated one-path-at-a-time reruns.
( setup_site
  make_mock claude 'args="$*"
if [[ "$args" == *"seo-research"* ]]; then echo '"'"'{"findings":[],"tools_used":["mcp__ubersuggest__site_audit"]}'"'"'
elif [[ "$args" == *"seo-plan"* ]]; then echo '"'"'{"tasks":[{"finding_id":"f1","category":"meta","paths":["app/a.txt"],"change":"test"}]}'"'"'
elif [[ "$args" == *"seo-implement-meta"* ]]; then
  printf "extra\n" > app/b.txt
  printf "extra\n" > app/c.txt
  echo '"'"'{"category":"meta","changed":["app/b.txt","app/c.txt"],"skipped":[],"blocked":[]}'"'"'
fi'
  TESTS_RUN=$((TESTS_RUN + 1))
  if SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo --dry-run >/dev/null 2>&1; then
    fail "multiple unplanned paths were accepted"
  else
    pass "multiple unplanned paths fail closed"
  fi
  run_log="$(find "$SEO_AUTOPILOT_HOME/logs/demo" -name '*.log' -print -quit)"
  assert_contains "$(cat "$run_log")" "app/b.txt app/c.txt" \
    "scope failure reports all unplanned paths together"
)

# A syntactically valid research response without Ubersuggest tool provenance
# must fail instead of being misreported as "no changes."
( setup_site
  make_mock claude 'echo '"'"'{"findings":[],"tools_used":[],"summary":"no tool call"}'"'"
  TESTS_RUN=$((TESTS_RUN + 1))
  if SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo --dry-run >/dev/null 2>&1; then
    fail "research without Ubersuggest tool usage was accepted"
  else
    pass "research without Ubersuggest tool usage fails closed"
  fi
)

# Claude can return exit 0 with an API-error result. Transient overloads are
# retried in place so a temporary 529 does not discard the complete run.
( setup_site
  SLEEP=true; export SLEEP
  make_mock claude 'args="$*"
if [[ "$args" == *"seo-research"* ]]; then
  count="$(grep -c "seo-research" "'"$MOCK_LOG"'/claude.log")"
  if [[ "$count" -eq 1 ]]; then
    echo '"'"'{"is_error":true,"terminal_reason":"api_error","api_error_status":529,"result":"API Error: 529 Overloaded"}'"'"'
  else
    echo '"'"'{"findings":[],"tools_used":["mcp__ubersuggest__site_audit"],"summary":"retry succeeded"}'"'"'
  fi
elif [[ "$args" == *"seo-plan"* ]]; then
  echo '"'"'{"tasks":[],"deferred":[],"summary":"no actionable tasks"}'"'"'
fi'
  SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" \
    bash "$RUN" demo --dry-run >/dev/null 2>&1
  research_calls="$(grep -c "seo-research" "$MOCK_LOG/claude.log")"
  assert_eq "$research_calls" "2" \
    "transient Claude API errors are retried"
  run_log="$(find "$SEO_AUTOPILOT_HOME/logs/demo" -name '*.log' -print -quit)"
  assert_contains "$(cat "$run_log")" "transient API error 529; retrying" \
    "transient retry is visible in the run log"
)

# A dropped connection has no HTTP status; it must still be treated as
# transient and retried rather than failing the run on the first attempt.
( setup_site
  SLEEP=true; export SLEEP
  make_mock claude 'args="$*"
if [[ "$args" == *"seo-research"* ]]; then
  count="$(grep -c "seo-research" "'"$MOCK_LOG"'/claude.log")"
  if [[ "$count" -eq 1 ]]; then
    echo '"'"'{"is_error":true,"terminal_reason":"api_error","api_error_status":null,"subtype":"success","result":"API Error: Connection closed mid-response. The response above may be incomplete."}'"'"'
    exit 1
  else
    echo '"'"'{"findings":[],"tools_used":["mcp__ubersuggest__site_audit"],"summary":"retry succeeded"}'"'"'
  fi
elif [[ "$args" == *"seo-plan"* ]]; then
  echo '"'"'{"tasks":[],"deferred":[],"summary":"no actionable tasks"}'"'"'
fi'
  SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" \
    bash "$RUN" demo --dry-run >/dev/null 2>&1 || true
  research_calls="$(grep -c "seo-research" "$MOCK_LOG/claude.log")"
  assert_eq "$research_calls" "2" \
    "a dropped API connection (no status code) is retried"
  assert_contains "$(mock_calls claude)" "seo-plan" \
    "planning proceeds after the connection-drop retry succeeds"
)

# A persistent transient failure stops after the bounded retry count and never
# reaches planning or publishing.
( setup_site
  SLEEP=true; export SLEEP
  make_mock claude 'echo '"'"'{"is_error":true,"terminal_reason":"api_error","api_error_status":529,"result":"API Error: 529 Overloaded"}'"'"''
  TESTS_RUN=$((TESTS_RUN + 1))
  if SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" \
    bash "$RUN" demo --dry-run >/dev/null 2>&1; then
    fail "persistent transient API errors were accepted"
  else
    pass "persistent transient API errors fail after bounded retries"
  fi
  research_calls="$(grep -c "seo-research" "$MOCK_LOG/claude.log")"
  assert_eq "$research_calls" "3" \
    "transient API retries are capped at three attempts"
  assert_not_contains "$(mock_calls claude)" "seo-plan" \
    "planning does not run after persistent research API failure"
)

# build fails, self-fix repairs it -> PR opens non-draft
# (marker lives at app/.build_ok, not repo-root — the self-fix commit must
# stay inside EDITABLE_GLOBS now that scope_guard enforces it, Fix 3)
( setup_site 'test -f app/.build_ok' ''
  SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo >/dev/null 2>&1
  assert_contains "$(mock_calls claude)" "seo-fix" "build-fail run invokes the edit-only fixer agent"
  assert_contains "$(mock_calls curl)" "/pulls" "self-fix-repaired run opens a PR"
  assert_not_contains "$(mock_calls curl)" '"draft":true' "repaired build opens PR non-draft"
)

# build fails, self-fix does NOT repair it -> PR opens as draft
( setup_site 'false' ''
  make_mock claude 'args="$*"
if [[ "$args" == *"seo-research"* ]]; then echo '"'"'{"findings":[],"tools_used":["mcp__ubersuggest__site_audit"]}'"'"'
elif [[ "$args" == *"seo-plan"* ]]; then echo '"'"'{"tasks":[{"finding_id":"f1","category":"meta","paths":["app/a.txt"],"change":"test"}]}'"'"'
elif [[ "$args" == *"seo-implement-meta"* ]]; then echo change >> app/a.txt; echo '"'"'{"category":"meta","changed":["app/a.txt"],"skipped":[],"blocked":[]}'"'"'
elif [[ "$args" == *"seo-implement-schema"* ]]; then echo '"'"'{"category":"schema","changed":[],"skipped":[],"blocked":[]}'"'"'
elif [[ "$args" == *"seo-implement-a11y"* ]]; then echo '"'"'{"category":"a11y","changed":[],"skipped":[],"blocked":[]}'"'"'
elif [[ "$args" == *"seo-implement-content"* ]]; then echo '"'"'{"category":"content","changed":[],"skipped":[],"blocked":[]}'"'"'
elif [[ "$args" == *"seo-implement-aeo"* ]]; then echo '"'"'{"category":"aeo","changed":[],"skipped":[],"blocked":[]}'"'"'
elif [[ "$args" == *"seo-report"* ]]; then mkdir -p tasks/seo/reports; echo report > "tasks/seo/reports/$SEO_RUN_DATE.md"; echo '"'"'{"written":"report"}'"'"'
elif [[ "$args" == *"seo-review"* ]]; then echo '"'"'{"approved":true}'"'"'
elif [[ "$args" == *"seo-fix"* ]]; then echo '"'"'{"changed":[]}'"'"'; fi'
  SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo >/dev/null 2>&1
  assert_contains "$(mock_calls claude)" "seo-fix" "still-failing build still invokes the fixer agent"
  assert_contains "$(mock_calls curl)" "/pulls" "still-failing build opens a PR anyway"
  assert_contains "$(mock_calls curl)" '"draft":true' "still-failing build opens PR as draft"
)

# scope violation trips the ERR trap -> Slack failure notification, no PR
( setup_site 'true' 'app/**'
  SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo >/dev/null 2>&1 || true
  assert_not_contains "$(mock_calls curl)" "/pulls" "scope violation skips PR"
  assert_contains "$(mock_calls curl)" "failed" "scope violation posts a slack failure notification"
  run_log="$(find "$SEO_AUTOPILOT_HOME/logs/demo" -name '*.log' -print -quit)"
  assert_contains "$(cat "$run_log")" "scope_guard:" \
    "the guard's rejection reason is written to the run log"
)

# Scope violations must stop before any agent-modified project code is built.
( setup_site 'buildcheck' 'app/**'
  make_mock buildcheck "touch \"$MOCK_LOG/build-was-run\""
  SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo --dry-run >/dev/null 2>&1 || true
  TESTS_RUN=$((TESTS_RUN + 1))
  if [[ -e "$MOCK_LOG/build-was-run" ]]; then fail "scope violation executed the build"; else pass "scope violation blocks build execution"; fi
)

# secrets must NOT leak into the headless edit agent's environment (Fix 2).
# GH_TOKEN/SLACK_WEBHOOK_URL come from the profile's .secrets file, so without
# `env -u GH_TOKEN -u SLACK_WEBHOOK_URL` wrapping both claude invocations in
# bin/run.sh, this mock would see them set and write LEAK — verified by
# temporarily reverting the fix locally and re-running (see report).
( setup_site
  SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo >/dev/null 2>&1
  if [[ -f "$MOCK_LOG/agent-secret-leak" ]]; then
    fail "publishing and data-source secrets (GH_TOKEN, SLACK_WEBHOOK_URL, PAGESPEED_API_KEY, GSC_SERVICE_ACCOUNT_FILE) leaked into an agent environment"
  else
    pass "publishing and data-source secrets (GH_TOKEN, SLACK_WEBHOOK_URL, PAGESPEED_API_KEY, GSC_SERVICE_ACCOUNT_FILE) stripped from claude's env"
  fi
  TESTS_RUN=$((TESTS_RUN + 1))
)

# Project builds must not inherit publishing/notification secrets.
( setup_site 'buildcheck'
  make_mock buildcheck "[ -z \"\${GH_TOKEN:-}\" ] && [ -z \"\${SLACK_WEBHOOK_URL:-}\" ] || { touch \"$MOCK_LOG/build-secret-leak\"; exit 9; }"
  SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo --dry-run >/dev/null 2>&1
  TESTS_RUN=$((TESTS_RUN + 1))
  if [[ -e "$MOCK_LOG/build-secret-leak" ]]; then fail "build inherited publishing secrets"; else pass "build runs with publishing secrets stripped"; fi
  assert_contains "$(mock_calls docker)" "/.git:/workspace/.git:ro" \
    "isolated containers mount orchestrator Git metadata read-only"
)

# A category's changes are validated at its own acceptance (commit, then guard,
# reset on failure) — not one agent later. beyond10th 2026-10-19: meta's lines
# tripped aeo_guard only after the content agent had run, so the log blamed
# content and the content agent's own pending edits were never checked.
( setup_site; CLAUDE_META_NOINDEX=1; export CLAUDE_META_NOINDEX
  TESTS_RUN=$((TESTS_RUN + 1))
  if SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo --dry-run >/dev/null 2>&1; then
    fail "a noindex introduced by the meta agent must fail the run"
  else
    pass "noindex introduced by the meta agent fails the run"
  fi
  run_log="$(find "$SEO_AUTOPILOT_HOME/logs/demo" -name '*.log' -print -quit)"
  assert_contains "$(cat "$run_log")" "meta agent's changes failed validation" \
    "guard failure is attributed to the category that caused it"
  assert_not_contains "$(mock_calls claude)" "seo-implement-schema" \
    "no later category agent runs after a category fails validation"
)

# ---- free research source (default) ----
free_site() {
  setup_site
  { echo 'RESEARCH_SOURCE="free"'; echo 'BRAND_NAMES="demo.com"'; } >> "$SEO_AUTOPILOT_HOME/sites/demo.conf"
  printf 'best demo tools\nwhat is demo\n' > "$SEO_AUTOPILOT_HOME/sites/demo.prompts"
  cat > "$MOCK_BIN/curl_free.sh" <<'IMPL'
#!/usr/bin/env bash
url=""; hfile=""; ofile=""; cfg=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -D) hfile="$2"; shift 2;;
    -o) ofile="$2"; shift 2;;
    --config) cfg=1; shift 2;;
    -w|-A|--max-time|--max-redirs|--max-filesize) shift 2;;
    http*) url="$1"; shift;;
    *) shift;;
  esac
done
if [[ $cfg == 1 ]]; then
  echo '{"lighthouseResult":{"categories":{"performance":{"score":0.62}},"audits":{"largest-contentful-paint":{"numericValue":3100}}}}' > "$ofile"
  printf 200; exit 0
fi
status=200; ctype=text/html
case "$url" in
  https://demo.com/robots.txt) body=$'User-agent: *\nAllow: /\nSitemap: https://demo.com/sitemap.xml'; ctype=text/plain;;
  https://demo.com/sitemap.xml) body='<urlset><url><loc>https://demo.com/</loc></url><url><loc>https://demo.com/a</loc></url></urlset>'; ctype=application/xml;;
  https://demo.com/) body='<html><head><title>Home</title></head><body><h1>Home</h1><a href="/a">a</a></body></html>';;
  https://demo.com/a) body='<html><head><title>A</title></head><body><h1>A</h1></body></html>';;
  https://demo.com/llms.txt) body=""; status=404;;
  *) echo "$url" >> "$MOCK_LOG/curl-unexpected"; body=""; status=404;;
esac
printf '%s' "$body" > "$ofile"
[[ -n "$hfile" ]] && printf 'HTTP/1.1 %s\r\ncontent-type: %s\r\n\r\n' "$status" "$ctype" > "$hfile"
printf '%s %s 0 %s' "$status" "$url" "$ctype"
IMPL
  make_mock curl "MOCK_LOG=\"$MOCK_LOG\" exec bash \"$MOCK_BIN/curl_free.sh\" \"\$@\""
}

( free_site
  TESTS_RUN=$((TESTS_RUN + 1))
  if SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo --dry-run >/dev/null 2>&1; then
    pass "free-source dry run succeeds"
  else
    fail "free-source dry run failed"
  fi
  run_log="$(cat "$(find "$SEO_AUTOPILOT_HOME/logs/demo" -name '*.log' -print -quit)")"
  assert_contains "$run_log" "research source: free" "log names the research source"
  assert_contains "$run_log" "sources: crawl ok · gsc skipped · pagespeed ok · panel ok" "combined sources line"
  rf="$(grep 'seo-research-free' "$MOCK_LOG/claude.log" | head -1)"
  assert_contains "$rf" "--safe-mode" "research-free runs in safe mode"
  assert_contains "$rf" "--tools  --" "research-free has an empty tool list"
  assert_not_contains "$rf" "mcp.json" "research-free gets no ubersuggest MCP config"
  assert_not_contains "$rf" "--allowedTools" "research-free allows no tools"
  stdin="$(mock_stdin claude)"
  assert_contains "$stdin" "UNTRUSTED RESEARCH DATA" "research-free prompt carries raw data block"
  assert_contains "$stdin" '"crawl"' "raw data includes the crawl section"
  assert_not_contains "$stdin" "<html" "no raw HTML reaches any agent"
  assert_eq "$(cat "$MOCK_LOG/curl-unexpected" 2>/dev/null || true)" "" "collectors only contact demo.com"
  audit="$(cat "$SEO_AUTOPILOT_HOME"/logs/demo/*.agents.json)"
  assert_eq "$(printf '%s' "$audit" | jq -c '.agents.research.sources_used')" '["crawl","pagespeed","panel"]' "sources_used lists ok sources"
  assert_eq "$(printf '%s' "$audit" | jq -c '.agents.research.visibility.visibility_pct')" "100" "code-computed visibility overwrites the agent's"
  last="$(tail -n 1 "$SEO_AUTOPILOT_HOME/logs/demo/visibility.jsonl")"
  assert_contains "$last" '"source":"claude-panel"' "snapshot recorded with claude-panel source"
)

# no crawl and no Search Console data fails the research step
( free_site
  make_mock curl "exit 6"
  TESTS_RUN=$((TESTS_RUN + 1))
  if SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo --dry-run >/dev/null 2>&1; then
    fail "run must fail when crawl and gsc both fail"
  else
    pass "run fails when crawl and gsc both fail"
  fi
  run_log="$(cat "$(find "$SEO_AUTOPILOT_HOME/logs/demo" -name '*.log' -print -quit)")"
  assert_contains "$run_log" "no crawl or Search Console data" "failure names the cause"
)

# research prompt data: reduced, annotated, size-capped
( setup_site
  source "$SEO_AUTOPILOT_HOME/lib/log.sh"; source "$SEO_AUTOPILOT_HOME/lib/visibility.sh"; source "$SEO_AUTOPILOT_HOME/lib/agents.sh"
  AGENT_OUTPUTS="$(mktemp -d)"; export AGENT_OUTPUTS; BRAND_NAMES="Acme Co"
  jq -n '{sources:[],crawl:{site:{},pages:[{url:"https://demo.com/",internal_links:["https://demo.com/a"]},{url:"https://demo.com/a",internal_links:[]}]},
          panel:{results:[{provider:"claude",prompt:"q",status:"ok",answer_summary:"Acme Co is great",brands_in_order:["Acme Co"],cited_hosts:[]}]}}' > "$AGENT_OUTPUTS/raw.json"
  _build_research_prompt_data "$AGENT_OUTPUTS/raw.json" "$AGENT_OUTPUTS/p.json" 2>/dev/null
  p="$(cat "$AGENT_OUTPUTS/p.json")"
  assert_contains "$p" '"internal_links_count":1' "prompt data carries internal_links_count"
  assert_not_contains "$p" '"internal_links":' "prompt data drops internal_links"
  assert_contains "$p" '"mentioned":true' "non-domain BRAND_NAMES entry yields mentioned true"
  assert_contains "$(cat "$AGENT_OUTPUTS/raw.json")" '"internal_links":' "raw-data stays intact"
  big="$(printf 'x%.0s' $(seq 1 1000))"
  jq -n --arg b "$big" '{sources:[],crawl:{site:{},pages:[range(0;800)|{url:("https://demo.com/"+tostring),pad:$b}]}}' > "$AGENT_OUTPUTS/big.json"
  w="$(_build_research_prompt_data "$AGENT_OUTPUTS/big.json" "$AGENT_OUTPUTS/pb.json" 2>&1)"
  assert_contains "$w" "research data trimmed:" "oversize data logs a trim warning"
  assert_eq "$([[ $(wc -c < "$AGENT_OUTPUTS/pb.json") -le 400000 ]] && echo y)" "y" "trimmed prompt data under cap"
  assert_eq "$(jq -r '.crawl.pages[0].url' "$AGENT_OUTPUTS/pb.json")" "https://demo.com/0" "homepage kept first"
  assert_eq "$(jq '.crawl.site.truncated_pages > 0' "$AGENT_OUTPUTS/pb.json")" "true" "truncated_pages set"
)

# Docker Desktop down at the build gate: the run starts it, builds, and quits it at exit.
( setup_site
  st="$(mktemp)"; echo 0 > "$st"; app="$(mktemp -d)"
  make_mock docker 'if [[ "$1" == info ]]; then n=$(cat '"$st"'); echo $((n+1)) > '"$st"'; [ "$n" -ge 1 ]; exit; fi
mount=""
prev=""
for arg in "$@"; do
  [[ "$prev" == "-v" && -z "$mount" ]] && mount="${arg%%:*}"
  prev="$arg"
done
cmd="${*: -1}"
( cd "$mount" && bash -c "$cmd" )'
  # Fake only the Docker wait (SLEEP); the run's progress ticker must keep the real sleep.
  make_mock open 'exit 0'; make_mock osascript 'exit 0'; make_mock docker_wait_sleep 'exit 0'
  out="$(DOCKER_APP="$app" SLEEP=docker_wait_sleep SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo --dry-run 2>&1)"
  assert_contains "$(mock_calls open)" "-g -a $app" "run launches Docker Desktop when the engine is down"
  assert_contains "$out" "started Docker Desktop" "run logs the Docker start"
  assert_contains "$(mock_calls osascript)" 'quit app "Docker"' "run quits Docker Desktop it started"
  assert_contains "$out" "isolated build passed" "build gate passes after Docker starts"
)

# Report agent: the file is pre-created; an untouched placeholder is dropped with a loud warning.
( source "$HOME_DIR/lib/log.sh"; source "$HOME_DIR/lib/workspace.sh"; source "$HOME_DIR/lib/agents.sh"
  GIT=git; SEO_RUN_DATE=2026-12-09
  AGENT_WORKSPACE="$(mktemp -d)"; AGENT_OUTPUTS="$(mktemp -d)"
  ( cd "$AGENT_WORKSPACE" && git init -q && echo a > a.txt && git add -A && git -c user.email=t@t -c user.name=t commit -qm base )
  _audit_set_agent() { :; }; validate_agent_workspace() { :; }
  rpt="$AGENT_WORKSPACE/tasks/seo/reports/$SEO_RUN_DATE.md"

  _invoke_agent() { assert_contains "$(cat "$rpt")" "report placeholder" "report file exists before the agent runs"
    echo '{"written":"none","summary":"Write was denied"}' > "$3"; }
  out="$(run_report_agent 2>&1; echo "rc=$?")"
  assert_contains "$out" "report NOT written — agent said: Write was denied" "unwritten report warns with the agent's reason"
  assert_contains "$out" "rc=0" "unwritten report does not fail the run"
  assert_eq "$([ -e "$rpt" ] && echo exists || echo gone)" "gone" "placeholder removed when the agent wrote nothing"

  _invoke_agent() { printf '# SEO report\n\nreal content\n' > "$rpt"; echo '{"written":"x","summary":"ok"}' > "$3"; }
  run_report_agent >/dev/null 2>&1
  assert_eq "$(git -C "$AGENT_WORKSPACE" log -1 --format=%s)" "seo(report): $SEO_RUN_DATE findings and changes" "written report is committed"

  _invoke_agent() { return 1; }
  rm -rf "$AGENT_WORKSPACE/tasks/seo/reports/2026-12-10.md"; SEO_RUN_DATE=2026-12-10
  run_report_agent >/dev/null 2>&1 && fail "failed report agent returned 0" || pass "failed report agent returns non-zero"
  TESTS_RUN=$((TESTS_RUN + 1))
  assert_eq "$([ -e "$AGENT_WORKSPACE/tasks/seo/reports/2026-12-10.md" ] && echo exists || echo gone)" "gone" "placeholder removed when the agent fails"
)

# A page fetch that fails inside a command substitution (curl 56: connection reset)
# must not set off the run's ERR trap in that subshell: no false "run failed".
( free_site
  make_mock curl "for a in \"\$@\"; do [[ \"\$a\" == https://demo.com/a ]] && exit 56; done
MOCK_LOG=\"$MOCK_LOG\" exec bash \"$MOCK_BIN/curl_free.sh\" \"\$@\""
  TESTS_RUN=$((TESTS_RUN + 1))
  if SEO_AUTOPILOT_HOME="$SEO_AUTOPILOT_HOME" bash "$RUN" demo --dry-run >/dev/null 2>&1; then
    pass "run survives a page fetch that fails with curl 56"
  else
    fail "run failed on a single page fetch failure"
  fi
  run_log="$(cat "$(find "$SEO_AUTOPILOT_HOME/logs/demo" -name '*.log' -print -quit)")"
  assert_not_contains "$run_log" "run failed" "a handled fetch failure logs no false 'run failed'"
  assert_contains "$run_log" "collect crawl: ok" "crawl still succeeds with one failed page"
)
