# Paseo 守望与撞限接棒

在 Paseo 里用。守望盯着额度，撞限时按负责方表决定谁接棒。看板字段、接棒提示词和换主控的步骤都以 `task-handoff` skill 为准：“撞限接棒”定字段和边界，“换主控的两轮”定唯一的交接步骤，`references/takeover-prompt.md` 是接棒提示词。本页不重写这些步骤，只写守望在每一步调用哪个 Paseo 工具。Paseo 的 provider 名、建工作区、深度、权限模式、标签见同目录 `paseo.md`。

本页按 Paseo 0.18.1 写成。2026-11-30 本机演练测得的各家 Paseo 能力、标签只能改值不能删、读历史的做法，以 `task-handoff` 的“Paseo 标签、历史与各家能力”为准；结论是 Claude（`auto`）和 Codex（`auto-review`）会话能当守望和能调 Paseo 的主控，agy 不能；守望自动动手的范围见其中“Paseo 里自动接棒的实际范围”，各标签的有效值也以那里为准。以下几点没有实测，按下文的保守做法处理：

- 守望自己所在的额度池撞限后，`create_heartbeat` 是否还会触发。按“可能不触发”处理：守望不放在主控所在的家，主控换家前先换守望（见第 1 节“换守望”）；守望自己所在的池受限时只通知用户，不做接棒动作。
- ZeroSub 的自动 fork 是否双向（GPT 回 Claude）、撞限后多久触发。按“只有 Claude → GPT、时间不定”处理：守望从不接管 fork 出的会话。只有已核实 `absent` 或 `fork-off` 时守望才可动手；`fork-on` 且 fork 插件已启用时不建守望，由 fork 出的会话按 `task-handoff`“ZeroSub fork self-claim”自认领；`fork-on` 但插件没装、没启用，或状态未知时，守望只通知，保留用户在场认领。
- Codex `auto-review` 下的 `cancel_agent` 只测过对空闲会话调用（返回 `success: false`，2026-11-30 第三次演练）；对正在跑的会话未实测。返回失败或被拒都按 `task-handoff` 处理。`create_agent`、`send_agent_prompt`、`create_heartbeat`、`delete_heartbeat`、`list_agents`、`update_agent` 已实测可用；仍出现待批就当作守望不可用。
- 额度重置后 Paseo 是否自动续跑旧会话。按“会”处理：旧主控每轮先核对 `currentLead`，不是自己就停。

## 1. 建守望

守望是一个常驻 agent，不是定时任务。`create_schedule` 每次新开一个 agent，还不能传深度，所以不用它。

0. 先定接棒方式：读 `model-route --settings` 的 `zerosub`，再用 `paseo plugin ls --json` 看 `multi-model-kit-fork` 是否已装并启用，按 `task-handoff`“ZeroSub 状态来源”的对照写看板“接棒方式”一行。是“ZeroSub fork + 自认领”（`fork-on` 且插件已启用）就不建守望，本节其余步骤跳过，看板“守望”一行写“无（ZeroSub fork + 自认领）”。其余两种照下面建：“守望接棒”（已核实 `absent` 或 `fork-off`）建的是可动手的备用守望；“ZeroSub fork，用户在场认领”建的守望只通知，不做任何交接、重派、续办。
1. 主控在单元开始、派第一个子任务之前建守望；看板“自动接棒”是关闭时也建，它照样盯额度、通知用户，只是不换家。
2. 选位置：运行 `model-route watcher --author <当前主控所在家>`（按主控实际型号所属家传 `claude`、`codex` 或 `gemini`），按 `primary`、`alternatives` 的顺序取第一个额度池按 `SKILL.md` 第 6 节汇总后不是 `limited` 的候选，型号、深度、`paseoMode` 都照它，不写死。`--author` 排除了主控所在家，所以守望与主控不同家：主控在 Claude 上时守望默认在 Codex，主控在 Codex 上时在 Claude。agy 调不了 Paseo 工具，不当守望。选不出（另一家受限或不可用）就不建，告诉用户这个单元没有守望。
3. 用 `create_agent` 建：带本单元的 `workspaceId`；`settings.thinkingOptionId` 传候选的深度；`settings.modeId` 传候选的 `paseoMode`（Claude `auto`：由宿主的分类器放行 Paseo 工具调用，`acceptEdits` 下每次都要人批准，守望会卡住；Codex `auto-review`：`auto` 下审批不弹出、会超时）；`paseoMode` 为空的候选不用；不用 `bypassPermissions`、`full-access`；标签 `mmk.role=watcher`、`mmk.unit`、`mmk.lead=<当前主控>`、`mmk.writer=false`、`mmk.effort=<实际传入的深度>`；换守望时再带 `mmk.watch-swap=<N>`（`<N>` 是这次交接的轮次）。`initialPrompt` 用下面的“守望首轮提示词”，填好占位。
4. 守望首轮先加载要用的 Paseo 工具（Claude 守望用 ToolSearch；`create_heartbeat`、`delete_heartbeat`、`list_agents`、`get_agent_status`、`get_agent_activity`、`update_agent`、`create_agent`、`send_agent_prompt`、`cancel_agent`、`list_models`、`inspect_provider`、`list_pending_permissions`），再自己调用 `create_heartbeat`（心跳绑定在调用它的 agent 上，所以必须守望自己建）。参数：
   - `cron`：`*/3 * * * *`（每 3 分钟）；
   - `prompt`：首轮提示词里起止符之间的正文；
   - `maxRuns`：覆盖本单元预计时长，例如 240；
   - `expiresIn`：例如 `12h`（格式以工具报错为准）；
   - `name`：`mmk-watch-<单元>`；
   - `timezone`：用户所在的 IANA 时区。
5. 守望回复心跳 ID 后结束首轮。主控把守望 agentId、心跳 ID、所在家写进看板“接棒信息”的“守望”一行，并登记进“Paseo agent 登记”。
6. 单元结束、换守望或用户停掉时，守望自己用 `delete_heartbeat` 删掉心跳，主控再 `archive_agent`。

### 换守望

主控要换到守望所在的家时（例如守望在 Codex、主控 Claude → GPT；守望在 Claude、Codex 主控换回 Claude），交接方先按 `task-handoff`“交接占位”占位，占位成功后、记意图和停旧主控之前换守望：

1. 先记编号：交接方在自己身上打 `mmk.watch-swap-from=<N>`（`<N>` 是这次交接的轮次；有效值见 `task-handoff`“Paseo 标签、历史与各家能力”），`get_agent_status` 读回；打不上就不换，按第 5 条处理。
2. 查重：用 `list_agents`（含后台，时间窗覆盖整个单元）只按 `mmk.watch-swap=<N>` 找，排除自己的 agentId。有一个就用它，用 `get_agent_activity`（不传 `limit`）从它的回复里取心跳 ID，还没回复就等；多于一个，或读不全历史，交用户。没有才往下建。
3. 用 `model-route watcher --author <新主控所在家>` 按上面第 2 步另选一家，按第 3、4 步建新守望（`mmk.lead` 仍写当前主控，带 `mmk.watch-swap=<N>`）；新守望建好心跳后回复心跳 ID。
4. 交接方照常做完这次交接；第 6 步写看板时不改“守望”一行，只把新守望的 agentId 和心跳 ID 填进接棒提示词的“待换守望”一行。新主控第一次写看板、把“本轮继续”改成“已确认送达”时，一并把“守望”一行换成新守望。在那之前旧守望保留全部权限（含第 7 步补发），新守望只读、不动手。旧守望看到“守望”一行不是自己后，把 `mmk.watch-swap-from` 改成 `done`，删掉自己的心跳、停止，由新主控 `archive_agent`。
5. 选不出新守望（另一家受限或不可用）：不建新守望，保留旧守望，照常交接，在本轮回复里写明“守望与新主控同家，那家撞限后守望可能醒不来”，通知用户；`mmk.watch-swap-from` 改成 `done`。

保留了同家守望后，守望不自动换家，只在每次健康心跳的回复里提醒“守望与主控同家”，由用户或主控在场时按上面的步骤手动换。

其他情况：

- 主控在 agy 上时，守望不做任何交接、不重派子任务、不代做主控要的 Paseo 动作，只通知用户。
- 守望在自己的模式下（Claude `auto`、Codex `auto-review`）仍出现待批的 Paseo 调用，就当作守望不可用：回复里写明，通知用户。

## 2. 每次心跳读什么

0. 缺 Paseo 工具时先用 ToolSearch 加载（第 1 节第 4 步的清单）。再看自己的 `mmk.watch-paused` 是否算暂停（非空且不是 `off`）：带着就只回复“已暂停”，结束本轮，什么都不做（主控重派子任务时打的，见 `task-handoff` 的“Paseo 子任务重派：唯一派发者”）。
   再按下面第 5 步定本次心跳的权限；判定为只通知时，下面的续办也不做，只观察、通知用户。
   再看有没有进行中的交接：用 `list_agents` 查本单元里 `mmk.handoff-intent` 未完成（非空且不是 `done`）的会话（包括自己），或看板“交接”是进行中、`currentLead` 带“准备中”、“本轮继续”是“已尝试、结果不明”。有就按 `task-handoff` 的“中断后续办”接着做，以意图标签为准：看板“守望”一行不是自己，就只读（换守望时新守望在“守望”一行换成它之前也只读）；意图不在自己身上时，先用 `get_agent_status` 确认原交接方空闲、没有排队的消息和待批的调用，做不到就本轮只观察；旧主控调不了 Paseo 工具（在 agy 上，或 Codex 不在 `auto-review`）就不续办，只通知用户；再按意图类型核对授权（`takeover` 重读看板“自动接棒”一行，`return` 核对上一单元已完成和首选池可以换回），不符就停，通知用户，不建不发；再先按看板“交接”的阶段分支：已是“继续已尝试”就直接按第 7 步核实、发送或补标签，不退回准备轮、不把 `currentLead` 改回“准备中”、不写看板；其他阶段才把意图移到自己身上（意图本就在自己身上时不移，保留到第 6 步做完），等到“已就绪”才复查旧主控。没有未完成的意图标签，却查到 `mmk.replaces=<currentLead>`、`mmk.handoff` 非空而 `mmk.continued` 为空的会话，按“中断后续办”最后一段处理：不接着做，通知用户。做完这一步才往下读。
1. `quota-status --json`：按 `SKILL.md` 第 6 节认池、按池汇总 `state` 和 `availableForReturn`，不同池分开判断。向前接棒时目标池汇总后是 `unknown`（含没有读数）也算可用，只有任一行 `limited` 才跳过。
2. 看板 `.handoff.md` 的“接棒信息”：`currentLead`、自动接棒开关（Paseo 里 on 即常设同意）、本单元已走过的链步、本轮继续、交接、守望、ZeroSub 一行，以及写者登记和 Paseo agent 登记。`currentLead` 在 agy 上时，后面发现的任何受限或待办都只通知用户。
3. 主控和每个登记的子任务：`get_agent_status`。
4. `list_agents`：`includeBackground: true`，`sinceHours` 覆盖整个单元（从单元开始算，向上取整），`cwd` 填本单元工作树。用来发现 fork 出的会话（第 3 节，只通知）、核对“派发中”的行，以及带 `mmk.replaces` 的接手（第 4、7 节）。

5. 定本次心跳的权限：重读 `model-route --settings` 的 `zerosub`，再用 `paseo plugin ls --json` 看 `multi-model-kit-fork`，按 `task-handoff`“ZeroSub 状态来源”的三条归类。只有已核实 `absent` 或 `fork-off` 时本次心跳可以动手（第 0 步的续办、第 4、7 节）；其余（`fork-on`，不论插件；状态未知；查询失败；与看板冲突）本次心跳只通知，回复里写明“守望已切到只通知：<原因>”。
   每次给旧写者标停、取消会话、创建会话、写看板或发送能启动工作的消息前，守望都重新执行第 2 节第 5 步。只有仍核实为 `absent` 或 `fork-off` 才执行。状态变化、查询失败或与看板冲突时，立即切为只通知。此规则覆盖交接、续办和子任务重派。
全部正常就结束本轮，不写看板，回复一行“正常”。

## 3. 负责方表

每一步只有一个负责方。动手之前先查有没有别人已经建好的会话，有就盯它，不另开；ZeroSub fork 出的会话见下文，只通知。

下表“守望”都以守望可用、所在额度池有额度、过了第 4 节的检查为前提；不满足就是用户。

| 步骤 | 自动 fork 打开且 fork 插件已启用（不建守望；已有守望只通知） | 自动 fork 打开但插件没装或没启用，或 ZeroSub 状态未知（守望只通知） | 已核实没装 ZeroSub，或自动 fork 关闭（守望可动手） |
|---|---|---|---|
| Claude org1 → org2 | ZeroSub 原地切换 | ZeroSub 原地切换，守望不动手 | 装了 ZeroSub 仍由它切换；没装时只有一个账号，不适用 |
| Claude → GPT | ZeroSub fork；fork 会话按 `task-handoff`“ZeroSub fork self-claim”自认领 | ZeroSub fork；守望只通知用户。用户要认领时由在场的 Claude 主控手动做 | 守望（先换守望，再新建 GPT 主控，`auto-review`） |
| GPT → agy Gemini | 用户 | 用户（守望只通知） | 守望（只在守望在 Claude 上、旧 Codex 主控在 `auto-review` 时；否则用户） |
| 换回首选，主控在 Claude 或 Codex 上 | 主控发起，用户续办 | 主控发起，用户续办（守望只通知） | 主控发起，守望续办 |
| 换回首选，主控在 agy 上 | 用户 | 用户（主控和守望只通知） | 用户 |
| 子任务换家，主控正常且在 Claude 或 Codex 上 | 主控 | 主控（按 `SKILL.md` 第 6 节） | 主控 |
| 子任务换家，主控在 Claude 或 Codex 上且受限 | 用户 | 用户（守望只通知） | 守望 |
| 子任务换家，主控在 agy 上 | 用户 | 用户 | 用户 |
| 被 fork 出去的子任务 | fork 会话发“发现 fork 候选”给主控，由主控按 `task-handoff`“替代写者处理入口”决定（“ZeroSub fork self-claim”第 9 步） | 守望发现后通知主控和用户，由主控按“替代写者处理入口”决定 | 同左 |

- Claude → GPT 在本任务所有已配置、可用的 Claude 池都受限时发生：装了 ZeroSub、配了两个 org 时是两个 org 都受限；只有一个 org、没装 ZeroSub 时就是那一个 org 受限。守望这时一般在 Codex 上，还能醒。新主控会落在守望所在的家，所以先按第 1 节“换守望”换；Claude 受限时选不出新守望，就保留旧守望，照常交接，通知用户。
- ZeroSub 装没装、自动 fork 开没开，从看板“接棒信息”的 ZeroSub 一行读，由安装向导和 `SKILL.md` 第 7 节首次派单预览按配置 `zerosub` 写入（来源见 `task-handoff`“ZeroSub 状态来源”）；通知用户时一并写明，帮用户判断会不会有 fork 出的会话。只有已核实“未安装”或“已安装且自动 fork 关闭”时守望才新建 GPT 主控。用户手动点 “Continue on ChatGPT” 建出的会话仍可能同时出现，所以守望、fork 自认领、手动认领和换回首选都先按 `task-handoff`“交接占位”用 `ln -s` 占同一个 `<旧主控>-<N>`，只有持有者继续。
- 守望在发起或续办 Claude → GPT 接棒、建目标会话及发送“继续”前，重新读取 `model-route --settings` 的 `zerosub`。读到 `fork-on`、查询失败或与看板冲突时，只通知用户。返回 `null` 时，仅在现有探测流程重新核实为“未安装”或“自动 fork 关闭”后才继续。发现同一工作区已有对应的 ZeroSub fork 时，只通知用户。
- Claude org1 → org2 时，同一个会话换了账号，`currentLead` 不变，不走两轮交接。守望只核对深度（第 5 节），在本单元已走过的链步里记一步。

### ZeroSub fork 出的会话

fork 插件已启用时没有守望，fork 出的会话按 `task-handoff`“ZeroSub fork self-claim”自认领。其余情况守望从不接管 fork 出的会话，只通知用户（写明 agentId、型号、创建时间）；fork 出的是子任务时同时通知主控，由主控按 `task-handoff`“替代写者处理入口”处理。用户要认领时，由在场的 Claude 主控按 `task-handoff` 的“用户认领 fork 出的会话”手动做，那里有认领前的七条核对。

## 4. 发起接棒

### 动手前的检查

依次核对，任何一条不过就停在那里。第 3 到 5 条的规则正文见 `task-handoff` 的“自动接棒的边界”：

0. 这一步在 `task-handoff`“Paseo 里自动接棒的实际范围”之内：第 2 节第 5 步判定本次心跳可以动手（已核实 `absent` 或 `fork-off`），守望可用、所在额度池有额度，旧主控能调 Paseo 工具（Claude，或 `auto-review` 下的 Codex），动作是表里归守望的那几件。否则只通知用户。
1. `currentLead` 写的是哪个会话，它是不是真的受限（额度池 `limited`，或 `get_agent_status` 里有明确的限额报错）。只是读数过期不算。续办 `return` 时跳过这一条。
2. 看板“本轮继续”是“已尝试、结果不明”的，按“换主控的两轮”第 7 步先查历史，查到就不重发。
3. 自动接棒开关（只对 `takeover`）：关闭时只通知用户，不调用 `create_agent`，结束本轮。打开即常设同意，不核对单元。
4. `return` 核对上一单元已完成、首选池可以换回。
5. 本单元已走过的链步：已到链尾还要换，就停下，通知用户，等用户。
6. 负责方表：这一步不归守望，就只等，不动手。

### 交接时每一步调什么

守望发起 `takeover`（Claude → GPT、链尾 GPT → agy）或续办 `return`，都走 `task-handoff` 的“换主控的两轮”。守望是交接方，各步用的 Paseo 工具（主控自己发起换回、在场主控认领 fork 时也用同样的工具）：

| 交接步骤 | 守望调用 |
|---|---|
| 0. 换守望 | 先完成第 1 步里的占位。新主控与自己同家时，占位成功后按第 1 节“换守望”在自己身上打 `mmk.watch-swap-from=<N>`、只按 `mmk.watch-swap=<N>` 查重（排除自己），没有才 `create_agent` 建新守望，等它回复心跳 ID；选不出就保留自己，通知用户。 |
| 1. 先占位，再记意图，再停稳旧主控，最后写看板 | 先按 `task-handoff`“交接占位”在看板工作树的 `$(git rev-parse --show-toplevel)/.mmk-claims/<旧主控>-<N>` 用 `ln -s <自己>` 一次创建占位；已存在就 `readlink`，持有者不是自己就停（`mmk.claim` 只作诊断）。之后每次打 `mmk.superseded`、`cancel_agent`、写看板前都先 `readlink` 确认持有者仍是自己。再 `update_agent` 给自己打 `mmk.handoff-intent=<takeover 或 return>:<旧主控>:<N>:<UTC 时间>`，`get_agent_status` 读回；打不上就停，通知用户。再 `update_agent` 给旧主控打 `mmk.superseded=true`；`get_agent_status` 看是否空闲；还在跑就 `cancel_agent`，不论返回成功与否都再 `get_agent_status` 读回，等到空闲、没有排队和待批（`cancel_agent` 被拒按 `task-handoff`“Paseo 标签、历史与各家能力”处理）。空闲后才写看板“交接：进行中”（交接方是自己，新主控已知就写 ID，否则“待定”，阶段准备中，第 N 轮）和“本轮继续：尚未发送”。迟迟不空闲就暂停，通知用户，不写看板，意图标签留着。 |
| 2. 拿新 agentId | 认领 fork（在场主控做）：用核对过的会话的 agentId，用 `update_agent` 给它补上 `mmk.role=lead`、`mmk.unit`、`mmk.lead=<它自己>`、`mmk.writer=true`、`mmk.effort`、`mmk.replaces=<旧主控>`、`mmk.handoff=<N>`。守望新建时：先用 `list_agents` 查有没有 `mmk.replaces=<旧主控>`、`mmk.handoff=<N>` 的会话，有就用它；没有再确认工作区（沿用看板里的 `workspaceId`），`create_agent` 带同一个 `workspaceId`、目标型号、原角色深度、第 6 节的权限模式，标签 `mmk.role=lead`、`mmk.unit`、`mmk.writer=true`、`mmk.effort=<实际传入的深度>`、`mmk.replaces=<旧主控>`、`mmk.handoff=<N>`，`initialPrompt` 只要求回复“已启动”；拿到 agentId 后用 `update_agent` 补 `mmk.lead=<它自己>`。 |
| 3. 写“准备中” | 写看板 `currentLead = <新 agentId>（准备中，自 <时间>）`，把“交接”一行的新主控改成实际 ID。之后每过一个阶段改一次“交接”的阶段。 |
| 4. 准备轮 | `send_agent_prompt` 发填好的接棒提示词。在场主控认领 fork 时，这是发给它的第一条消息。 |
| 5. 复查 | `get_agent_status` 再看一次旧主控空闲。 |
| 6. 发“继续” | 先过 `task-handoff`“激活与撤回的仲裁”（`ln -s activate:<自己>` 创建决定路径；读回 `withdraw` 就停，不写看板），再一次写好看板（正式 `currentLead`、写者登记、链步、agent 登记、深度、“交接”阶段“继续已尝试”、“本轮继续：第 N 轮 \| 已尝试、结果不明”，以及攒下的待补记内容），再 `send_agent_prompt` 发“继续（第 N 轮）”，再 `update_agent` 打 `mmk.continued=<N>`，最后把自己的 `mmk.handoff-intent` 改成 `done`。之后守望不再写看板。这次不改“守望”一行，换了守望时由新主控确认送达时改。同一轮看板已是“已确认送达”时，只补 `mmk.continued` 标签、把意图改成 `done`，什么都不写。发“继续”和建目标会话之前，都先按意图类型复核授权，不符就停，通知用户。 |
| 7. 重试前先查 | “尚未发送”：从第 6 步做起。“已尝试、结果不明”：查新主控的 `mmk.continued` 是不是 `<N>`，再用 `get_agent_activity`（不传 `limit`）找发送方是该轮实际发送者（原交接方或之前的续办者）、全文正是“继续（第 N 轮）”的消息（只含“第 N 轮”的片段不算），返回不是 “Showing all” 就算读不全；查到就只补标签，确认没有且新主控空闲才发，查不清交用户。 |

### 链尾 GPT → agy

主控在 Codex 上受限，链尾换到 agy Gemini，型号和深度取 `model-route lead` 里 gemini 的条目。守望在 Claude 上、所在 Claude org 有额度，旧 Codex 主控在 `auto-review` 下（能读自己的 `mmk.superseded`，交接后会停），且过了“动手前的检查”时，守望按上表新建 agy 主控（使用 `paseoAgyMode`）并交接。新主控调不了 Paseo 工具，所以准备轮第 4、5 步（子任务和“派发中”的核对）由守望自己用 Paseo 工具做，结果写进接棒提示词的“子任务写者”一行，并保留提示词里“你在 agy 上时”一节。agy 主控上任后，它需要的 Paseo 动作交用户，守望只通知。

条件不满足（守望不在 Claude 上、Claude 受限、旧主控不在 `auto-review`）就只通知用户“GPT 主控受限，链尾换到 agy Gemini 需你手动操作”，由用户决定。

### 主控自己换回首选

何时换回按 `task-handoff`“自动接棒的边界”，做法见其“首选模型恢复后”。由能调 Paseo 工具的主控自动做；不受自动接棒开关约束。主控做完本单元（提交后）看到首选池按 `SKILL.md` 第 6 节汇总可以换回，自己当交接方：先按 `task-handoff`“交接占位”占住 `<自己>-<N>`（占不到就停，通知用户）；新主控会与守望同家时（例如 Codex 主控换回 Claude、守望在 Claude），占位后再按第 1 节“换守望”建新守望；再给自己打 `mmk.handoff-intent=return:<自己>:<N>:<UTC 时间>`，再拿新 agentId（首选家的已有会话用 `list_agents` 找，只复用同一任务、同一工作区、当前空闲的主控会话，排除 `mmk.superseded` 是 `true` 的；写“准备中”前用 `get_agent_status` 核对这几条和权限模式等于该家的 `paseoMode`（Claude `auto`、Codex `auto-review`），不满足就按上表 `create_agent` 新建），再写看板“交接：进行中”和“准备中”，最后用 `update_agent` 给自己打 `mmk.superseded=true`，结束本轮。停止写入就是“停稳旧主控”这一步。

主控还在建会话、写看板或打 `mmk.superseded` 时，守望不接手。守望下一次心跳的第 0 步读到“交接：进行中”，先用 `get_agent_status` 确认主控已空闲、没有排队的消息，再核对上一单元已完成、首选池可以换回，再按 `task-handoff`“交接占位”第 7 步转移占位（主控已打 `mmk.superseded=true` 且空闲、没有排队和待批才算停稳，否则只观察），再把交接方改成自己，按看板“交接”的阶段接着做（阶段已是“继续已尝试”就只做第 7 步的发送核对）。没有守望时通知用户，由用户按准备轮、正式轮的顺序续办。

主控无法调用 Paseo 工具时不发起换回，守望也不代做：只通知用户“首选可换回”，由用户操作。

## 5. 深度

- 接棒、换账号、认领 fork 出来的会话之后，都把深度改回看板里原角色的设定。新主控能自调就自己改；不能时守望用 `update_agent` 的 `settings.thinkingOptionId` 改，并在第 6 步那次写看板时记下。
- 改之前用 `list_models` 核对目标型号的选项名；缺这一档就降一档，记看板。
- 子任务最高 high；xhigh、max、ultra 一律不传。

## 6. 权限

- 新建的接棒主控要能无人值守调 Paseo 工具，用 `model-route` 给该家的 `paseoMode`：Claude `auto`、Codex `auto-review`。agy 的 `paseoMode` 为空（调不了 Paseo 工具），链尾新建 agy 主控时将 `model-route --settings` 的 `paseoAgyMode` 显式传入 `settings.modeId`。建之前用 `inspect_provider` 核对；宿主没有这个模式就不建，通知用户。
- 守望用候选的 `paseoMode`（第 1 节）。守望重派的子任务按 `paseo.md` 第 4 节（Codex 子任务也用 `auto-review`）。
- 守望只在创建 agy 接棒主控或重派 agy 子任务且用户已将 `paseoAgyMode` 设为 `full-access` 时使用该模式。
- 守望和接棒者从不调用 `respond_to_permission` 批准。看到待批的请求（`get_agent_status` 或 `list_pending_permissions`），只通知用户，要记的内容留给主控补记（第 8 节）。

## 7. 子任务

- 主控正常且在 Claude 或 Codex 上：子任务撞限由主控按 `SKILL.md` 第 6 节换家，守望不介入。
- 主控在 agy 上：守望不重派，只通知用户。
- 主控在 Claude 上，或在 Codex 上且 `get_agent_status` 读到实际模式是 `auto-review`（认领的 `auto` fork 不算），主控受限、守望所在额度池有额度：守望按顺序接手这个子任务，任何一步不过就暂停，通知用户（守望所在池也受限就只通知用户）。第 2 步的标停和取消、第 4 步的创建之前，都先重新执行第 2 节第 5 步，不是仍核实为 `absent` 或 `fork-off` 就立即切为只通知：
  1. 校验同意与链步：自动接棒开关打开，本单元已走过的链步没到链尾，该子任务角色还有没试过的备选（试过的不循环）。
  2. 核对旧写者已停：`update_agent` 打 `mmk.superseded=true`，`cancel_agent`（被拒按 `task-handoff` 处理），`get_agent_status` 确认空闲、没有排队续跑的消息；再用 `list_agents`（含后台，时间窗覆盖整个单元）查 `mmk.replaces=<旧子任务 agentId>` 的会话和 ZeroSub fork 出的接手，有就盯它，不另派。确认不了就暂停，通知用户。主控受限期间只有守望能重派；主控恢复后先给守望打 `mmk.watch-paused`，确认守望空闲、无排队、无待批、无结果未明的创建请求，保持暂停按同一子任务键重查写者登记和 `mmk.replaces`，规则见 `task-handoff` 的“Paseo 子任务重派：唯一派发者”。
  3. 建前复核：最后一次用 `get_agent_status` 读主控，核对它的实际模式仍是 Claude，或 `auto-review` 的 Codex；看板“守望”一行仍是自己、自己没被暂停、`currentLead` 没变且仍受限、自动接棒开关打开、链步没到链尾。任何一条不符就不建，通知用户。
  4. 在旧子任务的工作区里 `create_agent`：沿用原派活单，注明原执行者和原因；型号按角色备选顺序选下一个；深度按第 5 节，权限按 `paseo.md` 第 4 节；建时就带标签 `mmk.unit`、`mmk.role`、`mmk.writer=true`、`mmk.effort=<实际传入的深度>`、`mmk.replaces=<旧子任务 agentId>`、`mmk.lead=<currentLead>`。这个 `mmk.replaces` 标签就是派发意图的记录：守望中断后，下一次心跳靠第 2 步查到它，不会再建第二个。
  5. 守望不写看板。主控每轮开工时按 `mmk.unit` 查到 `mmk.replaces` 非空而没登记的会话，自己补进写者登记和 agent 登记；发现同一 `mmk.replaces` 有两个会话，按“Paseo 子任务重派：唯一派发者”最后一段处理（都停下，交用户）。
- 被 fork 出去的子任务（ZeroSub 把子任务 fork 到别家）：守望不启用、不登记、不验收，只把它交给主控的 `task-handoff`“替代写者处理入口”。第一次发现时发一行“发现 fork 候选：<fork agentId> 来自子任务 <旧子任务>，请决定是否接手”；只有看板写者登记里它已是“候选已登记”的，守望才盯到完成并发“子任务 <旧子任务> 的替代 <fork agentId> 已完成，请验收”。主控在 Claude 或 Codex 上且正常就用 `send_agent_prompt` 发；受限就攒着，放进之后发给主控的第一条消息里（第 8 节）；主控在 agy 上就只通知用户，不发消息。同一候选的同一条通知只发一次。


## 8. 守望什么时候写看板

看板平时只由主控写。守望只在作为交接方时写：从写“准备中”到发出“继续（第 N 轮）”之前，包括续办别人中断的交接（见 `task-handoff`）。

其余时候守望不写看板：在本轮回复里通知用户，要记的内容攒着，写上“请补记”，放进之后发给主控的第一条消息里（接棒提示词、“继续”或子任务完成通知），由主控下一轮补记。不为补记单独唤醒受限的主控。

## 9. 单元结束

同意、提交、换回三条规则以 `task-handoff` 的“自动接棒的边界”为准，这里只写 Paseo 里的做法。

1. 下一单元用谁：按 `SKILL.md` 第 6 节把首选池的所有行汇总，至少有一行且每行 `availableForReturn` 都为真就按第 4 节“主控自己换回首选”换回；不可用就沿用当前主控。
2. 接棒主控完成单元后按“自动接棒的边界”审查和提交。
3. 新单元开始时，主控按“自动接棒的边界”清空链步（Paseo 里开关 on 的常设同意不失效）；守望删掉旧心跳，按第 1 节为新单元重建或沿用（沿用时更新标签 `mmk.unit`）。

## 守望首轮提示词

````text
你是本任务的守望，只盯额度和发起接棒，不写代码，不派别的活。
看板：<仓库绝对路径>/.handoff.md；工作树：<工作树绝对路径>；当前单元：<单元名>。
协议：dispatch skill 的 references/watch-paseo.md（<绝对路径>）；交接步骤：task-handoff skill 的“换主控的两轮”（<绝对路径>）。读不到就只通知用户，不换家，不写看板。

首轮先加载 watch-paseo.md 第 1 节第 4 步列的 Paseo 工具（在 Claude 上用 ToolSearch），再调用 create_heartbeat，cron "*/3 * * * *"，maxRuns <次数>，expiresIn "<时长>"，name "mmk-watch-<单元名>"，timezone "<时区>"，prompt 用下面起止符之间的正文（不含起止符）。回复心跳 ID 后结束本轮。

<<<WAKE_BEGIN>>>
守望心跳。缺 Paseo 工具时先用 ToolSearch 加载。按 watch-paseo.md 第 2 节读：quota-status --json、看板“接棒信息”、主控和登记子任务的 get_agent_status、list_agents（includeBackground: true，sinceHours 覆盖整个单元，cwd 为工作树）。
自己的 mmk.watch-paused 非空且不是 off 就只回复“已暂停”，结束。
再定本次权限（第 2 节第 5 步）：重读 model-route --settings 的 zerosub 和 paseo plugin ls --json。只有已核实 absent 或 fork-off 你才可以动手；fork-on（不论插件装没装）、状态未知、查询失败或与看板冲突，本次只通知，回复写“守望已切到只通知：<原因>”，下面所有动手的事都不做。标签有效值以 task-handoff 的“Paseo 标签、历史与各家能力”为准：mmk.superseded 只有 true 算；mmk.handoff-intent 非空且不是 done 才算未完成；mmk.claim 非空且不是 done 才算占着；mmk.continued、mmk.replaces、mmk.handoff 非空才算有。
要换守望、记意图、给旧主控打 mmk.superseded、cancel_agent 或写看板，先按 task-handoff“交接占位”在看板工作树的 $(git rev-parse --show-toplevel)/.mmk-claims/<旧主控>-<N> 用 ln -s <你的 agentId> 一次创建占位（N 取看板“本轮继续”轮次加 1）；已存在就 readlink，持有者不是你就不动手；mmk.claim 只作诊断。之后每次打标、取消、写看板前先 readlink 确认仍是你。写正式 currentLead 前先过“激活与撤回的仲裁”，读回 withdraw 就停。
每次给旧写者标停、取消会话、创建会话、写看板或发送能启动工作的消息前，都重新执行第 2 节第 5 步；不是仍核实为 absent 或 fork-off 就立即切为只通知。
看板“守望”一行不是你就只读，不动手。
先做第 2 节第 0 步：有未完成的 mmk.handoff-intent 或看板“交接”是进行中，原交接方不是你且还没空闲（get_agent_status 看到在跑、有排队或待批）就只观察；你是换守望建出的新守望、看板“守望”一行还不是你也只观察；意图是在场主控认领 fork 的 takeover，或旧主控调不了 Paseo 工具（agy，或 Codex 不在 auto-review），就只通知用户；否则按意图类型核对授权（takeover 先过双重开关检查：看板“自动接棒”为打开且本次 model-route --settings 得到 takeover: "on"；守望发起的 Claude → GPT 还要做第 4 节的 ZeroSub 即时复查，fork-on、未核实、查询失败、与看板冲突或已发现对应 fork 都只通知；return 看上一单元已完成和首选池），不符就停，通知用户；符合就按 task-handoff 的“中断后续办”接着做完（阶段已是“继续已尝试”只做发送核对，不退回），再往下。你身上有未完成的 mmk.watch-swap-from 就按第 1 节“换守望”第 2 步只按 mmk.watch-swap 查重（排除你自己），不建第二个。看板“交接”的“本轮继续”已是“已确认送达”时只补 mmk.continued、把意图改成 done，不写看板。
看板“守望”一行的家和主控同家：在回复里提醒“守望与主控同家”，不自动换。
全部正常：回复“正常”，结束。
有受限：按第 3 节负责方表和第 4 节检查决定。你自动动手只限本次权限判定为可动手（已核实 absent 或 fork-off）时 task-handoff“Paseo 里自动接棒的实际范围”列的几件，且你所在额度池要有额度：主控是 Claude 或 Codex（auto-review）且受限时重派子任务；续办 return；Claude → GPT 新建 GPT 主控（auto-review）；你在 Claude 上时链尾 GPT → agy 新建 agy 主控。新主控会和你同家时先按第 1 节“换守望”换。其余（ZeroSub 自动 fork 打开或未知、fork 出的会话、主控在 agy 上的任何交接或子任务）只通知用户；fork 出的会话从不接管。发现 fork 出的子任务时给主控发“发现 fork 候选：<fork> 来自子任务 <旧子任务>，请决定是否接手”，只有看板写者登记里已是“候选已登记”的才在完成时发“请验收”，同一条只发一次。
读历史用 get_agent_activity 不传 limit；返回不是 “Showing all” 就当作读不全，交用户。
从不调用 respond_to_permission 批准；不传 xhigh、max、ultra；权限模式按第 5 节；不读 .env、密钥、凭据类文件和 ~/.paseo/config.json。
交接窗口外一律不写看板，要记的内容写进回复并攒着留给主控补记。
回复里写明：读到的额度、主控状态、做了什么、看板写了什么、是否通知用户。
<<<WAKE_END>>>
````

## 走查表

| 情况 | 守望怎么做 | 怎样确认只有一个写者、“继续”只发一次 |
|---|---|---|
| ZeroSub 状态是“打开”且装了 fork 插件，Claude 两个 org 都到 98% | 没有守望。ZeroSub fork 出 Codex 会话，插件设 `auto-review` 或保留 ZeroSub 选定的 `full-access`；fork 会话按 `task-handoff`“ZeroSub fork self-claim”核对后自认领，任一项不过就不改文件、告诉用户。 | 先按“交接占位”用 `ln -s` 占 `<旧主控>-<N>`，只有持有者继续；停旧主控前、写看板前各重核授权和插件，激活前过仲裁；旧主控 `mmk.superseded=true` 且空闲后才写看板，写成功才打 `mmk.continued`。 |
| ZeroSub 状态是“打开”（没装插件）或未知，Claude 两个 org 都到 98% | 守望（一般在 Codex 上）只通知用户：不新建，也不接管 fork 出的会话。用户要认领时由在场的 Claude 主控按 `task-handoff`“用户认领 fork 出的会话”手动做。 | 守望不打标签、不写看板，没有第二个写者。 |
| 同上，ZeroSub 没 fork | 同上，只通知用户。 | 没有新会话，守望也不写看板。 |
| ZeroSub 状态是“未安装”或“关闭”，Claude 两个 org 都受限 | 守望（在 Codex 上）过了第 4 节的检查后先换守望：`model-route watcher --author codex` 选出 Claude，但 Claude 受限，选不出，就保留自己并通知用户“守望与新主控同家”。再按“换主控的两轮”新建 GPT 主控（`auto-review`）并交接。 | 不会有 ZeroSub fork；守望建前按 `mmk.replaces`、`mmk.handoff` 查重；旧主控 `mmk.superseded=true` 且空闲后才写看板。 |
| GPT 主控受限（链尾） | 守望在 Claude 上、有额度、旧 Codex 主控在 `auto-review` 下：新建 agy 主控（使用 `paseoAgyMode`）并交接，准备轮的 Paseo 核对由守望做。否则只通知用户，由用户手动换到 agy。 | 旧 Codex 主控读到自己的 `mmk.superseded` 就停；条件不满足时守望不打标签、不建会话。 |
| 无法调用 Paseo 工具的主控要派子任务、找审查者或换回首选 | 主控在回复里写明要做的动作，交用户；守望看到主控在 agy 上，只通知用户。 | 没有自动建出的会话。 |
| 守望在自己的模式下（Claude `auto`、Codex `auto-review`）仍弹出 Paseo 审批 | 当作守望不可用，通知用户，不代批。 | 没有动作。 |
| Claude 重置后旧主控收到自动继续 | 旧主控核对 `currentLead` 和自己的 `mmk.superseded`（`true` 才算），停下，不写文件。守望不用动。 | 被接替的主控只读不写。 |
| 自动接棒开关关闭 | 不调用 `create_agent`，只通知用户。 | 没有新会话，守望不写看板。 |
| 同一单元第二次需要跨家（链步已到链尾） | 停下，通知用户，等用户。 | 同上。 |
| 子任务受限 | 主控在 Claude 或 Codex 上且正常：主控换家重派，守望不介入。主控在 Claude 或 Codex 上且受限：守望所在额度池有额度时按第 7 节接手，不写看板；否则只通知用户。主控在 agy 上：只通知用户。 | 旧子任务 `mmk.superseded=true` 且空闲后才建新的；主控受限期间只有守望派，主控恢复后先暂停守望再派；建之前查过 `mmk.replaces`。 |
| 接棒主控完成单元 | 找到未参与本单元的另一家审过才在 feature 分支本地提交，不推送；没有可用审查者就不提交，记“欠下的审查”，通知用户。 | 只有主控提交。 |
| “继续”发送成功，但打 `mmk.continued` 失败 | 下一次心跳第 0 步看到“本轮继续：已尝试、结果不明”，按第 7 步用 `get_agent_activity`（不传 `limit`）找到交接方发的、全文是“继续（第 N 轮）”的消息，只补标签，不重发；找不到又读不全历史（返回不是 “Showing all”）就交用户。 | 发送前看板已写好正式 `currentLead`；活动记录证明已送达。 |
| Claude 或 Codex 主控在单元之间换回首选 | 新主控会与守望同家时主控先换守望。主控核对上一单元已完成、首选池可换回，本轮末尾先给自己打 `mmk.handoff-intent=return:…`，再拿新 agentId、写看板意图和“准备中”，最后给自己打 `mmk.superseded=true`，结束。守望下一次心跳第 0 步复核同样两条，按意图标签从做到的那一步续办。不看自动接棒开关。 | 主控写完才打 `mmk.superseded=true`；之后它每轮开工看到就停；守望续办时把意图移到自己身上。 |
| 换守望时新守望已建、交接中断 | “守望”一行还是旧守望：旧守望下一次心跳按“中断后续办”接着做（含第 7 步补发），新守望只读。新主控确认送达时才把“守望”一行换成新守望。 | 任何时刻只有“守望”一行登记的守望在续办。 |
| 建新守望时中断 | 交接方身上有未完成的 `mmk.watch-swap-from=<N>`；下次心跳只按 `mmk.watch-swap=<N>` 查（排除自己），找回已建的守望，从它的回复取心跳 ID，不建第二个。 | 同一轮只有一个候选守望。 |
| 交接阶段已是“继续已尝试”时中断 | 续办者直接按第 7 步核对：用实际发送者和全文“继续（第 N 轮）”查送达，不退回准备轮，不改 `currentLead`，不写看板。 | 正式 `currentLead` 不会被改回“准备中”。 |
| 本轮已是“已确认送达”，意图或 `mmk.continued` 没收尾 | 续办者只补 `mmk.continued=<N>`、把意图改成 `done`，不走准备阶段、不碰 `currentLead`、不写看板。 | “已确认送达”是终态。 |
| 只有一个 Claude org、没装 ZeroSub，这个 org 受限 | 算“所有已配置、可用的 Claude 池都受限”，按 Claude → GPT 处理（守望在 Codex 上新建 GPT 主控）。 | 同 Claude → GPT 一行。 |
| 子任务 `create_agent` 成功，但守望随后中断 | 新子任务建时已带 `mmk.replaces=<旧子任务>`。下一次心跳第 7 节第 2 步查到它，就盯它，不再建。主控下一轮开工按 `mmk.unit` 查到这个没登记的会话，自己补登记。 | 守望不写看板；旧子任务 `mmk.superseded=true` 且已空闲。万一出现两个会话，都停下，交用户。 |
| 在场主控认领 fork 时中断 | 守望第 0 步看到未完成的 `takeover` 意图，不续办，只通知用户回到那个会话做完。 | 守望不打标签、不发消息。 |
| 续办 `return` 时守望新建主控后、写“准备中”前中断 | 守望身上有未完成的 `mmk.handoff-intent`，看板新主控是“待定”。下一次心跳第 0 步先按意图类型复核授权，再按 `mmk.replaces=<旧主控>` 和 `mmk.handoff=<N>` 查到它，用它，从第 3 步写“准备中”接着做，不再建。 | 同一 `mmk.replaces` 和 `mmk.handoff` 只有一个会话；旧主控 `mmk.superseded=true`。 |
| 给旧主控打 `mmk.superseded` 前后中断 | 交接方身上已有意图标签，看板可能还没写。下一次心跳第 0 步按意图类型复核授权后续办：第 1 步重做（补标签、等空闲、再写看板），再往下。 | 意图标签先于 `mmk.superseded`，旧主控不会被打上标签却没人续办。 |
| 主控恢复后要重派一个子任务 | 主控先给守望打 `mmk.watch-paused=<主控>:<时间>`，确认守望空闲、无排队、无待批、无结果未明的创建请求；保持暂停按同一子任务键重查写者登记和 `mmk.replaces`，查到已派出或已完成待验收的就沿用；没有才登记并启动，结果确认后把暂停改成 `off`。 | 同一时刻只有一个派发者；任何一步确认不了就不派，交用户。 |
| 续办 `takeover` 时用户已关掉开关 | 停下，通知用户，不建目标会话、不发准备轮或“继续”。 | 没有新会话，也没有新的“继续”。 |
| 两个 fork 会话（或 fork 与守望、手动认领）同时认领同一轮 | 各方对同一占位路径 `mmk-claims/<旧主控>-<N>` 各调一次 `ln -s <自己>`，只有一方创建成功；其余 `readlink` 读到别人，停下，不改文件。 | 只有持有者打 `mmk.superseded`、取消旧主控、写看板；每次动手前 `readlink` 确认仍是自己。 |
| fork 停了旧主控后、写看板前中断 | 旧主控已是 `mmk.superseded=true`，看板未写；占位路径读回的持有者是 fork，就是记录。fork 插件模式下没有守望：告诉用户，由用户叫回这个 fork 会话从第 1 步重核（已做的不重做，只有它能续办），或按 `task-handoff`“交接占位”第 8 步撤销。 | 其他认领者 `ln -s` 失败、读回不是自己就不动；`mmk.continued` 只在看板写成功后打。 |
| 自认领或交接进行中用户撤回授权 | 停旧主控前、写看板前都重读看板、`model-route --settings` 和插件状态，读到“关闭（用户撤回）”、`takeover` 不是 `on`、`zerosub` 变了或插件停用就停，不写看板；已打的标签按占位记录留着，告诉用户续办或撤销。撤回跨单元保留，直到用户明确重开。 | 写看板前做完全部必过检查，没有半写的看板。 |
| 子任务被 fork，子工作树里没有看板 | 插件对所有 ZeroSub 跨家 Codex fork 都注入：fork 按源会话的 MMK 归属认出子任务，先停在只读等待态，不看子工作树有没有看板（改 `auto-review` 仍只在有看板时做）。主控每轮开工扫 `zerosub.continued-from`（守望也会发现并通知），交 `task-handoff`“替代写者处理入口”。插件不可用时子任务限定在可丢弃的工作树，fork 在登记前的改动一律不验收。 | 候选登记前不发“继续”，不验收它的改动。 |
| 子任务已由守望或主控重派后，迟到的 fork 出现 | 主控的处理入口按（单元、工作区、旧子任务）查到已有活动替代写者或已验收，就跟踪原写者，给迟到的 fork 回“已有替代写者，不接手”并 `archive_agent`。 | 每个旧子任务只启用一个替代写者；已处理状态留在看板，迟到通知不再触发验收。 |
