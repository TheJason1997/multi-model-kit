---
name: dispatch
description: 主控派子任务时用：按配置解析角色和流程、分档派小活并抽查、写统一派活单和回执、升档或限额换家、按可用家数审查和开圆桌。
---

# 派活

谁直接收到用户的任务，谁就是主控。

## 1. 读取配置与选路

先运行 `model-route --settings` 读取 `workflow` 和 `terminalDispatch`；派子任务前运行 `model-route <角色>` 取得 `primary`（供应商、型号、档位、深度）、`alternatives`（备选顺序）、`reviewMode` 和 `notes`。

- **命令路径**：会话开始时如果注入了 `model-route` 的绝对路径，优先用它；没有就用 `PATH` 里的 `model-route`。命令不存在时，退回到规则里的专长分工并告诉用户；这时读不到流程和通道设置：T3 Code 里照常派活，终端里由主控直接做或交用户接力，流程环节只用已经装了的，并在汇报里写明实际有没有异家审查。
- **流程槽位**：`workflow` 包含 `brainstorm`、`plan`、`doc-review`、`work` 四个槽位。
  - 槽位是空字符串 `""`：跳过该环节。
  - 四个槽位全空（或 `{}`）：不走流程，直接做。
  - 槽位写了自定义 skill 名：调用该 skill。
  - 默认流程 skill 未安装：每个会话只提示一次安装方式（不替用户执行安装），然后跳过该环节继续。安装方式：
    - Claude Code：先运行 `claude plugin marketplace add EveryInc/compound-engineering-plugin`，再运行 `claude plugin install compound-engineering@compound-engineering-plugin`
    - Codex：先运行 `codex plugin marketplace add EveryInc/compound-engineering-plugin`，再运行 `codex plugin add compound-engineering@compound-engineering-plugin`
    - Antigravity：`agy plugin install https://github.com/EveryInc/compound-engineering-plugin`
    - Gemini CLI：选已有流程 skill 或将槽位留空

再按 `references/routing.md` 第一张表判断走哪条路。“直接答或直接做”不派活；改动碰到钱、权限、数据、对外消息，或用户点名时，仍要派一次审查。

## 2. 每个子任务判断四件事

1. **要不要派**：一条命令能做完，或几十行以内、原因清楚的小改动，由主控自己做。同一目标的一批材料合并派一次。
2. **按角色取路由**：对照 `references/routing.md` 选角色，运行 `model-route <角色>` 取默认供应商、型号、档位、深度和备选。用户或项目指令里点名的模型优先。
3. **调档与升档**：证据不足或第一次没做对，说明原因后自动升一档（小档升中档，中档升大档），只升一次；仍不行交回主控。用 `model-route <角色> --tier <上一档>` 取同家上一档的型号（没有大档的供应商会返回中档加 `high`，`notes` 里有说明）。活的性质变了（如 `search` 变成跨来源论证）改查 `research`，这是重新选路，供应商可能跟着变。升档时用一句话告诉用户。
4. **限额或报错换家**：按 `alternatives` 顺序改派，试过的候选不循环；全部不可用交回主控。

## 3. 小活分档与抽查

同一目标的一批材料派一次；一条命令能做完的主控自己做。

| 材料或动作 | 角色与深度 | 主控验收 |
|---|---|---|
| Notion、Slack、anysearch 批量检索 | `search` 小档 low；跨来源论证升 `research` | 查原页、消息定位、查询范围 |
| web-fetch、opencli 读已知页面 | `fetch` 小档 low | 查原链接、分页、缺页 |
| 定位代码、system-one 初判 | `locate` / `triage` 小档 low | 查文件行号、判定依据和例外 |
| 整理格式、回执、翻译、跑既有测试 | `format` / `receipt` / `translate` / `test` 小档 low | 对照输入、命令和原始输出 |
| 跨文件机械替换 | `mechanical` 小档 medium | 查差异范围并重跑测试 |
| 截图或界面视觉核对、简单浏览器或 opencli 步骤 | `visual` 小档 low | 查截图和操作步骤 |

各小活的首选与次选型号见 `references/routing.md` 第三节。
- **回执要求**：小模型回执必须写清三项：来源定位、实际读取范围、没取到的材料。
- **主控抽查**：每种来源至少抽查一条；抽到一条错就复查同批。

## 4. 写单子与审查

照 `references/brief-template.md` 写：六项加看板摘录，并在单子里写明 `model-route` 解析出的实际型号、深度、备选、执行通道和复核方式。看板只由主控写；摘录由主控从 `.handoff.md` 里挑出贴进单子，不让执行者自己去读。看板格式见 `task-handoff`。

- 只放和这个子任务有关的用户原话、已定决策、别的执行者的结论。
- 给审查者的摘录不带作者对自己改动的评价（如“已自测通过”），只放用户原话、已定决策、代码和测试输出。
- **选审查者**：运行 `model-route review --author <作者供应商> --author-model <作者型号>`（`--author` 只接受 `claude`、`codex`、`gemini`）。单元有多个作者时全部传入，每个 `--author` 后跟它的 `--author-model`，按顺序配对。`--author` 按实际型号所属家传，不按启动宿主：`claude-*` 传 `claude`，`gpt-*` 传 `codex`，`gemini-*` 传 `gemini`（在 agy 上跑的 `claude-opus-5-5` 传 `claude`）；派审查前再用实际型号核对一次独立性。同一型号经不同宿主运行算同型号，不算异家。多家都参与了写作、没有未参与的家时，按命令返回的实际 `reviewMode`（`same-provider` 或 `same-model`）处理并如实标明，不记成异家审查；改动碰到钱、权限、数据、对外消息时深度升到 `high`。
- **按 `reviewMode` 处理**：
  - `cross-provider`（多家可用）：异家审查。第一轮谈不拢，第二轮只问 `alternatives` 里还没参与的那一家；只有两家、第二轮没有第三家时，保留分歧交主控或用户定。
  - `same-provider`（仅一家可用、同家有其他型号，不降小档）：回执标明“同家复核”。
  - `same-model`（仅一个型号可用）：另开一个不带作者上下文的会话来读，回执标明“同型号二读”。
  - `primary` 为空（没有可用的审查者）：记“未复核”，不算审过。
- **单家高风险终审**：`reviewMode` 为 `same-provider`、`same-model` 或没有审查者时，涉及钱、权限、数据、对外消息等高风险变更，必须交用户终审。
- **如实汇报**：不得把没有实际执行的异家审查报告成已完成。

## 5. 通道

当前主控在 agy 上（或在 Codex 上但不是 `auto-review` 模式）时，不调用任何 Paseo 工具（含 `create_agent`），按 `task-handoff` 的“Paseo 标签、历史与各家能力”只在回复里写明要做的动作，交用户。下面的通道规则对能调 Paseo 工具的主控生效：Claude 主控，和 `auto-review` 下的 Codex 主控。

**能看到 Paseo 的 `create_agent` 就按 `references/paseo.md` 派活**（不受 `terminalDispatch` 限制）：先建工作区再建 agent，显式传型号、深度和权限模式，打 `mmk.*` 标签。派出后不轮询，完成会唤醒主控。

**否则能看到 T3 的 `delegate_task` 就用它**（不受 `terminalDispatch` 限制）。本线程首次派活前读取 `orchestrator_capabilities`，已有结果就复用；遇到工具错误或用户点名更换供应商时才重读，不把显示名当成实例 ID。每次显式传 `model-route` 返回的型号、深度和 `isolation: "worktree"`。

| 供应商 | `providerInstanceId` | 型号来源 | 深度选项 |
|---|---|---|---|
| Codex / GPT | 从 `orchestrator_capabilities` 取（如 `codex`） | `model-route` 返回值 | `reasoningEffort`（low/medium/high 等，必须显式传） |
| Gemini | 从 `orchestrator_capabilities` 取（如 `antigravity`） | `model-route` 返回值 | `thought_level`（low/medium/high 等） |
| Claude | 从 `orchestrator_capabilities` 取（如 `claudeAgent`） | `model-route` 返回值 | `effort`（low/medium/high） |

派出后不轮询，完成会唤醒主控。

**否则（终端里）看 `model-route --settings` 的 `terminalDispatch`**：

- **`terminalDispatch` 为 `none`**：终端里不能自动跨模型派活。改由主控直接做，或整理好派活单与材料交用户接力，并在汇报里明说实际执行方式和未跨模型的原因。
- **`terminalDispatch` 为 `ce`**：用 CE 的跨模型通道。执行和评审分别调用 `workflow` 里对应的 skill 及 CE 代码评审通道。示例配置只是兜底：仓库里没有 `.compound-engineering/config.local.yaml` 时才把 `references/ce-config.example.yaml` 复制过去；已有项目配置不得覆盖，只按需改本次要用的深度或开关。执行与评审都在对话里点名 `model-route` 选出的供应商、型号和深度，点名优先于配置；执行深度不看点名时，调用前把 `work_engine_effort` 里对应通道的值改成本单元选定的深度，并在回执里核对实际用的型号与深度；回落成主控自己做时，注明用的是会话自身的深度。如果异家审查正好落在当前主控这一家、而 CE 跨模型评审不会选主控自身，这一次把 `cross_model_review_mode` 设为 `off` 由主控审，或改派备选家。拿到合格的审查回执才算通过。`reviewMode` 是 `same-provider` 或 `same-model` 时不走 CE 的跨模型评审（它只找别家）：用宿主自带的子代理并指定返回的型号，做不到就由主控另开一个不带作者上下文的会话读，回执写明实际是谁审的。流程 skill 已因未安装被跳过时，这里也不再调用它。

## 6. 限额或报错

子任务换家沿用原派活单，注明原执行者和原因，按角色的 `alternatives` 顺序选下一个，试过的不循环。主控正常时这是普通派活，不受接棒开关和接棒链约束。在看板或给用户的汇报里记下改派。T3 子任务撞限时，先按 `task-handoff` 的“T3 限额后接手”核对旧任务，再派。Paseo 里重派前（含主控从受限中恢复后），先按 `task-handoff` 的“Paseo 子任务重派：唯一派发者”暂停守望、确认它空闲、读它的回复和 `mmk.replaces`，再派。

### 主控开始每个单元前

阈值取配置 `quota`：用量到 `softPct`（默认 85%）进省额度模式，到 `switchPct`（默认 98%）换 org 或接棒。读额度的入口是 `quota-status --json`：每行是一个额度池的一个窗口，给出 `source`、`sourceId`、`pool`、`window`、`seenAt`、`resetsAt`、`usedPct`、`state`（`ok`、`saving`、`limited`、`unknown`）和 `availableForReturn`。

- **认池**：用 `source` + `sourceId` + `pool` 认一个池，值照抄输出，不自己编名字。Claude org 账本是 `org-switch` / `claude-orgs` / <org 名>；agy 快照是 `agy` / `antigravity` / `gemini`（Gemini 型号）或 `3p`（agy 上的 Claude、GPT 型号）；Paseo 来源（含 Codex）的账号池可能使用稳定短名，以 `quota-status --json` 的 `pool` 为准。看板里的“计费额度池”写这三项。
- **按池汇总，不按家合并**：每个候选（一个 Claude org、Codex、agy 的 `gemini` 池、agy 的 `3p` 池）各对应一个池，分开判断。只把同一个池在不同来源、不同窗口里的行合并，例如 agy 快照的 `gemini` 池和 Paseo `mmk-antigravity` 报告里的 `gemini-5h`、`gemini-weekly` 窗口是同一个池；Claude org 账本和 Paseo 报告里的同一账号，只有能确认是同一账号才合并，确认不了就各算各的、都要满足。同一个池任一行 `limited` 就跳过这个候选；全部不是 `limited` 才算可用。不同池互不影响：org1 受限、org2 可用时，org2 照样可选。
- **没有读数**：某个候选池找不到可归属的行，按 `unknown` 处理。
- **换回首选**：首选池汇总后至少有一行，且每一行 `availableForReturn` 都为真，才换回；`unknown` 不算可换回。`availableForReturn` 只说明单条读数，不单独作换回依据。

1. 有 `quota-status` 就运行。Claude 主控看到 `省额度模式: 开` 就只调度和验收，把执行改派。看到 `省额度模式: 未知（读数已过期）` 按“关”处理，但不信任读数，只凭本家明确限额报错换家。没有“建议换到”且没有明确限额报错时，保持当前配置。某个额度池 `state` 为 `unknown` 时，只凭本家的明确限额报错换家。
2. Claude 主控看到 `建议换到: <org>`，在 T3 选该 org 对应的 Claude 实例，保留型号和选项。无法确认实例就报告缺口。终端用 `claude-org` 启动时，若未自动切换，输入 `/org switch <org>`。
3. Claude 收到 `建议换到: 无`，或当前供应商明确报限额且无法同家恢复时，终端把执行改派。在 T3 按 `task-handoff` 的“自动接棒的边界”里的链选下一家：Codex，再到 agy Gemini（本线程能力结果里有 agy 实例时才有这一家）；型号和深度取 `model-route lead` 里该家的条目。跨家前核对看板“自动接棒”：开关关闭或没同意本单元，就只记看板、通知用户，不换家。按第 5 节读取或复用本线程的能力结果，核对目标实例、型号和该家的深度选项。没有可用目标就报告缺口。
4. T3 切换前更新检查点并提交看板。跨家时在看板“接棒信息”记一条接棒记录：链步、当前单元、目标家与型号，和守望切换后补记的一样。用 `t3_thread_configure` 设置本线程的目标 `modelSelection`。成功后按下文用下一轮的目标供应商核对已登记的守望者，再告诉用户下一轮用哪家及守望是否生效，结束本轮。
5. T3 主线程每轮开工，按当前单元和本线程实际配置核对看板的接棒记录，并读已登记守望最近一次回复里的“切换意图”：当前配置等于其中目标而看板还没有对应记录时（例如原生恢复抢在守望的继续之前），先补记接棒记录。当前单元有跨家的接棒记录、实际配置是记录里的目标家（Claude 换 org 不算），就是接棒主控：单元做完按“自动接棒的边界”审查和提交，不走“每单元”的推送。
6. 本线程不在首选家、首选池按本节开头的汇总规则可以换回时，在下一单元开工前把本线程换回首选：更新检查点，用 `t3_thread_configure` 改回，不记链步。单元中途不换回。

T3 任务需要在一轮中途撞限后自动恢复时，趁主线程还能用，按 [守望线程](references/watch.md) 建立异家守望。每一新轮开工前（含用户手动换家、原生恢复和守望唤醒），以主线程当前配置核对登记，并读守望最近的回复补记标“请补记”的内容。若同家，确认新异家日程已启用并登记后再停旧日程；无法覆盖就保留旧日程，如实报告缺口。终端中途撞限仍由启动器换 org。

在 Paseo 里，主控在单元开始时按 [Paseo 守望](references/watch-paseo.md) 建守望（`zerosub` 是 `fork-on` 且装了 fork 插件时不建，fork 会话按 `task-handoff`“ZeroSub fork self-claim”自认领；只有已核实 `absent` 或 `fork-off` 时守望可动手，其余守望只通知）。撞限时谁接棒按其中的负责方表：ZeroSub 管同家换账号和它 fork 出的会话，本套守望补上其余步骤；交接步骤按 `task-handoff` 的“换主控的两轮”。子任务撞限、主控正常时仍按本节开头换家。

## 7. 首次派单预览

当前主控在 agy 上（或在 Codex 上但不是 `auto-review` 模式）时，预览里的 Paseo 查询（`list_providers`、`list_models`、`inspect_provider`、`list_agents`）不调，对应格子写“未知（主控不调 Paseo 工具）”，按 `task-handoff` 的规则交用户。

派第一单前，或配置变化后第一次派单前，先给用户一份预览。每个要用到的角色一行，列出：

| 角色 | 宿主 | 计费额度池 | 型号 | 深度 | 隔离位置 | 材料接收方 | 审查者 | 撞限时交给 |
|---|---|---|---|---|---|---|---|---|

- 只用只读查询：`model-route <角色>`、`model-route review --author …`、`quota-status --json`，Paseo 里加 `list_providers`、`list_models`、`inspect_provider`、`list_agents`。`quota-status --json` 会调用 `paseo usage --json` 读额度，不是模型推理调用；读不到或超时就填“未知”。
- 不发起任何付费调用，不建工作区或 agent。
- Paseo 里还要定看板“接棒信息”的 ZeroSub 一行：先读 `model-route --settings` 的 `zerosub` 字段，有值就按 `task-handoff`“ZeroSub 状态来源”写入；没配置才往下探测：用 `paseo plugin ls --json` 看是否装了 ZeroSub，再看 `list_agents` 返回的任一 agent 元数据里有没有 `zerosub.agent`，有就算“已安装”（`plugin ls` 没列出也一样）。两处都查成功且都没有才记“未安装”；一处查询失败、另一处没命中就记“未知”。装了时自动 fork 开关读不到，就问用户一次，按回答记“已安装且自动 fork 关闭”或“打开”；用户没答记“已安装、自动 fork 未知”（按“未知”处理：守望只等 ZeroSub fork，不自建）。不读 ZeroSub 的状态文件。安装向导写过这一行就沿用，配置变化后重新确认。
- Paseo 里同时定看板“接棒方式”一行：`zerosub` 是 `fork-on` 且 `paseo plugin ls --json` 列出已启用的 `multi-model-kit-fork` 时，写“接棒方式：ZeroSub fork + 自认领”，预览里写明本任务不建守望；其余按 `task-handoff`“ZeroSub 状态来源”的对照写。
- 查不到的格子写“未知”和原因，不猜。

## 8. 故障处理

- 并行子任务各用各的端口和数据库，否则测试排队跑。
- 同一个文件：第二个子任务等第一个合入后再派。
- 子任务卡住 20 分钟：停掉，缩小范围，重派。

## 9. 收回执

- **异议**：执行者交了异议就没动手。主控必须回应：改单重派，或说明理由后维持原单；两种结果都记进看板。每份单子只有一轮异议，维持原单后执行者照做。异议涉及钱、权限、数据、对外消息而主控驳回时，先停下，把异议和驳回理由各用一两行告诉用户，用户定了再继续。
- **用户直接对执行者说的话**优先于派活单：执行者照做，回执里原样写明。主控把原话记进看板，并调整其余子任务。
- 执行者之间的问题写在回执里，由主控转达。
- 没有看板的任务同样要回应异议，回应写在重派的单子或给用户的汇报里。
- 小活回执缺来源定位、实际读取范围或没取到的材料时要求补齐，并按“每种来源至少抽查一条、错一条复查同批”抽检。
- 主控按完成标准命令自己验证，不只看回执；审查回执核对实际复核方式，不把同家复核或同型号二读记成异家审查。

## 10. Gemini

- **主笔**（文档、文案等）：交回全文，主控原样存进文件；只改核实出的事实错误，并告诉用户改了哪里。
- **当顾问或出第二份方案**：只读，不改文件。
- 两种情况下，它说的事实都由主控核实后才采纳。

## 11. 圆桌

需要各可用独立参与方分别给意见时，读 `references/roundtable.md`。
