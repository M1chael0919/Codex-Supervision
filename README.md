# Codex-Supervision

用 **Gemini（Antigravity）单窗口监督 OpenAI Codex** 的务实工程编排方案，专门解决 Codex 在设计、编码与 AI/仿真实验中常见的四类问题：

1. **过度设计**：只有 1 个实现却提前写接口、工厂、策略模式、插件架构；
2. **安全系数过高**：在 MVP 主流程还没跑通前，堆砌大量针对极低概率边界的防御代码；
3. **门槛太严导致原地踏步**：被 P1/P2 级别的 lint、类型体操或非核心单测卡死，反复重试停滞不前；
4. **主线漂移与算力空转**：绕开排第 1 的 P0 硬骨头去刷次要支线诊断，未过分钟级离线探针就拉起长时间重型仿真/训练，或把实验脚本留在仓库外只提交战报。

核心思路是**角色错位**：不要让 Gemini 当“挑刺型 Code Reviewer”，而是当 **Pragmatic Gatekeeper（减法裁判）**——只做减法、降门槛、控半径、破僵局，禁止新增需求或加码防护。

---

## 核心架构

本方案采用 **「双阶段编排 + 微步 Diff 门禁 + 极简死循环熔断」**：

```text
用户需求
   │
   ▼
[Phase A: 设计瘦身阶段 (read-only, 最多 2 轮)]
  Gemini 定复杂度预算 (00_brief.md)
    -> Codex 出方案 (r1_codex_out.md)
    -> Gemini 隔离上下文做反过度设计审计 (r1_verdict.md: PASS / TRIM / FORCE_UNBLOCK)
    -> (仅 TRIM 时) Codex resume 裁剪 1 轮 -> 仍不收敛则 Gemini 强行拍板定稿 (final_approved.md)
   │
   ▼
[Phase B: 微步编码与实验监督阶段 (workspace-write, 微步 Diff + 算力门禁)]
  Gemini 拆分为 2~5 个小微步 (每步 1~3 个文件 + 1 个冒烟验证，实验类需明确离线早停探针与算力预算)
    -> run_codex.ps1 执行单个微步
       ├─ 自动对比运行前后快照，生成精准的微步 Diff 报告 (s<K>_diff.md)
       ├─ 自动检查修改文件数是否超出 -MaxFiles 预算
       └─ 流式监控 JSONL 事件：连续失败 >= 3 次或超时自动熔断进程树，保留 thread_id 与现场 Diff
    -> Gemini 仅审预算 + s<K>_diff.md (PASS / TRIM_DIFF / FORCE_UNBLOCK / FORCE_PIVOT)
       ├─ 证据与源码同库：禁止把运行/评测脚本留在工作区外只提交文档
       ├─ 离线探针先行：未显著跑赢最简基线，禁止启动重型仿真/训练
       └─ P0 漂移拦截：绕开 Top P0 刷支线或越界扩跑，立即 FORCE_PIVOT 归位或提请拍板
    -> 每微步最多返工 1 次，永不死循环，逐步推进到交付
```

---

## 目录结构

仓库同时提供 **英文版（`codex-supervisor`）** 与 **中文版（`codex-supervisor-zh`）** 两套独立 Skill，内容与能力完全等价，按需选用其中一套即可：

```text
Codex-Supervision/
├── README.md
└── skills/
    ├── codex-supervisor/                # 英文版 Skill（通用）
    │   ├── SKILL.md                     # Antigravity Skill 主流程定义（Phase A + Phase B）
    │   ├── references/
    │   │   └── review-rubric.md         # 反过度设计硬规则、P0/P1-P2 门禁分级、Diff 门禁与裁决模板
    │   └── scripts/
    │       └── run_codex.ps1            # Windows PowerShell 封装：UTF-8、Diff 快照、文件数预算、死循环熔断
    └── codex-supervisor-zh/             # 中文版 Skill（全中文提示词与裁决模板）
        ├── SKILL.md
        ├── references/
        │   └── review-rubric.md
        └── scripts/
            └── run_codex.ps1
```

---

## 环境要求

- **Windows + PowerShell 5.1+**
- **Node.js & Codex CLI**：
  ```powershell
  npm install -g @openai/codex
  codex --version
  ```
  > 如果本机已登录 Codex Desktop App，`codex` CLI 会自动复用 `~/.codex/auth.json`，无需重复登录。
- **Antigravity（Gemini）**：支持加载全局或项目级 Skill。

---

## 安装方式

### 方式 1：安装为全局 Skill（推荐，所有项目生效）

**安装中文版（`codex-supervisor-zh`）**：
```powershell
$target = "$env:USERPROFILE\.gemini\config\skills\codex-supervisor-zh"
New-Item -ItemType Directory -Path $target -Force | Out-Null
Copy-Item -Recurse -Force ".\skills\codex-supervisor-zh\*" $target
```

**或安装英文版（`codex-supervisor`）**：
```powershell
$target = "$env:USERPROFILE\.gemini\config\skills\codex-supervisor"
New-Item -ItemType Directory -Path $target -Force | Out-Null
Copy-Item -Recurse -Force ".\skills\codex-supervisor\*" $target
```

### 方式 2：安装为单项目 Skill（随项目仓库共享）

将 `skills/codex-supervisor-zh`（或 `skills/codex-supervisor`）复制到目标项目的 `.agents/skills/` 目录即可。

---

## 使用示例

在 Antigravity 对话中直接触发：

- **设计 + 微步编码一条龙**：
  > 用 `codex-supervisor` 先让 Codex 设计 XXX 模块的精简方案，你帮我砍掉过度设计；收敛后按微步切片让 Codex 分步实现，每步审 Diff 把关。
- **仅审查 Codex 已有设计文档**：
  > 用 `codex-supervisor` 审一下 `docs/design.md`，按反过度设计清单裁掉多余抽象和过严门槛，给我最终精简版。
- **直接进入微步编码监督**：
  > 按 `docs/plan.md`，用 `codex-supervisor` 的 Phase B 微步模式监督 Codex 落地实现，每步最多改 3 个文件。

---

## `run_codex.ps1` 参数说明

| 参数 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `-PromptFile` | 必填 | UTF-8 提示词文件路径（通过 stdin 传入，避免命令行转义和中文乱码） |
| `-OutputFile` | 必填 | Codex 最终回复输出文件（`-o`），同时生成 `.events.jsonl` 原始事件日志 |
| `-WorkDir` | 当前目录 | Codex 执行的工作目录 |
| `-Sandbox` | `read-only` | `read-only`（设计/审查）或 `workspace-write`（微步编码） |
| `-SessionId` | 空 | 传入上次的 `thread_id`，使用 `codex exec resume` 续跑同一微步 |
| `-SessionFile` | 空 | 自动保存解析出的 `thread_id` 到指定文件 |
| `-DiffOutFile` | 空 | 自动生成本微步改动文件清单、`git diff --stat`、patch 与新文件预览（兼容非 Git 目录） |
| `-MaxFiles` | `0`（不限） | 本微步允许改动的文件数上限，输出 `CODEX_OVER_FILE_BUDGET=True/False` |
| `-TimeoutSeconds` | `300` | 单微步硬超时（秒），超时触发 `TIMEOUT` 熔断（退出码 `124`） |
| `-MaxConsecutiveFailures` | `3` | 连续命令执行失败次数上限，达到后触发 `CONSECUTIVE_FAILURES` 熔断（退出码 `125`） |
| `-Model` | 空 | 可选覆盖 Codex 模型名称 |

---

## 为什么选择“微步 Diff 门禁 + 极简熔断”？

1. **从根源控半径**：把任务拆成 2~5 个微步（每步 1~3 个文件），Codex 客观上没有空间一口气写出过度架构。
2. **Gemini 审查开销极低**：Gemini 隔离上下文，只看预算清单 + 几十行 `s<K>_diff.md`，不读 Codex 冗长的试探过程，审查成本通常远低于 Codex 执行本身，还能避免 Codex 跑偏空转浪费额度。
3. **不误杀、不留烂摊子**：熔断器只抓最确凿的死循环信号（连续失败命令 / 超时），不做脆弱的关键词猜测拦截；即使熔断，也会完整保留 `thread_id` 与当前 Diff 现场供 Gemini 立即接管。
