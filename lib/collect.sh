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
  "$CURL" -sS -L --max-redirs 5 --max-time 10 --max-filesize 2097152 \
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
        next
      }
      prev_ua = 0
      if (key == "disallow" && index(agents "|", "|" bot "|") > 0 && val == "/") blocked = 1
    }
    END { if (blocked) print "blocked"; else if (seen) print "allowed"; else print "unspecified" }'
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

  # sitemap (one level of index)
  local sm_url sm_status
  sm_url="$(tr -d '\r' < "$robots" | grep -i '^[[:space:]]*sitemap:' | head -n1 | sed -E 's/^[^:]*:[[:space:]]*//' || true)"
  [[ -n "$sm_url" ]] || sm_url="$origin/sitemap.xml"
  : > "$tmp/locs"
  out="$(_collect_fetch "$sm_url" "$tmp/sm.xml" "$tmp/hdr")" || out=""
  sm_status="${out%% *}"
  if [[ "$sm_status" == 200 ]]; then
    if grep -q '<sitemapindex' "$tmp/sm.xml"; then
      local child n=0
      _collect_locs "$tmp/sm.xml" > "$tmp/children"
      while IFS= read -r child; do
        [[ -n "$child" && "$(_collect_host_key "$child")" == "$(_collect_host_key "$final")" ]] || continue
        n=$((n + 1)); [[ $n -le 20 ]] || break
        out="$(_collect_fetch "$child" "$tmp/child.xml" "$tmp/hdr")" || continue
        [[ "${out%% *}" == 200 ]] && _collect_locs "$tmp/child.xml" >> "$tmp/locs"
      done < "$tmp/children"
    else
      _collect_locs "$tmp/sm.xml" >> "$tmp/locs"
    fi
  fi
  local hk; hk="$(_collect_host_key "$final")"
  local u
  : > "$tmp/sm_urls"
  while IFS= read -r u; do
    [[ -n "$u" && "$(_collect_host_key "$u")" == "$hk" ]] && printf '%s\n' "$u"
  done < "$tmp/locs" | awk '!seen[$0]++' > "$tmp/sm_urls" || true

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

# Later tasks replace these stubs.
collect_gsc()       { echo "not configured" >&2; return 3; }
collect_pagespeed() { echo "not configured" >&2; return 3; }
collect_panel()     { echo "not configured" >&2; return 3; }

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
