#!/usr/bin/env bash
# Container entrypoint for the DeepSeek Harness Web surface.
#
# The image ships the built tree and the loader overlay that binds the server
# inside the container's network namespace; this script owns only what a
# deployment varies at run time — the in-container port and the extra browser
# authorities — reports the Docker socket state a docker-out-of-docker
# deployment usually gets wrong, and execs the CLI so the process is PID 1 and
# receives signals directly. Extra arguments reach `dsh web`
# (`docker run … -- --port 4000`).
set -euo pipefail

readonly OVERLAY=/app/docker/listen-all.patch.yml
readonly DSH_BIN=/app/apps/cli/lib/bin.js

DSH_HOME="${DSH_HOME:-/home/node/.dsh}"
DSH_PORT="${DSH_PORT:-3080}"
export DSH_HOME DSH_PORT

# DSH writes sessions, settings, and credentials under $DSH_HOME, which a
# deployment usually bind-mounts from the host; a uid mismatch there is the
# common startup failure, so name it here instead of leaving a truncated boot.
if ! mkdir -p "$DSH_HOME" 2>/dev/null || [ ! -w "$DSH_HOME" ]; then
  echo "dsh: $DSH_HOME is not writable by uid $(id -u) gid $(id -g)" >&2
  echo "dsh: make the mounted host directory writable by that identity — on Linux: sudo chown -R $(id -u):$(id -g) <host directory>; on Docker Desktop: the drive must be shared and the directory not read-only" >&2
  exit 1
fi

# Knowledge base: the wiki itself lives on the bind-mounted workspace and is
# expected to be tracked in git, but a wiped workspace should still come back
# with the schema and the page skeleton. Only seed an absent directory; an
# existing one belongs to the user.
KB_SEED=/opt/dsh-kb-seed
if [ -d "$KB_SEED" ] && [ ! -d "$DSH_HOME/knowledge" ]; then
  cp -a "$KB_SEED" "$DSH_HOME/knowledge"
  echo "dsh: seeded $DSH_HOME/knowledge from $KB_SEED" >&2
fi

# Docker-out-of-docker: the socket arrives as a bind mount, and a group-id
# mismatch between that mount and this container's user is the usual reason the
# client cannot reach the daemon. Docker Desktop normally needs no group id.
if command -v docker >/dev/null 2>&1 && [ -z "${DOCKER_HOST:-}" ] && [ -S /var/run/docker.sock ]; then
  if ! docker version >/dev/null 2>&1; then
    socket_gid="$(stat -c '%g' /var/run/docker.sock 2>/dev/null || echo unknown)"
    echo "dsh: /var/run/docker.sock is mounted but unusable by uid $(id -u) gid $(id -g); its group id here is $socket_gid — add that group to the container (compose.yaml: DSH_DOCKER_GID=$socket_gid), point DSH_DOCKER_SOCKET at a socket proxy, or grant the id in an override file" >&2
  fi
fi

# 新版 dsh 拒绝通配地址；把补丁里的 0.0.0.0 替换为本容器 eth0 的具体地址
LISTEN_IP="$(hostname -i | awk '{print $1}')"
if grep -q '0\.0\.0\.0' "$OVERLAY"; then
  RUNTIME_OVERLAY="$(mktemp)"
  sed "s/0\.0\.0\.0/${LISTEN_IP}/g" "$OVERLAY" > "$RUNTIME_OVERLAY"
else
  RUNTIME_OVERLAY="$OVERLAY"
fi

args=(web --patch "$RUNTIME_OVERLAY"  --port "$DSH_PORT" --no-open)

if [ -n "${DSH_TRUSTED_HOSTS:-}" ]; then
  IFS=', ' read -r -a authorities <<<"${DSH_TRUSTED_HOSTS}"
  for authority in "${authorities[@]}"; do
    [ -n "$authority" ] && args+=(--trusted-host "$authority")
  done
fi

if [ -z "${DEEPSEEK_API_KEY:-}" ]; then
  echo "dsh: DEEPSEEK_API_KEY is unset; choose a model provider and enter its credential in the Web UI settings, or pass the variable" >&2
fi

# GitHub credential. `gh auth login` writes its token into the container's
# home, so a recreate loses it; a token in the environment is re-read on every
# call instead, which is what compose.yaml forwards as GITHUB_TOKEN. Pointing
# git at gh's credential helper makes HTTPS pushes resolve the same token.
if [ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]; then
  if command -v gh >/dev/null 2>&1; then
    git config --global credential.https://github.com.helper '!gh auth git-credential'
    git config --global credential.https://gist.github.com.helper '!gh auth git-credential'
    echo "dsh: GitHub credentials resolve from the environment token" >&2
  else
    echo "dsh: GH_TOKEN/GITHUB_TOKEN is set but gh is missing; pushes to GitHub will not authenticate" >&2
  fi
fi

echo "dsh: serving the Web GUI on port $DSH_PORT — open the 'dsh web:' URL printed below, which carries this launch's access token" >&2

exec node "$DSH_BIN" "${args[@]}" "$@"
