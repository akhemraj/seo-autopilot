#!/usr/bin/env bash
set -euo pipefail

AGENT_CATEGORIES=(meta schema a11y content aeo)

init_agent_audit() {
  AGENT_AUDIT="$SEO_AUTOPILOT_HOME/logs/$SLUG/$SEO_RUN_DATE.agents.json"
  mkdir -p "$(dirname "$AGENT_AUDIT")"
  jq -n \
    --arg slug "$SLUG" \
    --arg domain "$DOMAIN" \
    --arg run_date "$SEO_RUN_DATE" \
    '{
      schema_version: 1,
      slug: $slug,
      domain: $domain,
      run_date: $run_date,
      agents: {},
      summary: {
        findings: 0,
        tasks: 0,
        deferred: 0,
        tasks_by_category: {meta:0,schema:0,a11y:0,content:0,aeo:0}
      }
    }' > "$AGENT_AUDIT" || return 1
  chmod 600 "$AGENT_AUDIT"
  export AGENT_AUDIT
  log_info "agent audit: $AGENT_AUDIT"
}

_audit_output_is_safe() {
  local file="$1" secret
  for secret in "${GH_TOKEN:-}" "${SLACK_WEBHOOK_URL:-}" "${PAGESPEED_API_KEY:-}"; do
    [[ -z "$secret" ]] && continue
    if printf '%s\n' "$secret" | grep -F -q -f - "$file"; then
      return 1
    fi
  done
  command -v "${GITLEAKS:-gitleaks}" >/dev/null 2>&1 || return 1
  "${GITLEAKS:-gitleaks}" stdin --no-banner --redact < "$file" >/dev/null
}

_audit_set_agent() {
  local role="$1" file="$2" tmp
  [[ -n "${AGENT_AUDIT:-}" && -f "$AGENT_AUDIT" && -f "$file" ]] || return 0
  tmp="$(mktemp "$(dirname "$AGENT_AUDIT")/.agents.XXXXXX")"
  if _audit_output_is_safe "$file"; then
    jq --arg role "$role" --slurpfile value "$file" \
      '.agents[$role] = $value[0]' "$AGENT_AUDIT" > "$tmp" || {
        rm -f "$tmp"; return 1;
      }
  else
    jq --arg role "$role" \
      '.agents[$role] = {redacted:true, reason:"secret-like content omitted"}' \
      "$AGENT_AUDIT" > "$tmp" || {
        rm -f "$tmp"; return 1;
      }
    log_warn "$role audit output omitted because it matched a secret detector"
  fi
  chmod 600 "$tmp"
  mv -f "$tmp" "$AGENT_AUDIT"
}

_audit_set_summary() {
  local findings="$1" tasks="$2" deferred="$3" tmp
  tmp="$(mktemp "$(dirname "$AGENT_AUDIT")/.agents.XXXXXX")"
  jq \
    --argjson findings "$findings" \
    --argjson tasks "$tasks" \
    --argjson deferred "$deferred" \
    --slurpfile plan "$AGENT_OUTPUTS/plan.json" \
    '.summary.findings = $findings |
     .summary.tasks = $tasks |
     .summary.deferred = $deferred |
     .summary.tasks_by_category = {
       meta: ([$plan[0].tasks[] | select(.category=="meta")] | length),
       schema: ([$plan[0].tasks[] | select(.category=="schema")] | length),
       a11y: ([$plan[0].tasks[] | select(.category=="a11y")] | length),
       content: ([$plan[0].tasks[] | select(.category=="content")] | length),
       aeo: ([$plan[0].tasks[] | select(.category=="aeo")] | length)
     }' "$AGENT_AUDIT" > "$tmp" || {
       rm -f "$tmp"; return 1;
     }
  chmod 600 "$tmp"
  mv -f "$tmp" "$AGENT_AUDIT"
}

_write_agent_runtime_config() {
  local settings="$AGENT_RUN_DIR/settings.json"
  local mcp="$AGENT_RUN_DIR/mcp.json"
  jq -n --arg real "$REPO_PATH" \
    --arg home "$SEO_AUTOPILOT_HOME" \
    --arg keydir "${GSC_SERVICE_ACCOUNT_FILE:+$(dirname "$GSC_SERVICE_ACCOUNT_FILE")}" '{
    permissions: {
      # In Claude Code permission rules, one leading slash is relative to the
      # project root and two leading slashes mean filesystem-absolute. Agents
      # start in the isolated workspace, so these rules grant access only there.
      allow: ["Read(/**)", "Edit(/**)"],
      deny: ([
        "Read(//**/.env)", "Read(//**/.env.*)", "Read(//**/*.secrets)",
        "Read(//**/.git/**)", "Edit(//**/.git/**)",
        "Read(//**/.ssh/**)", "Read(//**/.aws/**)",
        "Read(//**/.npmrc)", "Read(//**/.netrc)",
        "Read(//**/.docker/**)", "Read(//**/.kube/**)",
        "Read(//**/.azure/**)", "Read(//**/.config/gh/**)",
        "Read(//**/.config/gcloud/**)", "Read(//**/*history)",
        "Read(/" + $real + "/**)", "Edit(/" + $real + "/**)",
        "Read(/" + $home + "/sites/**)", "Edit(/" + $home + "/sites/**)",
        "Read(/" + $home + "/logs/**)", "Edit(/" + $home + "/logs/**)"
      ] + (if $keydir == "" then [] else ["Read(/" + $keydir + "/**)"] end))
    },
    sandbox: {
      enabled: true,
      failIfUnavailable: true,
      allowUnsandboxedCommands: false
    }
  }' > "$settings" || return 1
  jq -n --arg url "${UBERSUGGEST_MCP_URL:-https://ubersuggest-mcp.neilpatelapi.com/mcp}" \
    '{mcpServers:{ubersuggest:{type:"http",url:$url,alwaysLoad:true}}}' > "$mcp" || return 1
  chmod 600 "$settings" "$mcp"
  jq -e . "$settings" "$mcp" >/dev/null || return 1
}

_agent_prompt() {
  local role="$1" category="${2:-}"
  local template="$SEO_AUTOPILOT_HOME/commands/agents/$role.md"
  [[ -f "$template" ]] || {
    log_err "missing agent prompt: $template"
    return 1
  }
  if [[ "$role" == "panel" ]]; then
    # The panel must behave like an ordinary assistant: the template and the
    # question only. No run config, NOTES, domain, brand or untrusted blocks.
    cat "$template"
    printf '\n\nQUESTION: %s\n' "${PANEL_QUESTION:-}"
    return 0
  fi
  {
    cat "$template"
    printf '\n\n--- TRUSTED RUN CONFIG ---\n'
    printf 'DOMAIN=%s\nUBERSUGGEST_TARGET=%s\nRUN_DATE=%s\n' \
      "$DOMAIN" "$UBERSUGGEST_TARGET" "$SEO_RUN_DATE"
    printf 'EDITABLE_GLOBS=%s\nEXCLUDE_GLOBS=%s\n' "$EDITABLE_GLOBS" "$EXCLUDE_GLOBS"
    printf 'MAX_FILES=%s\nMAX_NEW_PAGES=%s\nMAX_DIFF_LINES=%s\n' \
      "$MAX_FILES" "$MAX_NEW_PAGES" "$MAX_DIFF_LINES"
    printf 'CATEGORY=%s\nNOTES=%s\n' "$category" "$NOTES"
    printf '%s\n' '--- END TRUSTED RUN CONFIG ---'
    if [[ "$role" == "research-free" ]]; then
      if [[ -f "$AGENT_OUTPUTS/raw-data.prompt.json" ]]; then
        printf '\n--- UNTRUSTED RESEARCH DATA ---\n'
        cat "$AGENT_OUTPUTS/raw-data.prompt.json"
        printf '\n--- END UNTRUSTED RESEARCH DATA ---\n'
      fi
    elif [[ -f "$AGENT_OUTPUTS/findings.json" ]]; then
      printf '\n--- UNTRUSTED RESEARCH DATA ---\n'
      cat "$AGENT_OUTPUTS/findings.json"
      printf '\n--- END UNTRUSTED RESEARCH DATA ---\n'
    fi
    if [[ -f "$AGENT_OUTPUTS/plan.json" ]]; then
      printf '\n--- UNTRUSTED PLAN DATA ---\n'
      cat "$AGENT_OUTPUTS/plan.json"
      printf '\n--- END UNTRUSTED PLAN DATA ---\n'
    fi
    if [[ "$role" == "implement" && -f "$AGENT_OUTPUTS/plan.json" ]]; then
      printf '\n--- TRUSTED EXACT PATH ALLOWLIST FOR %s ---\n' "$category"
      jq -r --arg category "$category" \
        '.tasks[] | select(.category == $category) | .paths[]' \
        "$AGENT_OUTPUTS/plan.json" | sort -u
      printf '%s\n' '--- END TRUSTED EXACT PATH ALLOWLIST ---'
    fi
    if [[ "$role" == "revise" && -f "$AGENT_OUTPUTS/review.json" ]]; then
      printf '\n--- UNTRUSTED REVIEW FINDINGS ---\n'
      cat "$AGENT_OUTPUTS/review.json"
      printf '\n--- END UNTRUSTED REVIEW FINDINGS ---\n'
      printf '%s\n' '--- TRUSTED EXACT REVIEW-REVISION PATH ALLOWLIST ---'
      cat "$AGENT_OUTPUTS/revise-paths.txt"
      printf '%s\n' '--- END TRUSTED EXACT REVIEW-REVISION PATH ALLOWLIST ---'
    fi
    if [[ "$role" == "report" ]]; then
      local snapshot_source=claude-panel history
      [[ "${RESEARCH_SOURCE:-free}" == "ubersuggest" ]] && snapshot_source=ubersuggest
      history="$(visibility_history_for_report "$snapshot_source")"
      if [[ -n "$history" ]]; then
        printf '\n--- TRUSTED VISIBILITY HISTORY (oldest first, one JSON object per run) ---\n'
        printf '%s\n' "$history"
        printf '%s\n' '--- END TRUSTED VISIBILITY HISTORY ---'
      fi
    fi
    if [[ "$role" == "report" ]]; then
      local c
      printf '\n--- UNTRUSTED SPECIALIST DEFERRALS (work intentionally not done; needs a human or a later run) ---\n'
      for c in "${AGENT_CATEGORIES[@]}"; do
        [[ -f "$AGENT_OUTPUTS/$c.json" ]] || continue
        jq -c --arg category "$c" '{category: $category, deferred: (.deferred // [])} | select(.deferred | length > 0)' \
          "$AGENT_OUTPUTS/$c.json" 2>/dev/null || true
      done
      printf '%s\n' '--- END UNTRUSTED SPECIALIST DEFERRALS ---'
    fi
    if [[ "$role" == "fix" && -f "$AGENT_OUTPUTS/build.log" ]]; then
      printf '\n--- UNTRUSTED BUILD OUTPUT (LAST 200 LINES) ---\n'
      tail -200 "$AGENT_OUTPUTS/build.log"
      printf '\n--- END UNTRUSTED BUILD OUTPUT ---\n'
    fi
    if [[ "$role" == "report" || "$role" == "review" || "$role" == "revise" ]]; then
      printf '\n--- UNTRUSTED CANDIDATE DIFF ---\n'
      $GIT -C "$AGENT_WORKSPACE" --no-pager diff --no-ext-diff \
        "${AGENT_BASE_SHA}...HEAD"
      printf '\n--- END UNTRUSTED CANDIDATE DIFF ---\n'
    fi
  }
}

_agent_raw_is_transient_error() {
  local raw="$1"
  [[ -s "$raw" ]] || return 1
  jq -e '
    (.is_error == true or .terminal_reason == "api_error") and
    (
      ((.api_error_status // 0) as $status |
        ([429, 500, 502, 503, 504, 529] | index($status)) != null) or
      ((.result // "") | test(
        "overload|rate.?limit|temporar|try again|service unavailable|gateway timeout|" +
        "connection (closed|reset|error|refused)|mid-response|socket hang up|" +
        "ECONNRESET|ECONNREFUSED|ETIMEDOUT|timed out|network error|fetch failed";
        "i"
      ))
    )
  ' "$raw" >/dev/null 2>&1
}

_invoke_agent() {
  local role="$1" tools="$2" output="$3" category="${4:-}"
  local prompt="$AGENT_RUN_DIR/$role${category:+-$category}.prompt"
  local raw="$AGENT_RUN_DIR/$role${category:+-$category}.raw"
  local schema="$SEO_AUTOPILOT_HOME/commands/agents/schemas/$role.json"
  local attempt rc status max_attempts=3
  # Only the panel role may search the web; every other role keeps WebSearch denied.
  local disallowed="Bash,Skill,WebFetch,WebSearch,NotebookEdit"
  [[ "$role" == "panel" ]] && disallowed="Bash,Skill,WebFetch,NotebookEdit"
  _agent_prompt "$role" "$category" > "$prompt" || return 1
  chmod 600 "$prompt"

  local args=(
    -p
    --setting-sources ""
    --disable-slash-commands
    --no-session-persistence
    --name "seo-$role${category:+-$category}"
    --permission-mode dontAsk
    --settings "$AGENT_RUN_DIR/settings.json"
    --tools "$tools"
    --disallowedTools "$disallowed"
    --output-format json
  )
  # Safe mode disables all MCP servers, including the explicit strict config.
  # The research agent instead uses empty filesystem setting sources, no
  # built-in tools, disabled slash commands, and the single strict MCP config.
  [[ "$role" == "research" ]] || args+=(--safe-mode)
  [[ -f "$schema" ]] || {
    log_err "missing agent output schema: $schema"
    return 1
  }
  args+=(--json-schema "$(jq -c . "$schema")")
  if [[ "$role" == "research" ]]; then
    args+=(--mcp-config "$AGENT_RUN_DIR/mcp.json" --strict-mcp-config
      --allowedTools "${UBER_TOOLS:-mcp__ubersuggest__*}")
  else
    args+=(--mcp-config '{"mcpServers":{}}' --strict-mcp-config)
    [[ "$role" == "panel" ]] && args+=(--allowedTools WebSearch)
  fi

  # The panel has no file tools; run it from an empty directory so no repo
  # CLAUDE.md/AGENTS.md (which may name the brand) can ever load.
  local cwd="$AGENT_WORKSPACE"
  if [[ "$role" == "panel" ]]; then
    cwd="$AGENT_RUN_DIR/panel-cwd"
    [[ -d "$cwd" ]] || mkdir -m 700 "$cwd" || return 1
  fi

  for (( attempt=1; attempt<=max_attempts; attempt++ )); do
    rc=0
    (
      cd "$cwd"
      env -u GH_TOKEN -u SLACK_WEBHOOK_URL -u PAGESPEED_API_KEY -u GSC_SERVICE_ACCOUNT_FILE \
        CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 \
        "$CLAUDE" "${args[@]}" < "$prompt" > "$raw"
    ) || rc=$?

    if _agent_raw_is_transient_error "$raw"; then
      status="$(jq -r '.api_error_status // "unknown"' "$raw" 2>/dev/null || echo unknown)"
      if [[ "$attempt" -lt "$max_attempts" ]]; then
        log_warn "$role${category:+/$category} agent received transient API error $status; retrying ($attempt/$max_attempts)"
        "${SLEEP:-sleep}" "$(( attempt * 5 ))"
        continue
      fi
      log_err "$role${category:+/$category} agent failed after $max_attempts attempts (transient API error $status)"
      return 1
    fi

    if [[ "$rc" -ne 0 ]]; then
      log_err "$role${category:+/$category} agent process failed (rc=$rc)"
      return "$rc"
    fi
    if ! jq -e . "$raw" >/dev/null 2>&1; then
      log_err "$role${category:+/$category} agent returned invalid JSON"
      return 1
    fi
    if jq -e '.is_error == true or .terminal_reason == "api_error"' \
      "$raw" >/dev/null 2>&1; then
      status="$(jq -r '.api_error_status // "unknown"' "$raw")"
      log_err "$role${category:+/$category} agent returned API error $status"
      return 1
    fi
    break
  done

  jq -e '
    if has("structured_output") then .structured_output
    elif (.result? | type) == "string" then
      (.result as $result |
        try ($result | fromjson) catch {summary:$result})
    else . end
  ' "$raw" > "$output" || return 1
  chmod 600 "$output"
}

run_research_agent() {
  if [[ "${RESEARCH_SOURCE:-free}" == "ubersuggest" ]]; then
    _run_research_ubersuggest
  else
    _run_research_free
  fi
}

# Reduced, annotated copy of raw-data.json for the prompt: internal_links
# become a count (code alone needs them), panel results carry code-computed
# mentioned/rank, and crawl pages are trimmed from the end past the size cap.
_build_research_prompt_data() { # raw_json out_json
  local raw="$1" out="$2" cap=400000 omitted=0 total tmp
  tmp="$(mktemp "$AGENT_OUTPUTS/.prompt.XXXXXX")" || return 1
  annotate_panel_mentions "$raw" | jq -c '
    if (.crawl.pages | type) == "array" then
      .crawl.pages |= map(if has("internal_links") then
        del(.internal_links) + {internal_links_count: ((.internal_links // []) | length)} else . end)
    else . end' > "$tmp" || { rm -f "$tmp"; return 1; }
  if [[ "$(wc -c < "$tmp" | tr -d ' ')" -gt "$cap" ]]; then
    total="$(jq '.crawl.pages | length' "$tmp")"
    local keep="$total" next
    while [[ "$keep" -gt 1 ]]; do
      keep=$(( keep - (keep + 9) / 10 ))
      [[ "$keep" -lt 1 ]] && keep=1
      jq -c --argjson k "$keep" --argjson t "$total" \
        '.crawl.pages |= .[:$k] | .crawl.site.truncated_pages = ($t - $k)' "$tmp" > "$tmp.n" \
        || { rm -f "$tmp" "$tmp.n"; return 1; }
      next="$(wc -c < "$tmp.n" | tr -d ' ')"
      omitted=$(( total - keep ))
      [[ "$next" -le "$cap" ]] && break
    done
    jq -c --argjson k "$keep" --argjson t "$total" \
      '.crawl.pages |= .[:$k] | .crawl.site.truncated_pages = ($t - $k)' "$tmp" > "$tmp.n" || return 1
    mv -f "$tmp.n" "$tmp"
    log_warn "research data trimmed: $omitted crawl pages omitted"
  fi
  chmod 600 "$tmp"
  mv -f "$tmp" "$out"
}

_run_research_free() {
  local raw="$AGENT_OUTPUTS/raw-data.json" findings="$AGENT_OUTPUTS/findings.json"
  local vis tmp used line
  if ! collect_raw_data "$raw"; then
    log_err "no crawl or Search Console data"
    return 1
  fi
  line="$(jq -r '[.sources[] | "\(.name) \(.status)"] | join(" · ")' "$raw")"
  log_info "sources: $line"
  _build_research_prompt_data "$raw" "$AGENT_OUTPUTS/raw-data.prompt.json" || return 1
  _invoke_agent research-free "" "$findings" || return 1
  jq -e '.findings | type == "array"' "$findings" >/dev/null || return 1
  vis=""
  if ! vis="$(compute_visibility "$raw")"; then
    log_warn "could not compute AI visibility from $raw"
    vis=""
  fi
  used="$(jq -c '[.sources[] | select(.status == "ok") | .name]' "$raw")" || return 1
  tmp="$(mktemp "$AGENT_OUTPUTS/.findings.XXXXXX")"
  jq --argjson used "$used" --arg vis "$vis" '
    del(.visibility) + {sources_used: $used}
    + (if $vis == "" then {} else {visibility: ($vis | fromjson)} end)' \
    "$findings" > "$tmp" || { rm -f "$tmp"; return 1; }
  chmod 600 "$tmp"
  mv -f "$tmp" "$findings"
  _audit_set_agent research "$findings" || return 1
  record_visibility_snapshot "$findings" claude-panel || return 1
  local n aeo summary
  n="$(jq '.findings | length' "$findings")"
  aeo="$(jq '[.findings[] | select(.kind=="aeo")] | length' "$findings")"
  log_info "research: $n finding(s) · aeo $aeo · sources: $(jq -r '.sources_used | join(", ")' "$findings")"
  summary="$(visibility_summary_line claude-panel)"
  if [[ -n "$summary" ]]; then
    log_info "$summary"
  else
    log_skip "no AI visibility data (no prompts file or no panel answers)"
  fi
}

_run_research_ubersuggest() {
  _invoke_agent research "" "$AGENT_OUTPUTS/findings.json" || return 1
  jq -e '.findings | type == "array"' "$AGENT_OUTPUTS/findings.json" >/dev/null \
    || return 1
  jq -e '.tools_used | type == "array" and
    any(.[]; startswith("mcp__ubersuggest__"))' \
    "$AGENT_OUTPUTS/findings.json" >/dev/null || {
      log_err "research agent did not report any Ubersuggest tool usage"
      return 1
    }
  _audit_set_agent research "$AGENT_OUTPUTS/findings.json" || return 1
  record_visibility_snapshot "$AGENT_OUTPUTS/findings.json" ubersuggest || return 1
  local findings tools aeo visibility
  findings="$(jq '.findings | length' "$AGENT_OUTPUTS/findings.json")"
  aeo="$(jq '[.findings[] | select(.kind=="aeo")] | length' "$AGENT_OUTPUTS/findings.json")"
  tools="$(jq -r '.tools_used | join(", ")' "$AGENT_OUTPUTS/findings.json")"
  log_info "research: $findings finding(s) · aeo $aeo · tools: $tools"
  visibility="$(visibility_summary_line ubersuggest)"
  if [[ -n "$visibility" ]]; then
    log_info "$visibility"
  else
    log_skip "no AI visibility data (no Ubersuggest brand for $UBERSUGGEST_TARGET?)"
  fi
}

run_planning_agent() {
  _invoke_agent plan "Read,Grep,Glob" "$AGENT_OUTPUTS/plan.json" || return 1
  jq -e '.tasks | type == "array"' "$AGENT_OUTPUTS/plan.json" >/dev/null \
    || return 1
  _audit_set_agent plan "$AGENT_OUTPUTS/plan.json" || return 1
  local findings tasks deferred meta schema a11y content aeo
  findings="$(jq '.findings | length' "$AGENT_OUTPUTS/findings.json")"
  tasks="$(jq '.tasks | length' "$AGENT_OUTPUTS/plan.json")"
  deferred="$(jq '(.deferred // []) | length' "$AGENT_OUTPUTS/plan.json")"
  meta="$(jq '[.tasks[] | select(.category=="meta")] | length' "$AGENT_OUTPUTS/plan.json")"
  schema="$(jq '[.tasks[] | select(.category=="schema")] | length' "$AGENT_OUTPUTS/plan.json")"
  a11y="$(jq '[.tasks[] | select(.category=="a11y")] | length' "$AGENT_OUTPUTS/plan.json")"
  content="$(jq '[.tasks[] | select(.category=="content")] | length' "$AGENT_OUTPUTS/plan.json")"
  aeo="$(jq '[.tasks[] | select(.category=="aeo")] | length' "$AGENT_OUTPUTS/plan.json")"
  _audit_set_summary "$findings" "$tasks" "$deferred" || return 1
  log_info "plan: $tasks task(s) · meta $meta · schema $schema · a11y $a11y · content $content · aeo $aeo · deferred $deferred"
}

run_category_agents() {
  local category before
  for category in "${AGENT_CATEGORIES[@]}"; do
    log_info "agent: $category specialist"
    before="$($GIT -C "$AGENT_WORKSPACE" rev-parse HEAD)"
    if ! _invoke_agent implement "Read,Grep,Glob,Edit,Write" \
      "$AGENT_OUTPUTS/$category.json" "$category"; then
      $GIT -C "$AGENT_WORKSPACE" reset --hard -q "$before"
      log_err "$category agent failed; refusing a partial implementation"
      return 1
    fi
    _audit_set_agent "$category" "$AGENT_OUTPUTS/$category.json" || return 1
    jq -e --arg category "$category" '
      .category == $category and
      (.changed | type == "array") and
      (.skipped | type == "array") and
      (.blocked | type == "array")
    ' "$AGENT_OUTPUTS/$category.json" >/dev/null || {
      log_err "$category agent returned an invalid implementation status"
      $GIT -C "$AGENT_WORKSPACE" reset --hard -q "$before"
      return 1
    }
    if [[ "$(jq '.blocked | length' "$AGENT_OUTPUTS/$category.json")" -gt 0 ]]; then
      log_err "$category agent was blocked: $(jq -r '[.blocked[] | "\(.path): \(.reason)"] | join(" | ")' "$AGENT_OUTPUTS/$category.json")"
      log_err "$category agent was blocked; refusing to report a partial success"
      $GIT -C "$AGENT_WORKSPACE" reset --hard -q "$before"
      return 1
    fi
    # Deferrals are intentional non-work (cap budget, facts a human must
    # supply, claims outside the allowlist). They are surfaced in the report,
    # never treated as a failed implementation.
    local deferred_n
    deferred_n="$(jq '(.deferred // []) | length' "$AGENT_OUTPUTS/$category.json")"
    [[ "$deferred_n" -gt 0 ]] &&
      log_warn "$category: $deferred_n deferred item(s) for the report — $(jq -r '[.deferred[] | .path] | join(", ")' "$AGENT_OUTPUTS/$category.json")"
    if agent_workspace_has_changes; then
      local changed planned f
      local unplanned=()
      changed="$($GIT -C "$AGENT_WORKSPACE" status --porcelain --untracked-files=all | sed 's/^...//')"
      planned="$(jq -r --arg category "$category" \
        '.tasks[] | select(.category == $category) | .paths[]' \
        "$AGENT_OUTPUTS/plan.json")"
      while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        printf '%s\n' "$planned" | grep -Fqx -- "$f" ||
          unplanned+=("$f")
      done <<< "$changed"
      if [[ "${#unplanned[@]}" -gt 0 ]]; then
        log_err "$category agent changed ${#unplanned[@]} unplanned path(s): ${unplanned[*]}"
        log_err "planner must explicitly authorize every companion path"
        return 1
      fi
      # Commit first: the guards diff BASE...HEAD, so pending edits would
      # otherwise go unchecked here and surface one agent later, blamed on it.
      commit_agent_changes "$category" || return 1
      validate_agent_workspace || {
        $GIT -C "$AGENT_WORKSPACE" reset --hard -q "$before"
        log_err "$category agent's changes failed validation; discarded"
        return 1
      }
      log_info "$category: $(printf '%s\n' "$changed" | grep -c . || true) changed file(s) accepted"
    else
      log_skip "$category agent made no changes"
    fi
  done
}

REPORT_PLACEHOLDER="<!-- seo-autopilot: report placeholder, replace this whole file -->"

run_report_agent() {
  local expected="tasks/seo/reports/$SEO_RUN_DATE.md" placeholder=0
  # Create the report file up front so the agent only edits an existing file;
  # a run once lost its report because creating a new file was denied.
  if [[ ! -e "$AGENT_WORKSPACE/$expected" ]]; then
    mkdir -p "$(dirname "$AGENT_WORKSPACE/$expected")"
    printf '%s\n' "$REPORT_PLACEHOLDER" > "$AGENT_WORKSPACE/$expected"
    placeholder=1
  fi
  _invoke_agent report "Read,Grep,Glob,Edit,Write" "$AGENT_OUTPUTS/report.json" || {
    [[ "$placeholder" -eq 0 ]] || rm -f "$AGENT_WORKSPACE/$expected"
    return 1
  }
  _audit_set_agent report "$AGENT_OUTPUTS/report.json" || return 1
  if [[ ! -s "$AGENT_WORKSPACE/$expected" ]] || grep -qF "$REPORT_PLACEHOLDER" "$AGENT_WORKSPACE/$expected"; then
    if [[ "$placeholder" -eq 1 ]]; then
      rm -f "$AGENT_WORKSPACE/$expected"
    else
      $GIT -C "$AGENT_WORKSPACE" checkout -q -- "$expected" 2>/dev/null || rm -f "$AGENT_WORKSPACE/$expected"
    fi
    log_warn "report NOT written — agent said: $(jq -r '.summary // "no summary"' "$AGENT_OUTPUTS/report.json" 2>/dev/null | cut -c1-300)"
    return 0
  fi
  if agent_workspace_has_changes; then
    local changed
    changed="$($GIT -C "$AGENT_WORKSPACE" status --porcelain --untracked-files=all | sed 's/^...//')"
    [[ "$changed" == "$expected" ]] || {
      log_err "report agent may write only $expected"
      return 1
    }
    validate_agent_workspace || return 1
    $GIT -C "$AGENT_WORKSPACE" add -A
    $GIT -C "$AGENT_WORKSPACE" -c core.hooksPath=/dev/null \
      commit -q -m "seo(report): $SEO_RUN_DATE findings and changes"
  fi
}

_review_summary() { # review.json -> "N critical · M high · K medium/low — paths"
  jq -r '
    (.findings // []) as $f |
    "\([$f[] | select(.severity=="critical")] | length) critical · " +
    "\([$f[] | select(.severity=="high")] | length) high · " +
    "\([$f[] | select(.severity=="medium" or .severity=="low")] | length) medium/low" +
    (([$f[] | select(.severity=="critical" or .severity=="high") | .path] | unique) as $p |
     if ($p | length) > 0 then " — " + ($p | join(", ")) else "" end)
  ' "$1" 2>/dev/null || true
}

review_has_critical() { # review.json
  jq -e 'any((.findings // [])[]; .severity == "critical")' "$1" >/dev/null 2>&1
}

run_review_agent() {
  _invoke_agent review "Read,Grep,Glob" "$AGENT_OUTPUTS/review.json" || return 1
  _audit_set_agent review "$AGENT_OUTPUTS/review.json" || return 1
  jq -e '.approved == true' "$AGENT_OUTPUTS/review.json" >/dev/null || {
    log_warn "review rejected the candidate: $(_review_summary "$AGENT_OUTPUTS/review.json")"
    return 1
  }
}

review_open_findings_file() { printf '%s' "$AGENT_OUTPUTS/review-open.md"; }

# Record the findings a human must judge. Called only for a candidate the
# reviewer still rejects after its one revision pass and that holds no
# critical finding; run.sh turns REVIEW_OPEN into a draft PR (needs-review).
_flag_review_open() { # review.json
  local file="$1" out line
  out="$(review_open_findings_file)"
  REVIEW_OPEN=1
  {
    printf '## Reviewer findings still open — needs-review\n\n'
    printf 'The read-only reviewer did not approve this candidate after its one revision pass. It is published as a draft so a human can judge; nothing was merged.\n\n'
    jq -r '(.findings // [])[] | . as $f |
      "- **\($f.severity)** `\($f.path)`" +
      ((($f.paths // []) | map(select(. != $f.path))) as $more |
        if ($more | length) > 0 then " (also " + ($more | join(", ")) + ")" else "" end) +
      ": \($f.reason)"' "$file"
    printf '\n_Reviewer summary:_ %s\n' "$(jq -r '.summary // ""' "$file")"
  } > "$out"
  chmod 600 "$out"
  while IFS= read -r line; do
    [[ -n "$line" ]] && log_warn "open finding: $line"
  done < <(jq -r '(.findings // [])[] | select(.severity=="critical" or .severity=="high") |
    "[\(.severity)] \(.path): \(.reason | .[0:300])"' "$file")
}

run_review_revision_agent() {
  local paths_file="$AGENT_OUTPUTS/revise-paths.txt"
  local candidate_paths changed path
  local unapproved=()

  # A finding may name one path or several (`paths`); the revision allowlist
  # is the union, so a pattern flagged across sibling files can be fixed in one
  # pass instead of failing the run on the files the reviser could not touch.
  jq -r '
    (.findings // [])[] |
    select(.severity == "critical" or .severity == "high") |
    (.path, ((.paths // [])[])) |
    select(type == "string" and length > 0)
  ' "$AGENT_OUTPUTS/review.json" | sort -u > "$paths_file"
  [[ -s "$paths_file" ]] || {
    log_err "review rejected the candidate without an actionable critical/high path"
    return 1
  }

  candidate_paths="$($GIT -C "$AGENT_WORKSPACE" diff --name-only \
    "${AGENT_BASE_SHA}...HEAD")"
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    printf '%s\n' "$candidate_paths" | grep -Fqx -- "$path" ||
      unapproved+=("$path")
  done < "$paths_file"
  if [[ "${#unapproved[@]}" -gt 0 ]]; then
    log_err "review revision requested paths outside the candidate diff: ${unapproved[*]}"
    return 1
  fi

  _invoke_agent revise "Read,Grep,Glob,Edit,Write" \
    "$AGENT_OUTPUTS/revise.json" || return 1
  _audit_set_agent revise "$AGENT_OUTPUTS/revise.json" || return 1
  jq -e '
    (.changed | type == "array") and
    (.skipped | type == "array") and
    (.blocked | type == "array")
  ' "$AGENT_OUTPUTS/revise.json" >/dev/null || {
    log_err "review revision agent returned an invalid status"
    return 1
  }
  [[ "$(jq '.blocked | length' "$AGENT_OUTPUTS/revise.json")" -eq 0 ]] || {
    log_err "review revision agent was blocked"
    return 1
  }
  agent_workspace_has_changes || {
    log_err "review revision agent made no changes"
    return 1
  }

  changed="$($GIT -C "$AGENT_WORKSPACE" status --porcelain \
    --untracked-files=all | sed 's/^...//')"
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    grep -Fqx -- "$path" "$paths_file" || {
      log_err "review revision agent changed an unauthorized path: $path"
      return 1
    }
  done <<< "$changed"

  local before; before="$($GIT -C "$AGENT_WORKSPACE" rev-parse HEAD)"
  commit_agent_changes review-fix || return 1
  validate_agent_workspace || {
    $GIT -C "$AGENT_WORKSPACE" reset --hard -q "$before"
    log_err "review revision changes failed validation; discarded"
    return 1
  }
  log_info "review revision: $(printf '%s\n' "$changed" | grep -c . || true) changed file(s) accepted"
}

# Review policy, in order:
#   1. An unchanged candidate is not reviewed twice — a second pass over the
#      same bytes only adds model variance and cost.
#   2. The first rejection gets exactly one path-locked revision pass, then a
#      refreshed report and an independent re-review.
#   3. A candidate still rejected after that is published as a DRAFT PR
#      (needs-review) carrying the open findings, so an hour of reviewed work
#      reaches a human instead of being discarded.
#   4. A critical finding (security or integrity) that survives always aborts.
ensure_review_approved() {
  local head; head="$($GIT -C "$AGENT_WORKSPACE" rev-parse HEAD)"
  if [[ "${REVIEW_VERDICT_SHA:-}" == "$head" ]]; then
    log_skip "candidate unchanged since the last review verdict — not re-reviewing"
    return 0
  fi
  if run_review_agent; then
    REVIEW_VERDICT_SHA="$head"
    return 0
  fi
  if [[ "${REVIEW_REVISION_USED:-0}" -eq 0 ]]; then
    REVIEW_REVISION_USED=1
    cp "$AGENT_OUTPUTS/review.json" "$AGENT_OUTPUTS/review-initial.json"
    _audit_set_agent review_initial "$AGENT_OUTPUTS/review-initial.json" || return 1
    log_warn "review rejected candidate — attempting one path-locked revision pass"
    if run_review_revision_agent; then
      # The report was written before review. Refresh it so the final artifact
      # describes the revised candidate rather than the rejected version.
      run_report_agent || return 1
      head="$($GIT -C "$AGENT_WORKSPACE" rev-parse HEAD)"
      if run_review_agent; then
        REVIEW_VERDICT_SHA="$head"
        return 0
      fi
    else
      log_warn "revision pass produced no acceptable change — the reviewed candidate stands as is"
      $GIT -C "$AGENT_WORKSPACE" reset --hard -q "$head"
      $GIT -C "$AGENT_WORKSPACE" clean -fdq
      cp "$AGENT_OUTPUTS/review-initial.json" "$AGENT_OUTPUTS/review.json"
    fi
  fi
  if review_has_critical "$AGENT_OUTPUTS/review.json"; then
    log_err "review holds a critical finding after the revision pass — aborting: $(_review_summary "$AGENT_OUTPUTS/review.json")"
    return 1
  fi
  _flag_review_open "$AGENT_OUTPUTS/review.json"
  REVIEW_VERDICT_SHA="$head"
  log_warn "review still rejects the candidate — it will be published as a DRAFT (needs-review) with the open findings"
  return 0
}

run_fix_agent() {
  local build_log="$1"
  cp "$build_log" "$AGENT_OUTPUTS/build.log"
  _invoke_agent fix "Read,Grep,Glob,Edit,Write" "$AGENT_OUTPUTS/fix.json" || return 1
  _audit_set_agent fix "$AGENT_OUTPUTS/fix.json"
}

run_agentic_workflow() {
  _write_agent_runtime_config || return 1
  init_agent_audit || return 1
  log_info "research source: ${RESEARCH_SOURCE:-free}"
  run_research_agent || return 1
  log_info "agent: read-only planner"
  run_planning_agent || return 1
  if [[ "$(jq '.tasks | length' "$AGENT_OUTPUTS/plan.json")" -eq 0 ]]; then
    log_skip "planner produced no actionable tasks; specialists skipped"
    return 0
  fi
  run_category_agents || return 1
  if [[ "$($GIT -C "$AGENT_WORKSPACE" rev-list --count "${AGENT_BASE_SHA}..HEAD")" -eq 0 ]]; then
    log_err "planner produced actionable tasks, but specialists produced no source changes"
    return 1
  fi
  log_info "agent: report writer"
  run_report_agent || return 1
  log_info "agent: read-only reviewer"
  ensure_review_approved || return 1
}
