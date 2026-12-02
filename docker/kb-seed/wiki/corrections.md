# 用户纠正记录（append-only）

界面上每次「提交纠正」都会在此追加一个 `## [时间] correction | 目标页` 块，
字段为 `- target:`、`- note:`、`- status: open|applied|rejected`。

agent 处理规则：读到 `status: open` 的条目后，先改对应页面，再把状态改为 `applied`，
并在 `wiki/log.md` 记一条 `## [日期] correction | 目标页`。
