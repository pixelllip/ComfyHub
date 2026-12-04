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
    的输入，以及 Krea 官方的提示词写法与 RAW / Turbo 参数；成品提示词的正文规则在 `r2i-prompt`，
    只加载这一份会缺镜头与景层的判据；官方原文逐字放在它的 `references/` 里，出处 / 许可见那份
    `SOURCES.md`）；
  `moss-image`（MOSS-Image 提示词 / Layout JSON 单套 schema / 参数 + 官方 ComfyUI 模板四个
   变体与 TextGenerate 摘线）；
  `card-writer`（角色卡 / 画风卡写作：卡里只存**一版自然语言正面提示词**；
   角色 600+ token 全身上下、画风 100~200 token **起**（下限不是上限，复杂画风按
   上色 / 打光 / 面部·头发·衣物·其他物体的材质分部位写长）；要 Danbooru tag 版时当场另翻、不存卡）；
  `aesthetic-direction`（决定一张图"为什么好看"：先定一个记忆点，再用"机位高度 + 距离 +
   俯仰、主体位置、主体大小、画框切点"四个数字与三层景定构图，用"介质族 + 分部位画法"定画风，
   出图后按症状诊断该改哪一句；12 种构图与 12 套画风在 `references/`，与 `r2i-prompt` 七段的
   接线表也在那里。只交决策单，成品正文交 `r2i-prompt`，卡正文交 `card-writer`）；
  `style-reverse`（从参考图反推可复用画风提示词：把内容与画风分开，按介质、线稿、
   上色、明暗、色板、光、局部区域材质、后期逐项取证；区域按“表面 → 上色 / 明暗 →
   笔触 / 纹理 → 边缘 → 高光 / 透光 → 完成度”拆读，支持只提取画风、整图反推与
   保留内容换画风；只产出证据与提示词，不自动出图；存卡交 `card-writer`，七段成品交
   `r2i-prompt`）；
  `r2i-prompt`（角色卡、画风卡、参考图这三种输入任意组合 → 一整段成品提示词，没有参考图时
    同样走这条；角色卡是锁定人物身份规格，多角色各认各的卡；衣物只从单一来源取（用户要求 >
    参考图 > 角色卡 > 场景推断）；长度由职责决定：人物段（脸 / 发 / 衣）任何档位都不超过场景段，
    场景段必须承担记忆点、视觉重心、三层景与色彩锚点，背景不许抢戏也不许空，减人物段的词要补进
    场景段而不是净删；工作台输入区 `+` 菜单 /
    `@` 插卡（角色卡可多选 = 多角色同框），卡片正文逐字进槽位、**卡本身不进成品**：画风卡是锁定
    渲染规格，面部 / 身体 / 头发 / 衣物的具体渲染写进对应部位的句子，结尾只留 ≤25 词总括；
    参考图的表情按可见面部配置如实写出；改既有提示词时先列锁定条目、只改差量，不整段重写；
    成品正文放进三反引号 text 围栏）；
  `three-view-prompt`（角色 / 角色卡 → 一张三视图提示词：正面、左侧面、背面三份同高同比例、
    同一套服装，左右不对称细节按"她自己的左 / 右"映射；结构是默认按正面写全身、最后一段锁
    侧面 / 背面，关键细节量化、单侧写可见性、叠穿写边线、反漂移贴部件；单次出图做不到 90 度
    与像素级一致时给分图重绘的退路。只写提示词，出图仍走 comfy-workflow-guide）；
  `part-asset-sheet`（立绘 + 部件差分资产图：左边一条全身立绘，右边每个可换的层各自成块
    （上衣 / 下装 / 鞋 / 发型 / 大配饰…），6~12 块、平铺、完整轮廓、各占一格、互不重叠，
    裁完即用；按换装层列件而把内搭 / 袖口 / 腰带折进大件，零件写"平铺的完整件"而不是
    "她穿着的…"，成对件写一对、单侧写她的哪一侧，纯色隔离底并拉开明度，出图后按硬验收
    逐条查、小件糊了就先收件数再分图重切。只管版面 / 部件 / 验收，成品正文骨架仍归
    `r2i-prompt`，三视图走 `three-view-prompt`）。
  这些 Skill 随发布包一起分发。

  **手机端只有其中四份**：`r2i-prompt` / `card-writer` / `krea-2` / `moss-image`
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
