# DeepSeek Harness (`dsh`) container image: builds this checkout's complete
# repository build and serves the Web surface from it.
#
# The build context must carry `.git`. `pnpm run build` records the source
# commit and worktree state in the Web build metadata, reading both from the
# Git worktree, so a context without it fails the build rather than shipping
# wrong metadata. `pnpm install` also links workspace packages by path, which is
# why the runtime stage copies the whole built workspace instead of a subset.
#
# The build compiles the repository with `tsc` (4 GiB heap for the host face)
# and bundles the frontend with Vite; give the builder at least 6 GiB and a
# BuildKit-capable Docker (the pnpm store uses a cache mount).

ARG NODE_IMAGE=node:24-bookworm-slim

# ── build ─────────────────────────────────────────────────────────────────────

FROM ${NODE_IMAGE} AS build

# Registry the workspace install resolves packages from; empty keeps the npm
# default, and a mirror is what makes the install complete on a throttled
# network.
ARG NPM_REGISTRY=

# Corepack fetches the pinned pnpm from the npm registry; set this to a mirror
# when the default registry is throttled (corepack honors COREPACK_NPM_REGISTRY).
ARG COREPACK_NPM_REGISTRY=

# Native workspace packages (node-pty, the system addon) compile from source on
# this platform, and the build reads Git metadata from the worktree.
RUN apt_retry() { n=0; until "$@"; do n=$((n + 1)); [ "$n" -ge 6 ] && return 1; echo "apt attempt $n failed; retrying in 5s" >&2; sleep 5; done; }; \
    apt_retry apt-get update -o Acquire::Retries=8 -o Acquire::http::Timeout=60 \
 && apt_retry apt-get install -y --no-install-recommends \
      -o Acquire::Retries=8 -o Acquire::http::Timeout=60 build-essential python3 git \
 && rm -rf /var/lib/apt/lists/*

# `CI=true` keeps `postinstall` from installing repository Git hooks into this
# throwaway worktree, and corepack downloads the pinned pnpm without prompting.
ENV CI=true \
    PNPM_HOME=/pnpm \
    COREPACK_ENABLE_DOWNLOAD_PROMPT=0
ENV PATH=${PNPM_HOME}:${PATH}
RUN corepack enable

WORKDIR /app
COPY . .

# Corepack resolves the pnpm version from `packageManager` in package.json. The
# store lives in a cache mount, so a rebuild after a source edit relinks from
# the cache instead of downloading every package again.
RUN --mount=type=cache,id=dsh-pnpm-store,target=/pnpm/store \
    --mount=type=cache,id=dsh-corepack,target=/root/.cache/node/corepack \
    pnpm_retry() { n=0; until "$@"; do n=$((n + 1)); [ "$n" -ge 5 ] && return 1; echo "pnpm attempt $n failed; retrying in 10s" >&2; sleep 10; done; }; \
    if [ -n "$COREPACK_NPM_REGISTRY" ]; then export COREPACK_NPM_REGISTRY; fi; \
    pnpm_retry pnpm install --frozen-lockfile --store-dir /pnpm/store ${NPM_REGISTRY:+--registry="$NPM_REGISTRY"}

# A checkout keeps package directories whose package.json a branch switch
# deleted, with only their node_modules left inside. `.dockerignore` keeps the
# directory but drops that node_modules, so the tsdown workspace globs
# (`packages/*/*`) still match an empty directory where entry resolution fails
# under the name of the nearest package.json — the repository root's. The
# repository's clean script removes exactly this residue, and refuses to touch a
# directory holding anything else. It runs through tsx directly so pnpm's
# pre-script dependency verification cannot install against another store.
RUN ./node_modules/.bin/tsx scripts/clean.ts

RUN pnpm run build

# The image is a deployment artifact, not a checkout; dropping the history here
# keeps it out of the runtime layer.
RUN rm -rf /app/.git

# ── runtime ───────────────────────────────────────────────────────────────────

FROM ${NODE_IMAGE} AS runtime

# Debian's archive can return intermittent 502s through throttling proxies; the
# apt steps below retry instead of failing the whole build. Set APT_MIRROR to
# another archive host (scheme + host, e.g. https://mirrors.aliyun.com) when the
# default is unreachable, then rebuild.
ARG APT_MIRROR=

LABEL org.opencontainers.image.title="DeepSeek Harness" \
      org.opencontainers.image.description="DeepSeek Harness (dsh) Web surface" \
      org.opencontainers.image.source="https://github.com/deepseek-ai/deepseek-harness" \
      org.opencontainers.image.licenses="MIT"

# Git because the agent's shell commands and dsh's own review flows expect it.
# The Docker client (with buildx and compose) drives a daemon outside this
# image through a mounted socket; no daemon runs in the container.
RUN apt_retry() { n=0; until "$@"; do n=$((n + 1)); [ "$n" -ge 6 ] && return 1; echo "apt attempt $n failed; retrying in 5s" >&2; sleep 5; done; }; \
    if [ -n "$APT_MIRROR" ]; then \
      sed -i "s|http://deb.debian.org|$APT_MIRROR|g" /etc/apt/sources.list /etc/apt/sources.list.d/*.sources 2>/dev/null || true; \
    fi; \
    apt_retry apt-get update -o Acquire::Retries=8 -o Acquire::http::Timeout=60 \
 && apt_retry apt-get install -y --no-install-recommends \
      -o Acquire::Retries=8 -o Acquire::http::Timeout=60 git ca-certificates curl \
 && install -m 0755 -d /etc/apt/keyrings \
 && curl --retry 8 --retry-delay 5 --retry-all-errors -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc \
 && chmod a+r /etc/apt/keyrings/docker.asc \
 && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian $(. /etc/os-release && echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list \
 && apt_retry apt-get update -o Acquire::Retries=8 -o Acquire::http::Timeout=60 \
 && apt_retry apt-get install -y --no-install-recommends \
      -o Acquire::Retries=8 -o Acquire::http::Timeout=60 docker-ce-cli docker-buildx-plugin docker-compose-plugin \
 && rm -rf /var/lib/apt/lists/*

# ── dsh-datalayer optional external tools (image extras) ─────────────────────
# Deliberately above `COPY --from=build /app /app`: a source rebuild must not
# invalidate this ~1.2 GB layer. `git lfs install --system` writes /etc/gitconfig
# and so has to run while the image is still root (USER node comes much later).
# The assert loops one binary at a time because `command -v a b c` succeeds when
# any single name resolves, which would make the guard a no-op.
RUN apt_retry() { n=0; until "$@"; do n=$((n + 1)); [ "$n" -ge 6 ] && return 1; echo "apt attempt $n failed; retrying in 5s" >&2; sleep 5; done; }; \
    apt_retry apt-get update -o Acquire::Retries=8 -o Acquire::http::Timeout=60 \
 && apt_retry apt-get install -y --no-install-recommends \
      -o Acquire::Retries=8 -o Acquire::http::Timeout=60 \
      git-lfs poppler-utils ffmpeg unzip p7zip-full file zstd \
      libimage-exiftool-perl mediainfo \
      tesseract-ocr tesseract-ocr-chi-sim tesseract-ocr-eng \
      libreoffice-writer libreoffice-calc libreoffice-impress \
      fonts-noto-cjk \
 && git lfs install --system \
 && rm -rf /var/lib/apt/lists/* \
 && for b in git-lfs pdftotext pdfinfo pdftoppm ffprobe ffmpeg tesseract \
             soffice exiftool mediainfo 7z unzip file zstd; do \
      command -v "$b" >/dev/null || { echo "image-extras: missing binary $b" >&2; exit 1; }; \
    done

# ── Office document toolchain ─────────────────────────────────────────────────
# The office skills read and write DOCX, XLSX, and PPTX through python-docx,
# openpyxl, and python-pptx, and verify rendered layout through LibreOffice Kit.
# This stage carries no Python at all before this layer (the build stage's
# python3 does not cross stages), so an agent otherwise installs the libraries
# per task into the workspace, where they vanish when the image is rebuilt.
# The venv sits under /opt because deployments bind-mount /home/node over the
# image's home directory. Versions are pinned so an image tag keeps building
# the same toolchain.
ARG OFFICE_VENV=/opt/office-venv
RUN apt_retry() { n=0; until "$@"; do n=$((n + 1)); [ "$n" -ge 6 ] && return 1; echo "apt attempt $n failed; retrying in 5s" >&2; sleep 5; done; }; \
    apt_retry apt-get update -o Acquire::Retries=8 -o Acquire::http::Timeout=60 \
 && apt_retry apt-get install -y --no-install-recommends \
      -o Acquire::Retries=8 -o Acquire::http::Timeout=60 python3 python3-venv \
 && rm -rf /var/lib/apt/lists/* \
 && python3 -m venv "${OFFICE_VENV}" \
 && "${OFFICE_VENV}/bin/pip" install --no-cache-dir --disable-pip-version-check \
      --retries 8 --timeout 60 \
      python-docx==1.2.0 \
      openpyxl==3.1.5 \
      python-pptx==1.0.2 \
      pandas==3.0.6 \
      lxml==6.1.3 \
      pillow==13.0.0 \
 && "${OFFICE_VENV}/bin/python" -c "import docx, openpyxl, pptx, pandas, lxml, PIL"
ENV OFFICE_VENV="${OFFICE_VENV}"

# LibreOffice Kit renders Office files to images and inspects page layout without
# a running LibreOffice profile; the WASM backend makes that work inside this
# image. Same /opt reason as the venv: a global CLI dependency, not a workspace
# package, so a workspace mount cannot hide it from the agent.
ARG LIBREOFFICE_KIT_VERSION=0.2.2
ARG NPM_REGISTRY=
RUN --mount=type=cache,id=dsh-npm-cache,target=/root/.npm \
    mkdir -p /opt/office-cli \
 && cd /opt/office-cli \
 && npm init -y >/dev/null \
 && npm install --no-fund --no-audit --ignore-scripts \
      "@deepseek-ai/libreoffice-kit@${LIBREOFFICE_KIT_VERSION}" \
      "@deepseek-ai/libreoffice-kit-wasm@${LIBREOFFICE_KIT_VERSION}" \
      ${NPM_REGISTRY:+--registry="$NPM_REGISTRY"} \
 && test -f node_modules/@deepseek-ai/libreoffice-kit/lib/cli.js
ENV OFFICE_CLI=/opt/office-cli

# ── OpenSpec CLI (specpowers plugin dependency) ───────────────────────────────
# The specpowers plugin registers workflow skills only; its spec-driven phases
# call the OpenSpec CLI (`openspec validate`, `openspec status`,
# `openspec archive`) and stop on `openspec: command not found` in an image that
# lacks it. Installed globally as root because /usr/local is root-owned while
# the container serves as the unprivileged `node` user, and kept above
# `COPY --from=build /app` so a source rebuild does not reinstall it.
#
# The version is pinned: the plugin's gates read the CLI's change/spec layout,
# so an unpinned upgrade could change behavior under a fixed image tag.
ARG NPM_REGISTRY=
ARG OPENSPEC_VERSION=1.14.1
RUN --mount=type=cache,id=dsh-npm-cache,target=/root/.npm \
    npm install --global --no-fund --no-audit \
      "@fission-ai/openspec@${OPENSPEC_VERSION}" \
      ${NPM_REGISTRY:+--registry="$NPM_REGISTRY"} \
 && openspec --version

# ── Project-researcher toolchain: gh / jq / ripgrep ───────────────────────────
# The project-researcher preset researches GitHub repositories: `gh` answers API
# and release questions without a token exchange in the shell, `jq` shapes JSON,
# and `rg` searches a large checkout faster than the filesystem tools. They come
# from pinned release tarballs rather than apt: Debian's jq is 1.6, and there is
# no gh package on this base image. Each binary is asserted at the end, because a
# truncated download otherwise only surfaces on the agent's first call.
#
# Kept above `COPY --from=build /app /app` like every image-extras layer: a
# source rebuild must not invalidate it.
ARG GH_VERSION=2.103.0
ARG JQ_VERSION=1.8.2
ARG RG_VERSION=15.2.0
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) gh_arch=amd64; rg_arch=x86_64-unknown-linux-musl; jq_arch=amd64 ;; \
      arm64) gh_arch=arm64; rg_arch=aarch64-unknown-linux-musl; jq_arch=arm64 ;; \
      *) echo "researcher-tools: unsupported architecture $arch" >&2; exit 1 ;; \
    esac; \
    tmp="$(mktemp -d)"; \
    curl -fsSL -o "$tmp/gh.tgz" "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_linux_${gh_arch}.tar.gz"; \
    tar -xzf "$tmp/gh.tgz" -C "$tmp"; \
    install -m 0755 "$tmp/gh_${GH_VERSION}_linux_${gh_arch}/bin/gh" /usr/local/bin/gh; \
    curl -fsSL -o "$tmp/rg.tgz" "https://github.com/BurntSushi/ripgrep/releases/download/${RG_VERSION}/ripgrep-${RG_VERSION}-${rg_arch}.tar.gz"; \
    tar -xzf "$tmp/rg.tgz" -C "$tmp"; \
    install -m 0755 "$tmp/ripgrep-${RG_VERSION}-${rg_arch}/rg" /usr/local/bin/rg; \
    curl -fsSL -o /usr/local/bin/jq "https://github.com/jqlang/jq/releases/download/jq-${JQ_VERSION}/jq-linux-${jq_arch}"; \
    chmod 0755 /usr/local/bin/jq; \
    rm -rf "$tmp"; \
    gh --version; jq --version; rg --version

# ── Context7 MCP server (documentation lookups) ───────────────────────────────
# The researcher verifies a library's current API instead of recalling it; the
# preset connects this stdio server as `mcp__context7__*`. Installed under /opt
# for the same reason as the office venv: deployments bind-mount /home/node over
# the image's home, so a global CLI dependency cannot live there. Version pinned
# so an image tag keeps building the same tool. `--ignore-scripts` keeps the
# package's postinstall out of the layer; the server is plain JS.
ARG CONTEXT7_MCP_VERSION=4.4.4
ARG NPM_REGISTRY=
RUN --mount=type=cache,id=dsh-npm-cache,target=/root/.npm \
    mkdir -p /opt/dsh-mcp/context7 \
 && npm install --prefix /opt/dsh-mcp/context7 --no-fund --no-audit --ignore-scripts \
      "@upstash/context7-mcp@${CONTEXT7_MCP_VERSION}" \
      ${NPM_REGISTRY:+--registry="$NPM_REGISTRY"} \
 && test -f /opt/dsh-mcp/context7/node_modules/@upstash/context7-mcp/dist/index.js
ENV CONTEXT7_MCP_DIR=/opt/dsh-mcp/context7

# ── qmd: local hybrid retrieval over the knowledge base ───────────────────────
# qmd indexes the wiki under $DSH_HOME/knowledge and answers BM25 (and, once
# models are pulled, semantic) queries with no API key. The tool lives in the
# image so a wiped workspace still comes back with it; its index, model cache,
# and content stay on the mount under $HOME, because they are data. The wrapper
# is spelled out rather than linked so the shell the agent runs finds it on PATH
# and the shim cannot derive a wrong module root from $0.
ARG QMD_VERSION=2.8.3
ARG NPM_REGISTRY=
RUN --mount=type=cache,id=dsh-npm-cache,target=/root/.npm \
    mkdir -p /opt/qmd-tool \
 && npm install --prefix /opt/qmd-tool --no-fund --no-audit \
      "@tobilu/qmd@${QMD_VERSION}" \
      ${NPM_REGISTRY:+--registry="$NPM_REGISTRY"} \
 && test -f /opt/qmd-tool/node_modules/@tobilu/qmd/bin/qmd \
 && printf '#!/bin/sh\nexec node /opt/qmd-tool/node_modules/@tobilu/qmd/bin/qmd "$@"\n' > /usr/local/bin/qmd \
 && chmod 0755 /usr/local/bin/qmd \
 && qmd --version
ENV QMD_TOOL_DIR=/opt/qmd-tool

# ── Chromium for session browser tools ────────────────────────────────────────
# A Session can attach a Chromium through the browser-use provider, so an agent
# checks what a page actually renders instead of inferring it from markup. The
# build is pinned to the Playwright release that `@playwright/mcp` 0.0.80
# resolves, and lands in /opt because deployments bind-mount /home/node over the
# image's home directory. `install --with-deps` owns the Debian library list for
# this base image; the image-extras layer above already carries CJK fonts.
ARG PLAYWRIGHT_VERSION=1.63.0-alpha-2026-08-31
ENV PLAYWRIGHT_BROWSERS_PATH=/opt/ms-playwright
RUN --mount=type=cache,id=dsh-npm-cache,target=/root/.npm \
    mkdir -p /opt/dsh-mcp/playwright /opt/ms-playwright \
 && npm install --prefix /opt/dsh-mcp/playwright --no-fund --no-audit \
      "playwright@${PLAYWRIGHT_VERSION}" \
      ${NPM_REGISTRY:+--registry="$NPM_REGISTRY"} \
 && node /opt/dsh-mcp/playwright/node_modules/playwright/cli.js install --with-deps chromium \
 && rm -rf /var/lib/apt/lists/* \
 && chrome="$(find /opt/ms-playwright -type f -name chrome -print -quit)" \
 && test -n "$chrome" \
 && "$chrome" --headless=new --no-sandbox --disable-gpu --dump-dom about:blank >/dev/null \
 && echo "chromium ready: $chrome"
ENV DSH_PLAYWRIGHT_DIR=/opt/dsh-mcp/playwright

# ── graphify: deterministic AST + community graph over a repository ──────────
# graphify's `graphify` CLI is thin (install/benchmark/hook only): its pipeline
# runs through `python -m graphify.*` modules, so the image needs the Python
# package and a stable module path, not a bundled Claude skill. It lives in its
# own venv under /opt, like the office toolchain, and the version is pinned
# because the exporter's graph.json schema is what the knowledge base links to.
ARG GRAPHIFY_VERSION=0.1.14
RUN python3 -m venv /opt/graphify-venv \
 && /opt/graphify-venv/bin/pip install --no-cache-dir --disable-pip-version-check \
      "graphifyy==${GRAPHIFY_VERSION}" \
 && test -f /opt/graphify-venv/lib/python3*/site-packages/graphify/skill.md \
 && /opt/graphify-venv/bin/python -c "import graphify, graphify.detect, graphify.extract, graphify.cluster" \
 && printf '%s\n' '#!/bin/sh' 'exec /opt/graphify-venv/bin/python -m graphify "$@"' > /usr/local/bin/graphify \
 && chmod 0755 /usr/local/bin/graphify \
 && graphify --help >/dev/null \
 && echo "graphify ready"
ENV GRAPHIFY_VENV=/opt/graphify-venv

ENV HOME=/home/node \
    DSH_HOME=/home/node/.dsh \
    DSH_PORT=3080

# The build stage gets pnpm from corepack; this stage has to publish one too, or
# the market's plugin install/update has no package manager to spawn (`spawn
# pnpm ENOENT`, exit 127) and its own recovery cannot help: `corepack enable`
# and `npm install -g pnpm` both write under /usr/local, which is root-owned
# while the image serves as the unprivileged `node` user.
#
# PNPM_HOME also decides the store path, and that is not a cache preference:
# a profile's node_modules/.modules.yaml records the store it was built from,
# and pnpm 11 refuses every add/remove with ERR_PNPM_UNEXPECTED_STORE when the
# store it resolves differs. $DSH_HOME/.local/share/pnpm/store is the store the
# existing profiles under this mount already name.
ENV PNPM_HOME=/home/node/.dsh/.local/share/pnpm

# The native binding loader copies each prebuilt `.node` into a cache directory
# and dlopens the copy. Its default cache sits under os.tmpdir(), and a
# container's /tmp is normally a tmpfs — a mount this daemon gives `noexec`
# unless the deployment asks for `exec` — where every such load fails with
# "failed to map segment from shared object". Keep the cache on the container's
# own filesystem instead, writable by whatever uid the deployment runs as; the
# loader verifies a cached file against the source digest before loading it.
ENV NARB_NATIVE_CACHE_DIR=/var/cache/dsh-native
RUN install -d -m 1777 /var/cache/dsh-native

WORKDIR /app
COPY --from=build /app /app

# `dsh` for in-container use (`docker compose exec … dsh plugin add …`); the
# container's default command is the Web surface through the entrypoint.
RUN ln -s /app/apps/cli/lib/bin.js /usr/local/bin/dsh

# pnpm for the same in-container use, from the copy `COPY --from=build /app`
# already carries (the build stage ran `pnpm install`, and `pnpm` is a
# devDependency of the workspace root, so it is hoisted to /app/node_modules).
# The target is pnpm's real entrypoint rather than node_modules/.bin/pnpm on
# purpose: that shim derives its own directory from `$0`, so reaching it through
# a link in another directory looks for `../pnpm/bin/pnpm.mjs` beside the LINK
# and dies with MODULE_NOT_FOUND.
RUN ln -s /app/node_modules/pnpm/bin/pnpm.mjs /usr/local/bin/pnpm

# Knowledge-base seed: schema and wiki skeleton the entrypoint copies into
# $DSH_HOME/knowledge only when that directory does not exist yet. The live wiki
# stays on the mount (and belongs in git), so this is a re-bootstrap after a
# workspace wipe, never an overwrite.
COPY docker/kb-seed /opt/dsh-kb-seed

COPY docker/entrypoint.sh /usr/local/bin/dsh-entrypoint
# A Windows working tree can carry CRLF into this file (an editor without the
# repository's `eol=lf` checkout rule), which turns the shebang into
# `/usr/bin/env bash\r` and stops the container from starting.
RUN sed -i 's/\r$//' /usr/local/bin/dsh-entrypoint \
 && chmod 0755 /usr/local/bin/dsh-entrypoint

# The agent executes commands, so the default identity is the unprivileged
# `node` user and the workspace arrives as a mount.
USER node
WORKDIR /home/node

EXPOSE 3080

# The entrypoint binds the container's eth0 address (see LISTEN_IP in
# docker/entrypoint.sh), so probing 127.0.0.1 can never connect; try the
# container's own IPv4 addresses first and fall back to loopback.
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD node -e "const net=require('node:net');const os=require('node:os');const port=Number(process.env.DSH_PORT);const addrs=Object.values(os.networkInterfaces()).flat().filter((i)=>i&&i.family==='IPv4'&&!i.internal).map((i)=>i.address).concat('127.0.0.1');const tryAt=(i)=>{if(i>=addrs.length)process.exit(1);const socket=net.connect(port,addrs[i]);socket.on('connect',()=>{socket.destroy();process.exit(0)});socket.on('error',()=>tryAt(i+1))};tryAt(0)"

ENTRYPOINT ["/usr/local/bin/dsh-entrypoint"]
