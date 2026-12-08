#!/usr/bin/env bash
# Free-data collectors. Each collect_<name> <fragment_file> returns 0 ok, 3 skipped,
# anything else failed; its last stderr line becomes the status detail.
set -euo pipefail

CURL="${CURL:-curl}"
PYTHON="${PYTHON:-python3}"

declare -F log_info >/dev/null || log_info() { echo "$*"; }
declare -F log_warn >/dev/null || log_warn() { echo "$*" >&2; }
declare -F log_skip >/dev/null || log_skip() { echo "$*"; }

COLLECT_AI_BOTS="GPTBot ClaudeBot PerplexityBot Google-Extended CCBot"

# _collect_fetch <url> <body_file> <headers_file> -> "status final_url redirects content_type"
_collect_fetch() {
  "$CURL" -sS -L --proto '=http,https' --proto-redir '=http,https' --max-redirs 5 --max-time 10 --max-filesize 2097152 \
    -A "seo-autopilot (+https://${DOMAIN:-unknown})" \
    -D "$3" -o "$2" \
    -w '%{http_code} %{url_effective} %{num_redirects} %{content_type}' "$1" </dev/null 2>/dev/null
}

_collect_host_key() { # url -> lowercase host without leading www.
  printf '%s' "$1" | sed -E 's#^[A-Za-z]+://([^/:?\#]*).*#\1#' | tr '[:upper:]' '[:lower:]' | sed 's/^www\.//'
}

_collect_origin() { printf '%s' "$1" | sed -E 's#^([A-Za-z]+://[^/]*).*#\1#'; }

_collect_locs() { # xml file -> one <loc> value per line
  { grep -o '<loc>[^<]*</loc>' "$1" 2>/dev/null || true; } \
    | sed -e 's#<loc>##' -e 's#</loc>##' -e 's/&amp;/\&/g' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
}

# _collect_robots_status <robots_file> <bot> -> allowed|blocked|unspecified
_collect_robots_status() {
  local bot; bot="$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')"
  tr -d '\r' < "$1" | awk -v bot="$bot" '
    { sub(/#.*/, ""); line=$0; sub(/^[ \t]+/, "", line); sub(/[ \t]+$/, "", line) }
    line == "" { next }
    {
      i = index(line, ":"); if (i == 0) next
      key = tolower(substr(line, 1, i-1)); val = substr(line, i+1); sub(/^[ \t]+/, "", val)
      if (key == "user-agent") {
        if (!prev_ua) agents = ""
        agents = agents "|" tolower(val); prev_ua = 1
        if (tolower(val) == bot) { seen = 1 }
        if (val == "*") { sseen = 1 }
        next
      }
      prev_ua = 0
      if (key == "disallow" && val == "/") {
        if (index(agents "|", "|" bot "|") > 0) blocked = 1
        if (index(agents "|", "|*|") > 0) sblocked = 1
      }
    }
    # A bot-specific group wins; otherwise the "*" group applies.
    END {
      if (seen) print (blocked ? "blocked" : "allowed")
      else if (sseen) print (sblocked ? "blocked" : "allowed")
      else print "unspecified"
    }'
}

collect_crawl() {
  local frag="$1" raw tmp max home_url
  raw="$AGENT_OUTPUTS/raw"; tmp="$raw/tmp"; max="${CRAWL_MAX_PAGES:-50}"
  mkdir -p "$tmp" || return 1; rm -f "$tmp"/*
  home_url="https://$DOMAIN/"

  local out status final redirects ctype rc=0
  out="$(_collect_fetch "$home_url" "$tmp/body" "$tmp/hdr")" || rc=$?
  if [[ $rc -ne 0 ]]; then echo "homepage unreachable (curl exit $rc)" >&2; rm -rf "$tmp"; return 1; fi
  read -r status final redirects ctype <<< "$out"
  if [[ ! "$status" =~ ^[23] ]]; then echo "homepage returned HTTP $status" >&2; rm -rf "$tmp"; return 1; fi
  local origin; origin="$(_collect_origin "$final")"

  # pages are accumulated as one JSON object per line
  : > "$tmp/pages.ndjson"; : > "$tmp/seen"; : > "$tmp/skipped"
  _collect_add_page "$tmp" "$home_url" "$final" "$status" "$redirects" || return 1
  _collect_norm "$final" >> "$tmp/seen"

  # robots.txt
  local robots="$tmp/robots.txt" rstatus=""
  : > "$robots"
  out="$(_collect_fetch "$origin/robots.txt" "$robots" "$tmp/hdr")" || out=""
  rstatus="${out%% *}"
  [[ "$rstatus" == 200 ]] || : > "$robots"
  local bot lines=""
  for bot in $COLLECT_AI_BOTS; do
    lines="$lines$bot=$(_collect_robots_status "$robots" "$bot")"$'\n'
  done
  local robots_ai
  robots_ai="$(printf '%s' "$lines" | jq -R -s -c 'split("\n")|map(select(length>0)|split("="))|map({(.[0]):.[1]})|add')"

  # llms.txt
  local llms='{"present":false,"bytes":0}'
  out="$(_collect_fetch "$origin/llms.txt" "$tmp/llms" "$tmp/hdr")" || out=""
  if [[ "${out%% *}" == 200 ]]; then
    llms="$(jq -n -c --argjson b "$(wc -c < "$tmp/llms" | tr -d ' ')" '{present:true,bytes:$b}')"
  fi

  # sitemap: robots.txt Sitemap: lines (comments stripped, in-host only), else /sitemap.xml
  local sm_url hk cand default_sm="$origin/sitemap.xml" u
  hk="$(_collect_host_key "$final")"
  : > "$tmp/locs"; : > "$tmp/cands"
  tr -d '\r' < "$robots" | grep -i '^[[:space:]]*sitemap:' | sed -E -e 's/^[^:]*:[[:space:]]*//' -e 's/[[:space:]]*#.*$//' -e 's/[[:space:]]+$//' \
    | while IFS= read -r cand; do
        [[ -n "$cand" && "$(_collect_host_key "$cand")" == "$hk" ]] && printf '%s\n' "$cand"
      done | awk '!seen[$0]++' | head -n 5 > "$tmp/cands" || true
  sm_url="$(head -n1 "$tmp/cands")"; [[ -n "$sm_url" ]] || sm_url="$default_sm"
  : > "$tmp/sm_urls"
  _collect_sitemap_urls() { # collects in-host sitemap URLs from <sitemap url> into $tmp/locs
    local url="$1" child n=0 o
    o="$(_collect_fetch "$url" "$tmp/sm.xml" "$tmp/hdr")" || return 0
    [[ "${o%% *}" == 200 ]] || return 0
    if grep -q '<sitemapindex' "$tmp/sm.xml"; then
      _collect_locs "$tmp/sm.xml" > "$tmp/children"
      while IFS= read -r child; do
        [[ -n "$child" && "$(_collect_host_key "$child")" == "$hk" ]] || continue
        n=$((n + 1)); [[ $n -le 20 ]] || break
        o="$(_collect_fetch "$child" "$tmp/child.xml" "$tmp/hdr")" || continue
        [[ "${o%% *}" == 200 ]] && _collect_locs "$tmp/child.xml" >> "$tmp/locs"
      done < "$tmp/children"
    else
      _collect_locs "$tmp/sm.xml" >> "$tmp/locs"
    fi
    return 0
  }
  _collect_sm_filter() {
    : > "$tmp/sm_urls"
    while IFS= read -r u; do
      [[ -n "$u" && "$(_collect_host_key "$u")" == "$hk" ]] && printf '%s\n' "$u"
    done < "$tmp/locs" | awk '!seen[$0]++' > "$tmp/sm_urls" || true
  }
  while IFS= read -r cand; do
    [[ -n "$cand" ]] && _collect_sitemap_urls "$cand"
  done < "$tmp/cands"
  _collect_sm_filter
  if [[ ! -s "$tmp/sm_urls" ]] && ! grep -Fxq -- "$default_sm" "$tmp/cands"; then
    _collect_sitemap_urls "$default_sm"; _collect_sm_filter
    [[ -s "$tmp/sm_urls" ]] && sm_url="$default_sm"
  fi

  # crawl list: sitemap URLs (else homepage links), minus the homepage itself, capped
  local norm_home; norm_home="$(printf '%s' "$final" | sed -E 's#^https?://(www\.)?##; s#/$##')"
  local src="$tmp/sm_urls"
  if [[ ! -s "$src" ]]; then
    jq -r '.internal_links[]?' "$tmp/pages.ndjson" > "$tmp/home_links"; src="$tmp/home_links"
  fi
  local count=1 nu
  while IFS= read -r u; do
    [[ $count -lt $max ]] || break
    nu="$(_collect_norm "$u")"
    [[ "$nu" == "$norm_home" ]] && continue
    if grep -Fxq -- "$nu" "$tmp/seen"; then printf '%s\t%s\n' "$u" "$u" >> "$tmp/skipped"; continue; fi
    rc=0
    out="$(_collect_fetch "$u" "$tmp/body" "$tmp/hdr")" || rc=$?
    if [[ $rc -ne 0 ]]; then
      jq -n -c --arg u "$u" '{url:$u,requested_url:$u,status:0,fetch_failed:true}' >> "$tmp/pages.ndjson" || return 1
      count=$((count + 1)); printf '%s\n' "$nu" >> "$tmp/seen"
      continue
    fi
    read -r status final redirects ctype <<< "$out"
    if [[ "$(_collect_norm "$final")" != "$nu" ]] && grep -Fxq -- "$(_collect_norm "$final")" "$tmp/seen"; then
      printf '%s\t%s\n' "$u" "$final" >> "$tmp/skipped"; continue   # redirect target already crawled
    fi
    _collect_add_page "$tmp" "$u" "$final" "$status" "$redirects" || return 1
    count=$((count + 1))
    printf '%s\n%s\n' "$nu" "$(_collect_norm "$final")" >> "$tmp/seen"
  done < "$src"

  jq -s -c . "$tmp/pages.ndjson" > "$tmp/pages.json" || return 1
  jq -R -s -c 'split("\n")|map(select(length>0))' "$tmp/sm_urls" > "$tmp/sm_urls.json" || return 1
  jq -R -s -c 'split("\n")|map(select(length>0)|split("\t")|{r:.[0],f:.[1]})' "$tmp/skipped" > "$tmp/skipped.json" || return 1
  jq -n -c \
    --slurpfile pages "$tmp/pages.json" --slurpfile sm "$tmp/sm_urls.json" --slurpfile skipped "$tmp/skipped.json" \
    --argjson robots_ai "$robots_ai" --argjson llms "$llms" \
    --arg sm_url "$sm_url" --arg home "$norm_home" '
    def norm: sub("^https?://(www\\.)?"; "") | sub("/$"; "");
    def dups(f): [ .[] | select((f) != null and (f) != "") ] | group_by(f) | map(select(length > 1) | map(.url));
    $pages[0] as $p | $sm[0] as $s | $skipped[0] as $sk
    | ($p | map(.requested_url | norm) + ($sk | map(.r | norm))) as $reqs
    | ($s | all(. as $u | $reqs | index($u | norm) != null)) as $covered
    | ($p | map({key: (.requested_url | norm), value: (.url | norm)}) + ($sk | map({key: (.r | norm), value: (.f | norm)})) | from_entries) as $fin
    | ($p | map(.internal_links[]? | norm) | map({key: ., value: true}) | from_entries) as $linked
    | { site: { robots_ai: $robots_ai, llms_txt: $llms,
                sitemap: { url: $sm_url, count: ($s|length),
                           non_200: [ $p[] | select(.requested_url as $u | ($s | index($u)) != null) | select(.status != 200) | .requested_url ] },
                coverage: { crawled: ($p|length), sitemap: ($s|length) },
                duplicate_titles: ($p | dups(.title)),
                duplicate_descriptions: ($p | dups(.description)),
                orphans: (if $covered then
                  [ $s[] | (norm) as $n | ($fin[$n] // $n) as $f
                    | select($n != $home and $f != $home and ($linked | has($n) | not) and ($linked | has($f) | not)) ]
                  else null end) },
        pages: $p }' > "$frag" || return 1
  jq -e . "$frag" >/dev/null || return 1
  echo "$count pages crawled, sitemap $(jq '.site.sitemap.count' "$frag") URLs" >&2
  rm -rf "$tmp"
  return 0
}

_collect_norm() { printf '%s' "$1" | sed -E 's#^https?://(www\.)?##; s#/$##'; }

# _collect_add_page <tmpdir> <requested_url> <final_url> <status> <redirects>
_collect_add_page() {
  local tmp="$1" j
  if j="$("$PYTHON" -I "$SEO_AUTOPILOT_HOME/lib/extract_page.py" "$tmp/body" "$3" "$tmp/hdr" "$4" "$5" 2>/dev/null)" && [[ -n "$j" ]]; then
    printf '%s\n' "$j" | jq -c --arg r "$2" '. + {requested_url:$r}' >> "$tmp/pages.ndjson" || return 1
  else
    jq -n -c --arg u "$3" --arg r "$2" --argjson s "${4:-0}" '{url:$u,requested_url:$r,status:$s,extract_failed:true}' >> "$tmp/pages.ndjson" || return 1
  fi
  rm -f "$tmp/body" "$tmp/hdr"
}

# ---------------------------------------------------------------- Search Console
# Tunables (all GSC thresholds live here).
GSC_STRIKING_MIN_POS=4
GSC_STRIKING_MAX_POS=20
GSC_DECLINE_PCT=30
GSC_DECLINE_MIN_PREV_CLICKS=10
GSC_LOW_CTR_MIN_IMPRESSIONS=100
GSC_LOW_CTR_FACTOR=0.5
# Expected CTR by rounded position (index 0 = position 1 ... 20); beyond 20 uses the last value.
GSC_EXPECTED_CTR='[0.30,0.15,0.10,0.07,0.05,0.04,0.03,0.025,0.02,0.018,0.012,0.010,0.009,0.008,0.007,0.006,0.005,0.005,0.004,0.004]'
GSC_SCOPE="https://www.googleapis.com/auth/webmasters.readonly"
GSC_TOKEN_URL="https://oauth2.googleapis.com/token"

# _date_minus <yyyy-mm-dd> <days> -> yyyy-mm-dd (BSD date, GNU fallback)
_date_minus() {
  "${DATE:-date}" -j -v-"$2"d -f %Y-%m-%d "$1" +%Y-%m-%d 2>/dev/null \
    || "${DATE:-date}" -d "$1 - $2 days" +%Y-%m-%d
}

_gsc_b64url() { "${OPENSSL:-openssl}" base64 -A | tr '+/' '-_' | tr -d '=\n'; }

# curl config values are double-quoted: escape backslash and quote.
_gsc_cq() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }

# short, safe error label from a response file: Google's error status (or OAuth error code)
_gsc_errlabel() {
  jq -r '(if (.error|type)=="object" then .error.status elif (.error|type)=="string" then .error else "" end)
         | if type=="string" and test("^[A-Za-z0-9_]{1,40}$") then . else "" end' "$1" 2>/dev/null || true
}

# _gsc_post <url> <body> <out_file> [bearer_token] -> echoes HTTP code; secrets only via stdin config
_gsc_post() {
  local code
  code="$({
    printf 'url = "%s"\n' "$(_gsc_cq "$1")"
    printf 'request = "POST"\n'
    [[ -n "${4:-}" ]] && printf 'header = "%s"\n' "$(_gsc_cq "Authorization: Bearer $4")"
    if [[ -n "${4:-}" ]]; then printf 'header = "Content-Type: application/json"\n'; fi
    printf 'data = "%s"\n' "$(_gsc_cq "$2")"
  } | "$CURL" -sS --max-time 30 -o "$3" -w '%{http_code}' --config - 2>/dev/null)" || code=000
  printf '%s' "$code"
}

# _gsc_access_token -> stdout token; reason on stderr
_gsc_access_token() {
  local f="$GSC_SERVICE_ACCOUNT_FILE" email now hdr claims input sig jwt out code tok
  email="$(jq -r '.client_email // empty' "$f" 2>/dev/null)"
  [[ -n "$email" ]] && jq -e '.private_key|type=="string"' "$f" >/dev/null 2>&1 \
    || { echo "token request failed (service account file lacks client_email/private_key)" >&2; return 1; }
  now="$("${DATE:-date}" +%s)"
  hdr="$(printf '%s' '{"alg":"RS256","typ":"JWT"}' | _gsc_b64url)"
  claims="$(jq -n -c -j --arg iss "$email" --arg scope "$GSC_SCOPE" --arg aud "$GSC_TOKEN_URL" --argjson iat "$now" \
    '{iss:$iss,scope:$scope,aud:$aud,iat:$iat,exp:($iat+3600)}' | _gsc_b64url)"
  input="$hdr.$claims"
  sig="$(printf '%s' "$input" | "${OPENSSL:-openssl}" dgst -sha256 -sign <(jq -r .private_key "$f") 2>/dev/null | _gsc_b64url)"
  [[ -n "$sig" ]] || { echo "token request failed (could not sign JWT)" >&2; return 1; }
  jwt="$input.$sig"
  out="$(mktemp)"
  code="$(_gsc_post "$GSC_TOKEN_URL" \
    "grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Ajwt-bearer&assertion=$jwt" "$out")"
  if [[ "$code" != 200 ]]; then
    echo "token request failed (HTTP $code $(_gsc_errlabel "$out"))" | sed 's/ )/)/' >&2
    rm -f "$out"; return 1
  fi
  tok="$(jq -r '.access_token // empty' "$out" 2>/dev/null)"; rm -f "$out"
  [[ -n "$tok" ]] || { echo "token request failed (no access_token in response)" >&2; return 1; }
  printf '%s' "$tok"
}

# _gsc_query <token> <start> <end> <dimensions-json> <rowLimit> <out_file> -> rows array in out_file
_gsc_query() {
  local url body out code attempt=0 label
  url="https://searchconsole.googleapis.com/webmasters/v3/sites/$(jq -rn --arg p "$GSC_PROPERTY" '$p|@uri')/searchAnalytics/query"
  body="$(jq -n -c --arg s "$2" --arg e "$3" --argjson d "$4" --argjson l "$5" \
    '{startDate:$s,endDate:$e,dimensions:$d,rowLimit:$l}')"
  out="$(mktemp)"
  while :; do
    code="$(_gsc_post "$url" "$body" "$out" "$1")"
    case "$code" in
      200) break ;;
      429|5??) if [[ $attempt -lt 3 ]]; then attempt=$((attempt+1)); "${SLEEP:-sleep}" $((attempt*5)); continue; fi ;;
    esac
    label="$(_gsc_errlabel "$out")"
    echo "search analytics request failed (HTTP $code${label:+ $label})" >&2
    rm -f "$out"; return 1
  done
  jq -c '[(.rows // [])[] | {keys:.keys,clicks:(.clicks//0),impressions:(.impressions//0),ctr:(.ctr//0),position:(.position//0)}]' "$out" > "$6" \
    || { echo "search analytics response was not valid JSON" >&2; rm -f "$out"; return 1; }
  rm -f "$out"
}

collect_gsc() {
  local frag="$1" tmp token cs ce ps pe run_date
  [[ -n "${GSC_PROPERTY:-}" && -n "${GSC_SERVICE_ACCOUNT_FILE:-}" ]] || { echo "GSC_PROPERTY or GSC_SERVICE_ACCOUNT_FILE not configured" >&2; return 3; }
  [[ -r "$GSC_SERVICE_ACCOUNT_FILE" ]] || { echo "service account key file not readable" >&2; return 1; }
  run_date="${SEO_RUN_DATE:-$("${DATE:-date}" +%Y-%m-%d)}"
  ce="$(_date_minus "$run_date" 3)" && cs="$(_date_minus "$ce" 27)" \
    && pe="$(_date_minus "$cs" 1)" && ps="$(_date_minus "$pe" 27)" \
    || { echo "could not compute date windows" >&2; return 1; }
  tmp="$(mktemp -d)" || return 1
  token="$(_gsc_access_token)" || { rm -rf "$tmp"; return 1; }
  local spec name dims limit w s e
  for spec in 'q|["query"]|100' 'p|["page"]|50' 'qp|["query","page"]|200'; do
    name="${spec%%|*}"; dims="${spec#*|}"; limit="${dims##*|}"; dims="${dims%|*}"
    for w in cur prev; do
      if [[ "$w" == cur ]]; then s="$cs"; e="$ce"; else s="$ps"; e="$pe"; fi
      _gsc_query "$token" "$s" "$e" "$dims" "$limit" "$tmp/$name.$w.json" || { rm -rf "$tmp"; return 1; }
    done
  done
  jq -n -c --arg cs "$cs" --arg ce "$ce" --arg ps "$ps" --arg pe "$pe" \
    --slurpfile qc "$tmp/q.cur.json" --slurpfile qpv "$tmp/q.prev.json" \
    --slurpfile pc "$tmp/p.cur.json" --slurpfile ppv "$tmp/p.prev.json" \
    --slurpfile qpc "$tmp/qp.cur.json" \
    --argjson ectr "$GSC_EXPECTED_CTR" \
    --argjson smin "$GSC_STRIKING_MIN_POS" --argjson smax "$GSC_STRIKING_MAX_POS" \
    --argjson dpct "$GSC_DECLINE_PCT" --argjson dmin "$GSC_DECLINE_MIN_PREV_CLICKS" \
    --argjson lmin "$GSC_LOW_CTR_MIN_IMPRESSIONS" --argjson lfac "$GSC_LOW_CTR_FACTOR" '
    def prevmap: reduce .[] as $r ({}; .[$r.keys[0]] = $r.clicks);
    def withprev($k; $pm): map({($k): .keys[0], clicks, impressions, ctr, position, prev_clicks: ($pm[.keys[0]] // 0)});
    def median: sort | length as $n | if $n == 0 then 0 elif $n % 2 == 1 then .[($n-1)/2] else (.[$n/2-1] + .[$n/2]) / 2 end;
    def expected: (.position | round) as $p | ([ [$p,1]|max, ($ectr|length)] | min) as $i | $ectr[$i-1];
    ($qpv[0] | prevmap) as $qpm | ($ppv[0] | prevmap) as $ppm
    | ($qc[0] | withprev("query"; $qpm)) as $queries
    | ($pc[0] | withprev("page"; $ppm)) as $pages
    | ($queries | map(.impressions) | median) as $med
    | {current:{start:$cs,end:$ce}, previous:{start:$ps,end:$pe},
       queries:$queries, pages:$pages,
       signals:{
         striking_distance: [$queries[] | select(.position >= $smin and .position <= $smax and .impressions > $med)],
         low_ctr: [$queries[] | select(.impressions >= $lmin and .ctr < $lfac * expected)],
         declining: [$pages[] | select(.prev_clicks >= $dmin and ((.prev_clicks - .clicks) * 100 > $dpct * .prev_clicks))],
         cannibalisation: ($qpc[0] | map(select(.impressions > 0)) | group_by(.keys[0])
           | map(select(length >= 2) | {query: .[0].keys[0], pages: (map(.keys[1]) | unique)})) } }' > "$frag" \
    || { rm -rf "$tmp"; echo "could not assemble Search Console data" >&2; return 1; }
  rm -rf "$tmp"
  echo "$(jq '.queries|length' "$frag") queries, $(jq '.pages|length' "$frag") pages" >&2
}

# Later tasks replace these stubs.
# _pagespeed_urls -> up to 5 distinct URLs, one per line: homepage, top GSC pages by clicks, then crawled HTML 200 pages
_pagespeed_urls() {
  local raw="$AGENT_OUTPUTS/raw" home="https://$DOMAIN/" gsc='[]' crawl='[]'
  if [[ -f "$raw/crawl.json" ]]; then
    home="$(jq -r '.pages[0].url // empty' "$raw/crawl.json" 2>/dev/null)"; home="${home:-https://$DOMAIN/}"
    crawl="$(jq -c '[(.pages // [])[] | select(.status == 200 and ((.content_type // "") | test("html"; "i"))) | .url]' "$raw/crawl.json" 2>/dev/null)" || crawl='[]'
  fi
  if [[ -f "$raw/gsc.json" ]]; then
    gsc="$(jq -c '[(.pages // []) | sort_by(-.clicks)[] | .page]' "$raw/gsc.json" 2>/dev/null)" || gsc='[]'
  fi
  jq -n -r --arg h "$home" --argjson g "${gsc:-[]}" --argjson c "${crawl:-[]}" \
    '([$h] + $g + $c) | map(select(type == "string" and length > 0)) | reduce .[] as $u ([]; if index($u) then . else . + [$u] end) | .[0:5][]'
}

# _pagespeed_run <url> <out_file> -> PSI response in out_file; error label on stderr. Key only via stdin config.
_pagespeed_run() {
  local url code attempt=0 label
  url="https://www.googleapis.com/pagespeedonline/v5/runPagespeed?url=$(jq -rn --arg u "$1" '$u|@uri')&strategy=mobile"
  # _PSI_KEY is validated URL-safe in collect_pagespeed; appended in pure bash (never on any argv).
  [[ -n "${_PSI_KEY:-}" ]] && url="$url&key=$_PSI_KEY"
  while :; do
    code="$(printf 'url = "%s"\n' "$(_gsc_cq "$url")" | "$CURL" -sS --max-time 120 -o "$2" -w '%{http_code}' --config - 2>/dev/null)" || code=000
    case "$code" in
      200) return 0 ;;
      429|5??) if [[ $attempt -lt 3 ]]; then attempt=$((attempt+1)); "${SLEEP:-sleep}" $((attempt*5)); continue; fi ;;
    esac
    label="$(_gsc_errlabel "$2")"
    echo "HTTP $code${label:+ $label}" >&2
    return 1
  done
}

collect_pagespeed() {
  local frag="$1" tmp urls u out entries='[]' entry total=0 failed=0 reason=""
  _PSI_KEY=""
  if [[ -n "${PAGESPEED_API_KEY:-}" ]]; then
    if [[ "$PAGESPEED_API_KEY" =~ ^[A-Za-z0-9_-]+$ ]]; then
      _PSI_KEY="$PAGESPEED_API_KEY"
    else
      log_warn "PAGESPEED_API_KEY has unexpected characters; running PageSpeed without a key"
    fi
  fi
  urls="$(_pagespeed_urls)" || return 1
  [[ -n "$urls" ]] || { echo "no URLs to measure" >&2; return 1; }
  tmp="$(mktemp -d)" || return 1
  out="$tmp/resp.json"
  while IFS= read -r u; do
    [[ -n "$u" ]] || continue
    total=$((total+1))
    if reason="$(_pagespeed_run "$u" "$out" 2>&1)" \
       && entry="$(jq -c --arg u "$u" '
         def fieldv($k): .loadingExperience.metrics[$k].percentile? // null;
         (.lighthouseResult.audits // {}) as $a
         | (.lighthouseResult.categories.performance.score) as $sc
         | if ($sc | type) != "number" then error("no score") else . end
         | fieldv("LARGEST_CONTENTFUL_PAINT_MS") as $flcp
         | {url: $u,
            score: (($sc * 100) | round),
            lcp_ms: (if $flcp != null then $flcp else ($a["largest-contentful-paint"].numericValue | if type == "number" then round else null end) end),
            inp_ms: fieldv("INTERACTION_TO_NEXT_PAINT"),
            cls: (if $flcp != null and fieldv("CUMULATIVE_LAYOUT_SHIFT_SCORE") != null then fieldv("CUMULATIVE_LAYOUT_SHIFT_SCORE") / 100
                  else ($a["cumulative-layout-shift"].numericValue | if type == "number" then . else null end) end),
            field: ($flcp != null),
            failing_audits: ([$a[] | select((.score | type) == "number" and .score < 0.9 and .title != null) | {t: .title, s: .score}]
                             | sort_by([.s, .t]) | .[0:5] | map(.t))}' "$out" 2>/dev/null)"; then
      entries="$(printf '%s' "$entries" | jq -c --argjson e "$entry" '. + [$e]')"
    else
      failed=$((failed+1))
      if [[ "$reason" != HTTP* ]]; then
        if jq -e . "$out" >/dev/null 2>&1; then reason="no Lighthouse performance score"; else reason="response was not valid JSON"; fi
      fi
    fi
    rm -f "$out"
  done <<EOF2
$urls
EOF2
  rm -rf "$tmp"
  if [[ $failed -ge $total ]]; then echo "all $total URLs failed ($reason)" >&2; return 1; fi
  printf '%s\n' "$entries" > "$frag" || return 1
  if [[ $failed -gt 0 ]]; then echo "$failed of $total URLs failed" >&2; else echo "$total URLs measured" >&2; fi
}
# _panel_prompts -> cleaned prompt lines (<= PANEL_MAX_PROMPTS) on stdout; brand-naming
# lines go to $AGENT_OUTPUTS/raw/panel-dropped.txt. Nothing on stdout if there is no file.
_panel_prompts() {
  local file="$SEO_AUTOPILOT_HOME/sites/${SLUG:-}.prompts" dropped="$AGENT_OUTPUTS/raw/panel-dropped.txt"
  local line low blow hit kept=0 over=0 max="${PANEL_MAX_PROMPTS:-30}" brands=() b noglob=0
  mkdir -p "$AGENT_OUTPUTS/raw" || return 1
  : > "$dropped"; : > "$AGENT_OUTPUTS/raw/panel-over-cap.count"
  [[ -f "$file" ]] || return 0
  # Split on | with globbing off so a brand like "[Beta]" stays literal.
  [[ $- == *f* ]] && noglob=1
  set -f
  local oldifs="$IFS"; IFS='|'; for b in ${BRAND_NAMES:-}; do
    b="${b#"${b%%[![:space:]]*}"}"; b="${b%"${b##*[![:space:]]}"}"
    [[ -n "$b" ]] && brands+=("$(printf '%s' "$b" | tr '[:upper:]' '[:lower:]')")
  done; IFS="$oldifs"
  [[ $noglob == 1 ]] || set +f
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line//$'\r'/}"
    line="${line#"${line%%[![:space:]]*}"}"; line="${line%"${line##*[![:space:]]}"}"
    [[ -z "$line" || "$line" == \#* ]] && continue
    low="$(printf '%s' "$line" | tr '[:upper:]' '[:lower:]')"; hit=0
    for blow in ${brands[@]+"${brands[@]}"}; do
      [[ "$low" == *"$blow"* ]] && { hit=1; break; }
    done
    if [[ $hit == 1 ]]; then printf '%s\n' "$line" >> "$dropped"; continue; fi
    if [[ $kept -ge $max ]]; then over=$((over+1)); continue; fi
    kept=$((kept+1)); printf '%s\n' "$line"
  done < "$file"
  printf '%s\n' "$over" > "$AGENT_OUTPUTS/raw/panel-over-cap.count"
}

# _panel_fail_reason <captured_output> <agent_raw_json> -> one line, <= 200 chars, never the prompt.
# Prefers the last log_err line (timestamp/symbol/ANSI stripped), else .api_error_status.
_panel_fail_reason() {
  local r=""
  r="$(grep '✗' "$1" 2>/dev/null | tail -n 1 | sed -E $'s/\x1b\\[[0-9;]*[A-Za-z]//g; s/^\\[[0-9:]+\\][[:space:]]*✗[[:space:]]*//' || true)"
  if [[ -z "$r" ]]; then
    r="$(jq -r 'if .api_error_status != null then "API error \(.api_error_status)" else empty end' "$2" 2>/dev/null || true)"
  fi
  r="${r:-unknown error}"
  printf '%s' "${r:0:200}"
}

collect_panel() {
  local frag="$1" file="$SEO_AUTOPILOT_HOME/sites/${SLUG:-}.prompts" raw="$AGENT_OUTPUTS/raw"
  local prompts n=0 i=0 ok=0 q out results='[]' entry
  [[ -f "$file" ]] || { echo "no prompts file" >&2; return 3; }
  prompts="$(_panel_prompts)" || return 1
  [[ -n "$prompts" ]] || { echo "no usable prompts" >&2; return 3; }
  n="$(printf '%s\n' "$prompts" | grep -c .)"
  local ndrop over
  ndrop="$(grep -c . "$raw/panel-dropped.txt" 2>/dev/null || true)"; over="$(cat "$raw/panel-over-cap.count" 2>/dev/null || echo 0)"
  if [[ "${ndrop:-0}" -gt 0 || "${over:-0}" -gt 0 ]]; then
    log_warn "panel prompts: ${ndrop:-0} dropped for naming the brand, ${over:-0} skipped beyond PANEL_MAX_PROMPTS (${PANEL_MAX_PROMPTS:-30})"
  fi
  if [[ "${BRAND_NAMES_DEFAULTED:-0}" == 1 ]]; then
    log_warn "BRAND_NAMES not set; using '${BRAND_NAMES:-}' — set it in sites/${SLUG:-<slug>}.conf to the exact brand string"
  fi
  out="$(mktemp)" || return 1
  while IFS= read -r q; do
    [[ -n "$q" ]] || continue
    i=$((i+1)); log_info "panel $i/$n"
    PANEL_QUESTION="$q"   # plain shell variable, deliberately not exported
    if _invoke_agent panel WebSearch "$out" "$i" >"$raw/panel-$i.out" 2>&1 \
       && entry="$(jq -c --arg p "$q" '
         if (type == "object" and (.answer_summary | type) == "string"
             and (.brands_in_order | type) == "array" and all(.brands_in_order[]; type == "string")
             and (.cited_urls | type) == "array" and all(.cited_urls[]; type == "string")) then
           {provider: "claude", prompt: $p, status: "ok",
            answer_summary: (.answer_summary | .[0:600]),
            brands_in_order: (.brands_in_order | map(.[0:100]) | .[0:20]),
            cited_hosts: ([.cited_urls[]
                | capture("^(?i:https?)://(?<h>[^/?#:@]+@)?(?<host>[^/?#:]+)") | .host | ascii_downcase]
                | reduce .[] as $h ([]; if index($h) then . else . + [$h] end) | .[0:20])}
         else error("schema") end' "$out" 2>/dev/null)"; then
      ok=$((ok+1))
    else
      log_warn "panel $i/$n failed: $(_panel_fail_reason "$raw/panel-$i.out" "$AGENT_RUN_DIR/panel-$i.raw")"
      entry="$(jq -n -c --arg p "$q" '{provider:"claude",prompt:$p,status:"failed",answer_summary:"",brands_in_order:[],cited_hosts:[]}')"
    fi
    results="$(printf '%s' "$results" | jq -c --argjson e "$entry" '. + [$e]')" || return 1
    rm -f "$out"
  done <<EOF2
$prompts
EOF2
  unset PANEL_QUESTION
  rm -f "$out"
  jq -n -c --argjson r "$results" --rawfile d "$raw/panel-dropped.txt" \
    '{results: $r, dropped_prompts: ($d | split("\n") | map(select(length > 0)))}' > "$frag" || return 1
  if [[ $ok -eq 0 ]]; then echo "all $n prompts failed" >&2; return 1; fi
  echo "$ok/$n answered" >&2
}

collect_raw_data() { # out_json
  local out="$1" raw="$AGENT_OUTPUTS/raw" name rc err detail status label
  mkdir -p "$raw"
  local sources='[]' ok_list=""
  for name in crawl gsc pagespeed panel; do
    err="$(mktemp)"; rc=0
    rm -f "$raw/$name.json"
    "collect_$name" "$raw/$name.json" 2>"$err" || rc=$?
    detail="$(tail -n 1 "$err" 2>/dev/null || true)"; rm -f "$err"
    if [[ "$rc" == 0 ]] && ! jq -e . "$raw/$name.json" >/dev/null 2>&1; then
      rc=1; detail="invalid fragment"; rm -f "$raw/$name.json"
    fi
    case "$rc" in
      0) status=ok; ok_list="$ok_list $name"; log_info "collect $name: ok${detail:+ ($detail)}" ;;
      3) status=skipped; log_skip "collect $name: skipped${detail:+ ($detail)}" ;;
      *) status=failed; log_warn "collect $name: failed${detail:+ ($detail)}" ;;
    esac
    sources="$(jq -n -c --argjson s "$sources" --arg n "$name" --arg st "$status" --arg d "$detail" \
      '$s + [{name:$n,status:$st,detail:$d}]')"
  done
  printf '%s' "$sources" | jq -c '{sources: .}' > "$raw/merge.json"
  for name in $ok_list; do
    jq -c -s --arg n "$name" '.[0] + {($n): .[1]}' "$raw/merge.json" "$raw/$name.json" > "$raw/merge.next"
    mv "$raw/merge.next" "$raw/merge.json"
  done
  mv "$raw/merge.json" "$out"
  case "$ok_list " in *" crawl "*|*" gsc "*) return 0 ;; esac
  return 1
}
