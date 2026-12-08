#!/usr/bin/env bash
# AI-visibility numbers computed in code, plus the per-source visibility history log.

_visibility_log() { printf '%s' "$SEO_AUTOPILOT_HOME/logs/$SLUG/visibility.jsonl"; }

# Append this run's AI Search Visibility snapshot (if research produced one)
# so later runs, the report, and Slack can show a trend. Missing data is not an
# error: classical SEO findings still drive the run.
record_visibility_snapshot() {
  local findings="$1" source="${2:-ubersuggest}" log tmp
  jq -e '.visibility | type == "object"' "$findings" >/dev/null 2>&1 || return 0
  log="$(_visibility_log)"
  mkdir -p "$(dirname "$log")"
  tmp="$(mktemp "$(dirname "$log")/.visibility.XXXXXX")"
  [[ -f "$log" ]] && cat "$log" > "$tmp"
  jq -c --arg run_date "$SEO_RUN_DATE" --arg source "$source" \
    '{run_date: $run_date, source: $source} + .visibility' \
    "$findings" >> "$tmp" || { rm -f "$tmp"; return 1; }
  chmod 600 "$tmp"
  mv -f "$tmp" "$log"
}

# One-line trend, e.g. "AI visibility: 3.3% (▲ 0.5 pts) · rank 4 · 7 mentions".
# visibility_summary_line [source]: source defaults to ubersuggest when
# RESEARCH_SOURCE=ubersuggest, else claude-panel. Only that source's lines count
# (a line without "source" is ubersuggest). Prints nothing unless the newest
# such line is from this run ($SEO_RUN_DATE), so a stale snapshot is never
# re-announced as this week's.
visibility_summary_line() {
  local src="${1:-}" log
  if [[ -z "$src" ]]; then
    if [[ "${RESEARCH_SOURCE:-free}" == "ubersuggest" ]]; then src=ubersuggest; else src=claude-panel; fi
  fi
  log="$(_visibility_log)"
  [[ -s "$log" ]] || return 0
  jq -s -r --arg s "$src" --arg d "${SEO_RUN_DATE:-}" '
    map(select((.source // "ubersuggest") == $s)) |
    if length == 0 or .[-1].run_date != $d then empty else
    .[-1] as $c |
    (if length > 1 then .[-2] else null end) as $p |
    ($c.visibility_pct // 0) as $v |
    (if $p then ($v - ($p.visibility_pct // 0)) else null end) as $d |
    "AI visibility: \($v)% " +
    (if $d == null then "(first snapshot)"
     elif $d >= 0 then "(▲ \($d * 10 | round / 10) pts)"
     else "(▼ \(-$d * 10 | round / 10) pts)" end) +
    " · rank " + (if $c.avg_rank == null then "—" else ($c.avg_rank | tostring) end) +
    " · \($c.mentions // 0) mentions" end
  ' "$log" 2>/dev/null || true
}

# Last 6 history lines of one source (legacy lines without "source" are
# ubersuggest). Prints nothing when there are none.
visibility_history_for_report() {
  local src="${1:-ubersuggest}" log; log="$(_visibility_log)"
  [[ -s "$log" ]] || return 0
  jq -c --arg s "$src" 'select((.source // "ubersuggest") == $s)' "$log" 2>/dev/null | tail -6
}

# Shared brand matching (BRAND_NAMES is |-separated, literal, case-insensitive).
# Needs --arg brands. Used by compute_visibility and annotate_panel_mentions.
_VIS_MATCH_JQ='
  ($brands | split("|") | map(ascii_downcase | select(length > 0))) as $b |
  def has($s): ($s | ascii_downcase) as $l | any($b[]; . as $n | $l | contains($n));
  def annotate: . + {
    mentioned: (has(.answer_summary // "") or any((.brands_in_order // [])[]; has(.)) or any((.cited_hosts // [])[]; has(.))),
    rank: ((.brands_in_order // []) | to_entries | map(select(.value | has(.))) | (.[0].key // null) | if . == null then null else . + 1 end)
  };
'

# annotate_panel_mentions <raw_data_json>: prints the JSON with every
# panel.results[] given `mentioned` (bool) and `rank` (int or null).
annotate_panel_mentions() {
  jq -c --arg brands "${BRAND_NAMES:-}" "$_VIS_MATCH_JQ"'
    if (.panel.results | type) == "array" then .panel.results |= map(annotate) else . end
  ' "$1"
}

# compute_visibility <raw_data_json>: prints the visibility object computed
# from the panel results. Prints nothing when no panel result is ok.
compute_visibility() {
  jq -c --arg brands "${BRAND_NAMES:-}" "$_VIS_MATCH_JQ"'
    def r1: (. * 10 | round) / 10;
    [(.panel.results // [])[] | select(.status == "ok") | annotate] as $ok |
    if ($ok | length) == 0 then empty else
    ($ok | length) as $n |
    ([$ok[] | select(.mentioned)] | length) as $m |
    ([$ok[].rank | select(. != null)]) as $ranks |
    {
      visibility_pct: ($m / $n * 100 | r1),
      avg_rank: (if ($ranks | length) == 0 then null else (($ranks | add) / ($ranks | length) | r1) end),
      mentions: $m,
      by_provider: ($ok | group_by(.provider) | map({
        provider: .[0].provider,
        visibility_pct: (([.[] | select(.mentioned)] | length) / length * 100 | r1),
        mentions: ([.[] | select(.mentioned)] | length)
      })),
      top_competitors: (
        [$ok[] | ([(.brands_in_order // [])[] | select(has(.) | not)]
                  | reduce .[] as $x ([]; if any(.[]; ascii_downcase == ($x | ascii_downcase)) then . else . + [$x] end))[]]
        | group_by(ascii_downcase)
        | map({brand: .[0], visibility_pct: (length / $n * 100 | r1), c: length})
        | sort_by([-.c, .brand]) | .[:10] | map(del(.c)))
    } end
  ' "$1"
}
