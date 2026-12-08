PROFILE_SH="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/profile.sh"

setup_profile_home() { # writes a fixture profile; sets SEO_AUTOPILOT_HOME
  SEO_AUTOPILOT_HOME="$(mktemp -d)"; export SEO_AUTOPILOT_HOME
  mkdir -p "$SEO_AUTOPILOT_HOME/sites"
  local repo; repo="$(mktemp -d)"; ( cd "$repo" && git init -q )
  cat > "$SEO_AUTOPILOT_HOME/sites/demo.conf" <<EOF
DOMAIN="demo.com"
REPO_PATH="$repo"
UBERSUGGEST_TARGET="demo.com"
MAX_FILES=7
EOF
}

# defaults applied + required parsed
( setup_profile_home
  source "$PROFILE_SH"
  load_profile demo
  assert_eq "$DOMAIN" "demo.com" "reads DOMAIN"
  assert_eq "$BASE_BRANCH" "main" "defaults BASE_BRANCH"
  assert_eq "$SCHEDULE_HOUR" "12" "defaults SCHEDULE_HOUR to 12"
  assert_eq "$SCHEDULE_WEEKDAY" "1" "defaults SCHEDULE_WEEKDAY to Mon"
  assert_eq "$MAX_FILES" "7" "profile overrides MAX_FILES"
  assert_eq "$MAX_NEW_PAGES" "2" "defaults MAX_NEW_PAGES"
  assert_eq "$BUILD_CMD" "yarn build" "defaults BUILD_CMD"
  assert_eq "$DEPENDENCY_CMD" "auto" "defaults DEPENDENCY_CMD to auto"
  assert_eq "$RESEARCH_SOURCE" "free" "defaults RESEARCH_SOURCE to free"
  assert_eq "$DOCKER_AUTOSTART" "1" "defaults DOCKER_AUTOSTART to 1"
  assert_eq "$BRAND_NAMES" "demo.com|demo" "defaults BRAND_NAMES to DOMAIN|label"
  assert_eq "$BRAND_NAMES_DEFAULTED" "1" "flags defaulted BRAND_NAMES"
  assert_eq "$CRAWL_MAX_PAGES" "50" "defaults CRAWL_MAX_PAGES"
  assert_eq "$PANEL_MAX_PROMPTS" "30" "defaults PANEL_MAX_PROMPTS"
)

# explicit BRAND_NAMES is kept and not flagged as defaulted
( setup_profile_home
  echo 'BRAND_NAMES="EduSageAI|edusageai.com"' >> "$SEO_AUTOPILOT_HOME/sites/demo.conf"
  source "$PROFILE_SH"
  load_profile demo
  assert_eq "$BRAND_NAMES" "EduSageAI|edusageai.com" "explicit BRAND_NAMES kept"
  assert_eq "$BRAND_NAMES_DEFAULTED" "0" "explicit BRAND_NAMES not flagged"
)

# UBERSUGGEST_TARGET optional in free mode, required in ubersuggest mode
( setup_profile_home
  sed -i.bak '/^UBERSUGGEST_TARGET/d' "$SEO_AUTOPILOT_HOME/sites/demo.conf"
  source "$PROFILE_SH"
  TESTS_RUN=$((TESTS_RUN + 1))
  if load_profile demo 2>/dev/null; then pass "UBERSUGGEST_TARGET optional in free mode"
  else fail "UBERSUGGEST_TARGET optional in free mode"; fi
  echo 'RESEARCH_SOURCE="ubersuggest"' >> "$SEO_AUTOPILOT_HOME/sites/demo.conf"
  TESTS_RUN=$((TESTS_RUN + 1))
  err="$(load_profile demo 2>&1)" && fail "ubersuggest mode without target should fail"
  assert_contains "$err" "missing required: UBERSUGGEST_TARGET" "UBERSUGGEST_TARGET required in ubersuggest mode"
)

# invalid research settings rejected
( setup_profile_home
  source "$PROFILE_SH"
  echo 'RESEARCH_SOURCE="semrush"' >> "$SEO_AUTOPILOT_HOME/sites/demo.conf"
  TESTS_RUN=$((TESTS_RUN + 1))
  if load_profile demo 2>/dev/null; then fail "unknown RESEARCH_SOURCE accepted"; else pass "rejects unknown RESEARCH_SOURCE"; fi
)
( setup_profile_home
  source "$PROFILE_SH"
  echo 'DOCKER_AUTOSTART="yes"' >> "$SEO_AUTOPILOT_HOME/sites/demo.conf"
  TESTS_RUN=$((TESTS_RUN + 1))
  if load_profile demo 2>/dev/null; then fail "DOCKER_AUTOSTART=yes accepted"; else pass "rejects DOCKER_AUTOSTART other than 0/1"; fi
)
( setup_profile_home
  source "$PROFILE_SH"
  echo 'DOCKER_AUTOSTART="0"' >> "$SEO_AUTOPILOT_HOME/sites/demo.conf"
  load_profile demo
  assert_eq "$DOCKER_AUTOSTART" "0" "profile can disable DOCKER_AUTOSTART"
)
( setup_profile_home
  source "$PROFILE_SH"
  echo 'CRAWL_MAX_PAGES="lots"' >> "$SEO_AUTOPILOT_HOME/sites/demo.conf"
  TESTS_RUN=$((TESTS_RUN + 1))
  if load_profile demo 2>/dev/null; then fail "non-integer CRAWL_MAX_PAGES accepted"; else pass "rejects non-integer CRAWL_MAX_PAGES"; fi
)

# GSC_SERVICE_ACCOUNT_FILE must be absolute
( setup_profile_home
  printf 'GSC_SERVICE_ACCOUNT_FILE="keys/sa.json"\n' > "$SEO_AUTOPILOT_HOME/sites/demo.secrets"
  chmod 600 "$SEO_AUTOPILOT_HOME/sites/demo.secrets"
  source "$PROFILE_SH"
  TESTS_RUN=$((TESTS_RUN + 1))
  err="$(load_profile demo 2>&1)" && fail "relative GSC_SERVICE_ACCOUNT_FILE accepted"
  assert_contains "$err" "must be an absolute path" "rejects relative GSC_SERVICE_ACCOUNT_FILE"
  printf 'GSC_SERVICE_ACCOUNT_FILE="/keys/sa.json"\n' > "$SEO_AUTOPILOT_HOME/sites/demo.secrets"
  TESTS_RUN=$((TESTS_RUN + 1))
  if load_profile demo 2>/dev/null; then pass "absolute GSC_SERVICE_ACCOUNT_FILE loads"
  else fail "absolute GSC_SERVICE_ACCOUNT_FILE loads"; fi
)

# GSC/PageSpeed secrets are read, and do not leak between profiles
( setup_profile_home
  printf 'GSC_SERVICE_ACCOUNT_FILE="/k/sa.json"\nPAGESPEED_API_KEY="psk"\n' > "$SEO_AUTOPILOT_HOME/sites/demo.secrets"
  chmod 600 "$SEO_AUTOPILOT_HOME/sites/demo.secrets"
  repo_b="$(mktemp -d)"; ( cd "$repo_b" && git init -q )
  printf 'DOMAIN="b.com"\nREPO_PATH="%s"\n' "$repo_b" > "$SEO_AUTOPILOT_HOME/sites/other.conf"
  source "$PROFILE_SH"
  load_profile demo
  assert_eq "$GSC_SERVICE_ACCOUNT_FILE" "/k/sa.json" "reads GSC_SERVICE_ACCOUNT_FILE"
  assert_eq "$PAGESPEED_API_KEY" "psk" "reads PAGESPEED_API_KEY"
  load_profile other
  assert_eq "${GSC_SERVICE_ACCOUNT_FILE}${PAGESPEED_API_KEY}" "" "GSC/PageSpeed secrets do not leak between profiles"
)

# missing required -> failure
( setup_profile_home
  echo 'DOMAIN=""' >> "$SEO_AUTOPILOT_HOME/sites/demo.conf"
  cat > "$SEO_AUTOPILOT_HOME/sites/bad.conf" <<EOF
REPO_PATH="/tmp"
EOF
  source "$PROFILE_SH"
  if load_profile bad 2>/dev/null; then fail "missing DOMAIN should fail"; else pass "missing DOMAIN fails"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)

# secrets must not leak across profiles (regression: SLACK_WEBHOOK_URL/GH_TOKEN reset)
( SEO_AUTOPILOT_HOME="$(mktemp -d)"; export SEO_AUTOPILOT_HOME; mkdir -p "$SEO_AUTOPILOT_HOME/sites"
  repo_a="$(mktemp -d)"; ( cd "$repo_a" && git init -q )
  repo_b="$(mktemp -d)"; ( cd "$repo_b" && git init -q )
  cat > "$SEO_AUTOPILOT_HOME/sites/siteA.conf" <<EOF
DOMAIN="a.com"
REPO_PATH="$repo_a"
UBERSUGGEST_TARGET="a.com"
EOF
  cat > "$SEO_AUTOPILOT_HOME/sites/siteA.secrets" <<EOF
SLACK_WEBHOOK_URL="AAA"
EOF
  chmod 600 "$SEO_AUTOPILOT_HOME/sites/siteA.secrets"
  cat > "$SEO_AUTOPILOT_HOME/sites/siteB.conf" <<EOF
DOMAIN="b.com"
REPO_PATH="$repo_b"
UBERSUGGEST_TARGET="b.com"
EOF
  # siteB intentionally has no .secrets file
  source "$PROFILE_SH"
  load_profile siteA
  load_profile siteB
  assert_eq "$SLACK_WEBHOOK_URL" "" "secrets do not leak between profiles"
)

# Profiles are parsed as data; shell statements are rejected and never run.
( setup_profile_home
  marker="$(mktemp -d)/executed"
  printf 'touch "%s"\n' "$marker" >> "$SEO_AUTOPILOT_HOME/sites/demo.conf"
  source "$PROFILE_SH"
  TESTS_RUN=$((TESTS_RUN + 1))
  if load_profile demo >/dev/null 2>&1; then
    fail "profile shell statement was accepted"
  elif [[ -e "$marker" ]]; then
    fail "profile shell statement was executed"
  else
    pass "profile shell statements are rejected without execution"
  fi
)

# REPO_PATH not a git repo -> failure
( SEO_AUTOPILOT_HOME="$(mktemp -d)"; export SEO_AUTOPILOT_HOME; mkdir -p "$SEO_AUTOPILOT_HOME/sites"
  cat > "$SEO_AUTOPILOT_HOME/sites/nogit.conf" <<EOF
DOMAIN="x.com"
REPO_PATH="$(mktemp -d)"
UBERSUGGEST_TARGET="x.com"
EOF
  source "$PROFILE_SH"
  if load_profile nogit 2>/dev/null; then fail "non-git REPO_PATH should fail"; else pass "non-git REPO_PATH fails"; fi
  TESTS_RUN=$((TESTS_RUN + 1))
)
