# ComfyHub

**本机的 AI 绘图工作台**：把 ComfyUI 的"能跑"变成"好跑" —— AI 帮你写提示词、选工作流、投放参考图、
提交生成，产物自动进画廊；提示词 / 标签 / 角色卡 / 画风卡这些"库"是本地 SQLite 单文件，跨端走配对后的
局域网连接（跨网段可用 Tailscale 或手填地址）。

三句话：

- **一个 App 两种角色**：桌面（Windows）既是 UI 也是后端；手机（Flutter，可选）既能连桌面后端，
  也能在本机起 Run（规则与工具清单由桌面 run-kit 下发）。
- **数据全在自己文件夹里**：`<根>\.db`（库）、`<根>\storage`（产物 / 附件 / 缩略图）、`<根>\.run`（端口 / 日志 / 临时）。
  不许往 `%APPDATA%` / `%LOCALAPPDATA%` / `%TEMP%` 散（[docs/backend-runtime.md](docs/backend-runtime.md) §7）。
- **运行时不依赖 JVM / MySQL / Node**：后端是一个静态链接的 Rust 单文件 exe。

---

## 1. 快速开始

```powershell
flutter build windows --release          # 构建（末段会自动 cargo build --release 并把后端装进产物 backend\）
pwsh -File scripts\pack-release.ps1 -OutDir D:\dist\ComfyHub   # 想放到工作区外长期用（推荐，见 §6）
pwsh -File scripts\dev-app.ps1           # 日常开发：debug 版起起来，按 r 热重载
```

- **数据库不用先建**：后端首次启动自己建 `<根>\.db\comfyhub.db`（SQLite，DDL 编译期嵌在 exe 里）。
- **后端不用手动起**：App 启动时先探一次健康检查，连不上就自己执行 `backend\comfyhub-server-rs.exe`
  （不经过任何脚本、无控制台窗口）；已经健康就什么都不做。
- **端口不用配**：后端要一个空闲端口（`--port 0`），把真实端口写进 `<根>\.run\api.json`，
  App / 脚本都只读它（§5）。

## 2. 功能一览

| 页面 | 做什么 |
| --- | --- |
| **AI 工作台**（默认落地页） | 和模型对话干活：写提示词、查 danbooru、投放参考图、提交 ComfyUI、看实时进度与产物入口卡。生成中也能继续提问（按顺序排队，可「立即推送」让当前这一轮在动作边界收尾）；实时进度卡上可以直接停止正在跑的 ComfyUI 任务。审批闸门 / 提问闸门 / 轮次、调用与自动提交次数上限都在这一页看得见 |
| **画廊** | 生成产物：列表 / 详情 / 大图（滚轮缩放）/ 视频（Windows 调系统播放器，手机内嵌播放）/ 音频（音量、静音）；NSFW 标记与模糊；右键菜单；桌面详情页可开独立窗口（位置会记住）。没有关联提示词的产物可以从自带工作流补录。**手机上默认缓存看过的缩略图 / 原件**，详情菜单可「保存到手机相册」 |
| **提示词** | 本机提示词库：搜索、收藏、标签、工作流原文（界面格式 ↔ API 图的转换在服务端）；上传带工作流的 PNG 会自动建提示词并关联 |
| **标签** | 标签库只保留工作流元数据：底模、实际启用的 LoRA、产物类型；不再按提示词正文或 NSFW 生成标签，产物可手动增删，存量会在升级后重建 |
| **设置** | 首页顶部可按关键词搜索设置项并跳到对应位置。包含 Provider / 模型目录 / API Key / 额外请求头与查询参数、「远程访问与配对」、NSFW 开关、ComfyUI 自动捕获、AI 工具权限（含**自动提交工作流次数**）、**外观（主题 / 强调色）**、**通知**、**数据目录**；桌面端还有本地服务与后端地址、**联网代理**、**产物导出**、**备份与恢复**、**存储占用与清理** |

后端能力（都是 AI 的工具，不是界面按钮）：

- **ComfyUI 自动捕获**：轮询 `/history` → 解析节点图 → 产物入库成"提示词 + 媒体"（幂等靠 `prompt_id` + 文件 SHA-256）；
  另外两条入口是**应用上线时的离线补收**（扫 output 目录最近 24 小时）与**目录导入**（读 PNG 内嵌工作流）。见 §8。
- **工作流**：找能跑的 / 体检（模型与节点齐不齐）/ 摘拼节点 / **配方**（把一份具体工作流归纳成"骨架 + 模型槽位 + 旋钮"，
  换新模型不用重搭）/ 提交（`comfy_submit`，只能提交 API 格式节点图）。
- **蓝图与接线体检**：任意一份工作流都能摊成**节点-连线画布**（真实坐标 / 分组 / 旁路灰显 / 前端 only 节点一个不丢），
  并给出**哪里接错了**（类型不匹配 / 悬空引用 / 空必填 / 环 / 没输出节点 …）；在画布上或节点详情里还能**改参数、改标题、关掉某条分支**
  （布尔是开关、多行文本是多行框），改完就地复检、可复制或存成文件。入口：详情页「查看工作流 → 看蓝图」。
  见 [docs/workflow-blueprint-design.md](docs/workflow-blueprint-design.md)。
- **选择现有工作流**：AI 工作台 `+` 菜单「选择现有工作流」列出本机 ComfyUI 里已保存的工作流，每行写明**修改日期**、
  **从哪个目录读到的**与**是否已绑定画廊产物**；行尾可直接进**蓝图详情**。绑定过产物的那份挂**只读锁**（产物是历史）。
  选中后把路径写进输入框，AI 会照这一份出图，**不再自己编节点图**。带 `TextGenerate` 的工作流由 AI 服从其
  `system_prompt` 自己写终稿，再用 `comfy_submit(positivePrompt=…)` 摘线注入正面条件编码。
- **工作流 JSON 附件**：输入区挂上 `.json` 后点一下就进蓝图**编辑**；发送后气泡里是「工作流 · 文件名」的只读快照卡。
  文本附件（JSON / md / txt）会按正文抽取随请求发给模型（单份 64KB、合计 192KB，截断会明说），不是只显示不发送。
- **图像编辑**：把画廊产物 / 用户附件**投放**进 ComfyUI 的 `input`，生成遮罩，贴人物（抠图交给工作流里的 rembg 节点）。
- **工具与 Skills**：桌面全量工具清单（`server-rs/src/tools/tools.rs` 是唯一真源）+ 三层准入（选完预检 / 发送前禁用 /
  建 Run 前后端再验）；Skills 正文真源是磁盘（`<storage>\ai\skills` 与 `<项目根>\skills\builtin`），**不做缓存**。
  任务命中技能目录时，系统提示要求**先 `load_skill` 取正文再动笔**；目录行只是索引，不能代替正文规则。
  技能可以从网页安装并记录出处；组合分必载 / 默认 / 可选三档，Skills 页可以编辑默认组合。
- **长期记忆**：`<storage>\ai\memory.md`，一行一条，用户可手改；写超限**报错不截断**
  （100 条 × 单条 500 字）。只收两档：有可核对证据的**实测**与用户明确说过的**偏好**，写入前核对证据指针 /
  原话，推测留在会话状态里。每次 Run 注入最新一截并按问题挑相关条目，更早的由 `recall_memory` 按需查；
  界面有复核、编辑与批量删除。
- **会话状态**：跨 Run 保留这一场对话的任务 / 计划 / 已确认事实，落在 `<storage>\ai\sessions\<会话 id>.json`；
  模型通过工具读写，界面只读展示。
- **卡片库**：角色卡（画的是谁）+ 画风卡（画成什么样），同等地位。每张卡只有**一版自然语言正面提示词**
  + 负面提示词 + 示例产物；工作台输入区点 `+`（或输入 `@`）就能把卡插进这一条消息。见 §4。
- **外观**：主题三档（深色默认 / 浅色 / 跟随系统），强调色三档（默认**完整动态** Material You，
  整份配色含页面与卡片底色都由系统颜色派生；可改「跟随强调色」只作用于组件，或「固定配色」）。
  系统颜色 Windows 读 `HKCU` 的 `AccentColorMenu`，Android 12+ 读 `system_accent1_500`，读不到回默认紫；
  深浅色共用一条明度轴，导航栏作为壳层始终比正文暗。拉丁文字默认用随包 Google Sans，中文走系统字体。
  见 `lib/core/theme.dart`、`lib/core/system_accent.dart`。
- **手机端产物缓存 / 保存**：画廊格子与详情页看过的缩略图、原件默认落到
  `<app-support>/media-cache/`（不是整库复制，避免几十 GB）。**有上限**：缩略图 150MB、
  原件默认 1.5GB（设置页「产物缓存」可调 512MB~4GB），超了按**最久未用**淘汰到 80%；
  超过 200MB 的视频 / 音频**不在打开详情时自动下**（点「保存到手机相册」才下）。
  设置页能看占用、也能一键清理。详情菜单「保存到手机相册」
  把**这一条**交给 Android MediaStore（图片 / 视频 / 音频分别进 Pictures / Movies / Music）。
  见 `lib/core/media_cache.dart`、`lib/widgets/media_cache_card.dart`、
  `android/app/src/main/kotlin/com/example/viewer/MediaSaver.kt`。
- **换网络自动找回桌面**：桌面在局域网里 UDP 4039 广播当前端口，已配对手机收到后
  用**原配对令牌**探一次；只有当前地址不通才切换，**不重扫二维码、不轮换令牌**。
  跨网段 / AP 隔离仍走 Tailscale 或手填地址。见 `server-rs/src/mobile/discovery.rs`、
  `lib/core/lan_discovery.dart`。
- **手机从桌面搬 Provider**：手机「AI 模型与凭据」里点「从电脑同步 Provider」，把桌面那份
  清单 + 模型目录（含能力声明）搬进本机库 —— 桌面有 / 手机没有的**新建**，同 id 的**用桌面覆盖**，
  **只在手机上的保留不删**；API Key 不在其中（要单独从「远程访问与配对」取回）。
  见 [docs/pairing-design.md](docs/pairing-design.md) §14.6。

## 3. 架构

```
Flutter（Windows / Android）
   │  HTTP + SSE（默认 http://127.0.0.1:<自动端口>）
   ▼
Rust 后端（单文件 exe，SQLite 单文件）◄──► ComfyUI（127.0.0.1:8188）
```

- 桌面后端只改 `server-rs/`（Rust）；`legacy/`（退役的 Kotlin 后端）**2026-09-30 已删**，要对照从 git 历史取。
- 数据库是 SQLite 单文件，**没有数据库服务**；端口只有一个真源 `.run\api.json`。

### 目录

| 路径 | 装什么 |
| --- | --- |
| `lib/` | Flutter 前端（`pages/` 页面、`widgets/` 组件、`state/` 状态、`core/` 客户端与启动器、`models/` 形状） |
| `server-rs/src/` | Rust 后端，**按大功能分 10 个域**（模块地图与纪律在 `server-rs/src/lib.rs` 头注释）：`ai` `provider` `tools` `comfy` `workflow` `media` `library` `infra` `mobile` `web` |
| `server-rs/tests/` | 集成测试（`api_test/` 按域分文件 + `common.rs` 共享夹具） |
| `db/schema.sqlite.sql` | **唯一的建表真源**（收敛式 DDL，编译期嵌进后端） |
| `comfyui/` | AI 的写沙箱（`write_file`、蓝图保存落进 `comfyui\workflows\`），运行期按需创建，仓库不带任何模板 |
| `skills/` | 内置 Skills（`builtin/`，6 份） |
| `scripts/` | 构建 / 测试 / 打包（§7），**App 起停后端不经过它们** |
| `docs/` | 设计、契约、排错（§9） |

## 4. 卡片库：角色卡 + 画风卡

**角色卡**管"画的是谁"，**画风卡**管"画成什么样"（画师 / 媒介 / 上色 / 光 / 质感）——
两者**同等地位**、字段同形、共用同一个页面与同一套 AI 工具。

每张卡有：

- **名称**：只做标识（同名 = 同一张卡：AI 重复保存是**合并**，不会攒出第二张）；
- **正面提示词**（`prompt`）：**只有一版，整段自然语言**。角色卡要求 **600+ token、从头到脚每一个细节**；
  画风卡要求 **至少 100~200 token**——这是**下限不是上限**：单一媒介的一段话就够，复杂画风
  （上色风格 / 打光习惯 / 面部·头发·衣物·其他物体的材质分开处理 / 画面维度与后期）**按需写长**，
  写到覆盖为止。要 Danbooru tag 版时让 AI **当场另翻一版**，不存进卡里
  （2026-10-24 起：tag 栈不如一句话耐改，换底模 / 换 tag 体系都不用重写）；
- **负面提示词**；
- **示例产物**：可以挂最多 24 条画廊产物（对用户说文件名，工具参数里是 `#mediaId`），
  界面画成缩略图，AI 用 `comfy_use_media` 把示例投进 ComfyUI 当参考。

正文空着 = 卡没写完：工具会提醒，AI 会按角色 / 画风的长度要求补。写作规则与自检清单在
skill `prompt-engine` 的 `references/identity.md`（角色卡 600+ token 全身上下；画风卡 100~200 token 起，复杂画风按覆盖清单写长）。

**工作台怎么用**（`prompt-engine` skill）：输入区底行的 `+` 菜单里选「角色卡 / 画风卡…」
（或直接输入 `@`）→ 点卡选中，面板**不收起**，可以接着点第二、第三张角色卡（多角色同框）；
再点同一张 = 取消，画风卡仍然只有一张（选新的替换）。输入框上方每张卡一个 chip，发送时
每张角色卡各拼一段 `[CHARACTER CARD]`、画风卡一段 `[STYLE SPEC]`（**逐字正文**，按选中顺序）
放在用户要求前面；卡上有负面提示词时再各带一段 `[CHARACTER NEGATIVE]` / `[STYLE NEGATIVE]`
（模型据此选正面措辞，不把排除表抄进正文），末尾再带一行 `[卡片来源]`（说明这段正文就是
卡片库里的当前版本，核对内容不必再 `search_*` 查一遍）。模型按 skill `prompt-engine` 扩写成一整段提示词。AI 给的成品提示词一律放进
Markdown 代码块（系统提示要求围栏语言写 `text`），聊天气泡里可以一键复制。

为什么是结构化的一张表而不是长期记忆：记忆是"一行一条文本"、有 100 条上限、超限**直接报错**，
而卡片要按名字幂等地反复覆盖。

- **入口**：「预设库」页**顶部导航**直接切到「角色卡」/「画风卡」（与「常规预设」同级，
  不再是右上角的「卡片库」子页）；点卡片本体 = 编辑，示例缩略图仍单独可点。
  刻意不做成第六个一级导航项 —— 窄屏上六个图标会挤成两行。
- **AI 五条工具**：`search_character_cards` / `save_character_card`、
  `search_style_cards` / `save_style_card`，以及 `view_card_examples`（按卡名 / id
  看卡上挂的示例图，核对新产物有没有还原画面元素；详情看不清时可以带 `region`
  只附某一张示例的局部）。两个正面字段都是**整段替换**：想在已有内容上补两句，
  先把卡读出来、再给完整的那一份（追加会把两段风格不同的提示词粘成一条）。
- **端点**：
  - `GET/POST /api/ai/{character,style}-cards`、`GET/PUT/DELETE /api/ai/{character,style}-cards/{id}`
    （`PUT` 是全量替换，界面弹窗用）；
  - `GET/POST/PUT /api/ai/{character,style}-cards/{id}/examples`、
    `DELETE /api/ai/{character,style}-cards/{id}/examples/{mediaId}`。
- **老库升级**：schemaVersion 11 把卡表里残留的 `tag_prompt` **转成自然语言**灌进 `prompt`
  （只填空卡，已有正文一个字不动；只在升到 11 的那一次跑）。新库不再建那一列；
  老库那一列留在原地、再没人读。老 `tags`（JSON 数组）的更早一次迁移照旧。
- **不进同步范围**：卡片是桌面侧知识，手机提交走 `comfy_queue_submit`；与 `workflow_recipes` 同一档。

**常规预设点名**（2026-11-15）：`@` 面板第三个页签是「常规预设」。选中一条后先选用法：

- **直接用它的工作流**：把预设 id / 正文 / 参数 / 锁状态交给模型，要求它按这条预设保存的工作流
  （`comfy_submit(promptId=…)`）提交，不改写提示词与参数；没有保存工作流的预设这个选项置灰。
- **只跑提示词**：只取正文，工作流由模型按常规流程挑。
- **基于它修改提示词**：以原正文为底稿改写，要求模型把改后的完整版本给用户看。

**预设绑定工作流**（2026-11-19）：预设 = 提示词 + 生成参数 + 可选工作流；工作流原文存
`prompts.workflow_json`，可提交的 API 节点图通过 `prompts.source_ref` 指向 `capture_runs.raw`。

- 从产物「存为预设」时自动带上那条提示词的工作流（`workflowFromPromptId`），不再只剩一堆参数；
  普通「复制一份」也一起复制工作流原文与 `source_ref`。
- 「预设库 → 新建预设（原「新建提示词」）」和编辑页可以导入 ComfyUI 工作流 `.json`：
  桌面端直接把文件拖到编辑页的投放区，也可以点击选择；界面会先把原文读出来再交给后端，
  所以文件放在「下载」目录也能导入。界面格式（`nodes`/`links`）需要 ComfyUI 在线转换成
  API 图，连不上会明确报错；「导出（API）」得到的节点图原样可用。
- 编辑页可以「移除」工作流；不带任何工作流字段的普通保存**不会**清掉原绑定。

常规预设默认**锁定**（AI 只读）：用户已有的、用户手动新建的都锁着；预设库的卡片 / 详情页与编辑页
都有「允许 AI 编辑」开关，打开后才解锁。AI 侧新增 `save_prompt` / `update_prompt` 两条工具：
`save_prompt` 新建的预设默认解锁（它自己写的，后续还能改），`update_prompt` 遇到锁定条目返回
`PRESET_LOCKED` 并提示用户去解锁或另存，不会绕过。数据库是 `prompts.locked`（老库补列后全是 1）。

## 5. 端口、环境变量、运行布局

```powershell
Get-Content .run\api.json          # 后端实际监听的端口（唯一真源）
```

| 环境变量 | 作用 |
| --- | --- |
| `COMFYHUB_PORT` | 想要固定端口时设（默认 `0` = 让系统挑） |
| `COMFYHUB_SERVER_EXE` | 指定后端 exe（**把映像挪出受限区**的唯一开关，[docs/confinement-integrity.md](docs/confinement-integrity.md)） |
| `COMFYHUB_PROJECT_ROOT` | 覆盖运行根目录（工具白名单 / 库 / 产物都按它算） |
| `COMFYHUB_COMFY_URL` / `COMFYHUB_COMFY_OUTPUT` | ComfyUI 地址 / 产物目录的环境默认值 |
| `COMFYHUB_HTTPS_PROXY` | 出网代理（本机与内网强制直连；写 `direct` = 强制直连）。不设就按系统代理 |

要看"这次出网到底走不走代理"：`GET /api/system/outbound`（设置 → 本地服务 → 联网代理；
加 `?probe=1` 会真的向 Civitai / Danbooru 各发一次请求，5xx 也算"网络通了"）。

**两种运行布局**（改路径解析前必读 [docs/backend-runtime.md](docs/backend-runtime.md) §3）：源码树（根 = 有 `server-rs/Cargo.toml` 的那层，
后端用 `server-rs\target\{release,debug}\`）与发布包（根 = `ComfyHub.exe` 所在目录，后端在同级 `backend\`）。

## 6. 为什么建议放到工作区外

工作区里构建出来的 exe 带着 **Low 完整性标签**，Windows 取 `min(父进程, 映像)` ⇒ 进程也是 Low ⇒
**写不了工作区外**（ComfyUI 的 `input` / `output` 都在工作区外），表现是 `拒绝访问 (os error 5)`。
把整套 ComfyHub 打包到工作区外再运行就没有这个问题：

```powershell
pwsh -File scripts\pack-release.ps1 -OutDir D:\dist\ComfyHub
D:\dist\ComfyHub\ComfyHub.exe
```

真因、判据与另两条处方见 [docs/confinement-integrity.md](docs/confinement-integrity.md)；界面右上角受限时会有一条常驻横幅（`GET /api/system/confinement`）。

## 7. 脚本速查

| 脚本 | 干什么 |
| --- | --- |
| `dev-app.ps1` | 保证后端二进制是最新的 + `flutter run -d windows --debug`（改完按 `r` 热重载） |
| `backend.ps1` | e2e / dev 用的后端旁路：`start` / `stop` / `status` / `build`（先修映像标签） |
| `api-port.ps1` | 读 `.run\api.json` 拿端口（脚本侧唯一的读法） |
| `pack-release.ps1` | 打包 / 校验发布包（`-OutDir` 建议指到工作区外；`-Clean` 不动运行期数据） |
| `check-skills.ps1` | 打包 / 构建前体检：修正 skills 的转义，校验 `SKILL.md` 的 frontmatter（`pack-release.ps1` 与 `flutter build windows` 都会跑；失败详情用 `flutter build windows -v` 看） |
| `comfy-path.ps1` | 找 ComfyUI（判据与后端 `comfy_dirs` 必须一致） |
| `mcp-runtime.ps1` | 可选能力：MCP 运行时（检测优先，装不上下载便携版兜底） |
| `video-poster.ps1` | 给视频产物取封面 / 预览帧（可选能力） |
| `gen-builtin-catalog.ps1` | 重新生成内置模型目录的冻结副本 |
| `build-apk.ps1` | 打 Android 包（只出 arm64-v8a）；加 `-Install` 编完直接 `adb install -r` 到接上的手机 |
| `e2e-*.ps1` | 端到端自测（都不出网）：`ai-tools`、`capture`、`submit`、`image-edit`、`pair`、`recipe` |

## 8. 捕获与接口

**自动捕获三条入口**：轮询 `/history`（默认 4s）、应用上线时的离线补收、以及手动目录导入
（读 PNG 内嵌元数据）。轮询平时只看最近 100 条；窗口里最老的一条在库里从没见过时会改拉完整
`/history`，所以离线期间跑再多条也能按生成顺序补回来。如果离线期间 ComfyUI 重启过（它的
`/history` 是进程内的，重启即清空），上线后会扫描 output 目录里最近 24 小时的产物，把它们
连同 PNG 内嵌的 prompt / workflow 补进库；仍挂在 `/history` 里的文件留给轮询按 prompt_id
入库，不会重复建提示词。配置在设置页「ComfyUI 自动捕获」；一次运行到底怎么进来的，看
`capture_runs.source_kind`。

**REST API** 的机器可读真源是路由表本身：`server-rs/src/web/routes.rs`、`web/write_routes.rs`
与各模块自己的 `router()`（例如 `library/character_cards.rs`）。人读的契约文档：

| 文档 | 管什么 |
| --- | --- |
| [docs/run-event-contract.md](docs/run-event-contract.md) | 一轮 Run 的有序块类型 + 实时事件（SSE） |
| [docs/run-kit-contract.md](docs/run-kit-contract.md) | `GET /api/ai/run-kit` 下发给手机端的规则工件 |
| [docs/sync-api-contract.md](docs/sync-api-contract.md) | 同步 API 与手机排队提交 |
| [docs/tool-scope-contract.md](docs/tool-scope-contract.md) | `DESKTOP` / `MOBILE` 工具作用域 |
| [docs/sqlite-schema-contract.md](docs/sqlite-schema-contract.md) | 库结构、**加列怎么迁移**、红线 R1~R4 |

常用只读探针：`GET /api/health`（引擎与 schema 版本）、`GET /api/ai/tools`（当前能跑的工具）、
`GET /api/system/confinement`（本进程受不受限）、`GET /api/stats`。

### 8.1 产物导出（2026-10-27）

产物原件本来就在磁盘上（`<根>\storage\media\<stored_name>`），库里存的是**定位 + 元信息**；
此前缺的是"带出去"的入口。现在四个入口：画廊顶栏（全部 / 仅收藏）、画廊多选（选中项，
集合格子会展开成整组）、产物详情页「更多 → 导出这一条…」、设置页「导出产物」。

- 后端 `POST /api/media/export`（**只允许回环**，会往任意绝对路径写文件；手机端不显示入口）；
  实现只有一份：`server-rs/src/media/export.rs`。
- 落盘结构：`图片/` `视频/` `音频/` `其它/` 按类型分；同一集合单独一个文件夹（`collection.json`
  记成员顺序）；每份产物旁边一份 `<文件名>.json` 侧车（提示词 / 集合 / 工作流引用）。
- 工作流按内容 SHA-256 去重放 `工作流/`（界面格式 `*.ui.json`；有捕获记录时再带 `*.api.json`）。
- 根目录 `导出清单.json` 是总账：相对路径、数量、失败原因。文件缺失 / 复制失败**只报那一条**，
  其余照常导出；同名文件不覆盖，自动加序号。**只读库、不搬不移**。

### 8.2 备份与恢复（2026-11-06）

库是一个 SQLite 文件，备份也就是一个文件 —— 真正要设计的是"**什么时候换文件**"。

- **备份**走 `VACUUM INTO`：在一个读事务里把整库写成一个新文件，不停服务、产物没有 WAL。
  落在 `<根>\backups\comfyhub-<UTC 时间>.db`，自动保留最近 10 份；恢复前自动拍的那张
  `before-restore-*.db` 另算，保留 5 份。
- **只备份库**：提示词、标签、角色卡 / 画风卡、会话、工作流配方、捕获记录与索引都在里面；
  产物原图在 `<根>\storage`，不在备份内（几十 GB，而且恢复本来就不该动它）。
- **恢复分两步**：`POST /api/system/restore` 只做**校验 + 拍保险 + 落标记**，真正换文件发生在
  **后端下次启动**（`db::open_or_create` 里、开库之前 —— 活着的连接上换库会让 SQLite 读到
  两个库拼起来的页，而且不报错）。界面上因此是"已准备好，正在重启本地服务…"。
  崩在中间也没事：标记还在，下次启动接着做完（`restore-tmp` 不在就从备份重建）。
- **恢复只允许回环调用**（它会替换这台机器上的库；配对令牌不该顺带授权这个）。
- 端点：`GET/POST /api/system/backups`、`DELETE /api/system/backups/{name}`、
  `POST /api/system/restore`。实现只有一份（`server-rs/src/infra/backup.rs` +
  `server-rs/src/web/backup.rs`），界面在**设置 → 本地服务 → 备份与恢复**。

### 8.3 存储占用、孤儿文件与事件归档（2026-11-06）

桌面端此前看不到自己占了多少盘。现在**设置 → 本地服务 → 存储**：

- **占用**按目录列：数据库（含 `-wal` / `-shm`）、库备份、产物原图、产物缩略图、
  对话附件、附件缩略图、AI 数据（Skills / 记忆 / MCP 运行时）、运行日志。只读统计，
  不改任何东西。
- **孤儿文件** = 磁盘上有、库里没有对应行的文件。只扫四个平铺目录
  （`media` / `thumbs` / `ai-attachments` / `ai-thumbs`），**先扫描、再确认**，
  而且 **1 小时内动过的文件不算**（可能正在上传）。⚠ 恢复过更早的备份之后，
  备份之后新生成的产物也会落进这一类 —— 所以绝不自动删，界面上要把这一点说清楚。
- **事件归档**：`ai_run_events` 是按 Run 留尾部 4000 条（R5），更早的行会一直攒着。
  归档把 N 天前的行先写成 `<storage>\ai\run-events\run-events-<UTC>.jsonl`，再从库里删掉。
  **正在跑的 Run 一条不动**，一次最多 2 万条（还有就提示再点一次），
  归档文件只留最近 10 份（否则只是把库里的涨换成磁盘上的涨）。
- 端点：`GET /api/system/storage`、`POST /api/system/storage/orphans`（`apply` 缺省 false，
  删除时只允许回环）、`POST /api/system/events/archive`（只允许回环）。

## 9. 数据库

- 位置：`<根>\.db\comfyhub.db`；数据目录可以在「设置 → 数据目录」搬到别的盘（指针写在
  `<根>\data-dir.json`，库与 `storage` 一起走）。**SQLite 单文件，没有服务**。
- **产物原件不在库里**：落在 `<根>\storage\media\<stored_name>`，`media_assets` 只存
  `stored_name` / 大小 / 哈希 / 提示词与工作流等元信息。导出（§8.1）是**复制**，不搬不移。
- 建表真源：`db/schema.sqlite.sql`（收敛式 DDL，重跑安全）；版本号是 `PRAGMA user_version`
  （`server-rs/src/infra/db.rs` 的 `SCHEMA_VERSION` 与 DDL 末尾那行**必须相等**，有用例钉）。
- **加一列要三处一起改**：DDL + `infra/db.rs` 的 `NEW_COLUMNS`（`ALTER`，每次开库按
  `PRAGMA table_info` 探测）+ `SCHEMA_VERSION` +1。理由与防线见
  [docs/sqlite-schema-contract.md](docs/sqlite-schema-contract.md) §2。

## 10. 测试

```powershell
$env:PUB_HOSTED_URL='https://pub.dev'; flutter analyze; flutter test   # 前端：静态检查 + 用例
cargo test --manifest-path server-rs\Cargo.toml                       # 后端：lib + 集成
pwsh -File scripts\e2e-submit-test.ps1                                # 提交链路（6 幕，不出网、不花钱）
```

- **刻意不在这里写用例数与耗时**：它们每加一批用例就漂一次（历史上前一版写的还是
  「592 例 ≈ 65s」「lib 789 + 集成 158」，早就对不上了）。要数字就看 `flutter test` /
  `cargo test` 自己的输出，别抄进文档。
- **push / PR 时 GitHub Actions 会跑前两条**（`.github/workflows/ci.yml`，Windows runner）：
  `dart format --set-exit-if-changed` + `flutter analyze` + `flutter test`，
  `cargo fmt --check` + `cargo clippy --all-targets -- -D warnings` + `cargo test`。
  e2e 不进 CI（要本机后端与 ComfyUI 现场）。
- **依赖自动升级**：`.github/dependabot.yml` 每周一开一次 PR，把 pub / cargo / actions 的
  **小版本与补丁**合成一条（大版本仍然一条一个 PR，要人看 breaking change）。它不在回归链路上 ——
  不想被 PR 打扰就直接删掉这个文件，CI 不依赖它。
- 纯逻辑改动跑单测就够；**改了 `HarnessRunner` 的上下文拼装要跑三条 e2e**（见 [docs/ai-tools-wiring.md](docs/ai-tools-wiring.md)）。
- 要**活体**验收（真 ComfyUI）用 `spot_check`：`cargo test --test spot_check -- --ignored`。
- 测试落盘一律 `testpaths::scratch()`（`server-rs\target\.scratch\`）—— 受限会话里写 `%TEMP%` 必红。

## 11. 排错

**先在 [docs/pitfalls.md](docs/pitfalls.md) 里搜现象**（60+ 条：现象 → 原因 → 处理）。最常撞的三条：

| 现象 | 先怀疑 |
| --- | --- |
| `拒绝访问 (os error 5)` / `COMFY_WRITE_BLOCKED` | 进程受不受限（§6）；别去改 ACL、也别"换个终端重起" |
| "我改了但界面/服务没变" | **构建新鲜度**：Release 看 `data\app.so`、后端看 `server-rs\target\release\` 的时间 |
| `Invalid image file` | 投放的目录 ≠ 实例在读的 `input`（去向实例本身确认，别猜） |

## 12. 文档地图

| 文档 | 给谁看 |
| --- | --- |
| [AGENTS.md](AGENTS.md) | 全局规则与文档索引（动手前必读；细则都在 `docs/`） |
| [docs/ui-conventions.md](docs/ui-conventions.md) | 界面规范：导航 / 布局断点 / 列表与懒构建 / 文案 / 标题联动 / 翻页 |
| [docs/perf-measurement.md](docs/perf-measurement.md) | 帧耗时测量（Dart MCP Server；判据是长帧，不是平均帧率） |
| [docs/desktop-multi-window-plan.md](docs/desktop-multi-window-plan.md) | 桌面多窗口：3.50 官方多窗口为什么还不能用、先拆哪几处、怎么拆 |
| [docs/backend-runtime.md](docs/backend-runtime.md) | 后端运行时：静默启动 / 路径解析 / 数据目录 / 落盘布局 / Release 装配 |
| [docs/confinement-integrity.md](docs/confinement-integrity.md) | 受限环境：Low IL 完整性标签的机理、三条处方与四条纪律 |
| [docs/environment.md](docs/environment.md) | 本机环境硬约束、MCP 运行时、视频插件与 WebView 依赖 |
| [docs/ai-tools-wiring.md](docs/ai-tools-wiring.md) | AI 工具接线纪律：审批 / 附件 / 提交与产物 / 事件流 / 前缀缓存 / 结果缓存 |
| [docs/pitfalls.md](docs/pitfalls.md) | 排错表（现象 → 原因 → 处理） |
| [docs/implementation-master-plan.md](docs/implementation-master-plan.md) | 目标架构现状 + 14 条红线 + 分阶段验收判据 |
| [docs/ai-tools-and-skills.md](docs/ai-tools-and-skills.md) | AI 工具与 Skills 的接线（含与 DSH 的对照） |
| [docs/permission-audit.md](docs/permission-audit.md) | 写工作区外的 13 处，逐条标注退路 / 闸门 |
| [docs/pairing-design.md](docs/pairing-design.md) | 配对闸门与密钥下行 |
| [docs/workflow-recipe-design.md](docs/workflow-recipe-design.md) | 工作流配方 |
| [docs/workflow-blueprint-design.md](docs/workflow-blueprint-design.md) | 工作流蓝图与接线体检（含两份 krea2 结构样例的实测结论；样例不是出图起点） |
| [docs/mobile-harness-design.md](docs/mobile-harness-design.md) | 移动端 harness（Android Kotlin） |
| [docs/archive/](docs/archive/README.md) | **已归档**：做完了的任务书、被取代的进度快照、当时的审计与调研 —— 不是当前依据 |

## 13. 已知限制

- **桌面端只有 Windows 构建**：macOS / Linux 没有实现，仓库也不带这两份脚手架 ——
  留着只会让人以为"能编"。真要支持时用 `flutter create --platforms=macos .`（或 `linux`）重建，几分钟的事。
- **手机端是可选能力**：首次使用必须先连一次桌面取 `run-kit`（规则 / 系统提示 / 工具清单的真源），
  排队提交也要求桌面在线；本地 Run、附件、审批、通知、分享这些能力已经可用。
  见 [docs/mobile-harness-design.md](docs/mobile-harness-design.md)。
- **MCP 运行时是可选下载**（几百 MB，装不上只影响一批 ComfyUI 工具，不拦启动）。
- **ComfyUI 必须在跑**：AI 的 ComfyUI 工具都直连 `comfyUrl`（默认 `127.0.0.1:8188`），连不上会如实报。
- **NSFW 开关只影响两件事**：注入那段越狱/人格系统提示、以及把标记过的产物在列表里打码。

## 14. 开源与致谢

Flutter / Dart、Rust（axum / rusqlite / image / tokio）、ComfyUI（含 `comfy-mcp`、`comfy-cli`），
以及随包依赖 A2UI（`a2ui_core` / `a2ui_flutter`）、Material UI 的维护者。
