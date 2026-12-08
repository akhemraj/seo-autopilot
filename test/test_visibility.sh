VIS_SH="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/visibility.sh"

vis_fixture() { # writes raw-data.json to $1
  cat > "$1" <<'JSON'
{"panel":{"results":[
 {"provider":"claude","prompt":"q1","status":"ok","answer_summary":"Try CoGrader or EduSageAI.","brands_in_order":["CoGrader","EduSageAI","Other"],"cited_hosts":[]},
 {"provider":"claude","prompt":"q2","status":"ok","answer_summary":"Several tools.","brands_in_order":["CoGrader","cograder","Foo"],"cited_hosts":["www.edusageai.com"]},
 {"provider":"claude","prompt":"q3","status":"ok","answer_summary":"Nothing here.","brands_in_order":["CoGrader"],"cited_hosts":[]},
 {"provider":"claude","prompt":"q4","status":"ok","answer_summary":"No idea.","brands_in_order":["Bar"],"cited_hosts":[]},
 {"provider":"claude","prompt":"q5","status":"failed","answer_summary":"","brands_in_order":[],"cited_hosts":[]}
],"dropped_prompts":[]}}
JSON
}

( source "$VIS_SH"
  d="$(mktemp -d)"; vis_fixture "$d/raw.json"
  export BRAND_NAMES="EduSageAI|edusageai.com"
  out="$(compute_visibility "$d/raw.json")"
  assert_eq "$(jq '.mentions' <<<"$out")" "2" "mentions counts name and host-only"
  assert_eq "$(jq '.visibility_pct == 50' <<<"$out")" "true" "visibility_pct 50 over 4 answered"
  assert_eq "$(jq '.avg_rank == 2' <<<"$out")" "true" "avg_rank ignores host-only mention"
  assert_eq "$(jq -c '.top_competitors[0]' <<<"$out")" '{"brand":"CoGrader","visibility_pct":75}' "CoGrader first at 75"
  assert_eq "$(jq '[.top_competitors[].brand | ascii_downcase] | index("edusageai")' <<<"$out")" "null" "brand not a competitor"
  assert_eq "$(jq -c '.by_provider' <<<"$out")" '[{"provider":"claude","visibility_pct":50,"mentions":2}]' "by_provider"
  # case-insensitive summary
  jq '.panel.results[3].answer_summary="try edusageai"' "$d/raw.json" > "$d/r2.json"
  assert_eq "$(compute_visibility "$d/r2.json" | jq .mentions)" "3" "case-insensitive summary match"
  # cap at 10
  jq '.panel.results[0].brands_in_order = [range(0;15)|"C\(.)"]' "$d/raw.json" > "$d/r3.json"
  assert_eq "$(compute_visibility "$d/r3.json" | jq '.top_competitors|length')" "10" "competitors capped at 10"
  # all failed
  jq '.panel.results |= map(.status="failed")' "$d/raw.json" > "$d/r4.json"
  assert_eq "$(compute_visibility "$d/r4.json")" "" "all prompts failed => no visibility"
  # dot in brand is literal
  export BRAND_NAMES="edusageXcom"
  assert_eq "$(compute_visibility "$d/raw.json" | jq .mentions)" "0" "brand match is literal"
)

( source "$VIS_SH"
  export SEO_AUTOPILOT_HOME; SEO_AUTOPILOT_HOME="$(mktemp -d)"; SLUG=demo; SEO_RUN_DATE=2026-12-08
  mkdir -p "$SEO_AUTOPILOT_HOME/logs/demo"
  log="$(_visibility_log)"
  {
    echo '{"run_date":"a","source":"ubersuggest","visibility_pct":10,"avg_rank":2,"mentions":1}'
    echo '{"run_date":"b","source":"ubersuggest","visibility_pct":12,"avg_rank":2,"mentions":1}'
    echo '{"run_date":"2026-12-08","source":"claude-panel","visibility_pct":50,"avg_rank":2,"mentions":2}'
  } > "$log"
  assert_contains "$(visibility_summary_line claude-panel)" "(first snapshot)" "trend ignores other sources"
  assert_eq "$(visibility_summary_line ubersuggest)" "" "stale same-source snapshot => empty"
  RESEARCH_SOURCE=ubersuggest
  assert_eq "$(visibility_summary_line)" "" "free run w/o snapshot after ubersuggest history => empty (default source)"
  RESEARCH_SOURCE=free
  assert_eq "$(visibility_summary_line)" "$(visibility_summary_line claude-panel)" "default source is claude-panel for free"
  echo '{"run_date":"2026-12-01","source":"claude-panel","visibility_pct":40,"avg_rank":2,"mentions":2}' > "$log.tmp"; cat "$log" >> "$log.tmp"; mv "$log.tmp" "$log"
  assert_contains "$(visibility_summary_line)" "▲ 10 pts" "this-run snapshot shows delta vs previous same source"
  echo '{"run_date":"2026-12-01","source":"ubersuggest","visibility_pct":9,"avg_rank":2,"mentions":1}' > "$log"
  assert_eq "$(visibility_summary_line)" "" "ubersuggest history + free run => empty"
  {
    echo '{"run_date":"a","visibility_pct":10,"avg_rank":2,"mentions":1}'
    echo '{"run_date":"2026-12-08","source":"ubersuggest","visibility_pct":12,"avg_rank":2,"mentions":1}'
  } > "$log"
  assert_contains "$(visibility_summary_line ubersuggest)" "▲ 2 pts" "legacy lines count as ubersuggest"
  assert_eq "$(visibility_history_for_report ubersuggest | wc -l | tr -d ' ')" "2" "history for ubersuggest includes legacy"
  assert_eq "$(visibility_history_for_report claude-panel | wc -l | tr -d ' ')" "0" "history for other source empty"
  echo '{"visibility_pct":5,"mentions":1,"avg_rank":null}' > "$SEO_AUTOPILOT_HOME/f.json"
  record_visibility_snapshot "$SEO_AUTOPILOT_HOME/f.json" ignored >/dev/null 2>&1 || true
  echo '{"visibility":{"visibility_pct":5,"mentions":1,"avg_rank":null}}' > "$SEO_AUTOPILOT_HOME/f.json"
  record_visibility_snapshot "$SEO_AUTOPILOT_HOME/f.json" claude-panel
  assert_eq "$(tail -1 "$log" | jq -r .source)" "claude-panel" "snapshot records source"
)

( source "$VIS_SH"
  d="$(mktemp -d)"; vis_fixture "$d/raw.json"
  export BRAND_NAMES="EduSageAI|edusageai.com"
  a="$(annotate_panel_mentions "$d/raw.json")"
  assert_eq "$(jq -c '[.panel.results[] | [.mentioned,.rank]]' <<<"$a")" \
    '[[true,2],[true,null],[false,null],[false,null],[false,null]]' "annotate: mentioned/rank match compute_visibility"
  assert_eq "$(jq -c '.panel.results[0].prompt' <<<"$a")" '"q1"' "annotate keeps original fields"
)
