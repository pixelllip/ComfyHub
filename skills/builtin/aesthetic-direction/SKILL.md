---
name: aesthetic-direction
description: 决定一张二次元 / 2.5D 图"为什么好看"的构图与画风：先定记忆点，再用"四个数字（含距离）+ 三层景 + 画幅"引导构图（画幅定宽高预算，"画框容纳句 + 三层景 + 脸降级"帮助引导裁切但不保证；镜头 mm 与光圈 f/x 无效、不写；精确构图不在提示词范围内），用"介质族 + 分部位画法"定画风，出图后用四眼、放大保真检查与五轴诊断决定改哪一句。画风可再拆成"线"与"上色"两条轨道分别定，风格 LoRA 也可以只借线稿、上色由提示词决定。含 12 种构图配方、12 套画风配方、评图规则，以及与 r2i-prompt 七段骨架的接线表（决策单 → 槽位）。不替代 r2i-prompt 的七段骨架、card-writer 的卡片正文、krea-2 的出图流程。
whenToUse: 用户要"好看 / 有氛围 / 有构图 / 换画风 / 2.5D / 二次元 / 电影感 / 大片感"的图；要给一张图定构图与画风；图不好看要诊断改哪一句；要把某张图的构图或画风迁到新图；要跑风格对比实验；写画风卡但不确定风格方向时；要扩图（outpaint）把胸像 / 半身扩成全身或扩宽场景时。
version: 5
---

# 美学统筹：先定一个记忆点，再定几何，最后定介质

这张图凭什么被记住？——先回答这一句，再动提示词。回答不出来，后面写多少"电影感 / 高级感"都只会得到一张正确的废片。

## 0. 边界

| 管 | 不管 |
| --- | --- |
| 选构图、选画风、两者配比、出图后的诊断 | 成品七段骨架（`r2i-prompt`）——只交决策单，见第 4 节 |
| 给构图与画风写可执行的英文短语 | 角色卡 / 画风卡正文（`card-writer`） |
| 判断某套画风在当前模型上能不能落地 | 工作流节点接线与参数（`comfy-workflow-guide` / `krea-2`） |

顺序、字数、七段对接是**防漏清单**，不是构图控制器；同样的约束换个顺序，构图不会因此改变（R9）。

具体配方在 `references/`：

- `compositions.md` —— 12 种构图、四个数字、三层景、画幅 × 姿态、数字自洽；
- `style-families.md` —— 6 个介质族、12 套画风、2.5D 三段式、线的四个开关、LoRA 两条轨道；
- `light-and-color.md` —— 明度 / 色板 / 布光 / 边缘，四条条款的效力排序；
- `evaluation.md` —— 四眼诊断 + 放大保真检查、五轴评分、症状 → 改哪一句；
- `r2i-handoff.md` —— 与 `r2i-prompt` 七段的接线：决策单、槽位映射、头高 × 画幅的换算。

**实测记录、工作流契约与逐张判定不在 skill 里**：见仓库 `docs/archive/aesthetic-direction/`（不随发布包；模型读不到，也不需要读——本 skill 的可执行判据已经写在正文与 `references/`）。

## 1. 一个记忆点（30 秒，必须先做）

只选一个：

- **一个动作**：回头、抬手挡光、把伞压低、指尖停在唇边；
- **一束光**：逆光边缘、窗格投影、霓虹在水里的反光；
- **一个颜色**：朱红围巾、青色夜、奶油白的头发；
- **一个形状**：巨大的圆窗、狭长走廊、三角站位。

然后给它**一处主对比**：最亮、最锐或最饱和，按记忆点选一项为主，不要求三项同时顶格。其余区域可以丰富，但不要用同面积、同强度的大对比块与它争夺第一眼。判据：缩略图 120px 宽还能一眼指出它，放大后又能继续读到材质与光影。

> 反例：一张"什么都有"的图——脸清楚、背景清楚、道具清楚、颜色均匀——什么都不记得。这不是画风问题，是没定记忆点。

## 2. 定构图：一种构图 + 四个数字 + 三层景

从 `compositions.md` 的 12 种里**只选一种**（中轴对称 / 三分偏移 / 低机位 / 高机位 / 框中框 / 前景遮挡 / 逆光剪影 / 负空间 / 对角线 / 引导线 / 三角群像 / 极近特写）。

四个数字，每次都要写（机位那一组里必须带距离，否则头高只是档位，裁切只能靠猜）：

```text
camera at 1.5 m, four metres away, level          ← 机位高度 + 距离 + 俯仰
she stands on the right third                      ← 主体位置
head one eighth of the frame height                ← 主体多大（档位，不是像素）
the frame is cut across both thighs                ← 画框切点
```

> **镜头 mm 与光圈 f/x 不写进提示词。** 实测（2026-11-25，krea2 + 2.5D 画风卡，同 seed、只换这一句）：
> `85 mm at f/1.8, shallow depth of field` 换成 `24 mm at f/8, deep focus`，人物占画高、透视、背景糊化
> 程度全部不变——既没换出景深，也没换出广角。这两个数在本模型上是**装饰词，不是把手**。
> 要浅景深就写画面结果（"the background melted into one pale grey"），要广角就写空间结果
> （"the near wall runs close and wide at the frame edge"），不要指望 `mm` 生效。
> 想真正换焦距只能走工作流侧（镜头节点 / ControlNet / i2i）。

三层景，每层至少一件，写方位与前后关系：

```text
前景：an out-of-focus iron column fills the near left fifth
中景：a bench two steps behind her left shoulder
背景：the glass roof overhead, bare tracks beyond the platform edge
```

判据：**删掉任何一层，画面应该变空、机位应该变近。** 没这个反应，说明写的是形容词，不是景。

**要远景时**，四条必须一起写（缺一条镜头就往前挪一档）：

```text
the whole figure from hair to shoes sits inside the frame, with empty floor below her shoes and empty roof above her head
head one fourteenth of the frame height, shoulders one sixteenth of the width, small in the lower left third
a bench and a luggage cart in the near left foreground; the glass roof overhead; the platform edge across the bottom sixth
at this distance her face is a pale shape with no readable features
```

距离也要写：1/14 的头（按 6 头身算）约在 4–5 m 外；只写 `far away` 不算数。

`wide shot / full body / far away` 单独写通常不够。四条要一起写：只写愿望句容易退回中景，
只写头高数字也常被忽略；画框句 + 三层景 + 脸降级一起写，能提高主体退远的概率，但不保证。锁到 1/14 的代价通常是脸变成
没有五官的浅色形状；要可读的脸退到 1/12，或分两步出图。细节见 `compositions.md` §二点五。

这四条之外还有一条**自洽约束**：头高要和头身数、脚线配对（`头高 × 头身数 = 占画高`）。1/14 的头高只和
七头身自洽；换成 5.5 头身还写 1/14，会得到一根十四头身的竹竿。自洽只保证描述不矛盾，不保证落位（§二点七）。

**画幅定的是宽高预算，不是裁切开关。** 同一具站姿身体，在 2:3 里占约四成画宽，在 3:2 里只占约两成——这是几何。但 3:2 不会自动裁脚：把**画框容纳句、三层景、头高**写成一组互相咬合的描述（例如 "the whole figure from hair to shoes sits inside the frame, with bare floor below her shoes" + 1/10 头高 + 三层景），3:2 也能装下全身，只是上下余量更紧、换 seed 更容易切到鞋。要稳，用 2:3；要环境感，用 3:2 并接受更小的画宽占比与更紧的余量。

**引导裁切看"画框句 + 景层 + 脸降级"，不是镜头数字。** 实测：只改 mm / f 值裁切不变；补齐画框容纳句、景层锚点与脸降级曾帮助部分远景退远，但 2002 写全这些句子仍裁到膝上，所以它们只是引导，不是裁切开关（`compositions.md` §二点五 / §二点七）。

### 画幅无关的构图锁定（跨画幅同构）

目标是**同一个人、同一套构图，换任何画幅都完整入镜**（范例：站台图 2:3 与 3:2 双画幅成立）。写法是让描述只依赖**比例词**、不依赖绝对坐标：

1. **方位词用比例**：`the right third` / `the near left fifth` / `the bottom sixth` —— 换画幅语义不变；
   绝对坐标（`at 37% width`）换画幅即失效。
2. **容纳句画幅无关**：`the whole figure from hair to shoes sits inside the frame, with bare floor below her shoes and empty corridor above her head` —— 这句对 2:3 和 3:2 同时成立，是跨画幅的主力句。
3. **头高随画幅换算，其他不动**：竖幅 2:3 全身用 1/8，横幅 3:2 全身退到 1/10（人占画宽从 0.47 降到 0.16）；其余全部逐字复用。换画幅时**只改头高 / 肩宽两个数 + 距离档**，改别的必然漂移。
4. **头高与头身数同句绑定**：`her head about one tenth of the frame height, her full figure about seven and a half heads tall` —— 两个数是同一件事，拆开写容易让模型拿身体长度去凑头高。
5. **人物段必须轻量，脸部只给一句总述**（2026-11-26 对照实验定论，取代"模型保脸天性"的旧说）：远景档（头高 ≤ 1/10）的人物段照范例写——发与衣**合并成一段**（约 160 词），脸**不单独成段**，只在姿势段末尾给一句表情总述（`Her expression is quiet and reserved, with relaxed facial muscles`）。**不要写虹膜分层 / catchlight / 眉毛唇缝这类五官细目，也不要让同一个锚点在脸、发、衣三段各出现一次。**
   - 实测依据：同画幅同 seed，范例结构（人物段轻）竖幅头身 **5.3**、全身入镜；四条"优化规则"叠上（独立脸段 + 锚点双现 + 特征密度 ≥40%）之后，竖幅头身掉到 4–4.5、横幅掉到 2.3–2.4。人物段每多写一句五官，模型就把头放大一档——**不是它爱脸，是你的五官句在跟构图段抢预算**。
   - 要远景又要可读的脸，走两步出图（先锁远景，再 i2i 放大重画脸），别在一条提示词里既写全身又写近景五官。
6. **距离跟头高档走**：1/8 → 约 4 m；1/10 → 约 6–8 m；1/14 → 约 10–12 m。
7. **远景的全身余量别叠加"左留白 2/3"这种硬指标**：容纳句 + 头高 + 留白比例三个约束同时顶格时，模型会缩身或缩画幅来同时满足；留白写成"the open left side stays airy"（软描述）而不是"keeps two thirds of the width"（硬指标）。
8. **景层物用方位 + 前后关系，不用坐标**：`a bench two steps behind her left shoulder`、`the glass roof overhead` —— 这类句子在任何画幅下都能落位。前景遮挡物的位置指令只写"哪一侧 + 第几分之一"，实测再细（"只占左上角"）模型也只会落在那一侧的中部——它听"侧"，不听"角"。
9. **留白区点名走势物**：空的那一侧必须有一件**有方向的场景物**（`two steel rails with visible sleepers run from the lower left corner deep into the distance`），否则模型拿"玻璃顶棚 + 站台"自由发挥成天桥 / 廊道（实测翻车：竖幅站台漂成步行桥，轨道只在角落一现）。
10. **朝向三件套**：身体朝向、头部朝向、目光方向是三件事，都要写（`her body turned three-quarters toward the open left side, her head continuing that turn, her gaze travelling out beyond the frame edge`）。只写身体朝向、不写目光时，实测人物会转成正脸看镜头——"看镜头"是模型的默认读法，会压过身体句。补上"her face seen in three-quarter view from the left"这种**面部视角**词后，竖幅实测目光与面部视角双双锁定（四轮终审 A4 = 5）——朝向三件套 + 面部视角词四件一起写才稳。
11. **光方向要写"从哪条边来"**：只写"warm dusk light"不锁方向时，实测主光会随机落到右侧（竖幅第三轮 D16 翻车）；写成"the warm dusk light streams in from the left edge, her right side falling into soft shadow"，方向句必须带"edge"这种画面锚。终版实测双画幅光向全锁（D16 = 5/5）。
12. **画幅词只写一句、写结果**：`a 2:3 portrait frame` / `a 3:2 wide frame`；不要写 `landscape`（会被读成"风景画"——实测翻车：3:2 出了无人的沙漠）。

### 跨画幅同构的实测边界（2026-11-26 像素量化定论）

上面 12 条是**必要条件**。边界在哪里，用像素量过（krea2 + tanihara LoRA，3:2 横幅，固定 seed，四版写法迭代）：

| 版本 | 纵向尺寸的写法 | 人物占画高 | 鞋底余量 | 结果 |
| --- | --- | --- | --- | --- |
| v1 | 4 m + 描述性容纳句 | >100% | 出框 | 裁到大腿 |
| v2 | 7 m + "small within wide frame" + 站立句 | >100% | — | 头顶出框，姿势变蹲坐 |
| v3 | 百分比数字（身高 45% 画高 / 头顶 12% / 鞋底 40%） | 94.9% | 0.84% | 姿势与横向都执行了，纵向没进构图计算 |
| v4 | 机位语言 + "两排地砖" + 长椅到她肩膀 | 91.05% | 6.16% | 只有地砖句生效，长椅锚失效 |

**结论三条：**

1. **提示词能锁"是否完整入镜"，锁不住"人多小"。** 三次改写法把纵向余量从"出框"推到"贴边"（v1/v2 → v4 鞋底余量 6%），但**没有一次把人物拉到画高 60% 以下**。写法越具体（百分比 / 机位 / 尺度锚），模型越只执行其中能落地的那个词，"人小"本身几乎不响应。
2. **画幅与"人有多小"要先对齐，不是先写提示词。** 竖幅 2:3 全身 ≈ 画高 90%（范例即如此，且成功）；横幅 3:2 全身同样落在 90% 以上——**"全身 + 小人 + 大留白"是竖幅的活**。横幅要真"人小"，只有三条路：加大分辨率后重新构图裁切、先竖幅出图再扩图补白、或上 ControlNet / 深度图约束人物尺寸。在 3:2 里用文字压人高，四次实测全部失败，别再把时间花在这上面。
3. **跨画幅同构的正确工序**：两张图各自独立出图（同构图段文字、同 seed、不同画幅），**不要**先出一张再裁 / 拉伸 / 外扩成另一张。人物段务必按第 5 条轻量化——重人物段是横幅出"断躯 / 裁腿 / 头出框"的共同上游。

**竖幅终版实测（2026-11-26，轻人物段 + 容纳句 + 鞋下留地句，1184×1776，三轮迭代）：** v6 得 134/150——头顶余量 9.57%、人物占画高 89%、头身比 6.37–7.44（轻人物段之前只有 5.0–6.5）、右三分 70%、身体与目光全朝左、服装道具 10/10、2D 脸 + 3D 身 + 2.5D 发成立、三层景齐、光向锁左。

- **"鞋下的投影不吃底边"可以靠文字修，但要用拆开鞋与影的写法**：`the shoes and their cast shadow both sitting fully inside the picture with visible tiled floor below the shadow` —— v7 实测投影余量 0.00% → 0.50%、投影下方出现 9 行地砖。代价是这句会在同一区域捏出一条贴边的亮带（v7 因此从 134 掉到 129），**交付前必须人眼确认那条带是地砖缝还是合成接缝**。
- **提示词到此为止的部分**：手指（缺拇指、四指等长）、颈部粗细（颌宽的 0.15 vs 正常 0.45–0.55）、头身比要再往 7.5 上推——这三类要靠 LoRA / i2i 精修 / 分步出图，别再改措辞。

> **落地建议**：要鞋下真留白，别在 2:3 里硬压，改用**先 3:4 出图再裁成 2:3**（3:4 里鞋下必有地面），或出图后用 outpaint 补底边。这是工序问题，不是措辞问题。

**数字要自洽，但别指望它锁构图。** `头高 × 头身数 = 全身占画高`，三个数成组只让描述不矛盾。
实测里反复加数字规则（远景数字、三数配对、脚线、细节预算）都救不回来——不是某一条写错，
是提示词层面锁不住构图；同一组自洽数字换 seed 仍会偏。要可复现的构图，本 skill 不接：
走工作流侧（`comfy-workflow-guide` / `krea-2`）（`compositions.md` §二点七、§二点八）。

两条纪律：

1. **不叠构图。** "对称又三分"会让模型取平均，得到正面半身。
2. **构图先于内容。** 先列必须入画的条目（身份、动作、景层物），再定景别；装不下就补景层物或加宽画幅，不先裁人。

## 2.5 构图锁定的三层策略

提示词能引导构图原型，但锁不住精确坐标。要真正锁定构图，按三层策略逐级加码：

### 第一层：提示词层（现有方法，能引导原型）

四个数字 + 三层景 + 画幅，能把构图引导到"低机位 / 对称 / 负空间"这个原型层级。这是基础，所有图都要写。

### 第二层：负面提示词层（排除不想要的构图）

正面提示词说"要什么"，负面提示词说"不要什么"。两者一起用，能把构图锁得更紧：

```text
no extra people, no cropped feet, no cropped head, no text, no watermark,
no letterbox, no white borders, no multiple views, no split screen
```

按构图类型补充：

| 构图目标 | 负面提示词补充 |
| --- | --- |
| 全身像 | `no cropped feet, no cropped head, no cut off at knees` |
| 远景 / 负空间 | `no close-up, no portrait framing, no large figure` |
| 单人像 | `no extra people, no crowd, no background figures` |
| 极近特写 | `no full body, no wide shot, no environment` |
| 对称构图 | `no asymmetry, no off-center subject` |

负面提示词不是万能的——它排除的是"明显错误"，不是"精确坐标"。要像素级锁定，走第三层。

### 第三层：工作流层（ControlNet / OpenPose / 参考图）

要可复现的精确构图，必须走工作流侧。ComfyUI 具体节点与参数建议：

| 需求 | 节点 | 关键参数 |
| --- | --- | --- |
| 锁定人物姿态 | `ControlNet` + `OpenPose` | `control_net: openpose`, `strength: 0.8–1.0`, `start_percent: 0.0`, `end_percent: 0.8` |
| 锁定构图线稿 | `ControlNet` + `Canny` / `LineArt` | `control_net: canny`, `strength: 0.6–0.9`, `threshold_a: 100`, `threshold_b: 200` |
| 锁定深度与空间 | `ControlNet` + `Depth` | `control_net: depth_midas`, `strength: 0.7–1.0` |
| 锁定画风参考 | `IPAdapter` + `Reference Image` | `weight: 0.5–0.8`, `start_at: 0.0`, `end_at: 0.6` |
| 锁定人脸一致性 | `IPAdapter` + `FaceID` | `weight: 0.8–1.0`, 配合 `InstantID` 或 `PuLID` |

工作流层是最终方案，但成本最高：需要准备参考图、调节点、跑测试。建议先用前两层，不够再上加第三层。

## 2.6 细节预算：焦点靠对比组织，不靠清空背景

**背景的信息量不必与主体复杂度成反比。** 肖像可以配丰富环境，简洁人物也可以配空背景。先选画面目标，再分配细节：

| 目标 | 人物与环境的关系 | 写法 |
| --- | --- | --- |
| 人像优先 | 脸与局部光影最强，环境提供遮挡、材质和纵深 | 保留环境物件，但把大色块、强高光和硬边移离脸部 |
| 环境叙事 | 人物与环境共同承载信息，允许背景更丰富 | 用光路、遮挡与色彩呼应串起两者，不把背景压成无信息色块 |
| 剪影 / 海报 | 大形与色块优先 | 主动减少小细节，保留少数图形锚点 |

**2026-11-26 对照的用户终审**：1999 优于按旧规则生成的 2001；1999 保留了更多光影与人像细节。1999 的丰富背景没有自动毁掉焦点，2001 将背景缩成"轮廓 + 单高光"也没有自动改善人像。这是**单组对照的改向证据**，不是"提示词越长越好"或"丰富必然更好"的定律；1998、1999、2001 还同时改变了取景与场景内容，不能把每个差异都归因于一句背景描述。参考图与提示词见 `references/11-26/`。

### 规则一：保留能产生画面的细节，删掉只增加名词的细节

细节按功能分三类：

1. **身份细节**：眼形、虹膜、发束、服装结构、关键道具。近景人像要保留，不能为了"主体突出"先删它们。
2. **光影机制**：光从哪来、穿过什么、在哪落下、亮斑什么形状、暗部被什么环境色填起。它比"柔和 / 电影感"更能产生可见层次。
3. **空间与材质**：谁挡谁、哪片叶子透光、金属哪里氧化、玻璃在哪反射。可以丰富，但应服务同一空间与光源。

不要为了压缩字数把第三类一律改成剪影。**先删重复清单、无后续作用的物件和互相竞争的大对比块，不删唯一的因果链。** 例如香水瓶可以写切面和反光；是否保留，看它是否帮助材质、光路或叙事，而不是看它是否位于背景。

```text
The window light passes through the lace brim and prints small bright openings across her cheek, dense at the brow and thinning toward the jaw.
A cut-glass bottle catches a few small fragments of the same window light; the walnut table stays darker than her lit cheek.
```

### 规则二：焦点看局部对比与面积，不看全图极值排名

窗户可以比脸亮，紫花可以呼应紫丝带，近处镜框也可以有清晰雕花。**不要写"背景最亮 / 最饱和 / 最锐处必须全部低于脸"这种全图禁令。** 应检查：

- 主体是否占住最有辨识度的**局部明暗对比**，而不是脸上所有区域都一样亮；
- 背景高亮、高饱和或高锐度是否形成**同等级的大块第二焦点**；
- 强调色是否以**小面积重复**形成呼应，而不是平均撒满全图；
- 脸旁是否有足够的**明度隔离与轮廓间隔**，头发、帽子和背景是否粘在一起。

```text
The bright window remains a broad pale field at the right, while the strongest small-scale light-and-shadow pattern sits on her eyes and cheek.
Small violet blossoms echo the ribbons at a lower intensity; the foliage immediately behind her hair stays darker and quieter.
```

### 规则三：层次是"遮挡 + 光路 + 清晰度分区"，不是越远越糊

三层景仍然要有，但每层可以有可读细节。远景可以保留图案，近景也可以失焦；关键是**相邻物体之间能分出前后，细节强度有分区，不是全图均匀锐利**。

```text
The wallpaper is interrupted where the mirror frame crosses it and disappears behind the nearer leaves.
The nearest raised silver ornaments are readable; the far side of the frame softens, while the tabletop objects keep their silhouettes and a few selective reflections.
```

1999 的壁纸、植物、镜框、桌面与窗户不能再当作"全部挤在同一平面"的实测反例。若某张图仍读成装饰墙，先查**遮挡、尺度与透视**，不要只删物件。

### 规则四：近景人像保真是一条独立契约

近景 / 胸像档要同时保住**五官结构、局部受光、发丝与服装材质**。背景简化不能替代这四项；远景的"脸降级"也不能反向套用。

```text
Her iris layers, lash line and small catchlights remain readable. The lace-patterned light keeps its crisp small shapes on her cheek, with a soft rose-to-violet transition in the shadow. Fine hair tips separate at the outline, and the gauze, lace and satin keep distinct surface behaviour.
```

**先锁人像，再扩环境。** 扩图会重新分配人物占比，并可能重画脸、光斑与材质；2002 的人像细节与光影弱于 1999，说明"全身容纳 + 远景脸降级 + 大场景"不能当保真方案。要 1999 这种细节密度时，以近景原图为主，扩图只补环境；随后用局部 i2i / inpaint 修脸与关键光影，不让整图重绘把原图优点洗掉。若必须一次生成远景，接受脸的信息量下降，或拆成"环境底图 + 人像精修"两步。具体蒙版、重绘幅度与节点参数由工作流 skill 决定，这里只规定保真目标与验收顺序。

**2002 还暴露了构图契约的落差**：提示词写了从头到脚、帽顶与裙下留地，成片仍是膝上取景。它证明"容纳句 + 三层景 + 脸降级"不是全身锁定器；本组不能用来宣称扩图已成功。扩图验收要分别记录：原图区域是否被重画、人物是否完整入镜、新增区域是否延续光路、脸与关键光影是否保真。

## 2.7 扩图模式：写完整的图，不写"新增区"

扩图（outpaint）是把一张已有图（胸像 / 半身）扩展成更大的画面（全身 / 更宽场景）。**纯提示词就能完成扩图，不需要蒙版**——2026-11-26 实测证实（test_02006，成功版由外部 AI 在未提供任何 skill 的情况下写成）。

### 扩图与"从零写图"的关键差异

从零写图时，提示词是模型唯一的输入，人物段轻量化可以帮构图。扩图时，模型同时看到原图和提示词，**提示词的角色是告诉模型"最终画面长什么样"，不是"新增区画什么"**。

### 五条扩图纪律

1. **写完整的人，不写"新增区"。** 脸、发、姿势、服装、鞋全部写全，就像从零写一张图一样。不区分"原图区"和"新增区"——模型需要知道"这里有一个什么样的人"才能画出正确的下半身。不告诉它脸长什么样，它就自己编一个；不告诉它姿势是什么，它就自己摆一个。02004 和 02005 把人物描述压到零，结果一个重画了人、一个直接把人画没了。

2. **不写"保留契约"。** 不要写 `The figure already in the frame stays exactly as it is drawn` 这类句子。它不是指令，是愿望——模型不理解"保持原样"是什么意思，只理解"这个区域不需要我画"。正确做法是直接描述最终结果，模型就画出最终结果。

3. **取景数字写粗不写细。** `slightly right of centre, occupying approximately three-fifths of the frame height` 和 `four metres away` 两个粗数字就锁住了构图。不要写 `one sixteenth of the frame height above the bottom edge` 这种模型无法执行的精度。02004 用了六个精确数字全部失效；成功版只用了两个粗数字就成功。**人物位置不要写 `centred`**——居中会触发正面标准像，模型会把人放大、切脚；写 `slightly right of centre` 这类偏置。

4. **人物段占比不受"轻量化"限制。** 从零写远景图时"人物段轻量化"是正确的（重人物段会把头放大），但扩图时这个规则不适用。成功版人物段占 60–65%，人物完整入镜、头身比正常。扩图时人物段写全是保住人物的关键，不是构图的敌人。

5. **词数控制在 1000–1200 词。** 把预算集中在"画什么"上，不是"怎么画"上。02004 用了 3278 词、02005 用了 2427 词，大量篇幅花在"光路因果链""明度三档""清晰度四档"这类渲染机制描述上，把注意力从人物身上拉走了。成功版约 1100 词，人物、场景、光各写一段，干净有效。

### 第六条（最容易踩）：介质一致性靠每段挂机制词，不靠开篇一句

**开篇一句"水彩"救不了扩图。** 2026-11-27 实测：按前五条纪律写出的扩充版（test_02007）构图成功——全身入镜、姿势正确、场景延续——但**介质从水彩滑成赛璐璐**：软洗变硬边色块、细断线变粗黑闭合线、离黑暗部变近黑纯色、透明发梢变硬边发片。原因是渲染规律只在第一段写了一次，后面七段全是内容清单，模型把注意力全押在"画什么"上，渲染退回默认的赛璐璐。

对照成功版（test_02006），差别不在总词数，而在**渲染词是否跟着每个材质各出现一次**：

| 材质 | 成功版写法 | 滑坡版写法（失败） |
| --- | --- | --- |
| 头发 | `A single soft cel-shaded plane carries each large lock`、`narrow, broken blue-grey strokes and pale overlapping washes`、`lower tips become increasingly diluted` | 只写颜色渐变，不写笔触 |
| 白布 | `keeps its volume through crisp painted shadow folds`、`soft irregular boundaries` | 只写件名与褶皱方向 |
| 黑裙 | `stay nearly flat and swallow unnecessary surface detail`、`a few muted blue-grey reflections along the folds` | 只写裙型 |
| 地面 | `broad warm-grey and cool blue-grey washes`、`a few delicate broken strokes` | 只写地板材质 |
| 背景 | `loose translucent shapes rather than individually outlined botanical specimens`、`contours breaking apart` | 只写物件清单 |

**三条落地写法**（对应 style-reverse §8 A 与 §8 G）：

1. **每个材质第一次出现时带一句机制**：写"这个面怎么被画出来"（淡洗相接、干笔扫出、边缘断开、叠色加深），不只写"它是什么颜色怎么摆"。
2. **每个物体点名时带一个介质反差细节**：白布"褶皱入笔略硬过皮肤"、黑裙"吃进细节保持平"、发梢"末段稀释到能透出背景"。
3. **收尾段重申一次介质**：`all share the same delicate watercolour language, with their contours breaking apart and their colours thinning into the warm paper`——这一次不是总述，是**收口对齐**，防止各段各画各的。

**反面清单**：不要写 `crisp white highlights`、`buttoned`、`neat bows`、`clean finished edge`、`simple clean line` 这类**硬字**。它们是赛璐璐词汇，一个就会把对应区域拉回硬边。高光写"面状柔亮"不写"crisp"；边缘写"入笔可见、两头渐隐"不写"clean line"。

### 第七条：只点名原图里有的东西，道具按件数配额

**「点名即入画」在扩图里会吃掉构图。** 每多一件道具，模型就要给它找位置，人就被挤小或被裁。2026-11-27 实测：给场景塞了桌角 + 杯子 + 长凳 + 纸箱四件，成图有两件贴边被裁。

- **原图里没有的道具不写。** 扩图是"把已有画面扩大"，不是"给她换个房间"。原图背景是暖纸白 + 窗台栏杆 + 花枝 + 飘瓣，就只写这四类；不写桌、凳、箱、杯。
- **新增道具上限两件**，且每件都要能回答"它帮画面做哪一件事"（撑住中景 / 挡住一个空洞 / 给出景深）。回答不出来的删掉。
- **不要在提示词里加原图没有的服装件**：2026-11-27 实测写了 `white socks that rise to just below the knee`，原图是光腿 + 黑玛丽珍，结果凭空多出长袜。服装来源只有原图一处。

### 扩图自检

- [ ] 人物的脸、发、姿势、服装、鞋是否都写了？
- [ ] 有没有写"保留契约"（stays exactly / remains unchanged）？有就删掉，换成直接描述。
- [ ] 取景数字是否写粗（画高占比 + 距离），而不是写细（脚线 1/16、眼线 1/6）？位置是否写成了偏置而非 `centred`？
- [ ] 人物段占比是否 ≥ 50%？
- [ ] 总词数是否在 1000–1200 之间？
- [ ] 收尾段是否用了排除句锁定后期效果（no grain, no vignette, no bokeh）？
- [ ] **每个材质（发 / 白布 / 黑布 / 皮肤 / 地面 / 背景）第一次出现时，是否各带了一句渲染机制？** 只有开头一句介质词 = 必然滑向赛璐璐。
- [ ] 收尾段是否重申了一次介质（contours breaking apart, colours thinning into paper）？
- [ ] 全文有没有 `crisp` / `clean line` / `neat` / `buttoned` 这类硬字？有就换成软描述。
- [ ] 点名了原图没有的道具或服装件吗？新增道具是否 ≤ 2 件且各有一件事要做？

### 出图前的细节检查

- [ ] 记忆点由一处主对比承担，放大后还有可读的身份与材质细节？
- [ ] 是否保留了至少一条可见的光影因果链，而不只是"柔和 / 电影感"？
- [ ] 丰富背景是否仍与人物共享光源、空间和色板？
- [ ] 背景的大亮块、大饱和块或密集硬边是否形成第二焦点？只处理真正竞争的区域。
- [ ] 脸与头发的轮廓是否从紧邻背景中分离？
- [ ] 近景的五官、局部受光、发丝和服装材质是否都写了？有没有误用远景脸降级？
- [ ] 要扩图时，是否安排了原图保留与局部精修，而不是期待一次扩图同时保脸、保光、补全身？

## 3. 定画风：一个介质族 + 五层 + （2.5D 的三段式）

先选**介质族**（赛璐璐 / 厚涂 / 2.5D 混合 / 3D 渲染 / 平面印刷 / 传统媒介），再选族里的具体配方。**同族里换形容词，画面不会换族**——这是换画风时最硬的一条。

五层按顺序写，每层一句，句句可执行：

```text
介质与笔触 → 上色与明暗 → 色板与光 → 材质按部位（脸 / 头发 / 衣物 / 其他） → 收尾
```

其中第 1 层写"线"，第 2、3 层写"填充与色板"；两块各写一句，别合并成一句（见下）。

写 2.5D 时用三段式，不是给整张图一个 "2.5D"：

```text
脸：2D 动画画法（五官、虹膜、睫毛、腮红都写清）
身体：3D 体积（次表面、布料厚度、褶皱自阴影、接触阴影）
头发：2.5D（成束发片 + 宽高光带 + 轮廓处少量细发丝）
比例：adult proportions, seven and a half heads tall
```

> **两个必须补的句子**（漏了就翻车）：
> - 非赛璐璐介质（3D / 平面 / 水彩 / 水墨）**必须补脸部五官的画法**，否则脸变成空白色块；
> - 2.5D **必须锁比例**，否则"2D 脸 + 3D 身体"会折中成 chibi——但锁了也只是缓解，仍会偏矮；
>   要成人比例得换 3D 系工作流或专用 LoRA（`style-families.md` §三 第 4 套）。

**画风再拆一层：线和上色分开定。** 线管宽度 / 工具 / 断连 / 有无，上色管填充方式 / 明暗档数 / 色板 / 暗部色相；两条各写一句，混在一句里模型常只执行其中一半：

```text
line: thick rough black ink contours with dry-brush breaks
fill: two-tone soft airbrush, shadows tinted violet and lifted off black, palette of slate blue, bone white and one vermilion accent
```

**LoRA 先拆轨道，再决定强度。** 有的风格 LoRA 只锁线稿——留着它、把上色段写成自己的，线还在，色跟着提示词走；有的锁整套介质——提示词里写另一种介质就会出半张。判法是三张图的探针：原生词出基准 → 保留 LoRA 换掉整段上色 → 线在、色变就只借线稿；色不听就降到 0–0.4，或不在提示词里写另一种介质。只借线稿时 0.6–0.8 可用，但脸型与比例仍跟它走（`style-families.md` §4）。

## 3.5 光与色：四个条款，按效力排

一句话条款救不了构图，但能定气质。按效力从高到低写（经验排序）：

1. **色板**（最灵）：`The palette is three colours: slate blue, bone white, and one vermilion accent at her scarf; every shadow shifts toward violet and stays lifted off black.`
2. **光**：`One cool light from the upper left passes through the lace brim, printing small bright openings across her cheek; cool violet ambient fill on the shadow side.`
3. **明度**：`The frame holds three values — pale roof, mid-grey platform, dark skirt; the strongest local contrast sits on her eyes and cheek.`
4. **边缘**（最弱）：用画面结果替代——`the background melted into one pale grey tone, every far shape reading as one quiet plane`。

细节与四种布光见 `light-and-color.md`。

## 4. 拼装：自然语言顺序

这类模型吃长句自然语言，不吃 tag。按这个顺序拼：

```text
[1 线：介质 + 轮廓的宽度 / 工具 / 断连]
[2 上色：填充方式 + 明暗档数 + 色板 + 暗部色相]
[3 构图：四个数字 + 主体位置 + 三层景]
[4 主体：身份 / 服装 / 动作 / 朝向]
[5 光：主光源 + 穿透 / 遮挡 + 落点 + 亮斑形状 + 环境补色]
[6 收尾：焦点 / 边缘分级 / 颗粒 / 完成度]
```

这个顺序是**防漏清单**，不是构图控制器：同样的约束换个顺序，构图不会因此改变；决定构图的是第 2 步的四数字（含距离）+ 三层景 + 画框容纳句。文本量本身中性——R9 把同一条提示词扩到 4.8 倍仍是全身；加场景/材质/光不坏构图，加第二套构图或第二个主体才坏。

短例（约 150 词，够跑一张风格测试）：

```text
A watercolour illustration on cold-press paper: pencil underdrawing with a soft, broken contour.
Inside the shapes, transparent washes with pooled edges and granulation; a palette of indigo, ochre and warm grey; shadows kept warm and lifted off black.
The camera stands at eye level, 1.55 m, four metres away; she is on the right third, head one eighth of the frame height, the platform edge on the lower third; an out-of-focus iron column fills the near left fifth, a bench sits behind her left shoulder, the glass roof runs overhead.
She stands with her weight on her back foot, one hand on a leather satchel, looking away into the open side; long black hair, a slate-grey sweater, a charcoal pleated skirt.
Cool daylight from the glass roof, one soft shadow to her left, the far platform fading into pale haze.
Focus on her eyes, edges softening outward, faint paper grain.
```

**交给 `r2i-prompt` 时，不要照抄这几段。** 先压成一张决策单（记忆点 / 画幅 / 构图 / 头高 / 线填 / 光），
再按 `references/r2i-handoff.md` 落槽。三条硬规则：

1. slot 1 只放介质与线 / 填契约（40–70 词），分部位的线 / 色进 slot 4–6；
2. 头高按 `头高 × 头身数 ÷ (3 × 画幅宽高比)` 与画幅一起核对"人占画宽"；
3. 两套"四个数字"不是一套：aesthetic 的是机位（高度 + 距离）/ 位置 / 切点 + 景深结果句，r2i 的是位置 / 头高 / 肩宽 / 缺口。

## 5. 出图前自检（逐条过）

- [ ] 记忆点只有一个，并由一处主对比承担？放大后仍有身份、材质或光影细节可读？
- [ ] 背景丰富度服务画面目标，而不是机械地与人物复杂度成反比？有没有真正形成第二焦点的大对比块？
- [ ] 背景是否按前、中、后三层组织，且有明确遮挡关系？丰富区域是否仍共享同一光路与色板？
- [ ] 四个数字齐了？机位那一组带了距离吗？画框切点写的是"切在哪"，不是"半身"两个字？
- [ ] 数字自洽（头高 × 头身数 = 占画高；头高档配的距离是否对档）？全文没有 mm / f 值？要精确构图时，是否改用工作流侧，而不是继续磨提示词？
- [ ] 画幅、姿态、距离是一组自洽的数？全身时容纳句 + 三层景写全了吗？
- [ ] 全身时眼线在 10–15%，没有写成上三分之一？
- [ ] 三层景各至少一件？前景没有挡脸、没有挡主体轮廓？
- [ ] 画风以介质词开头？脸 / 头发 / 衣物 / 其他物体各有一句？
- [ ] 线与上色各写了一句？只借线稿的 LoRA 是否把上色段写全（填充 / 明暗 / 色板 / 暗部 / 保留本色处）？
- [ ] 写了两色或三色色板时，点名了保留固有色的部位？
- [ ] 非赛璐璐介质补了五官句？2.5D 锁了比例？
- [ ] 要交给 r2i 时，决策单压好了？slot 1 只有契约、分部位的线 / 色进了 4–6 段？
- [ ] 文本量不是问题：每段都服务同一组几何吗？有没有第二套构图 / 第二个主体？
- [ ] 全文没有点名要排除的物体？`without losing X` 这类保留质量的从句可以留，`no text / no watermark` 不行。

## 6. 出图后：四眼 + 放大检查 + 五轴，只改一句

按 `evaluation.md` 走：缩略图眼 → 眯眼眼 → 灰度眼 → 镜像眼 → 放大保真检查，然后五轴打分（焦点 / 明度 / 色彩 / 空间 / 画风），低于 3 的轴对应"症状 → 改这一句"表。缩略图看焦点，放大看身份与光影；前者合格不能抵消后者失败。

**一次只改一个变量，先改构图与明度，再改画风，最后改细节。** 三次没改善就换构图，不要在同一条提示词上磨。

## 6.5 跨图画风一致性

同一角色、同一套图，画风必须一致。画风漂移是最常见的"套图不像一套"的原因。按下面五条纪律执行：

### 1. 固定画风段文字（逐字复用）

画风段（介质 + 线 + 上色 + 色板 + 收尾）**逐字复用**，不要同义改写。哪怕把 `thick rough black ink contours` 改成 `bold dark ink lines`，也可能触发不同的画风解读。

建议：把画风段存成文本片段，每次复制粘贴，不要手打。

### 2. 固定 seed 或 seed 范围

- **单张图**：固定 seed，确保可复现。
- **套图**：固定 seed 范围（如 1000–1010），或每张图用相邻 seed（1000, 1001, 1002...）。相邻 seed 在部分模型上能保持一定的风格连续性。
- **禁忌**：不要每张图都随机 seed，画风会漂移。

### 3. 固定 LoRA 强度

风格 LoRA 的强度直接影响画风表现。同一套图里，LoRA 强度必须一致：

| 场景 | 建议 |
| --- | --- |
| 只借线稿 | 0.6–0.8，固定不变 |
| 整套介质 | 0.4–0.6，固定不变 |
| 角色 LoRA | 0.7–1.0，固定不变 |

**不要**在套图中间调整 LoRA 强度"试试看"——试完就回不去了。

### 4. 固定采样参数

以下参数在套图期间必须固定：

- **采样器**（如 `euler_a` / `dpmpp_2m` / `ddim`）
- **步数**（如 20 / 30 / 50）
- **CFG scale**（如 7 / 12 / 15）
- **分辨率**（如 832×1216 / 1024×1024）
- **Clip skip**（如 1 / 2）

任何一项变动都可能导致画风漂移。要改参数，整套图重跑。

### 5. 画风漂移的诊断流程

发现套图画风不一致时，按下面顺序定位：

```text
发现漂移 → 对比画风段文字 → 对比 seed → 对比 LoRA → 对比采样参数 → 修复
```

具体步骤：

1. **对比画风段文字**：把两张图的提示词逐字对比，找出差异。哪怕一个形容词不同，也可能是元凶。
2. **对比 seed**：确认是否用了相同或相邻 seed。随机 seed 是漂移的常见原因。
3. **对比 LoRA**：确认 LoRA 文件、强度、触发词是否一致。LoRA 版本更新也会导致漂移。
4. **对比采样参数**：确认采样器、步数、CFG、分辨率、Clip skip 是否一致。
5. **修复**：找到差异后，统一参数，重跑受影响的图。

**预防优于修复**：建一个"套图参数表"，把画风段、seed 范围、LoRA、采样参数写死，每次出图前核对。

## 7. 常用任务配方

| 任务 | 构图 | 画风 | 关键句 |
| --- | --- | --- | --- |
| **氛围大片** | 8 负空间 | 3 高调空气刷 | 主体小在角落 + 大面积空场 + 一个朱红强调 |
| **角色海报** | 3 低机位 | 4 物理 2.5D + 比例锁（或换 3D 工作流） | 机位 0.7m + 边缘光 + 3D 身体 / 2D 脸 |
| **私密特写** | 12 极近特写 | 5 水彩或 2 现代赛璐璐 | 切在眉与下巴 + 只给一个器官焦点 + 边缘向外变软 |
| **借线换色** | 按内容选 | 线：粗墨 / 铅笔；色：双色或水彩洗 | 线一句、色一句分开写；LoRA 只当线稿，上色段写全 |
| **动态抓拍** | 6 前景遮挡 / 9 对角线 | 1 九十年代赛璐璐 | 前景虚化占一侧 + 荷兰角 10° + 单档硬阴影 |

## 8. 出图参数

步数、cfg、采样器、分辨率由工作流决定，不在 skill 里写死；同一段提示词换工作流就是另一张图。
具体参数与接线见 `comfy-workflow-guide` / `krea-2`。

## 9. 八条最硬的结论

1. **构图能被引导到原型，锁不住坐标。** 机位、位置、切点、景层物写清，大多数能出那个构图原型；精确取景不在提示词范围内。
2. **换的是介质，不是形容词。** 线材、填充画法、色板任一换掉，一眼就是另一套画面；"airbrushed / soft" 只是把赛璐璐调柔。
3. **近景保脸靠显式细节，不靠背景让路。** 五官、局部受光、发丝与服装材质要分别写；逆光剪影才主动把脸降级，非赛璐璐介质要补五官句。
4. **线与上色可以分开定，LoRA 不必整套接受。** 同一个 LoRA 下只换线、只换上色都成立；有的 LoRA 可以只借它的线稿，上色由提示词显式决定。
5. **画幅定预算，容纳句只帮助引导裁切。** 高瘦姿态在竖幅里占画宽更大、上下余量更多；横幅里同一具身体只占约两成画宽，余量小、更容易裁。要稳用竖幅；横幅全身可以写"画框容纳句 + 三层景 + 头高"，但 2002 证明写全仍可能裁切。镜头 mm 与光圈 f/x 无效，不写。
6. **数字只做自洽检查，不当锁。** 头高 × 头身数 = 占画高；头高档配距离；两组一起校验。多次加数字规则都无效，精确取景要靠工作流侧。
7. **焦点不等于低信息量。** 丰富背景可以成立；用局部对比、面积、遮挡和光路组织注意力，不把所有背景压成剪影，也不强制窗户比脸暗。
8. **扩图写完整的图，不写"新增区"，介质靠每段挂机制词。** 纯提示词就能扩图，不需要蒙版。关键四条：人物写全、数字写粗、不写保留契约、词数 1000–1200。只写"新增区"会导致人物被重画或消失（02004 / 02005 实测）。但写全**不等于**保住介质——渲染词必须跟着每个材质各出现一次，只在开头说一次"水彩"会让整图滑向模型默认的赛璐璐（02007 实测）。
