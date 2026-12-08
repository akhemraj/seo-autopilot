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
  assert_eq "$(jq -r '.site.robots_ai.ClaudeBot' "$FRAG")" "allowed" "ClaudeBot falls back to the * group (allowed)"
  assert_eq "$(jq -c '.site.llms_txt' "$FRAG")" '{"present":true,"bytes":12}' "llms.txt detected"
)

# robots: "*" group fallback
( crawl_env
  fx demo.com / "$(pg Home)"
  fx demo.com /robots.txt "$(printf 'User-agent: *\nDisallow: /\n')"
  collect_crawl "$FRAG" 2>/dev/null
  assert_eq "$(jq -c '.site.robots_ai|[.[]]|unique' "$FRAG")" '["blocked"]' "* Disallow / blocks all five AI bots"
  assert_eq "$(jq '.site.robots_ai|length' "$FRAG")" "5" "five bots reported"
)
( crawl_env
  fx demo.com / "$(pg Home)"
  fx demo.com /robots.txt "$(printf 'User-agent: *\nDisallow: /\n\nUser-agent: GPTBot\nAllow: /\n')"
  collect_crawl "$FRAG" 2>/dev/null
  assert_eq "$(jq -r '.site.robots_ai.GPTBot' "$FRAG")" "allowed" "specific GPTBot group beats * block"
  assert_eq "$(jq -r '.site.robots_ai.ClaudeBot' "$FRAG")" "blocked" "other bots follow the * block"
)
( crawl_env
  fx demo.com / "$(pg Home)"
  fx demo.com /robots.txt "$(printf 'User-agent: Googlebot\nDisallow: /x\n')"
  collect_crawl "$FRAG" 2>/dev/null
  assert_eq "$(jq -c '.site.robots_ai|[.[]]|unique' "$FRAG")" '["unspecified"]' "no * and no group => unspecified"
)

# robots Sitemap: inline comment, off-host ignored, fallback to /sitemap.xml
( crawl_env
  fx demo.com / "$(pg Home)"
  fx demo.com /robots.txt "$(printf 'Sitemap: https://demo.com/map.xml   # main one\nSitemap: https://other.com/s.xml\n')"
  fx demo.com /map.xml "$(sm https://demo.com/a)"
  fx demo.com /a "$(pg A)"
  collect_crawl "$FRAG" 2>/dev/null
  assert_eq "$(jq -r '.site.sitemap.url' "$FRAG")" "https://demo.com/map.xml" "sitemap URL comment stripped"
  assert_eq "$(jq '.site.sitemap.count' "$FRAG")" "1" "sitemap read via commented robots line"
  assert_not_contains "$(mock_calls curl)" "other.com" "off-host robots sitemap never requested"
)
( crawl_env
  fx demo.com / "$(pg Home /h)"
  fx demo.com /robots.txt "Sitemap: https://demo.com/missing.xml"
  fx demo.com /sitemap.xml "$(sm https://demo.com/a)"
  fx demo.com /a "$(pg A)"
  collect_crawl "$FRAG" 2>/dev/null
  assert_eq "$(jq '.site.sitemap.count' "$FRAG")" "1" "falls back to /sitemap.xml when robots sitemap fails"
  assert_eq "$(jq -r '.site.sitemap.url' "$FRAG")" "https://demo.com/sitemap.xml" "fallback sitemap url reported"
)
( crawl_env
  fx demo.com / "$(pg Home)"
  collect_crawl "$FRAG" 2>/dev/null
  assert_contains "$(mock_calls curl)" "--proto =http,https --proto-redir =http,https" "crawl curl restricts protocols"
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
  collect_pagespeed() { return 3; }  # isolate from the real PageSpeed collector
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

# ---------------------------------------------------------------- Search Console
GSC_KEY_DIR="$(mktemp -d)"
openssl genrsa -out "$GSC_KEY_DIR/pk.pem" 2048 2>/dev/null
jq -n --rawfile k "$GSC_KEY_DIR/pk.pem" '{client_email:"sa@demo.iam.gserviceaccount.com",private_key:$k}' > "$GSC_KEY_DIR/sa.json"

# curl mock: reads the --config on stdin itself; token endpoint answers MOCK_TOKEN_STATUS (default 200);
# query endpoint serves $GFX/<dimensions joined by ->_<startDate>.json (404 if absent).
write_gsc_curl() {
  cat > "$MOCK_BIN/curl" <<IMPL
#!/usr/bin/env bash
echo "\$@" >> "$MOCK_LOG/curl.log"
cfg="\$(cat)"; printf '%s\n' "\$cfg" >> "$MOCK_LOG/curl.stdin.log"
ofile=""; while [[ \$# -gt 0 ]]; do case "\$1" in -o) ofile="\$2"; shift 2;; *) shift;; esac; done
url="\$(printf '%s\n' "\$cfg" | sed -n 's/^url = "\(.*\)"\$/\1/p')"
data="\$(printf '%s\n' "\$cfg" | sed -n 's/^data = "\(.*\)"\$/\1/p' | sed 's/\\\\"/"/g')"
echo "\$url" >> "$MOCK_LOG/gsc_urls.log"
if [[ "\$url" == *oauth2* ]]; then
  echo "\$data" >> "$MOCK_LOG/token_req.log"
  st="\${MOCK_TOKEN_STATUS:-200}"
  if [[ "\$st" == 200 ]]; then echo '{"access_token":"tok-SECRET-123","expires_in":3600}' > "\$ofile"; else echo '{"error":"invalid_grant","error_description":"Bad stuff with body text"}' > "\$ofile"; fi
  printf '%s' "\$st"; exit 0
fi
echo "\$data" >> "$MOCK_LOG/query_req.log"
key="\$(echo "\$data" | jq -r '(.dimensions|join("-")) + "_" + .startDate')"
f="$GFX/\$key.json"
if [[ -f "\$f" ]]; then cp "\$f" "\$ofile"; printf '200'; else echo '{"error":{"status":"NOT_FOUND","message":"secret body"}}' > "\$ofile"; printf '404'; fi
IMPL
  chmod +x "$MOCK_BIN/curl"
}
gsc_env() {
  setup_mocks; GFX="$(mktemp -d)"; write_gsc_curl
  AGENT_OUTPUTS="$(mktemp -d)"; SEO_AUTOPILOT_HOME="$COLLECT_HOME"; DOMAIN=demo.com
  SEO_RUN_DATE=2026-12-08; GSC_PROPERTY="sc-domain:demo.com"; GSC_SERVICE_ACCOUNT_FILE="$GSC_KEY_DIR/sa.json"
  SLEEP=true
  export GFX AGENT_OUTPUTS SEO_AUTOPILOT_HOME DOMAIN SEO_RUN_DATE GSC_PROPERTY GSC_SERVICE_ACCOUNT_FILE SLEEP
  source "$COLLECT_HOME/lib/log.sh"; source "$COLLECT"
  FRAG="$AGENT_OUTPUTS/raw/gsc.json"; mkdir -p "$AGENT_OUTPUTS/raw"
}
gfx() { printf '%s' "$2" > "$GFX/$1.json"; } # name rows-json
grow() { # key... clicks impressions ctr position -> row (keys given as one JSON array)
  jq -n -c --argjson k "$1" --argjson c "$2" --argjson i "$3" --argjson t "$4" --argjson p "$5" \
    '{keys:$k,clicks:$c,impressions:$i,ctr:$t,position:$p}'
}
grows() { local o="" r; for r in "$@"; do o="$o${o:+,}$r"; done; printf '{"rows":[%s]}' "$o"; }

# skipped without property / key file
( gsc_env; GSC_PROPERTY=""
  rc=0; collect_gsc "$FRAG" 2>/dev/null || rc=$?
  assert_eq "$rc" "3" "gsc skipped without property"
  assert_eq "$(mock_calls curl)" "" "gsc skipped: curl never called"
)
( gsc_env; GSC_SERVICE_ACCOUNT_FILE=""
  rc=0; collect_gsc "$FRAG" 2>/dev/null || rc=$?
  assert_eq "$rc" "3" "gsc skipped without key file setting"
)
( gsc_env; GSC_SERVICE_ACCOUNT_FILE="$GSC_KEY_DIR/nope.json"
  rc=0; err="$(collect_gsc "$FRAG" 2>&1)" || rc=$?
  assert_eq "$rc" "1" "gsc failed when key file missing"
  assert_contains "$err" "not readable" "gsc missing key file has readable detail"
  assert_eq "$(mock_calls curl)" "" "gsc missing key: curl never called"
)

# full fixture run
gsc_fixture() {
  gfx query_2026-11-08 "$(grows \
    "$(grow '["striker"]' 20 1000 0.02 8)" \
    "$(grow '["lowctr"]' 10 500 0.02 2)" \
    "$(grow '["top"]' 300 1000 0.30 1)" \
    "$(grow '["tiny"]' 1 50 0.02 6)" \
    "$(grow '["cannib"]' 5 120 0.04 12)")"
  gfx query_2026-10-11 "$(grows "$(grow '["striker"]' 18 900 0.02 9)")"
  gfx page_2026-11-08 "$(grows \
    "$(grow '["https://demo.com/a"]' 40 2000 0.02 5)" \
    "$(grow '["https://demo.com/b"]' 100 2000 0.05 3)")"
  gfx page_2026-10-11 "$(grows \
    "$(grow '["https://demo.com/a"]' 100 2100 0.05 4)" \
    "$(grow '["https://demo.com/b"]' 98 2000 0.05 3)")"
  gfx query-page_2026-11-08 "$(grows \
    "$(grow '["cannib","https://demo.com/a"]' 3 70 0.04 12)" \
    "$(grow '["cannib","https://demo.com/b"]' 2 50 0.04 13)" \
    "$(grow '["striker","https://demo.com/a"]' 20 1000 0.02 8)")"
  gfx query-page_2026-10-11 '{}'
}

( gsc_env; gsc_fixture
  rc=0; err="$(collect_gsc "$FRAG" 2>&1)" || rc=$?
  assert_eq "$rc" "0" "gsc collect ok"
  assert_eq "$(printf '%s' "$err" | tail -n 1)" "5 queries, 2 pages" "gsc last stderr line is summary"
  assert_eq "$(jq -c '[.current,.previous]' "$FRAG")" \
    '[{"start":"2026-11-08","end":"2026-12-05"},{"start":"2026-10-11","end":"2026-11-07"}]' "gsc date windows"
  assert_contains "$(cat "$MOCK_LOG/gsc_urls.log")" "sc-domain%3Ademo.com/searchAnalytics/query" "gsc property is URL-encoded"
  assert_eq "$(jq -r '.queries[]|select(.query=="striker")|.prev_clicks' "$FRAG")" "18" "gsc prev_clicks joined by key"
  assert_eq "$(jq -c '[.signals.striking_distance[].query]' "$FRAG")" '["striker"]' "gsc one striking-distance query"
  assert_eq "$(jq -c '[.signals.low_ctr[].query]' "$FRAG")" '["lowctr"]' "gsc one low-CTR query"
  assert_eq "$(jq -c '[.signals.declining[].page]' "$FRAG")" '["https://demo.com/a"]' "gsc one declining page"
  assert_eq "$(jq -c '.signals.cannibalisation' "$FRAG")" '[{"query":"cannib","pages":["https://demo.com/a","https://demo.com/b"]}]' "gsc one cannibalised query with 2 pages"
  assert_eq "$(jq -r 'keys|join(",")' "$FRAG")" "current,pages,previous,queries,signals" "gsc fragment layout"
  # token handling
  assert_not_contains "$(mock_calls curl)" "Bearer" "gsc: no Bearer on argv"
  assert_not_contains "$(mock_calls curl)" "tok-SECRET-123" "gsc: token not on argv"
  assert_not_contains "$(mock_calls curl)" "BEGIN" "gsc: key not on argv"
  assert_contains "$(mock_stdin curl)" "Authorization: Bearer tok-SECRET-123" "gsc: token passed via --config stdin"
  assert_not_contains "$(cat "$FRAG")" "tok-SECRET-123" "gsc: token not in fragment"
  # JWT claims
  jwt="$(sed 's/.*assertion=//' "$MOCK_LOG/token_req.log" | head -n 1)"
  b64d() { local s="$1"; s="$(printf '%s' "$s" | tr '_-' '/+')"; while (( ${#s} % 4 )); do s="$s="; done; printf '%s' "$s" | openssl base64 -d -A; }
  claims="$(b64d "$(printf '%s' "$jwt" | cut -d. -f2)")"
  assert_eq "$(printf '%s' "$claims" | jq -r .scope)" "https://www.googleapis.com/auth/webmasters.readonly" "jwt scope"
  assert_eq "$(printf '%s' "$claims" | jq -r .aud)" "https://oauth2.googleapis.com/token" "jwt aud"
  assert_eq "$(printf '%s' "$claims" | jq -r '.exp - .iat')" "3600" "jwt exp - iat"
  assert_eq "$(printf '%s' "$claims" | jq -r .iss)" "sa@demo.iam.gserviceaccount.com" "jwt iss"
  assert_eq "$(b64d "$(printf '%s' "$jwt" | cut -d. -f2)" | tail -c 1)" "}" "jwt claims end with } (no trailing newline)"
  # signature verifies
  printf '%s' "$(printf '%s' "$jwt" | cut -d. -f1,2)" > "$GSC_KEY_DIR/in"
  b64d "$(printf '%s' "$jwt" | cut -d. -f3)" > "$GSC_KEY_DIR/sig"
  openssl rsa -in "$GSC_KEY_DIR/pk.pem" -pubout -out "$GSC_KEY_DIR/pub.pem" 2>/dev/null
  assert_eq "$(openssl dgst -sha256 -verify "$GSC_KEY_DIR/pub.pem" -signature "$GSC_KEY_DIR/sig" "$GSC_KEY_DIR/in" 2>&1)" "Verified OK" "jwt signature verifies"
)

# no rows is ok
( gsc_env
  for k in query_2026-11-08 query_2026-10-11 page_2026-11-08 page_2026-10-11 query-page_2026-11-08 query-page_2026-10-11; do gfx $k '{}'; done
  rc=0; err="$(collect_gsc "$FRAG" 2>&1)" || rc=$?
  assert_eq "$rc" "0" "gsc no rows is ok"
  assert_eq "$(jq -c '.queries' "$FRAG")" "[]" "gsc no rows: queries empty"
  assert_eq "$(jq -c '.signals|map(.)' "$FRAG")" "[[],[],[],[]]" "gsc no rows: signals empty"
)

# token error
( gsc_env; MOCK_TOKEN_STATUS=401; export MOCK_TOKEN_STATUS
  rc=0; err="$(collect_gsc "$FRAG" 2>&1)" || rc=$?
  assert_eq "$rc" "1" "gsc token error failed"
  assert_eq "$(printf '%s' "$err" | tail -n 1)" "token request failed (HTTP 401 invalid_grant)" "gsc token error detail"
  assert_not_contains "$err" "Bad stuff" "gsc token error does not copy body"
)

# query API error: status only, no body
( gsc_env
  rc=0; err="$(collect_gsc "$FRAG" 2>&1)" || rc=$?
  assert_eq "$rc" "1" "gsc query error failed"
  assert_eq "$(printf '%s' "$err" | tail -n 1)" "search analytics request failed (HTTP 404 NOT_FOUND)" "gsc query error detail"
)

# retry on 429
( gsc_env; gsc_fixture
  cp "$MOCK_BIN/curl" "$MOCK_BIN/curl_real"
  cat > "$MOCK_BIN/curl" <<IMPL
#!/usr/bin/env bash
n=\$(cat "$MOCK_LOG/n" 2>/dev/null || echo 0)
cfg="\$(cat)"; if [[ "\$cfg" == *searchAnalytics* && \$n -lt 2 ]]; then
  echo \$((n+1)) > "$MOCK_LOG/n"; of=""; while [[ \$# -gt 0 ]]; do [[ "\$1" == -o ]] && of="\$2"; shift; done
  echo '{"error":{"status":"RESOURCE_EXHAUSTED"}}' > "\$of"; printf 429; exit 0
fi
printf '%s\n' "\$cfg" | exec "$MOCK_BIN/curl_real" "\$@"
IMPL
  printf '#!/usr/bin/env bash\necho "slept $1"\n' > "$MOCK_BIN/fakesleep"; chmod +x "$MOCK_BIN/fakesleep"; SLEEP="$MOCK_BIN/fakesleep"; export SLEEP
  rc=0; out="$(collect_gsc "$FRAG" 2>&1)" || rc=$?
  assert_eq "$rc" "0" "gsc retries 429 then succeeds"
  assert_contains "$out" "slept 5" "gsc backoff attempt*5"
)

# ---- PageSpeed ----
# curl mock: serves $PFX/resp.json (or $PFX/field.json for urls containing FIELDURL); urls containing
# FAILURL answer 429; every requested url is logged to psi_urls.log.
ps_env() {
  setup_mocks; PFX="$(mktemp -d)"
  AGENT_OUTPUTS="$(mktemp -d)"; SEO_AUTOPILOT_HOME="$COLLECT_HOME"; DOMAIN=demo.com; SLEEP=true
  unset PAGESPEED_API_KEY
  export PFX AGENT_OUTPUTS SEO_AUTOPILOT_HOME DOMAIN SLEEP
  source "$COLLECT_HOME/lib/log.sh"; source "$COLLECT"
  FRAG="$AGENT_OUTPUTS/raw/pagespeed.json"; mkdir -p "$AGENT_OUTPUTS/raw"
  cat > "$PFX/resp.json" <<'J'
{"lighthouseResult":{"categories":{"performance":{"score":0.62}},"audits":{
 "largest-contentful-paint":{"numericValue":3100.4,"score":0.5,"title":"Largest Contentful Paint","scoreDisplayMode":"numeric"},
 "cumulative-layout-shift":{"numericValue":0.123,"score":0.9,"title":"CLS","scoreDisplayMode":"numeric"},
 "a1":{"title":"A1","score":0.1,"scoreDisplayMode":"numeric"},"a2":{"title":"A2","score":0.2,"scoreDisplayMode":"numeric"},
 "a3":{"title":"A3","score":0.3,"scoreDisplayMode":"numeric"},"a4":{"title":"A4","score":0.4,"scoreDisplayMode":"numeric"},
 "a5":{"title":"A5","score":0.5,"scoreDisplayMode":"numeric"},"a6":{"title":"A6","score":0.6,"scoreDisplayMode":"numeric"},
 "ok":{"title":"Fine","score":1,"scoreDisplayMode":"binary"},"info":{"title":"Info","score":null,"scoreDisplayMode":"informative"}}}}
J
  jq '.loadingExperience={metrics:{LARGEST_CONTENTFUL_PAINT_MS:{percentile:2500},INTERACTION_TO_NEXT_PAINT:{percentile:180},CUMULATIVE_LAYOUT_SHIFT_SCORE:{percentile:7}}}' "$PFX/resp.json" > "$PFX/field.json"
  cat > "$MOCK_BIN/curl" <<IMPL
#!/usr/bin/env bash
echo "\$@" >> "$MOCK_LOG/curl.log"
cfg="\$(cat)"; printf '%s\n' "\$cfg" >> "$MOCK_LOG/curl.stdin.log"
ofile=""; while [[ \$# -gt 0 ]]; do case "\$1" in -o) ofile="\$2"; shift 2;; *) shift;; esac; done
url="\$(printf '%s\n' "\$cfg" | sed -n 's/^url = "\(.*\)"\$/\1/p')"
echo "\$url" >> "$MOCK_LOG/psi_urls.log"
if [[ -n "\${FAILURL:-}" && "\$url" == *"\$FAILURL"* ]]; then echo '{"error":{"status":"RESOURCE_EXHAUSTED","message":"body"}}' > "\$ofile"; printf 429; exit 0; fi
if [[ "\${FAILALL:-}" == 1 ]]; then echo '{"error":{"status":"INTERNAL"}}' > "\$ofile"; printf 500; exit 0; fi
if [[ -n "\${FIELDURL:-}" && "\$url" == *"\$FIELDURL"* ]]; then cp "$PFX/field.json" "\$ofile"; else cp "$PFX/resp.json" "\$ofile"; fi
printf 200
IMPL
  chmod +x "$MOCK_BIN/curl"
}
ps_urls() { sed -n 's/.*runPagespeed?url=\([^&]*\)&.*/\1/p' "$MOCK_LOG/psi_urls.log" | sed -e 's/%3A/:/g' -e 's/%2F/\//g'; }

( ps_env
  jq -n '{pages:[{page:"https://demo.com/a",clicks:5},{page:"https://demo.com/",clicks:99},{page:"https://demo.com/b",clicks:50},{page:"https://demo.com/c",clicks:20},{page:"https://demo.com/d",clicks:10},{page:"https://demo.com/e",clicks:1}]}' > "$AGENT_OUTPUTS/raw/gsc.json"
  rc=0; err="$(collect_pagespeed "$FRAG" 2>&1)" || rc=$?
  assert_eq "$rc" "0" "pagespeed ok with gsc"
  assert_eq "$(ps_urls | tr '\n' ' ')" "https://demo.com/ https://demo.com/b https://demo.com/c https://demo.com/d https://demo.com/a " "pagespeed: homepage + top gsc pages, deduped"
  assert_eq "$(printf '%s' "$err" | tail -n 1)" "5 URLs measured" "pagespeed summary line"
  assert_eq "$(jq -c '.[0]' "$FRAG")" '{"url":"https://demo.com/","score":62,"lcp_ms":3100,"inp_ms":null,"cls":0.123,"field":false,"failing_audits":["A1","A2","A3","A4","A5"]}' "pagespeed lab entry shape"
  assert_contains "$(mock_calls curl)" "--config -" "pagespeed uses --config -"
)
( ps_env
  jq -n '{pages:[{url:"https://www.demo.com/",requested_url:"https://demo.com/",status:200,content_type:"text/html"},
    {url:"https://www.demo.com/x",status:200,content_type:"text/html; charset=utf-8"},{url:"https://www.demo.com/img.png",status:200,content_type:"image/png"},
    {url:"https://www.demo.com/gone",status:404,content_type:"text/html"},{url:"https://www.demo.com/y",status:200,content_type:"text/html"},
    {url:"https://www.demo.com/z",status:200,content_type:"text/html"},{url:"https://www.demo.com/w",status:200,content_type:"text/html"},
    {url:"https://www.demo.com/v",status:200,content_type:"text/html"}]}' > "$AGENT_OUTPUTS/raw/crawl.json"
  rc=0; collect_pagespeed "$FRAG" 2>/dev/null || rc=$?
  assert_eq "$rc" "0" "pagespeed ok with crawl fallback"
  assert_eq "$(ps_urls | tr '\n' ' ')" "https://www.demo.com/ https://www.demo.com/x https://www.demo.com/y https://www.demo.com/z https://www.demo.com/w " "pagespeed fallback: crawl order, html 200 only"
)
( ps_env
  rc=0; collect_pagespeed "$FRAG" 2>/dev/null || rc=$?
  assert_eq "$rc" "0" "pagespeed ok with nothing earlier"
  assert_eq "$(ps_urls | tr '\n' ' ')" "https://demo.com/ " "pagespeed: homepage only without gsc/crawl"
)
( ps_env; PAGESPEED_API_KEY=psk; export PAGESPEED_API_KEY
  collect_pagespeed "$FRAG" 2>/dev/null || true
  assert_not_contains "$(mock_calls curl)" "psk" "pagespeed key not on argv"
  assert_contains "$(mock_stdin curl)" "key=psk" "pagespeed key passed via stdin config"
  assert_not_contains "$(cat "$FRAG")" "psk" "pagespeed key not in fragment"
)
( ps_env; PAGESPEED_API_KEY=Key_ok-123; export PAGESPEED_API_KEY
  REAL_JQ="$(command -v jq)"
  printf '#!/usr/bin/env bash\necho "$@" >> "%s/jq.argv.log"\nexec "%s" "$@"\n' "$MOCK_LOG" "$REAL_JQ" > "$MOCK_BIN/jq"; chmod +x "$MOCK_BIN/jq"; hash -r
  collect_pagespeed "$FRAG" 2>/dev/null || true
  assert_contains "$(mock_stdin curl)" "key=Key_ok-123" "pagespeed key still reaches curl via stdin config"
  assert_not_contains "$(mock_calls curl)" "Key_ok-123" "pagespeed key not on curl argv"
  assert_not_contains "$(cat "$MOCK_LOG/jq.argv.log")" "Key_ok-123" "pagespeed key not on any jq argv"
)
( ps_env; PAGESPEED_API_KEY='bad key&x=1"'; export PAGESPEED_API_KEY
  out="$(collect_pagespeed "$FRAG" 2>&1)" || true
  assert_contains "$out" "without a key" "invalid pagespeed key warns"
  assert_not_contains "$(mock_stdin curl)" "key=" "invalid pagespeed key is not sent"
)
( ps_env
  jq '.lighthouseResult.categories.performance.score = null' "$PFX/resp.json" > "$PFX/r2" && mv "$PFX/r2" "$PFX/resp.json"
  rc=0; err="$(collect_pagespeed "$FRAG" 2>&1)" || rc=$?
  assert_eq "$rc" "1" "null Lighthouse score: URL failed, not a 0 score"
  assert_eq "$(printf '%s' "$err" | tail -n 1)" "all 1 URLs failed (no Lighthouse performance score)" "null score detail"
)
( ps_env
  echo '{"lighthouseResult":{"runtimeError":{"code":"NO_FCP"},"categories":{"performance":{"score":null}}}}' > "$PFX/resp.json"
  jq -n '{pages:[{page:"https://demo.com/a",clicks:5}]}' > "$AGENT_OUTPUTS/raw/gsc.json"
  rc=0; collect_pagespeed "$FRAG" 2>/dev/null || rc=$?
  assert_eq "$rc" "1" "NO_FCP runtimeError with all URLs failing is failed"
  echo '{"error":{"code":400}}' > "$PFX/resp.json"
  rc=0; collect_pagespeed "$FRAG" 2>/dev/null || rc=$?
  assert_eq "$rc" "1" "missing lighthouseResult fails the URL"
)
( ps_env
  jq -n '{pages:[{page:"https://demo.com/a",clicks:5}]}' > "$AGENT_OUTPUTS/raw/gsc.json"
  jq 'del(.lighthouseResult.audits["largest-contentful-paint"], .lighthouseResult.audits["cumulative-layout-shift"])' "$PFX/resp.json" > "$PFX/r2"
  cp "$PFX/resp.json" "$PFX/good.json"; cp "$PFX/r2" "$PFX/resp.json"
  # the first url (homepage) lacks audits; second also; both measured with null lab values
  rc=0; err="$(collect_pagespeed "$FRAG" 2>&1)" || rc=$?
  assert_eq "$rc" "0" "missing lab audits still measured"
  assert_eq "$(jq -c '.[0]|{score,lcp_ms,cls}' "$FRAG")" '{"score":62,"lcp_ms":null,"cls":null}' "lab lcp/cls null when audits missing"
)
( ps_env
  jq -n '{pages:[{page:"https://demo.com/a",clicks:5}]}' > "$AGENT_OUTPUTS/raw/gsc.json"
  cp "$PFX/resp.json" "$PFX/good.json"
  jq '.lighthouseResult.categories.performance.score = null' "$PFX/good.json" > "$PFX/bad.json"
  # homepage ok, /a has no score => partial failure counted
  cat > "$MOCK_BIN/curl" <<IMPL
#!/usr/bin/env bash
cfg="\$(cat)"; of=""; while [[ \$# -gt 0 ]]; do [[ "\$1" == -o ]] && of="\$2"; shift; done
if [[ "\$cfg" == *"%2Fa&"* ]]; then cp "$PFX/bad.json" "\$of"; else cp "$PFX/good.json" "\$of"; fi
printf 200
IMPL
  rc=0; err="$(collect_pagespeed "$FRAG" 2>&1)" || rc=$?
  assert_eq "$rc" "0" "partial no-score: collector ok"
  assert_eq "$(printf '%s' "$err" | tail -n 1)" "1 of 2 URLs failed" "no-score URL counts as failed"
  assert_eq "$(jq length "$FRAG")" "1" "no-score URL omitted from fragment"
)
( ps_env; FIELDURL=nothing; export FIELDURL
  jq -n '{pages:[{page:"https://demo.com/f",clicks:5}]}' > "$AGENT_OUTPUTS/raw/gsc.json"
  FIELDURL="%2Ff"; export FIELDURL
  collect_pagespeed "$FRAG" 2>/dev/null || true
  assert_eq "$(jq -c '.[1]|{field,lcp_ms,inp_ms,cls}' "$FRAG")" '{"field":true,"lcp_ms":2500,"inp_ms":180,"cls":0.07}' "pagespeed prefers field data"
  assert_eq "$(jq -c '.[0]|{field,lcp_ms}' "$FRAG")" '{"field":false,"lcp_ms":3100}' "pagespeed lab values without field data"
)
( ps_env
  jq -n '{pages:[{page:"https://demo.com/a",clicks:5},{page:"https://demo.com/b",clicks:4},{page:"https://demo.com/c",clicks:3},{page:"https://demo.com/d",clicks:2}]}' > "$AGENT_OUTPUTS/raw/gsc.json"
  FAILURL="%2Fb"; export FAILURL
  rc=0; err="$(collect_pagespeed "$FRAG" 2>&1)" || rc=$?
  assert_eq "$rc" "0" "pagespeed partial failure still ok"
  assert_eq "$(jq length "$FRAG")" "4" "pagespeed omits the failed url"
  assert_eq "$(printf '%s' "$err" | tail -n 1)" "1 of 5 URLs failed" "pagespeed partial detail"
  assert_eq "$(grep -c '%2Fb' "$MOCK_LOG/psi_urls.log")" "4" "pagespeed retries 429 (1 + 3 retries)"
)
( ps_env; FAILALL=1; export FAILALL
  rc=0; err="$(collect_pagespeed "$FRAG" 2>&1)" || rc=$?
  assert_eq "$rc" "1" "pagespeed all fail is failed"
  assert_eq "$(printf '%s' "$err" | tail -n 1)" "all 1 URLs failed (HTTP 500 INTERNAL)" "pagespeed all-fail detail has no body"
)

# ---- panel ----
pn_env() {
  setup_mocks; PFX="$(mktemp -d)"
  AGENT_OUTPUTS="$(mktemp -d)"; AGENT_WORKSPACE="$(mktemp -d)"; AGENT_RUN_DIR="$(mktemp -d)"
  SEO_AUTOPILOT_HOME="$(mktemp -d)"; SLUG=demo; DOMAIN=demo.com; SLEEP=true
  BRAND_NAMES="EduSageAI|edusageai.com"; PANEL_MAX_PROMPTS=30; NOTES="secret-notes"
  UBERSUGGEST_TARGET=t; SEO_RUN_DATE=2026-01-01; EDITABLE_GLOBS=x; EXCLUDE_GLOBS=y
  MAX_FILES=1; MAX_NEW_PAGES=1; MAX_DIFF_LINES=1
  mkdir -p "$SEO_AUTOPILOT_HOME/sites" "$SEO_AUTOPILOT_HOME/commands"
  cp -R "$COLLECT_HOME/commands/agents" "$SEO_AUTOPILOT_HOME/commands/agents"
  echo '{}' > "$AGENT_RUN_DIR/settings.json"
  PROMPTS="$SEO_AUTOPILOT_HOME/sites/$SLUG.prompts"
  CLAUDE="$MOCK_BIN/claude"
  make_mock claude '
n=""; prev=""; for a in "$@"; do [[ "$prev" == --name ]] && n="$a"; prev="$a"; done
touch "'"$MOCK_LOG"'/prompt-$n"; echo "$n $PWD" >> "'"$MOCK_LOG"'/pwd.log"
if [[ -n "${PANEL_FAIL:-}" && "$n" == "seo-panel-$PANEL_FAIL" ]]; then exit 1; fi
echo "{\"structured_output\":{\"answer_summary\":\"Try Foo then Bar\",\"brands_in_order\":[\"Foo\",\"Bar\"],\"cited_urls\":[\"https://www.A.com/x?y\",\"junk\",\"http://B.org/\",\"https://www.a.com/z\"]}}"'
  export AGENT_OUTPUTS AGENT_WORKSPACE AGENT_RUN_DIR SEO_AUTOPILOT_HOME SLUG DOMAIN SLEEP BRAND_NAMES PANEL_MAX_PROMPTS NOTES \
    UBERSUGGEST_TARGET SEO_RUN_DATE EDITABLE_GLOBS EXCLUDE_GLOBS MAX_FILES MAX_NEW_PAGES MAX_DIFF_LINES CLAUDE
  source "$COLLECT_HOME/lib/log.sh"; source "$COLLECT_HOME/lib/agents.sh"; source "$COLLECT"
  FRAG="$AGENT_OUTPUTS/raw/panel.json"; mkdir -p "$AGENT_OUTPUTS/raw"
}
( pn_env
  printf 'Best tutoring app?\n' > "$PROMPTS"
  collect_panel "$FRAG" >/dev/null 2>&1 || true
  p="$(mock_stdin claude)"
  assert_contains "$p" "Best tutoring app?" "panel prompt carries the question"
  assert_contains "$p" "QUESTION:" "panel prompt has QUESTION marker"
  for bad in "DOMAIN=" "NOTES=" "TRUSTED RUN CONFIG" "secret-notes" "EduSageAI" "edusageai.com" "demo.com"; do
    assert_not_contains "$p" "$bad" "panel prompt carries no run config ($bad)"
  done
)
( pn_env
  printf 'Q one\n' > "$PROMPTS"
  collect_panel "$FRAG" >/dev/null 2>&1 || true
  a="$(mock_calls claude)"
  assert_contains "$a" "--tools WebSearch" "panel gets --tools WebSearch"
  assert_contains "$a" "--allowedTools WebSearch" "panel allows WebSearch"
  assert_contains "$a" "--safe-mode" "panel runs safe-mode"
  assert_contains "$a" "--strict-mcp-config" "panel strict mcp"
  assert_contains "$a" "--disallowedTools Bash,Skill,WebFetch,NotebookEdit" "panel disallow list lacks WebSearch"
  assert_not_contains "$a" "WebFetch,WebSearch" "panel disallow has no WebSearch"
  : > "$MOCK_LOG/claude.log"
  echo '{"findings":[],"tasks":[]}' > "$AGENT_OUTPUTS/findings.json"
  _invoke_agent plan "" "$AGENT_OUTPUTS/plan-out.json" >/dev/null 2>&1 || true
  a="$(mock_calls claude)"
  assert_contains "$a" "--disallowedTools Bash,Skill,WebFetch,WebSearch,NotebookEdit" "other roles still disallow WebSearch"
  pc="$AGENT_RUN_DIR/panel-cwd"; ws="$AGENT_WORKSPACE"
  assert_eq "$(grep '^seo-panel-1 ' "$MOCK_LOG/pwd.log" | cut -d' ' -f2-)" "$pc" "panel runs in empty panel-cwd"
  assert_eq "$(ls -A "$AGENT_RUN_DIR/panel-cwd" | wc -l | tr -d ' ')" "0" "panel-cwd stays empty"
  assert_eq "$(grep '^seo-plan' "$MOCK_LOG/pwd.log" | cut -d' ' -f2-)" "$ws" "other roles still run in workspace"
  assert_not_contains "$a" "--allowedTools" "other roles gain no allowedTools"
)
( pn_env
  { printf '# comment\r\n\r\n   \r\nIs EduSageAI good?\r\n  Is EDUSAGEAI.COM legit  \r\n'
    for i in $(seq 1 35); do printf 'Question %s?\r\n' "$i"; done; } > "$PROMPTS"
  collect_panel "$FRAG" >/dev/null 2>&1 || true
  assert_eq "$(jq '.results|length' "$FRAG")" "30" "prompt cap of 30 applied"
  assert_eq "$(jq -c '.dropped_prompts' "$FRAG")" '["Is EduSageAI good?","Is EDUSAGEAI.COM legit"]' "brand lines dropped and reported"
  assert_eq "$(jq -r '.results[0].prompt' "$FRAG")" "Question 1?" "first kept prompt"
  assert_eq "$(grep -c $'\r' "$FRAG" || true)" "0" "no CR in fragment"
  assert_eq "$(jq -r '[.results[].prompt|contains("\r")]|any' "$FRAG")" "false" "no CR in prompts"
  assert_eq "$(ls "$MOCK_LOG" | grep -c '^prompt-seo-panel-')" "30" "30 agents invoked"
  assert_contains "$(cat "$AGENT_OUTPUTS/raw/panel-dropped.txt")" "Is EduSageAI good?" "dropped file written"
)
( pn_env
  printf 'Q1\nQ2\nQ3\n' > "$PROMPTS"
  rc=0; collect_panel "$FRAG" 2>/dev/null || rc=$?
  assert_eq "$(jq -c '.results[0]|{provider,status,cited_hosts,brands_in_order}' "$FRAG")" \
    '{"provider":"claude","status":"ok","cited_hosts":["www.a.com","b.org"],"brands_in_order":["Foo","Bar"]}' "cited urls become hosts"
)
( pn_env
  printf 'Q1\nQ2\nQ3\n' > "$PROMPTS"; PANEL_FAIL=2; export PANEL_FAIL
  rc=0; err="$(collect_panel "$FRAG" 2>&1)" || rc=$?
  assert_eq "$rc" "0" "one failed prompt: collector ok"
  assert_eq "$(jq -c '.results[1]|{status,answer_summary,brands_in_order,cited_hosts}' "$FRAG")" \
    '{"status":"failed","answer_summary":"","brands_in_order":[],"cited_hosts":[]}' "failed prompt recorded empty"
  assert_eq "$(jq -r '.results[2].status' "$FRAG")" "ok" "later prompts kept"
  assert_eq "$(printf '%s' "$err" | tail -n 1)" "2/3 answered" "panel detail"
)
( pn_env
  printf 'Q1\n' > "$PROMPTS"; PANEL_FAIL=1; export PANEL_FAIL
  rc=0; collect_panel "$FRAG" >/dev/null 2>&1 || rc=$?
  assert_eq "$rc" "1" "all prompts failed is failed"
)
( pn_env
  rc=0; collect_panel "$FRAG" >/dev/null 2>&1 || rc=$?
  assert_eq "$rc" "3" "skipped without prompts file"
)
( pn_env
  printf 'Secret question text?\nQ2\n' > "$PROMPTS"; PANEL_FAIL=1; export PANEL_FAIL
  out="$(collect_panel "$FRAG" 2>&1)" || true
  assert_contains "$out" "panel 1/2 failed: panel/1 agent process failed (rc=1)" "failed panel prompt warns with the reason"
  assert_not_contains "$out" "Secret question text" "failure warning never contains the prompt"
)
( pn_env
  printf 'Q1\n' > "$PROMPTS"
  make_mock claude 'echo "{\"is_error\":true,\"api_error_status\":529}"; exit 0'
  SLEEP=true; export SLEEP
  out="$(collect_panel "$FRAG" 2>&1)" || true
  assert_contains "$out" "panel 1/1 failed:" "api error panel prompt warns"
  assert_contains "$out" "529" "api error status shown in the warning"
)
( pn_env
  { printf 'Is EduSageAI good?\n'; for i in $(seq 1 4); do printf 'Question %s?\n' "$i"; done; } > "$PROMPTS"
  PANEL_MAX_PROMPTS=3; export PANEL_MAX_PROMPTS
  out="$(collect_panel "$FRAG" 2>&1)" || true
  assert_contains "$out" "1 dropped for naming the brand, 1 skipped beyond PANEL_MAX_PROMPTS" "dropped and over-cap counts warned"
)
( pn_env
  printf 'Is [Beta] app good?\nIs Beta app good?\n' > "$PROMPTS"; BRAND_NAMES="[Beta]"; export BRAND_NAMES
  collect_panel "$FRAG" >/dev/null 2>&1 || true
  assert_eq "$(jq -c '.dropped_prompts' "$FRAG")" '["Is [Beta] app good?"]' "brand with glob chars matched literally"
)
( pn_env
  printf 'Q1\n' > "$PROMPTS"; BRAND_NAMES="demo.com|demo"; BRAND_NAMES_DEFAULTED=1; export BRAND_NAMES BRAND_NAMES_DEFAULTED
  out="$(collect_panel "$FRAG" 2>&1)" || true
  assert_contains "$out" "BRAND_NAMES not set; using 'demo.com|demo'" "defaulted BRAND_NAMES warns"
)
( pn_env
  printf 'Q1\n' > "$PROMPTS"
  out="$(collect_panel "$FRAG" 2>&1)" || true
  assert_not_contains "$out" "BRAND_NAMES not set" "explicit BRAND_NAMES does not warn"
)
( pn_env
  f="$(mktemp)"; echo '{"x":"PSIKEY-abc"}' > "$f"
  PAGESPEED_API_KEY="PSIKEY-abc"
  TESTS_RUN=$((TESTS_RUN + 1))
  if _audit_output_is_safe "$f"; then fail "audit output containing the PageSpeed key counted as safe"; else pass "audit output containing the PageSpeed key is flagged"; fi
  AGENT_AUDIT="$(mktemp)"; echo '{"agents":{}}' > "$AGENT_AUDIT"
  _audit_set_agent research "$f" >/dev/null 2>&1
  assert_eq "$(jq -c '.agents.research' "$AGENT_AUDIT")" '{"redacted":true,"reason":"secret-like content omitted"}' "audit output with the key is redacted"
)
