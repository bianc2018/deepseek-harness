#!/usr/bin/env bash
# Build the DeepSeek Harness image from this checkout, tagging it with the
# checkout's version and with `local` — the tag `compose.yaml` runs.
#
# Usage: docker/build.sh [options] [-- <extra docker build arguments>]
#
#   --tag <tag>        extra image tag (repeatable)
#   --platform <list>  comma-separated platforms for a buildx build
#                      (for example linux/amd64,linux/arm64)
#   --push             push every produced tag; a multi-platform build requires it
#   --no-cache         rebuild every layer
#   -h, --help         print this help
#
# Environment:
#   DSH_IMAGE   image repository (default: alliot/deepseek-harness)
#   DSH_TAG     version tag (default: the version in package.json)
set -euo pipefail

readonly ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

image="${DSH_IMAGE:-alliot/deepseek-harness}"
version="${DSH_TAG:-$(node -p "require('${ROOT}/package.json').version")}"
platforms=""
push=0
no_cache=0
extra_tags=()
extra_args=()

usage() {
  sed -n '2,/^set -euo/p' "$0" | sed 's/^# \{0,1\}//;$d'
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --tag)
      [ "$#" -ge 2 ] || { echo "docker/build.sh: --tag needs a value" >&2; exit 2; }
      extra_tags+=("$2")
      shift 2
      ;;
    --platform)
      [ "$#" -ge 2 ] || { echo "docker/build.sh: --platform needs a value" >&2; exit 2; }
      platforms="$2"
      shift 2
      ;;
    --push)
      push=1
      shift
      ;;
    --no-cache)
      no_cache=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      extra_args=("$@")
      break
      ;;
    *)
      echo "docker/build.sh: unknown option $1 (see --help)" >&2
      exit 2
      ;;
  esac
done

command -v docker >/dev/null 2>&1 || { echo "docker/build.sh: docker is not installed or not on PATH" >&2; exit 1; }

# `local` is the tag compose.yaml runs by default; the version tag names the
# release this checkout builds.
tags=("${image}:${version}" "${image}:local" "${extra_tags[@]}")

tag_args=()
for tag in "${tags[@]}"; do
  tag_args+=(--tag "$tag")
done

build_args=(--file "${ROOT}/Dockerfile")
[ "$no_cache" -eq 1 ] && build_args+=(--no-cache)

if [ -n "$platforms" ]; then
  build_args+=(--platform "$platforms")
  if [ "$push" -eq 1 ]; then
    build_args+=(--push)
  else
    # A multi-platform result cannot be loaded into the local image store; use
    # a single platform or --push.
    build_args+=(--load)
  fi
  echo "docker/build.sh: docker buildx build ${tag_args[*]} ${build_args[*]}" >&2
  docker buildx build "${tag_args[@]}" "${build_args[@]}" "${extra_args[@]}" "$ROOT"
else
  [ "$push" -eq 1 ] && build_args+=(--push)
  echo "docker/build.sh: docker build ${tag_args[*]} ${build_args[*]}" >&2
  docker build "${tag_args[@]}" "${build_args[@]}" "${extra_args[@]}" "$ROOT"
fi

echo
echo "docker/build.sh: built ${tags[*]}"
echo "docker/build.sh: run it with 'docker compose up --detach' (compose.yaml builds and runs ${image}:local)"
