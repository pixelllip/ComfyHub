---
name: aesthetic-direction
description: 决定一张二次元 / 2.5D 图"为什么好看"的构图与画风：先定记忆点，再用"四个数字 + 三层景 + 画幅"定构图（能引导原型、锁不住坐标，精确构图不在提示词范围内），用"介质族 + 分部位画法"定画风，出图后用四眼五轴诊断决定改哪一句。画风可再拆成"线"与"上色"两条轨道分别定，风格 LoRA 也可以只借线稿、上色由提示词决定。含 12 种构图配方、12 套画风配方、评图规则，以及与 r2i-prompt 七段骨架的接线表（决策单 → 槽位）。不替代 r2i-prompt 的七段骨架、card-writer 的卡片正文、krea-2 的出图流程。
whenToUse: 用户要"好看 / 有氛围 / 有构图 / 换画风 / 2.5D / 二次元 / 电影感 / 大片感"的图；要给一张图定构图与画风；图不好看要诊断改哪一句；要把某张图的构图或画风迁到新图；要跑风格对比实验；写画风卡但不确定风格方向时。
version: 1
---

# 美学统筹：先定一个记忆点，再定几何，最后定介质

这张图凭什么被记住？——先回答这一句，再动提示词。回答不出来，后面写多少"电影感 / 高级感"都只会得到一张正确的废片。

## 0. 边界

| 管 | 不管 |
| --- | --- |
| 选构图、选画风、两者配比、出图后的诊断 | 成品七段骨架（`r2i-prompt`）——只交决策单，见第 4 节 |
| 给构图与画风写可执行的英文短语 | 角色卡 / 画风卡正文（`card-writer`） |
| 判断某套画风在当前模型上能不能落地 | 工作流节点接线与参数（`comfy-workflow-guide` / `krea-2`） |

具体配方在 `references/`：

- `compositions.md` —— 12 种构图、四个数字、三层景、画幅 × 姿态、数字自洽；
- `style-families.md` —— 6 个介质族、12 套画风、2.5D 三段式、线的四个开关、LoRA 两条轨道；
- `light-and-color.md` —— 明度 / 色板 / 布光 / 边缘，四条条款的效力排序；
- `evaluation.md` —— 四眼诊断、五轴评分、症状 → 改哪一句；
- `r2i-handoff.md` —— 与 `r2i-prompt` 七段的接线：决策单、槽位映射、头高 × 画幅的换算。

**实测记录、工作流契约与逐张判定不在 skill 里**：见 `docs/archive/aesthetic-direction/`。

## 1. 一个记忆点（30 秒，必须先做）

只选一个：

- **一个动作**：回头、抬手挡光、把伞压低、指尖停在唇边；
- **一束光**：逆光边缘、窗格投影、霓虹在水里的反光；
- **一个颜色**：朱红围巾、青色夜、奶油白的头发；
- **一个形状**：巨大的圆窗、狭长走廊、三角站位。

然后给它**画面里最亮 / 最锐 / 最饱和**的位置，其余全部压低。判据：缩略图 120px 宽还能一眼指出它。

> 反例：一张"什么都有"的图——脸清楚、背景清楚、道具清楚、颜色均匀——什么都不记得。这不是画风问题，是没定记忆点。

## 2. 定构图：一种构图 + 四个数字 + 三层景

从 `compositions.md` 的 12 种里**只选一种**（中轴对称 / 三分偏移 / 低机位 / 高机位 / 框中框 / 前景遮挡 / 逆光剪影 / 负空间 / 对角线 / 引导线 / 三角群像 / 极近特写）。

四个数字，每次都要写：

```text
camera at 1.5 m, level, 50 mm          ← 机位高度 + 俯仰 + 镜头
she stands on the right third          ← 主体位置
head one eighth of the frame height    ← 主体多大（档位，不是像素）
the frame is cut across both thighs    ← 画框切点
```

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

`wide shot / full body / far away` 单独写没有用，长焦数字反而更近。四条缺一不可：只写愿望句会退回中景，
只写头高数字也会被忽略；画框句 + 三层景 + 脸降级一起写，主体才真的退远。锁到 1/14 的代价是脸变成
没有五官的浅色形状；要可读的脸退到 1/12，或分两步出图。细节见 `compositions.md` §二点五。

这四条之外还有一条**自洽约束**：头高要和头身数、脚线配对（`头高 × 头身数 = 占画高`）。1/14 的头高只和
七头身自洽；换成 5.5 头身还写 1/14，会得到一根十四头身的竹竿。自洽只保证描述不矛盾，不保证落位（§二点七）。

**画幅由姿态定。** 站姿、跳跃、悬吊这类高瘦姿态用竖幅（2:3 / 3:4 / 4:5）：全身在 2:3 里占约四成画宽，人像才立得住；3:2 横里同一具身体只占约两成，人自动变成"场景里的小人"，模型又会为保脸把镜头拉近，于是裁脚。判据是几何：站姿包围盒约 1:3，画框宽高比超过 0.8（4:5）就保不住人像。横幅留给坐卧、群像与远景（`compositions.md` §二点六）。

**数字要自洽，但别指望它锁构图。** `头高 × 头身数 = 全身占画高`，三个数成组只让描述不矛盾。
实测里反复加数字规则（远景数字、三数配对、脚线、细节预算）都救不回来——不是某一条写错，
是提示词层面锁不住构图；同一组自洽数字换 seed 仍会偏。要可复现的构图，本 skill 不接：
走工作流侧（`comfy-workflow-guide` / `krea-2`）（`compositions.md` §二点七、§二点八）。

两条纪律：

1. **不叠构图。** "对称又三分"会让模型取平均，得到正面半身。
2. **构图先于内容。** 先列必须入画的条目（身份、动作、景层物），再定景别；装不下就补景层物或加宽画幅，不先裁人。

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
2. **光**：`One cool light from the upper left; a single soft shadow to her lower right; cool violet ambient fill on the shadow side.`
3. **明度**：`The frame holds three values — pale roof, mid-grey platform, dark skirt; her face is the brightest and sharpest note.`
4. **边缘**（最弱）：用镜头词替代——`85 mm at f/2.0, the background melted into pale grey`。

细节与四种布光见 `light-and-color.md`。

## 4. 拼装：自然语言顺序

这类模型吃长句自然语言，不吃 tag。按这个顺序拼：

```text
[1 线：介质 + 轮廓的宽度 / 工具 / 断连]
[2 上色：填充方式 + 明暗档数 + 色板 + 暗部色相]
[3 构图：四个数字 + 主体位置 + 三层景]
[4 主体：身份 / 服装 / 动作 / 朝向]
[5 光：一个光源 + 阴影方向 + 环境色]
[6 收尾：焦点 / 边缘分级 / 颗粒 / 完成度]
```

短例（约 150 词，够跑一张风格测试）：

```text
A watercolour illustration on cold-press paper: pencil underdrawing with a soft, broken contour.
Inside the shapes, transparent washes with pooled edges and granulation; a palette of indigo, ochre and warm grey; shadows kept warm and lifted off black.
The camera stands at eye level, 1.55 m, four metres away, 50 mm; she is on the right third, head one eighth of the frame height, the platform edge on the lower third; an out-of-focus iron column fills the near left fifth, a bench sits behind her left shoulder, the glass roof runs overhead.
She stands with her weight on her back foot, one hand on a leather satchel, looking away into the open side; long black hair, a slate-grey sweater, a charcoal pleated skirt.
Cool daylight from the glass roof, one soft shadow to her left, the far platform fading into pale haze.
Focus on her eyes, edges softening outward, faint paper grain.
```

**交给 `r2i-prompt` 时，不要照抄这几段。** 先压成一张决策单（记忆点 / 画幅 / 构图 / 头高 / 线填 / 光），
再按 `references/r2i-handoff.md` 落槽。三条硬规则：

1. slot 1 只放介质与线 / 填契约（40–70 词），分部位的线 / 色进 slot 4–6；
2. 头高按 `头高 × 头身数 ÷ (3 × 画幅宽高比)` 与画幅一起核对"人占画宽"；
3. 两套"四个数字"不是一套：aesthetic 的是机位 / 镜头 / 位置 / 切点，r2i 的是位置 / 头高 / 肩宽 / 缺口。

## 5. 出图前自检（逐条过）

- [ ] 记忆点只有一个，并且落在最亮 / 最锐 / 最饱和处？
- [ ] 四个数字齐了？画框切点写的是"切在哪"，不是"半身"两个字？
- [ ] 数字自洽（头高 × 头身数 = 占画高）？要精确构图时，是否改用工作流侧，而不是继续磨提示词？
- [ ] 画幅和姿态对上了？站姿、跳跃这类高瘦姿态用的是竖幅（宽高比 ≤ 0.8）？
- [ ] 三层景各至少一件？前景没有挡脸、没有挡主体轮廓？
- [ ] 画风以介质词开头？脸 / 头发 / 衣物 / 其他物体各有一句？
- [ ] 线与上色各写了一句？只借线稿的 LoRA 是否把上色段写全（填充 / 明暗 / 色板 / 暗部 / 保留本色处）？
- [ ] 写了两色或三色色板时，点名了保留固有色的部位？
- [ ] 非赛璐璐介质补了五官句？2.5D 锁了比例？
- [ ] 要交给 r2i 时，决策单压好了？slot 1 只有契约、分部位的线 / 色进了 4–6 段？
- [ ] 全文没有 `no / not / without / free of`？否定改成了"那个位置放什么"。

## 6. 出图后：四眼五轴，只改一句

按 `evaluation.md` 走：缩略图眼 → 眯眼眼 → 灰度眼 → 镜像眼，然后五轴打分（焦点 / 明度 / 色彩 / 空间 / 画风），低于 3 的轴对应"症状 → 改这一句"表。

**一次只改一个变量，先改构图与明度，再改画风，最后改细节。** 三次没改善就换构图，不要在同一条提示词上磨。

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

## 9. 六条最硬的结论

1. **构图能被引导到原型，锁不住坐标。** 机位、位置、切点、景层物写清，大多数能出那个构图原型；精确取景不在提示词范围内。
2. **换的是介质，不是形容词。** 线材、填充画法、色板任一换掉，一眼就是另一套画面；"airbrushed / soft" 只是把赛璐璐调柔。
3. **模型优先保脸。** 逆光剪影会被补成正面光；3D 与平面介质会把脸做成空白。要剪影就把脸写成"看不清的形状"，要非赛璐璐就补五官句。
4. **线与上色可以分开定，LoRA 不必整套接受。** 同一个 LoRA 下只换线、只换上色都成立；有的 LoRA 可以只借它的线稿，上色由提示词显式决定。
5. **画幅由姿态定，不由数字定。** 高瘦姿态用竖幅；横幅里站姿全身只占约两成画宽，模型会为保脸放大、裁脚。
6. **数字只做自洽检查，不当锁。** 头高 × 头身数 = 占画高；多次加数字规则都无效，精确取景要靠工作流侧。
