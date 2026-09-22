GITOPS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/git_ops.sh"

mk_repo() { # -> sets REPO_PATH with a base commit on 'main'
  REPO_PATH="$(mktemp -d)"; export REPO_PATH
  ( cd "$REPO_PATH"
    git init -q -b main
    git config user.email t@t.co; git config user.name t
    mkdir -p app/x components/campus
    echo base > app/x/a.txt; git add -A; git commit -q -m base )
  BASE_BRANCH=main; SEO_RUN_DATE=2026-07-23
  EXCLUDE_GLOBS="components/campus/** *.lock"; MAX_FILES=12; MAX_NEW_PAGES=2; MAX_DIFF_LINES=1500
  EDITABLE_GLOBS="app/** components/**"
  export BASE_BRANCH SEO_RUN_DATE EXCLUDE_GLOBS MAX_FILES MAX_NEW_PAGES MAX_DIFF_LINES EDITABLE_GLOBS
}

# glob_to_regex
( source "$GITOPS"
  assert_eq "$(glob_to_regex 'components/campus/**')" '^components/campus/.*$' "glob ** -> .*"
  assert_eq "$(glob_to_regex '*.lock')" '^[^/]*\.lock$' "glob *.lock escaped"
)

# create_branch is idempotent
( mk_repo; source "$GITOPS"
  b1="$(create_branch)"; b2="$(create_branch)"
  assert_eq "$b1" "seo/weekly-2026-07-23" "branch name"
  assert_eq "$b2" "seo/weekly-2026-07-23" "re-create reuses branch"
)

# Dependency definitions remain immutable even if a user broadens EDITABLE_GLOBS.
( mk_repo; source "$GITOPS"
  EDITABLE_GLOBS="**"
  create_branch >/dev/null
  ( cd "$REPO_PATH"; echo '{"scripts":{"postinstall":"echo unsafe"}}' > package.json
    git add -A; git commit -qam package )
  if scope_guard 2>/dev/null; then
    fail "package.json bypassed the immutable dependency boundary"
  else
    pass "dependency definitions are always immutable"
  fi
  TESTS_RUN=$((TESTS_RUN + 1))
)

# Only the current run's report receives the narrow scope exception.
( mk_repo; source "$GITOPS"
  create_branch >/dev/null
  ( cd "$REPO_PATH"; mkdir -p tasks/seo/reports
    echo stale > tasks/seo/reports/2020-01-01.md
    git add -A; git commit -qam stale-report )
  if scope_guard 2>/dev/null; then
    fail "a report for a different date must not bypass EDITABLE_GLOBS"
  else
    pass "only the exact run-date report is exempted"
  fi
  TESTS_RUN=$((TESTS_RUN + 1))
)

# has_commits false before, true after a commit
( mk_repo; source "$GITOPS"
  create_branch >/dev/null
  if has_commits; then fail "no commits yet"; else pass "has_commits false initially"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
  ( cd "$REPO_PATH"; echo edit >> app/x/a.txt; git commit -qam edit )
  if has_commits; then pass "has_commits true after commit"; else fail "should have commits"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)

# scope_guard: added Next.js route entrypoints cannot exceed MAX_NEW_PAGES
( mk_repo; source "$GITOPS"; MAX_NEW_PAGES=1
  create_branch >/dev/null
  ( cd "$REPO_PATH"; mkdir -p app/one app/two
    echo one > app/one/page.tsx; echo two > app/two/page.jsx
    git add -A; git commit -qam pages )
  if scope_guard 2>/dev/null; then fail "over MAX_NEW_PAGES must fail"; else pass "MAX_NEW_PAGES enforced"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)

# assert_clean_worktree rejects uncommitted agent/build output
( mk_repo; source "$GITOPS"
  create_branch >/dev/null
  ( cd "$REPO_PATH"; echo dirty >> app/x/a.txt )
  if assert_clean_worktree 2>/dev/null; then fail "dirty worktree must fail closed"; else pass "dirty worktree blocked before build"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)

# scope_guard: allowed edit passes, excluded edit fails
( mk_repo; source "$GITOPS"
  create_branch >/dev/null
  ( cd "$REPO_PATH"; echo hi >> app/x/a.txt; git commit -qam ok )
  if scope_guard 2>/dev/null; then pass "in-scope change passes"; else fail "in-scope should pass"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
  ( cd "$REPO_PATH"; echo x > components/campus/c.txt; git add -A; git commit -qam bad )
  if scope_guard 2>/dev/null; then fail "campus edit must fail scope_guard"; else pass "excluded change blocked"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)

# scope_guard: too many files fails
( mk_repo; source "$GITOPS"; MAX_FILES=1
  create_branch >/dev/null
  ( cd "$REPO_PATH"; echo a>app/f1; echo b>app/f2; git add -A; git commit -qam many )
  if scope_guard 2>/dev/null; then fail "over MAX_FILES must fail"; else pass "MAX_FILES enforced"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)

# scope_guard: NESTED file under an excluded glob must fail (regression for pathname-expansion bug)
( mk_repo; source "$GITOPS"
  create_branch >/dev/null
  ( cd "$REPO_PATH"; mkdir -p components/campus/legal; echo x > components/campus/legal/deep.txt; git add -A; git commit -qam nested )
  if scope_guard 2>/dev/null; then fail "nested excluded path must fail scope_guard"; else pass "nested excluded path blocked"; fi
)
# scope_guard: binary file change must fail closed
( mk_repo; source "$GITOPS"
  create_branch >/dev/null
  ( cd "$REPO_PATH"; printf '\x00\x01\x02BIN\xff' > app/logo.bin; git add -A; git commit -qam bin )
  if scope_guard 2>/dev/null; then fail "binary change must fail scope_guard"; else pass "binary change blocked"; fi
)

# scope_guard: positive EDITABLE_GLOBS allowlist — in-scope passes, root-level
# file outside EDITABLE_GLOBS fails, even though it doesn't match EXCLUDE_GLOBS
( mk_repo; source "$GITOPS"
  create_branch >/dev/null
  ( cd "$REPO_PATH"; echo hi >> app/x/a.txt; git commit -qam ok )
  if scope_guard 2>/dev/null; then pass "app/** change is inside EDITABLE_GLOBS"; else fail "in-EDITABLE change should pass"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)
( mk_repo; source "$GITOPS"
  create_branch >/dev/null
  ( cd "$REPO_PATH"; echo x > middleware.js; git add -A; git commit -qam mw )
  if scope_guard 2>/dev/null; then fail "middleware.js outside EDITABLE_GLOBS must fail scope_guard"; else pass "outside-EDITABLE change blocked"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)

# aeo_guard: a whole-site Disallow added to a robots file fails closed, while a
# path-scoped Disallow (the normal per-bot group) still passes.
( mk_repo; source "$GITOPS"
  create_branch >/dev/null
  ( cd "$REPO_PATH"; printf "export default function robots() {\n  return { rules: [{ userAgent: 'GPTBot', disallow: '/api/' }] }\n}\n" > app/robots.js
    git add -A; git commit -qam robots-ok )
  if scope_guard 2>/dev/null; then pass "path-scoped robots Disallow passes aeo_guard"; else fail "path-scoped Disallow should pass"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
  ( cd "$REPO_PATH"; printf "export default function robots() {\n  return { rules: [{ userAgent: 'OAI-SearchBot', disallow: '/' }] }\n}\n" > app/robots.js
    git commit -qam robots-bad )
  if scope_guard 2>/dev/null; then fail "whole-site Disallow must fail aeo_guard"; else pass "whole-site robots Disallow blocked"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)
( mk_repo; source "$GITOPS"; EDITABLE_GLOBS="app/** public/**"
  create_branch >/dev/null
  ( cd "$REPO_PATH"; mkdir -p public; printf "User-agent: *\nDisallow: /\n" > public/robots.txt
    git add -A; git commit -qam robots-txt-bad )
  if scope_guard 2>/dev/null; then fail "robots.txt Disallow: / must fail aeo_guard"; else pass "robots.txt whole-site Disallow blocked"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)

# aeo_guard: introducing noindex / nosnippet on a page fails closed.
( mk_repo; source "$GITOPS"
  create_branch >/dev/null
  ( cd "$REPO_PATH"; echo '<meta name="robots" content="noindex, nofollow">' >> app/x/a.txt; git commit -qam noindex )
  if scope_guard 2>/dev/null; then fail "added noindex must fail aeo_guard"; else pass "added noindex blocked"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)
( mk_repo; source "$GITOPS"
  create_branch >/dev/null
  ( cd "$REPO_PATH"; echo '<section data-nosnippet>secret</section>' >> app/x/a.txt; git commit -qam nosnippet )
  if scope_guard 2>/dev/null; then fail "added data-nosnippet must fail aeo_guard"; else pass "added data-nosnippet blocked"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)

# aeo_guard: the run report is prose and may discuss noindex/nosnippet (e.g. a
# deferred human task) without tripping the page-directive check.
( mk_repo; source "$GITOPS"
  create_branch >/dev/null
  ( cd "$REPO_PATH"; mkdir -p tasks/seo/reports
    echo 'Deferred: a human must add X-Robots-Tag: noindex on the console subdomain.' > "tasks/seo/reports/${SEO_RUN_DATE}.md"
    git add -A; git commit -qam report-mentions-noindex )
  if scope_guard 2>/dev/null; then pass "report may mention noindex without failing aeo_guard"; else fail "report prose must not trip the snippet check"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)

# aeo_guard: a dateModified bump with no substantive body change is cosmetic
# freshness and fails; the same bump alongside real content passes.
( mk_repo; source "$GITOPS"
  ( cd "$REPO_PATH"; printf 'dateModified: "2026-01-01"\nbody line one\nbody line two\n' > app/x/post.mdx
    git add -A; git commit -qam post )
  create_branch >/dev/null
  ( cd "$REPO_PATH"; sed -i '' 's/2026-01-01/2026-09-21/' app/x/post.mdx; git commit -qam bump )
  if scope_guard 2>/dev/null; then fail "cosmetic dateModified bump must fail aeo_guard"; else pass "cosmetic date bump blocked"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
  ( cd "$REPO_PATH"; printf 'one new callout paragraph\n' >> app/x/post.mdx; git commit -qam small-real-edit )
  if scope_guard 2>/dev/null; then pass "date bump with a single real body change passes aeo_guard"; else fail "any real body change justifies a date update"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
  ( cd "$REPO_PATH"; printf 'new para 1\nnew para 2\nnew para 3\nnew para 4\nnew para 5\n' >> app/x/post.mdx; git commit -qam real-refresh )
  if scope_guard 2>/dev/null; then pass "date bump with real content passes aeo_guard"; else fail "substantive refresh should pass"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)

# aeo_guard: a NEW dated entry (e.g. a sitemap row for a new page) is not a
# cosmetic date bump — only a date line that replaces another date line is.
( mk_repo; source "$GITOPS"
  ( cd "$REPO_PATH"; printf 'export default [\n  { url: "/a", lastModified: "2026-01-01" },\n]\n' > app/sitemap.js
    git add -A; git commit -qam sitemap )
  create_branch >/dev/null
  ( cd "$REPO_PATH"; printf 'export default [\n  { url: "/a", lastModified: "2026-01-01" },\n  { url: "/b", lastModified: "2026-09-22" },\n]\n' > app/sitemap.js
    git commit -qam add-entry )
  if scope_guard 2>/dev/null; then pass "adding a dated sitemap entry passes aeo_guard"; else fail "a new dated entry must not count as a cosmetic bump"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)
# The guard compares against the run base cumulatively, so a pure bump of an
# existing sitemap date (nothing else in the diff) is tested on its own.
( mk_repo; source "$GITOPS"
  ( cd "$REPO_PATH"; printf 'export default [\n  { url: "/a", lastModified: "2026-01-01" },\n]\n' > app/sitemap.js
    git add -A; git commit -qam sitemap )
  create_branch >/dev/null
  ( cd "$REPO_PATH"; sed -i '' 's/2026-01-01/2026-09-22/' app/sitemap.js; git commit -qam bump-existing )
  if scope_guard 2>/dev/null; then fail "rewriting an existing lastModified with no other change must fail"; else pass "existing-entry date bump still blocked"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)

# scope_guard: the tool's own report path is always allowed, regardless of EDITABLE_GLOBS
( mk_repo; source "$GITOPS"
  create_branch >/dev/null
  ( cd "$REPO_PATH"; mkdir -p tasks/seo/reports; echo report > "tasks/seo/reports/${SEO_RUN_DATE}.md"
    git add -A; git commit -qam report )
  if scope_guard 2>/dev/null; then pass "report path exempted from EDITABLE_GLOBS"; else fail "report path should always be allowed"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)

# scope_guard: the caps bound agent-written code, so the run's own report must
# not consume MAX_DIFF_LINES or MAX_FILES (a long report once failed a run whose
# code diff was under the cap).
( mk_repo; source "$GITOPS"; MAX_DIFF_LINES=20; MAX_FILES=1
  create_branch >/dev/null
  ( cd "$REPO_PATH"; mkdir -p tasks/seo/reports
    for i in $(seq 1 200); do echo "report line $i"; done > "tasks/seo/reports/${SEO_RUN_DATE}.md"
    echo edit >> app/x/a.txt
    git add -A; git commit -qam report-and-edit )
  if scope_guard 2>/dev/null; then pass "report lines and file do not count toward caps"; else fail "report must be exempt from MAX_DIFF_LINES and MAX_FILES"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
  ( cd "$REPO_PATH"; for i in $(seq 1 30); do echo "code line $i"; done >> app/x/a.txt; git commit -qam big-code )
  if scope_guard 2>/dev/null; then fail "code lines over MAX_DIFF_LINES must still fail"; else pass "code lines still bounded by MAX_DIFF_LINES"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)
