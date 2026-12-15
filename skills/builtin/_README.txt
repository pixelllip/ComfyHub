内置 Skills 目录（只读）
========================

把随项目分发的 Skill 放在这里，一个 Skill 一个目录：

    skills/builtin/<name>/SKILL.md
    skills/builtin/<name>/references/...     # 可选，正文里可以引用相对路径

也支持平铺写法：`skills/builtin/<name>.md`。

规则（与后端扫描器的规则一致）：

- `<name>` 必须是小写 kebab-case（`^[a-z0-9][a-z0-9-]{0,63}$`），且与 frontmatter 里的
  `name` 一致；
- `SKILL.md` 开头是 `---` 围起来的 frontmatter：`name`（必需）、`description`（必需）、
  可选 `whenToUse` / `version` / `user-invocable` / `disable-model-invocation` /
  `required-references`（逗号分隔的附带文件，`load_skill` 时整份预加载，手机上也靠它）/
  `audit-gates`（逗号分隔的自检闸门名，加载时登记进会话状态，没过完 `comfy_submit` 会被拒）；
- 同名的用户 Skill（`<storage>/ai/skills/<name>`）**优先级更高**：用户版本胜出，
  这一份会被隐藏并在界面上标"冲突"；
- 这个目录里的 Skill **不能通过界面或 AI 删除**（`DELETE /api/ai/skills/{name}` 返回
  `SKILL_READONLY`），只能停用；
- 本目录里目前有这些**随包分发**的内置 Skill（只保留提示词撰写与提示词分析）：
  `prompt-engine`（**提示词写作与合理性审查的唯一入口**）：七段固定骨架、写作判据、
  构图与画风规则、自检硬闸门留在 SKILL.md；配方与细则按需读它的 `references/`——
  `framing.md`（景别只写裁切边界，米数与头高百分比实测无效、一律不写）、
  `traps.md`（实测措辞禁令 + 颜文字记号表）、`identity.md`（角色卡 / 画风卡，含画风卡纠错）、
  `from-example.md`（画风卡有示例时以示例的提示词为底稿改，卡只当验收清单）、
  `styles.md`（介质族与 12 套画风、跨图一致性）、`compositions.md`（12 种构图）、
  `outpaint.md`（扩图）、`workbench.md`（工作台槽位与负面块）、
  `light-color.md`（光色与细节预算）、`evaluation.md`（出图后的四眼与五轴诊断）。
  `framing.md` 与 `traps.md` 每次动笔前都要读；
  `style-reverse`（看图反推画风：十轴取证、材质表、负面词与交付格式）；
  `three-view-prompt`（角色 / 角色卡 → 一张三视图提示词：正面、左侧面、背面三份同高同比例、
    同一套服装，左右不对称细节按"她自己的左 / 右"映射；只写提示词）；
  `part-asset-sheet`（立绘 + 部件差分资产图：6~12 块、平铺、完整轮廓、各占一格、互不重叠，
    只管版面 / 部件 / 验收，成品正文骨架归 `prompt-engine`）；
  `krea-2`（Krea 2 提示词规则、RAW / Turbo 参数档与合理性检查；官方原文在 `references/`）；
  `moss-image`（MOSS-Image 提示词规则、参数档、Layout JSON 单套 schema 与编译格式）。
  这些 Skill 随发布包一起分发。

  **手机端只有其中三份**：`prompt-engine` / `krea-2` / `moss-image`
  会在 App 第一次启动时由 `SkillSeeder` 从 APK 资源种进本机投放口
  （`<filesDir>/ai/skills`，只种一次、绝不覆盖用户改过的文件）。其余几份要 ComfyUI
  在场上，手机本地既不能跑也不该假装能跑 —— 所以**不种**。改名 / 换清单要同步改
  `android/harness/src/main/kotlin/com/comfyhub/harness/tools/SkillSeeder.kt` 的
  `SEEDED_SKILLS`。
- 用户自己的 Skill **不放这里**：拷进投放口 `<storage>\ai\skills` 就算装好
  （后端启动时 / 点「重新扫描」会自动给没有 frontmatter 的文件补登记）。
- **`description` 不超过 240 字、`whenToUse` 不超过 120 字**：系统提示的目录行按这个长度截断
  （`system_prompt.rs` 的 `clipped_for_prompt`），超了不是报错而是**静默切掉后半句**，模型就只剩
  半个描述去挑 Skill。`server-rs` 的 `随包_skill_的目录行不会被系统提示截断` 扫这一整个目录，
  超了当场红 —— 2026-12-04 一次就扫出六份超标（`r2i-prompt` 459 字、`inpaint-composite` 651 字）。

> 注意：本文件故意用 `.txt` 后缀 —— 扫描器只认 `*.md`，一个 `README.md` 会被当成
> 一个"缺少 description 的非法 Skill"列到界面上。
