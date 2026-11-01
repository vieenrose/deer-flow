#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# df-up.sh - start/recreate the DeerFlow stack WITH the DooD overlay.
#
# Why this exists: config.yaml selects AioSandboxProvider, which needs the host
# Docker socket mounted into the gateway (/var/run/docker.sock). The recipe keeps
# that mount in an opt-in overlay (docker/docker-compose.dood.yaml) so it is
# never granted by accident. A bare
#     docker compose -f docker/docker-compose.yaml up -d
# therefore recreates the gateway WITHOUT the socket, and every sandbox tool
# fails at runtime with:
#     failed to connect to the docker API at unix:///var/run/docker.sock
#
# This wrapper always passes both files, so that regression cannot happen.
# `scripts/deploy.sh` does the same thing via detect_sandbox_mode(); this is the
# fast path for day-to-day up/down/restart without a rebuild.
#
# SECURITY: the host Docker socket is root-equivalent control of this host.
# Keep the overlay opt-in rather than inlining the mount into
# docker/docker-compose.yaml.
#
# Usage:
#   ./scripts/df-up.sh              up (create/recreate, keep existing images)
#   ./scripts/df-up.sh down         stop + remove containers
#   ./scripts/df-up.sh restart      restart gateway
#   ./scripts/df-up.sh status       ps
#   ./scripts/df-up.sh check        verify the socket is actually mounted
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DOCKER_DIR="$REPO_ROOT/docker"
ENV_FILE="$REPO_ROOT/.env"
DOOD="$DOCKER_DIR/docker-compose.dood.yaml"

# Project name must match the deployment it is meant to update. Compose derives
# it from the compose file's directory ("docker") unless -p is given, and
# deploy.sh uses "deer-flow". Guessing wrong makes `up` try to create a second
# set of containers and collide on the hardcoded container_name values, so ask
# the running stack first and only fall back to the directory default.
detect_project() {
  local running
  running=$(docker inspect deerflow2-gateway \
    --format '{{index .Config.Labels "com.docker.compose.project"}}' 2>/dev/null | head -1)
  if [ -n "$running" ]; then
    echo "$running"
  else
    echo "docker"
  fi
}
PROJECT="${PROJECT:-$(detect_project)}"

compose() {
  if [ -f "$ENV_FILE" ]; then
    docker compose --env-file "$ENV_FILE" -p "$PROJECT" \
      -f "$DOCKER_DIR/docker-compose.yaml" -f "$DOOD" "$@"
  else
    docker compose -p "$PROJECT" \
      -f "$DOCKER_DIR/docker-compose.yaml" -f "$DOOD" "$@"
  fi
}

# The overlay only matters if the config actually asks for aio/DooD mode.
wants_dood() {
  [ -f "$REPO_ROOT/config.yaml" ] || return 1
  grep -q "aio_sandbox:AioSandboxProvider" "$REPO_ROOT/config.yaml"
}

if [ ! -f "$DOOD" ]; then
  echo "df-up.sh: missing overlay $DOOD" >&2
  exit 66
fi

if ! wants_dood; then
  echo "df-up.sh: config.yaml does not select AioSandboxProvider;" >&2
  echo "          starting WITHOUT the DooD overlay (sandbox tools will be unavailable)." >&2
  if [ -f "$ENV_FILE" ]; then
    docker compose --env-file "$ENV_FILE" -p "$PROJECT" -f "$DOCKER_DIR/docker-compose.yaml" "$@"
  else
    docker compose -p "$PROJECT" -f "$DOCKER_DIR/docker-compose.yaml" "$@"
  fi
  exit $?
fi

case "${1:-up}" in
  up)      shift; compose up -d "$@" ;;
  down)    shift; compose down "$@" ;;
  restart) shift; compose restart "$@" ;;
  stop)    compose stop ;;
  status)  compose ps ;;
  logs)    shift; compose logs -f "$@" ;;
  check)
    if docker inspect deerflow2-gateway --format '{{range .HostConfig.Binds}}{{println .}}{{end}}' 2>/dev/null | grep -q "docker.sock"; then
      echo "OK: gateway has /var/run/docker.sock mounted (DooD active)"
    else
      echo "MISSING: gateway has no docker.sock - run './scripts/df-up.sh up'" >&2
      exit 1
    fi
    ;;
  *) echo "usage: $0 [up|down|restart|stop|status|logs|check]" >&2; exit 64 ;;
esac
