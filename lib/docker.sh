# Docker Desktop lifecycle for the isolated build gate.
# Scheduled runs fire when nobody is at the keyboard, so Docker Desktop is
# usually not running. docker_ensure_running starts it when the engine is down;
# docker_stop_if_started quits it again at exit, but only if this run started it,
# so a Docker session the owner opened is never closed underneath them.
#
# Overridable for tests: DOCKER, OPEN, OSASCRIPT, SLEEP, DOCKER_APP,
# DOCKER_START_TIMEOUT (seconds, default 180), DOCKER_POLL (seconds, default 5).

DOCKER_STARTED_BY_RUN=0

_docker_engine_up() { "${DOCKER:-docker}" info >/dev/null 2>&1; }

# docker_ensure_running -> 0 when the engine is reachable, 1 otherwise (never fatal:
# the build gate then fails as before and the PR opens as a draft).
docker_ensure_running() {
  if [[ "${DOCKER_AUTOSTART:-1}" != "1" ]]; then
    return 0
  fi
  if _docker_engine_up; then
    log_info "docker: engine already running"
    return 0
  fi
  local app="${DOCKER_APP:-/Applications/Docker.app}"
  if [[ ! -d "$app" ]]; then
    log_warn "docker: engine is down and Docker Desktop is not installed at $app"
    return 1
  fi
  if ! "${OPEN:-open}" -g -a "$app" >/dev/null 2>&1; then
    log_warn "docker: could not launch Docker Desktop"
    return 1
  fi
  DOCKER_STARTED_BY_RUN=1
  local waited=0 timeout="${DOCKER_START_TIMEOUT:-180}" poll="${DOCKER_POLL:-5}"
  until _docker_engine_up; do
    if (( waited >= timeout )); then
      log_warn "docker: Docker Desktop did not become ready within ${timeout}s"
      return 1
    fi
    "${SLEEP:-sleep}" "$poll"
    waited=$(( waited + poll ))
  done
  log_ok "docker: started Docker Desktop (ready after ~${waited}s; will quit it at the end of the run)"
}

# docker_stop_if_started: quit Docker Desktop only if docker_ensure_running launched it.
docker_stop_if_started() {
  [[ "${DOCKER_STARTED_BY_RUN:-0}" == "1" ]] || return 0
  DOCKER_STARTED_BY_RUN=0
  if "${OSASCRIPT:-osascript}" -e 'quit app "Docker"' >/dev/null 2>&1; then
    log_info "docker: quit Docker Desktop (started by this run)"
  else
    log_warn "docker: could not quit Docker Desktop; it is still running"
  fi
  return 0
}
