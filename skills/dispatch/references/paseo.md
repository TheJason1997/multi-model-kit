# Paseo 通道

能看到 Paseo 的派活工具（`create_agent`、`create_workspace` 等）时按本页派活。型号、深度和备选仍由 `model-route <角色>` 决定；本页只管怎么在 Paseo 里落地。下文工具名与选项在 Paseo 0.18.1 上核对过；版本不同时先用只读查询核对。

## 1. 供应商名与 Paseo provider

`model-route` 的供应商名和 Paseo 的 provider ID 不同：

| `model-route` | Paseo provider | 实测可用型号 |
|---|---|---|
| `claude` | `claude` | Claude 各型号 |
| `codex` | `codex` | GPT 各型号 |
| `gemini` | `antigravity` | gemini-4-neon、gemini-4-carbon、gemini-4-hydrogen；另有 claude-opus-5-5、claude-sonnet-5-5 |

- Claude 进入省额度模式时，Sonnet 小活派 `antigravity/claude-sonnet-5-5`，计费走 agy。
- 派之前用 `list_providers`、`list_models` 核对 ID。找不到对应宿主就按备选顺序换，并在回执里写实际去向。
- 选审查者时 `--author` 按实际型号所属家传，不按启动宿主：`claude-*` 传 `claude`，`gpt-*` 传 `codex`，`gemini-*` 传 `gemini`。例如在 agy 上跑的 `claude-opus-5-5` 传 `--author claude`。派审查前再用实际型号核对一次独立性。

## 2. 先建工作区，再建 agent

1. `create_workspace`：`isolation: "worktree"`、`mode: "branch-off"`、`baseBranch` 填当前 feature 分支、`branchName` 填本单子的分支名。
2. 把返回的 `workspaceId` 和 `cwd` 写进看板。
3. `create_agent` 带同一个 `workspaceId`。不带 `workspaceId` 的子 agent 默认写父目录，不允许。
4. 两步之间失败：保留已建的工作区，用 `list_agents` 核对是否已经建出 agent，没有再重试 `create_agent`，不重复建工作区。

## 3. 型号与深度

- `provider` 写 `<Paseo provider>/<model>`，型号取 `model-route` 返回值。
- 深度用 `settings.thinkingOptionId`。派之前用 `list_models` 核对该型号有哪些选项。
- 子任务只传 low、medium、high。xhigh 只在用户点名时给主控。max 与 ultra 永不传：Codex 的 ultra 会自己再派子任务，绕过派活单和成本控制。
- 该型号缺所需档位时降一档，并在回执里写明。
- 接棒或换账号后，把深度改回原角色设定。

## 4. 权限模式

用 `settings.modeId` 指定，派之前用 `inspect_provider` 核对该宿主有哪些模式。

| 宿主 | 实测模式 | 普通执行 |
|---|---|---|
| `codex` | `auto`（workspace-write，默认审批）、`auto-review`、`full-access` | `auto-review`：主控、子任务、守望都用。`auto` 下 Paseo 工具调用的审批不弹出、会超时，本套不再新建 `auto` 的 Codex 会话，见 `task-handoff`“Paseo 标签、历史与各家能力” |
| `claude` | `plan`、`default`、`acceptEdits`、`auto`、`bypassPermissions` | `acceptEdits` |
| `claude`（守望、新建主控） | 同上 | `auto`：由宿主的分类器放行 Paseo 工具调用；`acceptEdits` 下每次 Paseo 调用都要人批准，无人值守会卡住。见 `watch-paseo.md` 第 1、6 节 |
| `antigravity` | `default`、`accept-edits`、`auto`、`plan`、`full-access` | 子任务和主控显式传 `model-route --settings` 的 `paseoAgyMode`。默认 `auto`，用户配置为 `full-access` 时才用 Full Access。agy 调不了 Paseo 工具，不能当守望 |

- 守望和新建主控的模式取 `model-route` 每个候选的 `paseoMode`（Claude `auto`、Codex `auto-review`；Gemini 为空），不写死。agy 主控和子任务用上述 `paseoAgyMode`，它调不了 Paseo 工具，在任时 Paseo 里没有自动交接，规则见 `task-handoff` 的“Paseo 标签、历史与各家能力”。
- 用户通过 `paseoAgyMode` 明确选择 Full Access 时才给 agy 派活或新建 agy 主控传 `full-access`。主动创建其他会话时不用 `bypassPermissions` 或 `full-access`。ZeroSub fork 按来源保留权限的规则见 `task-handoff` 的“ZeroSub fork self-claim”。宿主没有合适模式时停下，通知用户。
- 子任务的权限请求由主控看过具体命令后逐次处理：用 `respond_to_permission`，带通知里的 `agentId` 和 `requestId`，只批这一次，不加常驻放行规则。主控只批两类：只读命令；在该子任务自己的工作区内、且在派活单范围内的编辑和测试。联网、写工作区外、装包、升级沙箱或权限模式、碰禁读文件的请求，默认拒绝或交用户。用户可以在使用中明说放宽（例如“本任务里本机回环测试服务可以直接批”）：主控按用户原话的范围执行，把原话记进看板“用户原话”，只对本任务有效；碰禁读文件和密钥的请求不在可放宽之列。守望和接棒者从不代批。

## 5. 只读审查

审查者不拿可写的项目工作区。

- **Claude**：`plan` 模式，放在作者的工作区里读。
- **agy**：`default` 模式，放在作者的工作区里读；它要改文件时会请求权限，主控拒绝（未实测全部路径）。
- **Codex**：没有只读模式。另建一个一次性工作区（从 feature 分支 branch-off，分支名如 `review/<单元>`），把 diff 文本写进派活单，不给作者的工作区。diff 只取本单元范围内的路径（`git diff <起点>..<终点> -- <路径>`），发出前检查增删两侧有没有密钥、凭据、私人信息，有就删掉那几行并在派活单里注明，删不干净就交用户。这个工作区是用完即弃的副本：上面的任何改动一律丢弃，不合入、不提交；审完 `archive_workspace`。主控只采用回执里的审查意见。
- 审查回执附 `git status --short`，主控核对没有改动文件。

## 6. 标签与“继续”

本套建的每个 agent 都打这些标签：

| 标签 | 值 |
|---|---|
| `mmk.role` | `model-route` 的角色名 |
| `mmk.unit` | 单元名 |
| `mmk.lead` | 当前主控的 agent ID |
| `mmk.writer` | `true` 或 `false`：是不是本单元的写者 |
| `mmk.effort` | 实际传入的深度 |

换主控时，“继续”只按 `task-handoff` skill“撞限接棒”里的交接步骤发送；交接方、目标 agent、轮次和 `currentLead` 都在那里校验。本页只管标签与去重：

- 子任务的 `mmk.role`、`mmk.unit`、`mmk.lead=<主控>` 必打：ZeroSub fork 了子任务时，fork 会话和主控靠它们认归属（`task-handoff`“ZeroSub fork self-claim”第 1、9 步和“替代写者处理入口”）；派活单“归属”一行同时写明原任务、主控和主控工作区。
- 交接占位是主工作树 git 公共目录下 `mmk-claims/<旧主控>-<N>` 的原子符号链接，由自认领、守望、手动认领和换回首选共用；`mmk.claim` 只作诊断。规则见 `task-handoff`“交接占位”。
- 正文写“继续（第 N 轮）”，发送后在接收方打 `mmk.continued=<N>`；被接替的主控打 `mmk.superseded=true`。
- 标签删不掉：撤销时把值设为空字符串、`done` 或 `off`。各标签的有效值（例如 `mmk.superseded` 只有 `true` 算）以 `task-handoff` 的“Paseo 标签、历史与各家能力”为准。
- `send_agent_prompt` 不幂等：发送前先查接收方的标签。
- 重试前用 `get_agent_activity`（不传 `limit`）找该轮实际发送者发的、全文正是“继续（第 N 轮）”的消息（只含“第 N 轮”的片段不算）；返回不是 “Showing all” 就算历史读不全，和查不清一样暂停，通知用户。

## 7. 通知与收尾

- `notifyOnFinish` 默认开：完成、出错、需要权限时会唤醒主控。派出后不轮询。
- `cancel_agent` 只中止当前一轮，会话还在；收尾用 `archive_agent`，工作区合入后用 `archive_workspace`。

## 8. 与 Paseo 自带 skill 的关系

本套启用时，Paseo 自带的 `paseo-handoff` 不替代看板，`paseo-committee` 不替代圆桌。交接仍按 `task-handoff` skill，圆桌仍按 `roundtable.md`。

## 9. 守望与接棒

守望怎么建、撞限时谁接棒、交接每一步调哪个工具，见同目录 `watch-paseo.md`。Paseo 里接棒开关 on 即常设同意，ZeroSub 状态读配置 `zerosub`，正文见 `task-handoff` 的“自动接棒的边界”和“ZeroSub 状态来源”。`zerosub` 是 `fork-on` 且 `paseo plugin ls --json` 列出已启用的 `multi-model-kit-fork` 时不建守望，fork 出的会话按 `task-handoff`“ZeroSub fork self-claim”自认领。
