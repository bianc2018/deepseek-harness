# 调研工具链（镜像层 + 挂载层）

给「项目调研员」这套 preset 准备的工具，分两处落位：**可复现的安装物进镜像，可变的状态和数据留挂载层**。
重建镜像 = `docker compose build && docker compose up -d`（在宿主执行；`/home/node` 是 bind mount，重建不会丢数据）。

## 镜像里有什么（`Dockerfile`，全部在 `COPY --from=build /app /app` 之前）

| 工具 | 版本 | 位置 | 用途 |
| --- | --- | --- | --- |
| gh | 2.103.0 | `/usr/local/bin/gh` | GitHub API：issues/PR/releases/contributors，`gh api` 自动分页 |
| jq | 1.8.2 | `/usr/local/bin/jq` | 解析 `gh api` / lockfile / JSON |
| ripgrep | 15.2.0 | `/usr/local/bin/rg` | 大仓库全文扫描与索引 |
| Context7 MCP | 4.4.4 | `/opt/dsh-mcp/context7` | 按版本查库文档（`mcp__context7__*`） |
| qmd | 2.8.3 | `/opt/qmd-tool`，wrapper `/usr/local/bin/qmd` | 知识库本地检索（BM25；模型可选） |
| Chromium | Playwright 1.63.0-alpha-2026-08-31 / Chromium 1243 | `/opt/ms-playwright`，`PLAYWRIGHT_BROWSERS_PATH` 指向它 | Session 浏览器工具（`mcp__playwright-mcp__*`） |
| graphify | graphifyy 0.1.14 | `/opt/graphify-venv`，wrapper `/usr/local/bin/graphify` | 确定性 AST/社区图谱模块（`python -m graphify.*`） |
| 知识库种子 | — | `/opt/dsh-kb-seed` | entrypoint 在 `$DSH_HOME/knowledge` 不存在时播种 |

为什么在 `/opt`：部署把宿主目录挂到 `/home/node`，会遮住镜像里的 home，所以全局 CLI 依赖不能放 home（Dockerfile:86-90 有同样的注释）。

## 挂载层里有什么（`/home/node`，重建不丢，但挂载被清会丢）

| 内容 | 路径 | 恢复方式 |
| --- | --- | --- |
| preset「项目调研员」 | `~/.dsh/profiles/web/local-plugins/dsh-preset-project-researcher/` | 重装 bundle（见下） |
| 知识库浏览插件 | `~/.dsh/profiles/web/local-plugins/dsh-knowledge-viewer/` | 重装 bundle |
| archify skill 插件 | profile 依赖 `@tt-a1i/archify-dsh` | `dsh plugin --profile web add @tt-a1i/archify-dsh@1.0.0` |
| profile 配置 | `~/.dsh/profiles/web/cordis.patch.yml` | 备份重建；含 archify 的 `includeDefaultRoots: true` 修正 |
| 知识库内容 | `~/.dsh/knowledge/` | git 仓库 + 远端；缺失时 entrypoint 从 `/opt/dsh-kb-seed` 播种 |
| qmd 索引 / 模型 | `~/.cache/qmd/` | `qmd update` 重建索引；模型 `qmd pull` 重新下载 |

## 重建与验收

```powershell
cd D:\Docker\deepseek-harness\data\workspace\deepseek-harness
docker tag alliot/deepseek-harness:local alliot/deepseek-harness:prev   # 回滚点
docker compose build
docker compose up -d
docker compose exec deepseek-harness bash /app/docker/verify-toolkit.sh
```

镜像预计 +800MB 左右（Chromium 约 450~600MB、qmd 约 300MB、graphify 约 200MB），构建时间 +8~15 分钟；
构建期需要 GitHub releases、npm registry、PyPI、Playwright CDN 四处网络，受限时用 `.env` 的
`DSH_NPM_REGISTRY` / 代理。

`verify-toolkit.sh` 会检查：四个 CLI 版本、`/opt` 下的 MCP/浏览器/venv 路径、qmd 能否执行、
Chromium 能否 headless 启动（不下载模型）。

## 会话里能用到什么（preset：项目调研员）

- 工具：`bash`/`terminal_*`、`read/write/edit`、`glob/grep`、`web_search/web_fetch`、`job_*`、`present`、`todo`、`ask_user`、`subagent*`、`skill`。
- MCP：`mcp__qmd__*`（知识库检索）、`mcp__context7__*`（库文档）、`mcp__playwright-mcp__*`（浏览器）。
- Skill：`archify`（生成交互式架构图 HTML），由 `@tt-a1i/archify-dsh` 提供。
- 知识库：`~/.dsh/knowledge`，页面浏览/搜索/纠错在 Web UI 左侧栏「知识库」。

## 已知限制

- dsh GUI 需要带 token 的登录地址；容器内 agent 不自带该凭据，需要用户提供或在宿主用 `docker logs` 取。
- 浏览器只支持 Chromium；截图只有图像模型能读，文本模型看到的是说明文字。
- qmd 默认只跑 BM25；向量/重排要 `qmd pull`（约 2GB 模型）并 `qmd embed`。
- graphify 的完整流水线是「skill 驱动」的（原版是 Claude Code skill，用 Agent 派子代理抽语义）；
  镜像里只有其 Python 模块与 CLI 外壳，dsh 版 skill 尚未编写。

## 挂载被清空后的恢复（按顺序）

```bash
# 1) 镜像内工具无需恢复（重建镜像即回）
# 2) profile 插件（两个本地 bundle）
dsh plugin --profile web add file:/home/node/.dsh/profiles/web/local-plugins/dsh-preset-project-researcher   # 若目录还在
dsh plugin --profile web add @tt-a1i/archify-dsh@1.0.0
# 3) 知识库：entrypoint 已播种骨架；真实内容从 git 远端恢复
cd ~/.dsh/knowledge && git pull   # 若已 git init 并 push 过
# 4) qmd 索引
qmd collection add ~/.dsh/knowledge --name kb --mask "wiki/**/*.md,raw/**/*.md,schema/**/*.md"
qmd update
```

> 注意：`local-plugins/` 本身也在挂载层，如果整个挂载被清空，两个本地 bundle 的源码也没了，
> 需要从仓库/备份恢复后再 `dsh plugin add file:...`。
