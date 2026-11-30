# multi-model-kit

[English](https://github.com/TheJason1997/multi-model-kit/blob/main/README.md) | 简体中文

<p align="center">
  <a href="https://thejason1997.github.io/multi-model-kit/architecture/story.zh.html">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/TheJason1997/multi-model-kit/main/docs/architecture/story.zh-dark.svg">
      <img src="https://raw.githubusercontent.com/TheJason1997/multi-model-kit/main/docs/architecture/story.zh-light.svg" alt="动画演示：npx 安装向导与共享配置、Paseo 工作区优先派活与小档分工、独立复核、85%/98% 阈值与延伸到 agy 的接棒链、磁盘优先检查点" width="100%">
    </picture>
  </a>
</p>

<p align="center">
  <a href="https://thejason1997.github.io/multi-model-kit/architecture/story.zh.html"><b>打开可交互的版本</b></a>
  （可拖动进度、点任意节点、搜索、切换深浅色）
</p>

`multi-model-kit` 是一套面向多模型协作编码的规则、skill、本地路由脚本与插件清单，支持 [Paseo](https://github.com/getpaseo/paseo)、[T3 Code](https://github.com/pingdotgg/t3code)、[Claude Code](https://claude.com/claude-code)、[Codex](https://github.com/openai/codex)、[Gemini CLI](https://github.com/google-gemini/gemini-cli) 与 [Antigravity](https://antigravity.google)（`agy`），无需部署服务端或数据库。无论你订阅了 1 家、2 家还是全部 3 家模型供应商，它都能按任务难度分档派活、在独立 Git 工作树中隔离子任务改动、安排独立模型交叉审查，并在上下文压缩、触发限额或跨机切换时保持进度可恢复。

## 能做什么

- **适配实际订阅组合**：通过一份 `config.json` 协调已启用的供应商（支持 `claude`、`codex`、`gemini` 中的任意 1 至 3 家），按已启用账号自动推导备选顺序。
- **灵活接入开发流程**：可将脑暴、规划、方案评审与执行槽位映射到你常用的自定义 skill，也可直接跳过流程环节按需执行。
- **按任务难度分档派活**：将检索、跑测试、格式整理、翻译与机械修改交给轻量小档模型处理，把核心编码、疑难排障、长文档与架构权衡留给中大档模型。
- **隔离工作树与单一提交**：子任务在独立的 Git 工作树分支中运行，不直接改动主工作区；统一由主控核验回执并完成集成与提交。
- **独立模型交叉审查**：优先选择未参与本单元编写的其他供应商执行代码审查；单家订阅时自动退回同家其他中大档型号或干净上下文复核。
- **平滑应对额度限制**：用量达到 85% 时进入省额度模式，达到 98% 时按预设路径切换账号、改派子任务或执行接棒，避免长任务中途中断。
- **抗上下文压缩与跨机续跑**：关键节点优先将任务看板与压缩前检查点写入本地 `.handoff.md`，在上下文压缩、会话重启或云端与本机切换后均可准确恢复状态。

## 架构

以下五张架构图均支持交互浏览，点击任意节点即可查看上下游链路：

- **[总览（Overview）](https://thejason1997.github.io/multi-model-kit/architecture/overview.zh.html)**：展示同一份 `config.json` 如何驱动 `model-route`，打通 Paseo、T3 Code 与终端三条通道，并由收到请求的已启用模型担任主控。

- **[派活与复核（Dispatch & review）](https://thejason1997.github.io/multi-model-kit/architecture/dispatch.zh.html)**：展示常规查询如何成批派给小档模型并抽查出处，以及开发单元如何在隔离工作树中完成后送交独立审查。

- **[限额处理（Rate limits）](https://thejason1997.github.io/multi-model-kit/architecture/quota.zh.html)**：展示 `quota-status` 如何统一 85% / 98% 用量阈值，在 Paseo、T3 Code 与终端会话间协调备选与接棒路径。

- **[交接与恢复（Handoff & recovery）](https://thejason1997.github.io/multi-model-kit/architecture/handoff.zh.html)**：展示磁盘优先的 `.handoff.md` 检查点如何支撑上下文压缩恢复、主控移交、子任务隔离分支续做以及云端与手机端交接信号。

- **[完整流程演示（Interactive story）](https://thejason1997.github.io/multi-model-kit/architecture/story.zh.html)**：以分步动画串联安装配置、隔离派活、独立复核、限额恢复与检查点续跑的完整闭环。

在实际运行中，接收你任务的已启用模型担任**主控**，负责任务拆解、结果核验与 Git 提交。派发工作前，主控通过离线的 **`model-route`** 解析目标角色的首选模型与备选顺序，并结合 `quota-status` 选择额度健康的通道。**子任务**在独立的工作区或工作树分支中执行调研、编码、测试或审查，只回传结构化回执而不直接提交。单元进度、工作区引用与压缩前检查点保存在本地**看板**（`.handoff.md`）中；在 Paseo 和 T3 Code 通道下，还会配备一个跨供应商的轻量**守望**会话，在后台巡检额度与会话状态并协助完成恢复与交接。完整的协作细则、各宿主调用方式与边界情况均说明在 [skills/dispatch/](https://github.com/TheJason1997/multi-model-kit/tree/main/skills/dispatch/) 与 [skills/task-handoff/](https://github.com/TheJason1997/multi-model-kit/tree/main/skills/task-handoff/) 中。

## 安装

### 快速安装

核心脚本依赖 POSIX `sh` 与 [`python3`](https://www.python.org)（3.8+）；通过 `npx` / `npm` 安装以及启用可选的 `agy` 状态栏快照采集另需 [Node.js](https://nodejs.org)。请确保 `~/.local/bin` 已加入 `PATH`。

```sh
# 直接通过 npx 启动交互向导：
npx @jaxonshaw/multi-model-kit

# 或全局安装命令行工具：
npm i -g @jaxonshaw/multi-model-kit
multi-model-kit

# 或从源码克隆安装：
git clone https://github.com/TheJason1997/multi-model-kit.git
cd multi-model-kit
sh install.sh
```

在交互终端无参数运行时会打开五步向导，依次选择目标宿主、已订阅供应商、角色分工与开发流程，先预览全部变更，确认后将命令与 skill 软链持久化到 `~/.local/share/multi-model-kit/current`。

### Agent 辅助安装与卸载

- **非交互规划与执行**：AI Agent 可先运行无副作用的 `--plan --json` 生成安装计划与 `digest`，交用户确认后用 `--apply --digest "$digest" --yes` 执行写入；完整契约与退出码见 [INSTALL-AGENT.md](https://github.com/TheJason1997/multi-model-kit/blob/main/INSTALL-AGENT.md)。

  ```sh
  npx @jaxonshaw/multi-model-kit --plan --json
  npx @jaxonshaw/multi-model-kit --apply --digest "$digest" --yes
  ```

- **显式开启自动接棒（`--enable-takeover`）**：跨供应商自动接棒默认关闭，仅在 `--plan` 与 `--apply` 中同时显式传入 `--enable-takeover` 时才会开启。
- **卸载**：运行 `npx @jaxonshaw/multi-model-kit --uninstall`（或 `sh install.sh --uninstall`，Agent 可用 `--uninstall --plan --json` 与 `--apply`）即可移除已注册插件、规则标记块和命令软链，并保留 `~/.config/multi-model-kit/config.json`。

### 宿主接入

- **Paseo（首选通道）**：在 Paseo 会话内运行向导，或指定 `--host paseo --provider <claude|codex|gemini>`。Paseo 原生支持在隔离工作树与不同供应商会话间派发子任务，无需额外派活插件。
- **T3 Code**：传入 `--host t3 --provider <claude|codex|gemini>` 为当前内层供应商安装规则、skill 与路由命令。T3 Code 通过原生工作树委派与线程切换机制协调多模型协作。
- **终端（Claude Code / Codex / Gemini CLI）**：按需传入 `--host claude`、`--host codex`、`--host gemini`、`--host antigravity` 或 `--host terminal`。Claude Code 与 Codex 默认注册原生插件（加 `--global` 改为写入全局指令文件标记块与 skill 软链），Gemini CLI 与 Antigravity 共用 `~/.gemini/GEMINI.md` 和 `~/.gemini/skills/`（也可通过 `npx skills add TheJason1997/multi-model-kit`（[skills](https://github.com/vercel-labs/skills)） TheJason1997/multi-model-kit` 仅安装 skill，或配合 [Compound Engineering](https://github.com/EveryInc/compound-engineering-plugin) 实现普通终端跨模型派活）。

### 可选组件

- **[ZeroSub](https://github.com/kapybara-org/zerosub)**：配合 Paseo 管理多个 Claude 组织账号，并在触发限额时支持会话自动分支切换。
- **[Paseo 用量插件](https://github.com/TheJason1997/multi-model-kit/blob/main/plugins/paseo-usage/README.md)**：只读守护进程插件（`--quota-plugin`，需 Paseo 0.18.1+），将 ZeroSub 管理的账号与可选的 `agy` 状态栏额度快照（`--agy-snapshot`）接入 `paseo usage`。
- **`claude-org`**：面向双 Claude 账号终端用户的启动器（`bin/claude-org` 配合 `mods/org-switch`），支持 98% 用量自动切换账号及可选的前台接棒。
- **`byok-review`**：只读命令行工具（`bin/byok-review`），自动剔除 UTF-8 diff 文件中的常见敏感凭据后发送至已配置的 BYOK HTTP 接口进行代码审查。

## 配置

用户配置文件位于 `~/.config/multi-model-kit/config.json`（或 `$XDG_CONFIG_HOME/multi-model-kit/config.json`）。如果你同时订阅了 `claude`、`codex`、`gemini` 三家并沿用默认角色映射，无需创建配置文件，`model-route` 会自动回退读取 `config/defaults.json`。你可以通过向导或手动创建 `config.json`，按需设置启用供应商（`enabled`）与备选顺序（`fallback`）、覆盖角色分工（`roles`）或三档型号（`models`）、调整额度阈值（`quota`，默认 `85` / `98`）、控制自动接棒开关（`takeover`）、替换开发流程槽位（`workflow`：`brainstorm`、`plan`、`doc-review`、`work`）、设置终端派活方式（`terminalDispatch`）、开关规则自动注入（`autoload`）或配置 BYOK 审查连接（`connections`）。在 Paseo 里 `takeover` 设为 `"on"` 即对所有单元的常设同意（与终端一致，T3 Code 仍逐单元确认）；`zerosub`（`"absent"` / `"fork-off"` / `"fork-on"`）是对 ZeroSub 状态的声明：只有已核实未安装 ZeroSub（`"absent"`）或其自身的自动 fork 确实关闭（`"fork-off"`）、本任务所有已配置且可用的 Claude 额度池都受限、且通过接棒检查时，守望才新建 `auto-review` 的 GPT 主控；`"fork-on"` 且启用了 Paseo 插件 `multi-model-kit-fork` 时不建守望，由插件准备 ZeroSub fork 出的会话按看板自认领。默认用 `auto-review`，若 ZeroSub 从 Claude 的 Bypass Permissions 模式带入 `full-access`，则保留该模式。

`model-route` 全程离线运行，不发起网络请求也不写入文件。修改配置后，运行 `model-route --preview` 即可一次性预览全部角色的首选模型与备选序列，也可单独查询某个角色、流程配置或当前额度快照：

```json
{
  "enabled": ["claude", "codex"],
  "fallback": ["codex", "claude"],
  "roles": {
    "lead": { "provider": "claude", "tier": "large", "effort": "high" },
    "implement": { "provider": "claude", "tier": "medium", "effort": "medium" },
    "review": { "provider": "codex", "tier": "medium", "effort": "medium" }
  },
  "quota": { "softPct": 85, "switchPct": 98 },
  "workflow": {},
  "terminalDispatch": "none"
}
```

```sh
model-route --preview
model-route implement
model-route --settings
quota-status --json
```

## 目录说明

| 路径 | 说明 |
|---|---|
| `package.json`、`bin/multi-model-kit`、`install.sh` | npm 启动器、交互式向导、`--plan`/`--apply` Agent 安装器、`--check` 与 `--uninstall`。 |
| `INSTALL-AGENT.md` | Agent 非交互安装、升级、卸载契约与退出码说明。 |
| `config/defaults.json` | 默认角色分工、模型三档映射、`roleModels`、85% / 98% 额度阈值、流程槽位与备选顺序。 |
| `bin/model-route` | 离线 POSIX `sh` + `python3` 路由命令（支持 `<角色>`、`--preview`、`--settings` 与 `review` 解析）。 |
| `bin/quota-status` | 额度查询命令，汇总 `org-switch` 记录、`paseo usage --json` 与 `agy` 快照（支持 `--json` 与文本输出）。 |
| `bin/claude-org`、`mods/org-switch/` | 可选的双 org Claude Code 终端启动器、窗口用量记录插件与前台接棒辅助脚本。 |
| `bin/byok-review` | 可选的 BYOK 只读 diff 审查命令，发送前自动脱敏常见凭据。 |
| `plugins/paseo-usage/` | 可选的只读 Paseo 用量插件（`multi-model-kit-usage`），接入 ZeroSub 账号与 `agy` 快照。 |
| `rules/multi-model.md` | 共享全局协作规则，由原生插件 `SessionStart` 钩子或 `--global` 标记块加载。 |
| `skills/dispatch/` | 路由表、Paseo / T3 / 终端通道指南、守望机制、派活单模板与圆桌讨论细则。 |
| `skills/task-handoff/` | `.handoff.md` 看板模板、压缩前检查点、接棒提示词与跨机/云端交接指南。 |
| `skills/prompt-library/` | 12 条思考提示词及按任务类型的选用指南。 |
| `hooks/`、`.claude-plugin/`、`.codex-plugin/`、`.agents/plugins/` | Claude Code 与 Codex 原生插件清单、本地市场配置及 `SessionStart` 钩子。 |
| `docs/architecture/` | 可交互 HTML 架构图、深浅色动画 SVG、JSON 源文件与构建脚本 `build.sh`。 |

规则与 skill 以中文编写，模型在任何对话语言下均可照常遵循。

## 重建架构图

架构图由 [Archify](https://github.com/tt-a1i/archify) 根据 `docs/architecture/src/*.json` 生成：

```sh
sh docs/architecture/build.sh /path/to/archify/bin/archify.mjs
```

## 许可证

[MIT](https://github.com/TheJason1997/multi-model-kit/blob/main/LICENSE)
