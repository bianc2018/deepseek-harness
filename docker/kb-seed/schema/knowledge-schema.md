# 知识库 schema（research-kb）

本目录是 LLM 维护的持久 wiki（Karpathy LLM Wiki 模式），不是 RAG 索引。

## 三层

- `raw/` —— 不可变证据层，LLM 只读。`repos/<owner>__<repo>/excerpts/` 存关键文件原件，
  `derived/<owner>__<repo>/` 存确定性工具产物（如 graphify-out）。**任何 wiki 结论都必须能指回这里的一条证据。**
- `wiki/` —— 合成层，LLM 全权维护。互链 markdown，人类与后续会话读这一层。
- `schema/` —— 本文件，约定页面类型、frontmatter、三个工作流。

## 唯一入口与时间线

- `wiki/index.md` 内容目录：每页一行，`- [标题](路径) — 一句摘要（项目 · 类型 · 置信度）`。查询先读它。
- `wiki/log.md` append-only，条目固定前缀：`## [YYYY-MM-DD] ingest|update|query|lint|correction | 主题`，
  正文两行内写清改了什么。可用 `grep '^## \[' wiki/log.md | tail -5` 看最近动作。

## 页面类型

| kind | 路径 | 内容 |
| --- | --- | --- |
| overview | `projects/<owner>__<repo>/overview.md` | 是什么、解决什么问题、结论先行、生态位置 |
| architecture | `projects/<owner>__<repo>/architecture.md` | 模块、入口点、数据流、依赖（带 `路径:行号`） |
| build-and-test | `projects/<owner>__<repo>/build-and-test.md` | 工具链、真跑过的构建/测试命令与结果 |
| pitfalls | `projects/<owner>__<repo>/pitfalls.md` | 版本陷阱、平台差异、踩过的坑 |
| module | `projects/<owner>__<repo>/modules/<name>.md` | 单模块拆解 |
| concept | `concepts/<slug>.md` | 跨项目概念、方法论、决策记录 |
| correction | `wiki/corrections.md` | 用户纠正记录（见下） |

## frontmatter（必填）

```yaml
---
title: 一句话标题
project: <owner>/<repo>        # 概念页写 concept/<slug>
kind: overview|architecture|build-and-test|pitfalls|module|concept
updated: 2026-10-22            # 最后实质更新时间
confidence: verified|inferred  # verified = 有命令输出/源码行号支撑
sources:                       # 相对 raw/ 的路径或外链，至少一条
  - raw/repos/<owner>__<repo>/excerpts/README.md
---
```

- `confidence: inferred` 的页面必须有一节 `## 待验证`，列出能证伪它的具体命令。
- 结论必须带证据：源码引用写 `路径:行号`，命令引用写命令本身与关键输出。
- 已知错误或过期结论不删，改为「~~旧结论~~（2026-10-22 已推翻：证据…）」，并追加 log。

## 三个工作流

- **ingest**：新来源 → 读 raw → 与用户确认要点 → 写/改 5-15 页 → 更新 `index.md` → 追加 `log.md`。
- **query**：先读 `index.md` → 读相关页 → 带证据回答；**回答本身有沉淀价值时回填成新页或补节**。
- **lint**：检查页面间矛盾、被新证据推翻的旧结论、孤儿页（index 未收录）、缺概念页、缺交叉引用；
  处理结果写进 `log.md`，条目类型 `lint`。

## 用户纠正（corrections）

用户在 Web UI「知识库」页面提交的纠正追加到 `wiki/corrections.md`，每条含：时间、目标页面、
更正内容、状态（`open` / `applied` / `rejected`）。Agent 每次 ingest/query 前先读该文件，
把 `open` 条目落实到页面后改成 `applied` 并在 `log.md` 记一条 `correction`。
