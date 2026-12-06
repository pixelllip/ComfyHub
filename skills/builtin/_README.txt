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
  可选 `whenToUse` / `version` / `user-invocable` / `disable-model-invocation`；
- 同名的用户 Skill（`<storage>/ai/skills/<name>`）**优先级更高**：用户版本胜出，
  这一份会被隐藏并在界面上标"冲突"；
- 这个目录里的 Skill **不能通过界面或 AI 删除**（`DELETE /api/ai/skills/{name}` 返回
  `SKILL_READONLY`），只能停用；
- 本目录里目前有这些**随包分发**的内置 Skill：
  `comfy-workflow-guide`（工作流第一站：判断 t2i / i2i / edit / inpaint / video 用途、
   给用户选现有工作流、复制副本再改、TextGenerate 摘线）；
  `img2img-reference`（把用户发来的图投放进 ComfyUI 的 input 目录，再覆盖 LoadImage）；
  `inpaint-composite`（图像编辑的局部重绘：保背景换人物 / 换背景保人物 / 两阶段"先生成人物再换上去"。
   配套工具 `comfy_make_mask` + `comfy_use_media`；工作流用**用户自己的**（本软件 2026-10-28 起不再随包带模板），
   贴人那条链要求 `easy imageRemBg` + `refine_foreground=true`）；
  `comfy-workflow-audit`（工作流审核的判定与修法）；
  `lora-training`（LoRA 数据集 / 打标 / 训练配方与验收）；
  `workflow-recipe`（换新模型：学配方 / 绑模型 / 四档结论）；
  `krea-2`（Krea 2 出图流程：先找用户自己保存的 krea2 工作流、按 apiGraph 认节点、只覆盖真实存在
    的输入，以及 Krea 官方的提示词写法与 RAW / Turbo 参数；成品提示词的正文规则在 `prompt-engine`，
    只加载这一份会缺镜头与景层的判据；官方原文逐字放在它的 `references/` 里，出处 / 许可见那份
    `SOURCES.md`）；
  `moss-image`（MOSS-Image 提示词 / Layout JSON 单套 schema / 参数 + 官方 ComfyUI 模板四个
   变体与 TextGenerate 摘线）；
  `prompt-engine`（**提示词写作的唯一入口**，2026-12-05 由 `r2i-prompt` / `aesthetic-direction` /
    `card-writer` 合并而来）：七段固定骨架 + 写作判据留在 SKILL.md，配方与细则按需读它的
    `references/`——`framing.md`（景别只写裁切边界，**米数与头高百分比实测无效、一律不写**）、
    `traps.md`（实测措辞禁令 + 颜文字记号表）、`identity.md`（角色卡 / 画风卡，含画风卡纠错）、
    `from-example.md`（画风卡有示例时以示例的提示词为底稿改，卡只当验收清单）、
    `styles.md`（介质族与 12 套画风）、`compositions.md`（12 种构图）、`outpaint.md`（扩图）、
    `workbench.md`（工作台槽位与负面块）。`framing.md` 与 `traps.md` 每次动笔前都要读；
  `r2i-prompt` / `aesthetic-direction` / `card-writer` 三份**保留名字但内容已转发**，
    只为兼容旧引用与历史记录，不要再按它们写作；
  `three-view-prompt`（角色 / 角色卡 → 一张三视图提示词：正面、左侧面、背面三份同高同比例、
    同一套服装，左右不对称细节按"她自己的左 / 右"映射；结构是默认按正面写全身、最后一段锁
    侧面 / 背面，关键细节量化、单侧写可见性、叠穿写边线、反漂移贴部件；单次出图做不到 90 度
    与像素级一致时给分图重绘的退路。只写提示词，出图仍走 comfy-workflow-guide）；
  `part-asset-sheet`（立绘 + 部件差分资产图：左边一条全身立绘，右边每个可换的层各自成块
    （上衣 / 下装 / 鞋 / 发型 / 大配饰…），6~12 块、平铺、完整轮廓、各占一格、互不重叠，
    裁完即用；按换装层列件而把内搭 / 袖口 / 腰带折进大件，零件写"平铺的完整件"而不是
    "她穿着的…"，成对件写一对、单侧写她的哪一侧，纯色隔离底并拉开明度，出图后按硬验收
    逐条查、小件糊了就先收件数再分图重切。只管版面 / 部件 / 验收，成品正文骨架仍归
    `prompt-engine`，三视图走 `three-view-prompt`）。
  这些 Skill 随发布包一起分发。

  **手机端只有其中四份**：`prompt-engine` / `card-writer` / `krea-2` / `moss-image`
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
