ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Engine already up: nothing launched, nothing quit.
( source "$ROOT/lib/log.sh"; source "$ROOT/lib/docker.sh"; setup_mocks
  make_mock docker 'exit 0'; make_mock open 'exit 0'; make_mock osascript 'exit 0'
  out="$(docker_ensure_running; docker_stop_if_started)"
  assert_contains "$out" "engine already running" "running engine is detected"
  assert_eq "$(mock_calls open)" "" "Docker Desktop not launched when engine is up"
  assert_eq "$(mock_calls osascript)" "" "Docker Desktop not quit when the run did not start it"
)

# Engine down: launch in background, wait until ready, quit at the end.
( source "$ROOT/lib/log.sh"; source "$ROOT/lib/docker.sh"; setup_mocks
  app="$(mktemp -d)"; state="$(mktemp)"; echo 0 > "$state"
  # docker info fails twice (initial check + first poll), then succeeds after one sleep.
  make_mock docker "n=\$(cat $state); echo \$((n+1)) > $state; [ \$n -ge 2 ]"
  make_mock open 'exit 0'; make_mock osascript 'exit 0'; make_mock sleep 'exit 0'
  DOCKER_APP="$app"; SLEEP=sleep
  out="$(docker_ensure_running && echo RC0; docker_stop_if_started)"
  assert_contains "$out" "RC0" "ensure returns 0 once the engine is ready"
  assert_contains "$out" "started Docker Desktop (ready after ~5s" "wait time is reported"
  assert_eq "$(mock_calls open)" "-g -a $app" "Docker Desktop launched in the background"
  assert_contains "$(mock_calls osascript)" 'quit app "Docker"' "Docker Desktop quit because the run started it"
  out2="$(DOCKER_STARTED_BY_RUN=1; docker_stop_if_started; docker_stop_if_started)"
  assert_eq "$(mock_calls osascript | wc -l | tr -d ' ')" "2" "stop is idempotent (one more quit, not two)"
)

# Engine never comes up: timeout warns, returns 1, still quits what it launched.
( source "$ROOT/lib/log.sh"; source "$ROOT/lib/docker.sh"; setup_mocks
  app="$(mktemp -d)"
  make_mock docker 'exit 1'; make_mock open 'exit 0'; make_mock osascript 'exit 0'; make_mock sleep 'exit 0'
  DOCKER_APP="$app"; SLEEP=sleep; DOCKER_START_TIMEOUT=15
  out="$(docker_ensure_running; echo "rc=$?"; docker_stop_if_started)"
  assert_contains "$out" "did not become ready within 15s" "timeout is reported"
  assert_contains "$out" $'\nrc=1\n' "timeout returns 1"
  assert_contains "$(mock_calls osascript)" 'quit app "Docker"' "launched app is still quit after a timeout"
)

# Not installed, and opt-out.
( source "$ROOT/lib/log.sh"; source "$ROOT/lib/docker.sh"; setup_mocks
  make_mock docker 'exit 1'; make_mock open 'exit 0'
  out="$(DOCKER_APP=/nonexistent/Docker.app docker_ensure_running; echo "rc=$?")"
  assert_contains "$out" "not installed" "missing Docker Desktop is reported"
  assert_eq "${out##*$'\n'}" "rc=1" "missing Docker Desktop returns 1"
  out="$(DOCKER_AUTOSTART=0 docker_ensure_running; echo "rc=$?")"
  assert_eq "$out" "rc=0" "DOCKER_AUTOSTART=0 does nothing"
  assert_eq "$(mock_calls open)" "" "nothing launched when not installed or opted out"
)
