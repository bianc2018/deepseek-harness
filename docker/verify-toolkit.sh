#!/usr/bin/env bash
# Verify the researcher toolchain this image is supposed to carry.
#
# Run inside the container:
#   docker compose exec deepseek-harness bash /app/docker/verify-toolkit.sh
#
# Read-only: it executes --version probes and one headless Chromium launch
# against about:blank. It never downloads models or writes to the knowledge base.
set -u

pass=0
fail=0

ok() { printf '  OK   %s\n' "$*"; pass=$((pass + 1)); }
bad() { printf '  FAIL %s\n' "$*"; fail=$((fail + 1)); }

check_cmd() {
  local label="$1"; shift
  if output=$("$@" 2>&1); then
    ok "$label → $(printf '%s' "$output" | head -1)"
  else
    bad "$label ($*)"
  fi
}

check_path() {
  local label="$1" path="$2"
  if [ -e "$path" ]; then ok "$label → $path"; else bad "$label missing: $path"; fi
}

echo "== CLIs"
check_cmd "gh" gh --version
check_cmd "jq" jq --version
check_cmd "rg" rg --version
check_cmd "qmd" qmd --version
check_cmd "graphify" graphify --help

echo "== image paths"
check_path "Context7 MCP" /opt/dsh-mcp/context7/node_modules/@upstash/context7-mcp/dist/index.js
check_path "qmd tool" /opt/qmd-tool/node_modules/@tobilu/qmd/bin/qmd
check_path "Playwright package" /opt/dsh-mcp/playwright/node_modules/playwright
check_path "Chromium" /opt/ms-playwright
check_path "graphify venv" /opt/graphify-venv/bin/python
check_path "knowledge seed" /opt/dsh-kb-seed/schema/knowledge-schema.md

echo "== environment"
[ -n "${PLAYWRIGHT_BROWSERS_PATH:-}" ] && ok "PLAYWRIGHT_BROWSERS_PATH=$PLAYWRIGHT_BROWSERS_PATH" \
  || bad "PLAYWRIGHT_BROWSERS_PATH unset"
case ":$PATH:" in
  *":/usr/local/bin:"*) ok "PATH includes /usr/local/bin" ;;
  *) bad "PATH misses /usr/local/bin: $PATH" ;;
esac

echo "== functional"
check_cmd "graphify import" /opt/graphify-venv/bin/python -c \
  "import graphify, graphify.detect, graphify.extract, graphify.cluster; print('modules ok')"

if [ -d /opt/ms-playwright ]; then
  chrome="$(find /opt/ms-playwright -type f -name chrome -print -quit)"
  if [ -n "$chrome" ] && "$chrome" --headless=new --no-sandbox --disable-gpu --dump-dom about:blank >/dev/null 2>&1; then
    ok "Chromium headless launch ($chrome)"
  else
    bad "Chromium headless launch"
  fi
fi

if [ -d "${DSH_HOME:-/home/node/.dsh}/knowledge" ]; then
  pages=$(find "${DSH_HOME:-/home/node/.dsh}/knowledge" -name '*.md' | wc -l)
  ok "knowledge base present (${pages} markdown files)"
else
  bad "knowledge base missing under ${DSH_HOME:-/home/node/.dsh}/knowledge"
fi

echo
printf 'summary: %d ok, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
