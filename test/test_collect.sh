COLLECT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/collect.sh"
COLLECT_HOME="$(cd "$(dirname "$COLLECT")/.." && pwd)"

# curl mock implementation: serves $FIXTURES/<host><path> ("/" -> __index).
# <file>.meta = "status|content-type|redirect-location" (all optional). Missing file = 404.
write_curl_impl() {
  cat > "$MOCK_BIN/curl_impl.sh" <<'IMPL'
#!/usr/bin/env bash
[[ "${MOCK_FAIL:-}" == 1 ]] && exit 6
url=""; hfile=""; ofile=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -D) hfile="$2"; shift 2;;
    -o) ofile="$2"; shift 2;;
    -w|-A|--max-time|--max-redirs|--max-filesize) shift 2;;
    http*) url="$1"; shift;;
    *) shift;;
  esac
done
redirects=0; status=200; ctype="text/html"
for _ in 1 2 3 4 5 6; do
  rest="${url#*://}"; host="${rest%%/*}"
  if [[ "$rest" == */* ]]; then path="/${rest#*/}"; else path="/"; fi
  file="$FIXTURES/$host$path"; [[ "$path" == */ ]] && file="${file}__index"
  status=200; ctype="text/html"; loc=""
  if [[ -f "$file.meta" ]]; then IFS='|' read -r s c l < "$file.meta"; status="${s:-200}"; ctype="${c:-text/html}"; loc="${l:-}"; fi
  if [[ -n "$loc" ]]; then url="$loc"; redirects=$((redirects+1)); continue; fi
  break
done
if [[ -f "$file" ]]; then [[ -n "$ofile" ]] && cp "$file" "$ofile"; else status=404; [[ -n "$ofile" ]] && : > "$ofile"; fi
[[ -n "$hfile" ]] && printf 'HTTP/1.1 %s\r\ncontent-type: %s\r\n\r\n' "$status" "$ctype" > "$hfile"
printf '%s %s %s %s' "$status" "$url" "$redirects" "$ctype"
IMPL
}

# fx <host> <path> <body> [meta]
fx() {
  local f="$FIXTURES/$1$2"; [[ "$2" == */ ]] && f="${f}__index"
  mkdir -p "$(dirname "$f")"; printf '%s' "$3" > "$f"
  [[ -n "${4:-}" ]] && printf '%s' "$4" > "$f.meta"
  return 0
}
pg() { # title links... -> html
  local t="$1"; shift; local l="" h
  for h in "$@"; do l="$l<a href=\"$h\">x</a>"; done
  printf '<html><head><title>%s</title></head><body><h1>%s</h1>%s</body></html>' "$t" "$t" "$l"
}
sm() { local o='<urlset>' u; for u in "$@"; do o="$o<url><loc>$u</loc></url>"; done; printf '%s</urlset>' "$o"; }

crawl_env() {
  setup_mocks; write_curl_impl
  make_mock curl "exec bash \"$MOCK_BIN/curl_impl.sh\" \"\$@\""
  FIXTURES="$(mktemp -d)"; AGENT_OUTPUTS="$(mktemp -d)"
  SEO_AUTOPILOT_HOME="$COLLECT_HOME"; DOMAIN=demo.com; CRAWL_MAX_PAGES=50
  export FIXTURES AGENT_OUTPUTS SEO_AUTOPILOT_HOME DOMAIN CRAWL_MAX_PAGES
  source "$COLLECT_HOME/lib/log.sh"; source "$COLLECT"
  FRAG="$AGENT_OUTPUTS/raw/crawl.json"
}

# apex -> www redirect
( crawl_env
  fx demo.com / "" "301|text/html|https://www.demo.com/"
  fx www.demo.com / "$(pg Home /a)"
  fx www.demo.com /a "$(pg A)"
  fx www.demo.com /robots.txt "Sitemap: https://www.demo.com/sitemap.xml"
  fx www.demo.com /sitemap.xml "$(sm https://www.demo.com/a)"
  collect_crawl "$FRAG" 2>/dev/null
  assert_eq "$(jq -r '.pages[0].url' "$FRAG")" "https://www.demo.com/" "apex redirects to www: first page is www URL"
  assert_eq "$(jq -c '.site.orphans' "$FRAG")" "[]" "apex redirects to www: www links are not orphans"
)

# sitemap index
( crawl_env
  fx demo.com / "$(pg Home /a /b /c)"
  fx demo.com /robots.txt "Sitemap: https://demo.com/sitemap-index.xml"
  fx demo.com /sitemap-index.xml '<sitemapindex><sitemap><loc>https://demo.com/s1.xml</loc></sitemap><sitemap><loc>https://demo.com/s2.xml</loc></sitemap></sitemapindex>'
  fx demo.com /s1.xml "$(sm https://demo.com/a https://demo.com/b)"
  fx demo.com /s2.xml "$(sm https://demo.com/c)"
  for p in a b c; do fx demo.com /$p "$(pg "T$p")"; done
  collect_crawl "$FRAG" 2>/dev/null
  assert_eq "$(jq '.site.sitemap.count' "$FRAG")" "3" "sitemap index: 3 URLs from two children"
  assert_eq "$(jq '.pages|length' "$FRAG")" "4" "sitemap index: homepage + 3 URLs crawled"
)

# other hosts ignored
( crawl_env
  fx demo.com / "$(pg Home /a)"
  fx demo.com /robots.txt "Sitemap: https://demo.com/sitemap.xml"
  fx demo.com /sitemap.xml "$(sm https://other.com/x https://demo.com/a)"
  fx demo.com /a "$(pg A)"
  collect_crawl "$FRAG" 2>/dev/null
  assert_not_contains "$(mock_calls curl)" "other.com/x" "sitemap URLs on other hosts are never requested"
  assert_eq "$(jq '.site.sitemap.count' "$FRAG")" "1" "other-host sitemap URLs not counted"
)

# cap
( crawl_env; CRAWL_MAX_PAGES=2
  fx demo.com / "$(pg Home)"
  fx demo.com /robots.txt "Sitemap: https://demo.com/sitemap.xml"
  fx demo.com /sitemap.xml "$(sm https://demo.com/a https://demo.com/b https://demo.com/c https://demo.com/d https://demo.com/e)"
  for p in a b c d e; do fx demo.com /$p "$(pg "T$p")"; done
  collect_crawl "$FRAG" 2>/dev/null
  assert_eq "$(jq '.pages|length' "$FRAG")" "2" "caps at CRAWL_MAX_PAGES"
  assert_eq "$(jq -r '.pages[0].url' "$FRAG")" "https://demo.com/" "homepage first when capped"
)

# robots + llms
( crawl_env
  fx demo.com / "$(pg Home)"
  fx demo.com /robots.txt "$(printf 'User-agent: GPTBot\nDisallow: /\n\nUser-agent: *\nAllow: /\n')"
  fx demo.com /llms.txt "hello llms!!"
  collect_crawl "$FRAG" 2>/dev/null
  assert_eq "$(jq -r '.site.robots_ai.GPTBot' "$FRAG")" "blocked" "GPTBot blocked"
  assert_eq "$(jq -r '.site.robots_ai.ClaudeBot' "$FRAG")" "unspecified" "ClaudeBot unspecified"
  assert_eq "$(jq -c '.site.llms_txt' "$FRAG")" '{"present":true,"bytes":12}' "llms.txt detected"
)

# pdf
( crawl_env
  fx demo.com / "$(pg Home)"
  fx demo.com /robots.txt "Sitemap: https://demo.com/sitemap.xml"
  fx demo.com /sitemap.xml "$(sm https://demo.com/f.pdf)"
  fx demo.com /f.pdf "%PDF-1.4 binary" "200|application/pdf|"
  rc=0; collect_crawl "$FRAG" 2>/dev/null || rc=$?
  assert_eq "$rc" "0" "pdf page: crawl succeeds"
  assert_contains "$(jq -r '.pages[1].content_type' "$FRAG")" "pdf" "pdf page has pdf content_type"
  assert_eq "$(jq -r '.pages[1].title' "$FRAG")" "null" "pdf page has no title"
)

# duplicates, non-200, orphans
( crawl_env
  fx demo.com / "$(pg Home /a /b)"
  fx demo.com /robots.txt "Sitemap: https://demo.com/sitemap.xml"
  fx demo.com /sitemap.xml "$(sm https://demo.com/a https://demo.com/b https://demo.com/c https://demo.com/gone)"
  fx demo.com /a "$(pg Same)"; fx demo.com /b "$(pg Same)"; fx demo.com /c "$(pg Unique)"
  collect_crawl "$FRAG" 2>/dev/null
  assert_eq "$(jq -c '.site.duplicate_titles' "$FRAG")" '[["https://demo.com/a","https://demo.com/b"]]' "duplicate titles"
  assert_eq "$(jq -c '.site.sitemap.non_200' "$FRAG")" '["https://demo.com/gone"]' "non-200 sitemap URLs"
  assert_eq "$(jq -c '.site.orphans' "$FRAG")" '["https://demo.com/c","https://demo.com/gone"]' "orphans"
)

# homepage unreachable
( crawl_env; export MOCK_FAIL=1
  rc=0; collect_raw_data "$AGENT_OUTPUTS/raw-data.json" 2>/dev/null || rc=$?
  assert_eq "$(jq -r '.sources[0].status' "$AGENT_OUTPUTS/raw-data.json")" "failed" "crawl fails when homepage unreachable"
  assert_eq "$rc" "1" "run fails with crawl failed and gsc skipped"
)

# merge
( crawl_env
  collect_crawl() { echo "boom" >&2; return 1; }
  rc=0; collect_raw_data "$AGENT_OUTPUTS/raw-data.json" 2>/dev/null || rc=$?
  assert_eq "$rc" "1" "merge: crawl failed + gsc skipped returns 1"
  assert_eq "$(jq -r '.sources[0].detail' "$AGENT_OUTPUTS/raw-data.json")" "boom" "merge: detail is last stderr line"
)
( crawl_env
  fx demo.com / "$(pg Home)"
  rc=0; collect_raw_data "$AGENT_OUTPUTS/raw-data.json" 2>/dev/null || rc=$?
  assert_eq "$rc" "0" "merge: crawl ok + rest skipped returns 0"
  assert_eq "$(jq '.sources|length' "$AGENT_OUTPUTS/raw-data.json")" "4" "merge: four sources"
  assert_eq "$(jq -r '[.sources[].status]|join(",")' "$AGENT_OUTPUTS/raw-data.json")" "ok,skipped,skipped,skipped" "merge: statuses"
  assert_eq "$(grep -c '<html' "$AGENT_OUTPUTS/raw-data.json" || true)" "0" "raw-data contains no HTML"
  assert_eq "$(ls "$AGENT_OUTPUTS/raw/tmp" 2>/dev/null | wc -l | tr -d ' ')" "0" "tmp work files removed"
)

# capped crawl: orphans unknown, coverage reported
( crawl_env; CRAWL_MAX_PAGES=2
  fx demo.com / "$(pg Home /a)"
  fx demo.com /robots.txt "Sitemap: https://demo.com/sitemap.xml"
  fx demo.com /sitemap.xml "$(sm https://demo.com/a https://demo.com/b https://demo.com/c)"
  for p in a b c; do fx demo.com /$p "$(pg "T$p")"; done
  collect_crawl "$FRAG" 2>/dev/null
  assert_eq "$(jq -c '.site.orphans' "$FRAG")" "null" "capped crawl: orphans null"
  assert_eq "$(jq -c '.site.coverage' "$FRAG")" '{"crawled":2,"sitemap":3}' "capped crawl: coverage numbers"
)

# sitemap URL redirecting to a 404 is non-200
( crawl_env
  fx demo.com / "$(pg Home /a)"
  fx demo.com /robots.txt "Sitemap: https://demo.com/sitemap.xml"
  fx demo.com /sitemap.xml "$(sm https://demo.com/a https://demo.com/old)"
  fx demo.com /a "$(pg A)"
  fx demo.com /old "" "301|text/html|https://demo.com/missing"
  collect_crawl "$FRAG" 2>/dev/null
  assert_eq "$(jq -c '.site.sitemap.non_200' "$FRAG")" '["https://demo.com/old"]' "redirect to 404 flagged via requested_url"
  assert_eq "$(jq -c '.site.coverage' "$FRAG")" '{"crawled":3,"sitemap":2}' "coverage counts crawled pages"
)

# redirect target also listed: crawled once, no duplicate title
( crawl_env
  fx demo.com / "$(pg Home /a)"
  fx demo.com /robots.txt "Sitemap: https://demo.com/sitemap.xml"
  fx demo.com /sitemap.xml "$(sm https://demo.com/a https://demo.com/old)"
  fx demo.com /a "$(pg A)"
  fx demo.com /old "" "301|text/html|https://demo.com/a"
  collect_crawl "$FRAG" 2>/dev/null
  assert_eq "$(jq '.pages|length' "$FRAG")" "2" "redirect target crawled once"
  assert_eq "$(jq -c '.site.duplicate_titles' "$FRAG")" "[]" "no duplicate-title from redirect"
  assert_eq "$(jq -c '.site.orphans' "$FRAG")" "[]" "redirecting sitemap URL not orphan"
)

# collector returning 0 with invalid JSON is failed and not merged
( crawl_env
  collect_crawl() { echo '{bad' > "$1"; return 0; }
  rc=0; collect_raw_data "$AGENT_OUTPUTS/raw-data.json" 2>/dev/null || rc=$?
  assert_eq "$(jq -r '.sources[0].status + "/" + .sources[0].detail' "$AGENT_OUTPUTS/raw-data.json")" "failed/invalid fragment" "invalid fragment marked failed"
  assert_eq "$(jq 'has("crawl")' "$AGENT_OUTPUTS/raw-data.json")" "false" "invalid fragment not merged"
)
