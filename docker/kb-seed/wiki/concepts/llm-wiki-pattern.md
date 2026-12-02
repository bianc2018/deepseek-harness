---
title: LLM Wiki 模式（Karpathy）
project: concept/llm-wiki
kind: concept
updated: 2026-10-22
confidence: verified
sources:
  - https://gist.github.com/karpathy/442a6bf555914893e9891c11519de94f
  - https://www.infoq.cn/article/5dhOzeriuezQajEPC41Y
  - schema/knowledge-schema.md
---

# LLM Wiki 模式

## 一句话

不要每次提问都重新推导（RAG 式“检索→生成”），而是让 LLM **增量维护一个持久、互链的 markdown wiki**：
知识编译一次、持续更新，维护成本趋近于零，所以 wiki 能一直保鲜。

## 三层

| 层 | 谁写 | 内容 |
| --- | --- | --- |
| raw sources | 人/工具，LLM 只读 | 原始证据：仓库快照、文档、图产物 |
| wiki | LLM 全权 | 互链的合成页面：摘要、实体页、概念页 |
| schema | 人定的约定 | 页面类型、frontmatter、工作流（在 dsh 里用 skill 实现） |

## 三个操作

- **Ingest**：读新来源 → 写摘要页 → 更新 `index.md` → 更新实体/概念页 → 追加 `log.md`。
  一次 ingest 通常会触及 10-15 页，这正是“连接知识”而不是“存文件”的关键。
- **Query**：先读 `index.md` 找页 → 读页 → 带引用回答；**好答案回填成新页面**，下次直接可用。
- **Lint**：查矛盾、被推翻的旧结论、孤儿页、缺概念页、缺交叉引用。

## 两个特殊文件

- `index.md`：内容目录——每页一行（链接 + 一句摘要 + 元数据）。几百页以内不需要 embedding 检索。
- `log.md`：append-only 时间线，条目统一前缀如 `## [2026-04-02] ingest | 标题`，
  可以用 `grep '^## \[' log.md | tail -5` 直接看最近动作。

## 为什么适合“项目调研”

调研的输出天然是多页、互链、需要长期更新的（架构会变、构建方式会变）。用一次性聊天回答，
下次还得重新调研；用 wiki，第二次只需要 `--update` 增量。

## 在本知识库的落地

- 目录与 frontmatter 约定见 `schema/knowledge-schema.md`。
- 浏览与纠错入口：dsh Web UI 左侧栏「知识库」页（`/kb-api/*` 由 dsh-knowledge-viewer 插件提供）。
- 可选增强：规模大了接 qmd（本地 markdown 混合检索 + MCP）；需要图结构就接 graphify。
