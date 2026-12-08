EXTRACT_PY="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/extract_page.py"
PYTHON=${PYTHON:-python3}

( d="$(mktemp -d)"
  cat > "$d/page.html" <<'HTML'
<!DOCTYPE html>
<html lang="en"><head>
<title>Hello</title>
<meta name="description" content="A demo page">
<link rel="canonical" href="https://www.demo.com/">
<meta name="robots" content="noindex">
<meta property="og:title" content="Hello">
<script type="application/ld+json">{"@context":"https://schema.org","@graph":[{"@type":"Organization","name":"Demo"},{"@type":"WebSite","name":"Demo"}]}</script>
<script type="application/ld+json">{ broken </script>
<style>body { color: red }</style>
</head><body>
<h1>First</h1><h1>Second</h1><h2>Sub</h2>
<p>one two three</p>
<a href="/a">A</a> <a href="https://www.demo.com/b#frag">B</a> <a href="https://other.com/c">C</a>
<a href="mailto:x@demo.com">m</a>
<img src="x.png"><img src="y.png" alt="ok">
<script>var ignored = "a b c d";</script>
</body></html>
HTML
  printf 'HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nX-Robots-Tag: noai\r\nLast-Modified: Mon, 01 Dec 2026 10:00:00 GMT\r\n\r\n' > "$d/h.txt"
  out="$("$PYTHON" -I "$EXTRACT_PY" "$d/page.html" "https://www.demo.com/" "$d/h.txt" 200 0)"
  assert_eq "$(echo "$out" | jq -r .title)" "Hello" "extract: title"
  assert_eq "$(echo "$out" | jq -r .title_len)" "5" "extract: title_len"
  assert_eq "$(echo "$out" | jq -r .description)" "A demo page" "extract: description"
  assert_eq "$(echo "$out" | jq -r .canonical)" "https://www.demo.com/" "extract: canonical"
  assert_eq "$(echo "$out" | jq -r '.h1|length')" "2" "extract: two h1"
  assert_eq "$(echo "$out" | jq -c .jsonld_types)" '["Organization","WebSite"]' "extract: jsonld types"
  assert_eq "$(echo "$out" | jq -r .jsonld_invalid)" "1" "extract: jsonld invalid"
  assert_eq "$(echo "$out" | jq -c .internal_links)" '["https://www.demo.com/a","https://www.demo.com/b"]' "extract: internal links"
  assert_eq "$(echo "$out" | jq -r .images_missing_alt)" "1" "extract: images missing alt"
  assert_eq "$(echo "$out" | jq -r .meta_robots)" "noindex" "extract: meta robots"
  assert_eq "$(echo "$out" | jq -r .x_robots_tag)" "noai" "extract: x-robots-tag from headers"
  assert_eq "$(echo "$out" | jq -r .lang)" "en" "extract: lang"
  assert_eq "$(echo "$out" | jq -r .has_og)" "true" "extract: has_og"
  assert_eq "$(echo "$out" | jq -r .word_count)" "10" "extract: word_count excludes title/script/style"
  assert_eq "$(echo "$out" | jq -r .status)" "200" "extract: status number"
  assert_eq "$(echo "$out" | jq -r .last_modified)" "Mon, 01 Dec 2026 10:00:00 GMT" "extract: last_modified"
)

# non-HTML content type, last header block wins
( d="$(mktemp -d)"; echo '%PDF-1.4 binary' > "$d/f.pdf"
  printf 'HTTP/1.1 301 Moved\r\nContent-Type: text/html\r\n\r\nHTTP/1.1 200 OK\r\nContent-Type: application/pdf\r\n\r\n' > "$d/h.txt"
  out="$("$PYTHON" -I "$EXTRACT_PY" "$d/f.pdf" "https://www.demo.com/f.pdf" "$d/h.txt" 200 1)"
  assert_eq "$(echo "$out" | jq -r '.title')" "null" "non-HTML content type yields empty facts (title)"
  assert_eq "$(echo "$out" | jq -r '.word_count')" "0" "non-HTML content type yields empty facts (words)"
  assert_eq "$(echo "$out" | jq -r '.redirects')" "1" "extract: redirects number"
  assert_eq "$(echo "$out" | jq -c '.internal_links')" "[]" "non-HTML: empty links"
)

# unreadable input exits 2
( d="$(mktemp -d)"; : > "$d/h.txt"
  rc=0; "$PYTHON" -I "$EXTRACT_PY" "$d/missing" "https://demo.com/" "$d/h.txt" 200 0 >/dev/null 2>&1 || rc=$?
  assert_eq "$rc" "2" "unreadable body exits 2"
)

# bad href does not truncate extraction
( d="$(mktemp -d)"; : > "$d/h.txt"
  printf '<html><body><a href="http://[bad">x</a><h1>Still here</h1><p>a b c</p></body></html>' > "$d/p.html"
  out="$("$PYTHON" -I "$EXTRACT_PY" "$d/p.html" "https://demo.com/" "$d/h.txt" 200 0)"
  assert_eq "$(echo "$out" | jq -r '.h1[0]')" "Still here" "bad href: h1 still extracted"
  assert_eq "$(echo "$out" | jq -r '.word_count')" "6" "bad href: word_count still populated"
)

# deeply nested JSON-LD counted invalid, no crash
( d="$(mktemp -d)"; : > "$d/h.txt"
  { printf '<html><body><script type="application/ld+json">'; head -c 200000 /dev/zero | tr '\0' '['; printf '</script><h1>ok</h1></body></html>'; } > "$d/p.html"
  rc=0; out="$("$PYTHON" -I "$EXTRACT_PY" "$d/p.html" "https://demo.com/" "$d/h.txt" 200 0 2>/dev/null)" || rc=$?
  assert_eq "$rc" "0" "nested jsonld: exit 0"
  assert_eq "$(echo "$out" | jq -r '.jsonld_invalid')" "1" "nested jsonld: counted invalid"
)

# non-UTF-8 bytes
( d="$(mktemp -d)"; : > "$d/h.txt"
  printf '<html><head><title>Caf\xe9 x</title></head><body>\xff\xfe</body></html>' > "$d/p.html"
  rc=0; out="$("$PYTHON" -I "$EXTRACT_PY" "$d/p.html" "https://demo.com/" "$d/h.txt" 200 0)" || rc=$?
  assert_eq "$rc" "0" "non-utf8: exit 0"
  assert_contains "$(echo "$out" | jq -r '.title')" "x" "non-utf8: title extracted"
)

# long title is clipped but title_len is full
( d="$(mktemp -d)"; : > "$d/h.txt"
  { printf '<html><head><title>'; head -c 10000 /dev/zero | tr '\0' 'a'; printf '</title></head></html>'; } > "$d/p.html"
  out="$("$PYTHON" -I "$EXTRACT_PY" "$d/p.html" "https://demo.com/" "$d/h.txt" 200 0)"
  assert_eq "$(echo "$out" | jq -r '.title_len')" "10000" "long title: full title_len"
  assert_eq "$(echo "$out" | jq -r '.title|length')" "300" "long title: value clipped to TEXT_MAX"
)
