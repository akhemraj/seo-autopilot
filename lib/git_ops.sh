#!/usr/bin/env bash
set -euo pipefail
GIT=${GIT:-git}

glob_to_regex() { # glob -> anchored ERE
  local g="$1" out="" i c
  # escape ERE metacharacters except * ? which we translate
  for (( i=0; i<${#g}; i++ )); do
    c="${g:$i:1}"
    case "$c" in
      '*') out+="__STAR__" ;;
      '?') out+="." ;;
      '.'|'+'|'('|')'|'['|']'|'{'|'}'|'^'|'$'|'|'|'\\') out+="\\$c" ;;
      *) out+="$c" ;;
    esac
  done
  out="${out//__STAR____STAR__/.*}"   # ** -> .*
  out="${out//__STAR__/[^/]*}"        # *  -> [^/]*
  printf '^%s$' "$out"
}

_in_repo() { cd "$REPO_PATH"; }

# Guard rejections must survive into the run log, not just the terminal;
# tests source this file without log.sh, so fall back to plain stderr there.
_guard_err() {
  if declare -F log_err >/dev/null 2>&1; then log_err "$*"; else printf '%s\n' "$*" >&2; fi
}

_guard_warn() {
  if declare -F log_warn >/dev/null 2>&1; then log_warn "$*"; else printf '%s\n' "$*" >&2; fi
}

_run_report_path() { printf '%s' "tasks/seo/reports/$SEO_RUN_DATE.md"; }

# A scheduled run that was missed during sleep fires on wake, often before the
# network is back; a single un-retried fetch then kills the whole week's run
# before any agent starts. Bound each attempt (libcurl aborts a transfer that
# stays under 1 KB/s for FETCH_LOW_SPEED_TIME seconds, instead of waiting out
# the OS receive timeout) and retry a few times with a growing pause.
fetch_origin_with_retry() {
  local max="${FETCH_ATTEMPTS:-3}" low_speed_time="${FETCH_LOW_SPEED_TIME:-60}" attempt
  for (( attempt=1; attempt<=max; attempt++ )); do
    if $GIT -c http.lowSpeedLimit=1000 -c "http.lowSpeedTime=$low_speed_time" fetch --quiet; then
      return 0
    fi
    if [[ "$attempt" -lt "$max" ]]; then
      _guard_warn "fetch from origin failed (network not ready?) — retrying ($attempt/$max)"
      "${SLEEP:-sleep}" "$(( attempt * 15 ))"
    fi
  done
  _guard_err "could not reach origin after $max fetch attempts — aborting before any agent runs"
  return 1
}

preflight_repo() {
  _in_repo
  if [[ -n "$($GIT status --porcelain)" ]]; then
    _guard_err "working tree not clean in $REPO_PATH — aborting"; return 1
  fi
  # Explicit returns: callers may invoke this inside `if`, where set -e is off.
  fetch_origin_with_retry || return 1
  $GIT checkout --quiet "$BASE_BRANCH" || return 1
  # Only fast-forward if the branch actually tracks an upstream (fresh/test
  # repos with a remote but no push yet — e.g. `git init && git remote add` —
  # have none; a normal `git clone` always does). The fetch above already
  # brought the upstream in, so merge it directly rather than `pull`, which
  # would be a second, un-retried network round-trip. Fail-closed: a tracked
  # branch still must fast-forward cleanly.
  if $GIT rev-parse --abbrev-ref --symbolic-full-name '@{u}' >/dev/null 2>&1; then
    $GIT merge --ff-only --quiet '@{u}' || return 1
  fi
}

create_branch() {
  _in_repo
  local b="seo/weekly-${SEO_RUN_DATE}"
  # This namespace is orchestrator-owned. Rebuild it from the refreshed base on
  # every run so a same-week retry cannot inherit stale or rejected changes.
  $GIT checkout --quiet -B "$b" "$BASE_BRANCH"
  printf '%s' "$b"
}

changed_files() { _in_repo; $GIT diff --name-only "${BASE_BRANCH}...HEAD"; }

assert_clean_worktree() {
  _in_repo
  if [[ -n "$($GIT status --porcelain)" ]]; then
    _guard_err "working tree became dirty after the edit/build step — refusing to build or publish uncommitted changes"
    return 1
  fi
}

scope_guard() {
  _in_repo
  local files; files="$(changed_files)"
  [[ -z "$files" ]] && return 0
  # exclude-glob check — split EXCLUDE_GLOBS WITHOUT pathname expansion
  local globs; read -ra globs <<< "$EXCLUDE_GLOBS"
  local glob re f offend=()
  while IFS= read -r f; do
    [[ -z "$f" ]] && continue
    for glob in "${globs[@]}"; do
      re="$(glob_to_regex "$glob")"
      if [[ "$f" =~ $re ]]; then offend+=("$f"); break; fi
    done
  done <<< "$files"
  if [[ ${#offend[@]} -gt 0 ]]; then
    _guard_err "scope_guard: changed files match EXCLUDE_GLOBS: ${offend[*]}"; return 1
  fi
  # Dependency definitions are a non-configurable trust boundary. The
  # dependency preparation phase may use network access, so agents can never
  # change package manifests, lockfiles, or package-manager configuration.
  local dependency_files=()
  while IFS= read -r f; do
    case "/$f" in
      */package.json|*/package-lock.json|*/npm-shrinkwrap.json|*/yarn.lock|\
      */pnpm-lock.yaml|*/bun.lock|*/bun.lockb|*/.npmrc|*/.yarnrc|*/.yarnrc.yml)
        dependency_files+=("$f")
        ;;
      */pnpm-workspace.yaml|*/.pnpmfile.cjs|*/.yarn/*)
        dependency_files+=("$f")
        ;;
    esac
  done <<< "$files"
  if [[ ${#dependency_files[@]} -gt 0 ]]; then
    _guard_err "scope_guard: dependency definitions are immutable: ${dependency_files[*]}"
    return 1
  fi
  # positive scope: every changed file must be inside EDITABLE_GLOBS (the tool's own report is always allowed)
  local eglobs; read -ra eglobs <<< "$EDITABLE_GLOBS"
  local outside=() ok
  while IFS= read -r f; do
    [[ -z "$f" ]] && continue
    [[ "$f" == "$(_run_report_path)" ]] && continue
    ok=0
    for glob in "${eglobs[@]}"; do
      re="$(glob_to_regex "$glob")"
      if [[ "$f" =~ $re ]]; then ok=1; break; fi
    done
    [[ "$ok" -eq 0 ]] && outside+=("$f")
  done <<< "$files"
  if [[ ${#outside[@]} -gt 0 ]]; then
    _guard_err "scope_guard: changed files outside EDITABLE_GLOBS: ${outside[*]}"; return 1
  fi
  # reject binary changes (not reviewable by line count; would evade MAX_DIFF_LINES)
  if $GIT diff --numstat "${BASE_BRANCH}...HEAD" | awk '$1=="-"||$2=="-"{b=1} END{exit !b}'; then
    _guard_err "scope_guard: binary file changes are not permitted"; return 1
  fi
  # Caps bound agent-written code. The run's own report is reviewed prose, not
  # code, so it counts toward neither the file cap nor the diff-line cap.
  local report; report="$(_run_report_path)"
  local n; n="$(printf '%s\n' "$files" | grep -Fvx -- "$report" | grep -c . || true)"; n=${n:-0}
  if [[ "$n" -gt "$MAX_FILES" ]]; then
    _guard_err "scope_guard: $n files > MAX_FILES=$MAX_FILES"; return 1
  fi
  # New Next.js route cap. Count added App Router page entrypoints plus added
  # Pages Router entries (excluding API and framework-reserved files).
  [[ "$MAX_NEW_PAGES" =~ ^[0-9]+$ ]] || {
    _guard_err "scope_guard: MAX_NEW_PAGES must be a non-negative integer"; return 1
  }
  local new_pages=0 base
  while IFS= read -r f; do
    [[ -z "$f" ]] && continue
    if [[ "$f" =~ ^(src/)?app/(.*/)?page\.(js|jsx|ts|tsx|md|mdx)$ ]]; then
      new_pages=$((new_pages + 1))
    elif [[ "$f" =~ ^pages/.*\.(js|jsx|ts|tsx|md|mdx)$ && ! "$f" =~ ^pages/api/ ]]; then
      base="${f##*/}"
      [[ "$base" == _* ]] || new_pages=$((new_pages + 1))
    fi
  done < <($GIT diff --diff-filter=A --name-only "${BASE_BRANCH}...HEAD")
  if [[ "$new_pages" -gt "$MAX_NEW_PAGES" ]]; then
    _guard_err "scope_guard: $new_pages new pages > MAX_NEW_PAGES=$MAX_NEW_PAGES"; return 1
  fi
  # diff-line cap (text files)
  local lines
  lines="$($GIT diff --numstat "${BASE_BRANCH}...HEAD" -- . ":(exclude)$report" |
    awk '{a+=$1; d+=$2} END{print a+d+0}')"
  if [[ "$lines" -gt "$MAX_DIFF_LINES" ]]; then
    _guard_err "scope_guard: $lines changed lines > MAX_DIFF_LINES=$MAX_DIFF_LINES"; return 1
  fi
  aeo_guard || return 1
  return 0
}

_added_lines() { # file -> lines added to it since BASE_BRANCH, without the '+'
  $GIT diff "${BASE_BRANCH}...HEAD" -- "$1" | grep '^+' | grep -v '^+++' | cut -c2- || true
}
_removed_lines() { # file -> lines removed from it since BASE_BRANCH, without the '-'
  $GIT diff "${BASE_BRANCH}...HEAD" -- "$1" | grep '^-' | grep -v '^---' | cut -c2- || true
}
# stdin -> the same lines with comments removed: whole-line comments (//, /*,
# *, #, <!--, {/*) are dropped and a trailing " // ..." is cut off. A comment
# that merely talks about noindex is not a directive; the directive itself
# never lives inside a comment, so nothing real is lost.
_code_lines() {
  sed -E -e '/^[[:space:]]*(\/\/|\/\*|\*|#|<!--|\{\/\*)/d' -e 's#[[:space:]]//.*$##'
}
_DATE_LINE_RE='(dateModified|lastmod|lastModified|last[_ -]?reviewed|last[_ -]?updated|updated|modified)[^0-9]{0,40}[0-9]{4}-[0-9]{2}-[0-9]{2}'

# Answer-engine eligibility guard. Answer engines are retrieval over search
# indexes, so an edit that removes a page from the index, hides its snippet, or
# fakes freshness is worse than no edit at all. Each check fails closed.
aeo_guard() {
  _in_repo
  local files; files="$(changed_files)"
  [[ -z "$files" ]] && return 0
  local f added
  local snippet_offend=()
  while IFS= read -r f; do
    [[ -z "$f" ]] && continue
    # The run report is prose about the site, not a page; it may legitimately
    # discuss noindex or robots rules a human must apply elsewhere.
    [[ "$f" == "$(_run_report_path)" ]] && continue
    added="$(_added_lines "$f")"
    [[ -n "$added" ]] || continue
    if [[ "$f" =~ (^|/)robots\.(txt|js|jsx|ts|tsx|mjs)$ ]]; then
      # A whole-site Disallow ("Disallow: /" or disallow: '/') in any bot group
      # is never an SEO improvement; path-scoped rules stay allowed.
      if printf '%s\n' "$added" | grep -Eiq \
        "disallow['\"]?[[:space:]]*:[[:space:]]*\[?[[:space:]]*['\"]?/['\"]?[[:space:]]*(\]|,|\}|$)"; then
        _guard_err "aeo_guard: $f adds a whole-site Disallow — search crawlers must keep access"
        return 1
      fi
      continue
    fi
    if printf '%s\n' "$added" | _code_lines | grep -Eiq \
      "noindex|nosnippet|max-snippet[[:space:]]*[:=][[:space:]]*['\"]?0"; then
      snippet_offend+=("$f")
    fi
  done <<< "$files"
  if [[ ${#snippet_offend[@]} -gt 0 ]]; then
    _guard_err "aeo_guard: noindex/nosnippet directives were introduced: ${snippet_offend[*]}"
    return 1
  fi
  # Cosmetic freshness: an existing modified/updated date was replaced while
  # nothing else in the file changed. Engines cross-check dates against
  # content; fake bumps cost trust and gain nothing, while any real body edit
  # is exactly what a modified date is for. A date line that arrives with a
  # brand-new entry (a sitemap row for a new page) is not a bump, so only
  # added/removed date-line pairs count.
  local adds dels date_add date_del pairs real
  while IFS=$'\t' read -r adds dels f; do
    [[ -z "$f" || "$adds" == "-" ]] && continue
    $GIT diff --diff-filter=M --name-only "${BASE_BRANCH}...HEAD" -- "$f" | grep -q . || continue
    date_add="$(_added_lines "$f" | grep -Eic "$_DATE_LINE_RE" || true)"
    date_del="$(_removed_lines "$f" | grep -Eic "$_DATE_LINE_RE" || true)"
    pairs=$(( date_add < date_del ? date_add : date_del ))
    [[ "$pairs" -gt 0 ]] || continue
    real=$(( adds + dels - 2 * pairs ))
    if [[ "$real" -lt 1 ]]; then
      _guard_err "aeo_guard: $f changes a modified/updated date with no other change — refresh the content or leave the date"
      return 1
    fi
  done < <($GIT diff --numstat "${BASE_BRANCH}...HEAD")
  return 0
}

has_commits() {
  _in_repo
  [[ "$($GIT rev-list --count "${BASE_BRANCH}..HEAD")" -gt 0 ]]
}
