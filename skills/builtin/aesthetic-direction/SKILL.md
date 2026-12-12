---
name: aesthetic-direction
description: 【已合并，请改用 prompt-engine】构图与画风的判据（裁切边界、三层景、介质族、分部位画法）已并入 prompt-engine；12 种构图与 12 套画风配方在 prompt-engine/references/ 下。读这份只会拿到旧口径。
whenToUse: 用户点名要 aesthetic-direction 这份 skill 时，改用 prompt-engine 并读它的 references/compositions.md 与 references/styles.md。
version: 10
---

# 审美统筹：先定一个记忆点，再定几何，最后定介质

这张图凭什么被记住？先回答这一句，再动提示词。回答不出来，后面写多少"电影感 / 高级感"都只会得到一张正确的废片。

## 0. 边界

| 管 | 不管 |
| --- | --- |
| 选构图、选画风、两者配比、出图后的诊断 | 成品七段骨架（`r2i-prompt`）：只交决策单，见 `references/r2i-handoff.md` |
| 给构图与画风写可执行的英文短语 | 角色卡 / 画风卡正文（`card-writer`） |
| 判断某套画风在当前模型上能不能落地 | 工作流节点接线与参数（`comfy-workflow-guide` / `krea-2`） |

顺序、字数、七段对接是防漏清单，不是构图控制器：同样的约束换个顺序，构图不会因此改变。

配方在 `references/`，正文只写判据：

- `compositions-12.md`：12 种构图配方、裁切边界的写法、三层景、常见翻车；
- `style-families-12.md`：6 个介质族、12 套画风配方、2.5D 三段式、线与上色两条轨道；
- `light-and-color.md`：色板 / 光 / 明度 / 边缘四条条款的效力排序；
- `evaluation-symptom.md`：四眼 + 放大保真、五轴评分、症状 → 改哪一句；
- `r2i-handoff.md`：与 `r2i-prompt` 七段的接线、决策单、三层景与画幅的分工。

实测记录与逐张判定不在 skill 里，见仓库 `docs/archive/aesthetic-direction/`。

## 1. 一个记忆点（30 秒，必须先做）

只选一个：**一个动作**（回头、抬手挡光、把伞压低、指尖停在唇边）、**一束光**（逆光边缘、窗格投影、霓虹在水里的反光）、**一个颜色**（朱红围巾、青色夜、奶油白的头发）、**一个形状**（巨大的圆窗、狭长走廊、三角站位）。

然后给它一处**主对比**：最亮、最锐或最饱和，按记忆点选一项为主，不要求三项同时顶格。其余区域可以丰富，但不要用同面积、同强度的大对比块与它争夺第一眼。

判据：缩略图 120px 宽还能一眼指出它，放大后又能继续读到材质与光影。

> 反例：一张"什么都有"的图，脸清楚、背景清楚、道具清楚、颜色均匀，结果什么都不记得。这不是画风问题，是没定记忆点。

## 2. 定构图：一种构图 + 裁切边界 + 三层景

从 `references/compositions-12.md` 的 12 种里只选一种，不叠两种（"对称又三分"会让模型取平均，得到正面半身）。

控景别靠**裁切边界**，只有这一样真执行：

```text
full-body shot, head to toe, both feet fully visible, the entire figure contained within the frame
three-quarter body shot, framed from the top of her head to mid-thigh
medium shot, framed from the waist up, both shoulders fully visible
close-up portrait, head and shoulders
```

- **写边界，不写百分比，也不写米数。** `her head one eighth of the frame height`、`figure occupies 80% of the frame height`、`four metres away`、`at 1.15 m` 这四类写法实测都不动裁切；只写头高百分比的那一版，比什么都不写还近。位置 / 构图原型 / 三层景照写，它们管的是构图而不是机位。
- 「半身」「胸像」这类景别词只作引导，**必须配边界句**：`full-body shot` 单独写过，仍然出半身。
- 想要人物小，靠的是**给场景重量**（三层景写厚、物件占进画面），不是给数字。
- **镜头 mm 与光圈 f/x 不写进提示词**：同 seed 实测把 `85 mm at f/1.8` 换成 `24 mm at f/8`，人物占画高、透视、背景糊化程度全部不变。要浅景深就写画面结果（`the background melted into one pale grey tone`），要广角就写空间结果。

三层景，每层至少一件，写方位与前后关系：

```text
前景：an out-of-focus iron column fills the near left fifth
中景：a bench two steps behind her left shoulder
背景：the glass roof overhead, bare tracks beyond the platform edge
```

判据：**删掉任何一层，画面应该变空、机位应该变近。** 没这个反应，说明写的是形容词，不是景。

**构图先于内容。** 先列必须入画的条目（身份、动作、景层物），再定边界；装不下就补景层物或加宽画幅，不先裁人。

## 2.5 构图锁定的三层策略

1. **提示词层**：裁切边界 + 三层景 + 画幅，能把构图引导到"低机位 / 对称 / 负空间"这个原型层级。所有图都写。
2. **负面提示词层**：排除明显错误，不是精确坐标。`no extra people, no cropped feet, no cropped head, no text, no watermark`。远景加 `no close-up, no portrait framing, no large figure`。
3. **工作流层**：要像素级可复现就走这里。锁定姿态用 ControlNet + OpenPose（`strength 0.8–1.0`）；锁线稿用 Canny / LineArt（`0.6–0.9`）；锁空间用 Depth（`0.7–1.0`）；锁画风用 IPAdapter（`0.5–0.8`）；锁脸用 IPAdapter FaceID 配合 InstantID / PuLID。

## 2.6 细节预算：焦点靠对比组织，不靠清空背景

背景的信息量不必与主体复杂度成反比。先选画面目标，再分配细节：

| 目标 | 人物与环境的关系 | 写法 |
| --- | --- | --- |
| 人像优先 | 脸与局部光影最强，环境提供遮挡、材质和纵深 | 保留环境物件，但把大色块、强高光和硬边移离脸部 |
| 环境叙事 | 人物与环境共同承载信息 | 用光路、遮挡与色彩呼应串起两者，不把背景压成无信息色块 |
| 剪影 / 海报 | 大形与色块优先 | 主动减少小细节，保留少数图形锚点 |

**规则一：保留能产生画面的细节，删掉只增加名词的细节。** 细节按功能分三类：身份细节（眼形、虹膜、发束、服装结构、关键道具）、光影机制（光从哪来、穿过什么、在哪落下、亮斑什么形状、暗部被什么环境色填起）、空间与材质（谁挡谁、哪片叶子透光、金属哪里氧化）。不要为了压缩字数把第三类一律改成剪影；先删重复清单、无后续作用的物件和互相竞争的大对比块，不删唯一的因果链。

**规则二：焦点看局部对比与面积，不看全图极值排名。** 窗户可以比脸亮，强调色可以小面积呼应。检查四件事：主体是否占住最有辨识度的局部明暗对比；背景的高亮、高饱和或高锐度是否形成同等级的大块第二焦点；强调色是否小面积重复出现；脸旁是否有足够的明度隔离，头发、帽子和背景有没有粘在一起。

**规则三：层次是"遮挡 + 光路 + 清晰度分区"，不是越远越糊。** 三层景每层都可以有可读细节，关键是相邻物体能分出前后、细节强度有分区，不是全图均匀锐利。

**规则四：近景人像保真是一条独立契约。** 近景 / 胸像档要同时保住五官结构、局部受光、发丝与服装材质；背景简化不能替代这四项，远景的"脸降级"也不能反向套用。**先锁人像，再扩环境**：扩图会重新分配人物占比并可能重画脸，要这种细节密度就以近景原图为主、扩图只补环境，再用局部 i2i / inpaint 修脸。

## 2.7 扩图模式：写完整的图，不写"新增区"

纯提示词就能完成扩图，不需要蒙版。本节规则按证据强度分三层：换图仍然成立的当规则，只在扩图验证过的当工序提示，只出现一次的只记账。

**第一层：跨图成立（可直接执行）**

1. **写完整的人，不写"新增区"。** 不区分原图区与新增区，脸、发、姿势、服装、鞋全部写全，就像从零写一张图。人物描述压到零时，模型要么重画一个人，要么直接不画人。
2. **不写"保留契约"。** `stays exactly as it is drawn` 这类句子不是指令；模型只理解"这个区域要不要我画"。
3. **介质一致性靠每段挂机制词，不靠开篇一句。** 每个材质类（发 / 白布 / 黑布 / 皮肤 / 地面 / 背景）第一次出现处各写一句"这个面怎么被画出来"，收尾段再重申一次介质做对齐。开篇只声明一次时，渲染会退回默认介质。

**第二层：扩图工序提示**

4. 只点名原图里有的东西，道具按件数配额：新增道具上限两件，每件要能回答"它帮画面做哪一件事"。
5. 人物位置写偏置；正中容易触发正面标准像。景别写裁切边界，不写百分比与米数。
6. **扩图工序下**人物段不低于一半（原图的人物必须写全）；从零写一张图时不适用，按 `prompt-engine` 的景别三档长度走（远景 50~75 词、中景与全身 75~125 词、景物不限词数），人物段不超过场景段，减下来的词补进场景段的四件事。总词数不设整体下限，只要求介质词、线 / 填充契约、色板与光的方向这三样画风约束写进去。

**第三层：只记账（单次观察）**

7. 姿势动词决定站还是蹲：沿用原图可见的姿态词，不把姿态拆成"膝盖前移""一条腿承重"这类结构描述。
8. 机位与人物大小要匹配：写平视又要求全身入画时，模型可能缩短身体来同时满足两者。
9. 硬字会把对应区域拉回硬边：高光、边缘、小结构先试软描述。

**扩图自检**：脸发姿势服装鞋是否都写了、有没有保留契约；每个材质类是否有机制句、收尾是否重申了介质；道具与服装件是否都来自原图、新增道具是否 ≤ 2 件；人物位置是否偏置、景别是否写成了裁切边界；姿态类别与原图一致。

## 3. 定画风：一个介质族 + 五层 + （2.5D 的三段式）

先选**介质族**（赛璐璐 / 厚涂 / 2.5D 混合 / 3D 渲染 / 平面印刷 / 传统媒介），再选族里的具体配方（`references/style-families-12.md`）。**同族里换形容词，画面不会换族**：线材、填充画法、色板任一换掉，一眼就是另一套画面。

五层按顺序写，每层一句，句句可执行：

```text
介质与笔触 → 上色与明暗 → 色板与光 → 材质按部位（脸 / 头发 / 衣物 / 其他） → 收尾
```

写 2.5D 时用三段式，不是给整张图一个 "2.5D"：脸是 2D 动画画法（五官、虹膜、睫毛、腮红写清），身体是 3D 体积（次表面、布料厚度、褶皱自阴影、接触阴影），头发是 2.5D（成束发片 + 宽高光带 + 轮廓处少量细发丝），并锁 `adult proportions, seven and a half heads tall`。

**两个必须补的句子**：非赛璐璐介质必须补脸部五官画法（否则脸变成空白色块）；2.5D 必须锁比例（否则折中成 chibi，锁了也只是缓解）。

**画风再拆一层：线和上色分开定。** 线管宽度、工具、断连、有无；上色管填充方式、明暗档数、色板、暗部色相。两条各写一句：

```text
line: thick rough black ink contours with dry-brush breaks
fill: two-tone soft airbrush, shadows tinted violet and lifted off black,
      palette of slate blue, bone white and one vermilion accent
```

**LoRA 先拆轨道，再决定强度。** 判法是三张图的探针：原生词出基准，保留 LoRA 换掉整段上色，线在色变就只借线稿（0.6–0.8）；色不听就降到 0–0.4，或不在提示词里写另一种介质。

## 3.5 光与色：四个条款，按效力排

1. **色板**（最灵）：`The palette is three colours: slate blue, bone white, and one vermilion accent at her scarf; every shadow shifts toward violet and stays lifted off black.`
2. **光**：`One cool light from the upper left passes through the lace brim, printing small bright openings across her cheek; cool violet ambient fill on the shadow side.`
3. **明度**：`The frame holds three values: pale roof, mid-grey platform, dark skirt; the strongest local contrast sits on her eyes and cheek.`
4. **边缘**（最弱）：用画面结果替代，`the background melted into one pale grey tone, every far shape reading as one quiet plane`。

细节与四种布光见 `references/light-and-color.md`。

## 4. 拼装：自然语言顺序

这类模型吃长句自然语言，不吃 tag。按这个顺序拼：

```text
[1 线：介质 + 轮廓的宽度 / 工具 / 断连]
[2 上色：填充方式 + 明暗档数 + 色板 + 暗部色相]
[3 构图：裁切边界 + 主体位置 + 三层景]
[4 主体：身份 / 服装 / 动作 / 朝向]
[5 光：主光源 + 穿透 / 遮挡 + 落点 + 亮斑形状 + 环境补色]
[6 收尾：焦点 / 边缘分级 / 颗粒 / 完成度]
```

这个顺序是防漏清单，不是构图控制器。文本量本身中性：同一条提示词扩到 4.8 倍仍是全身；加场景、材质、光不坏构图，加第二套构图或第二个主体才坏。

短例（约 150 词，够跑一张风格测试）：

```text
A watercolour illustration on cold-press paper: pencil underdrawing with a soft, broken contour.
Inside the shapes, transparent washes with pooled edges and granulation; a palette of indigo, ochre and warm grey; shadows kept warm and lifted off black.
The camera stands at eye level; a full-body shot, head to toe, both feet fully visible, the entire figure contained within the frame; she is on the right third, the platform edge on the lower third; an out-of-focus iron column fills the near left fifth, a bench sits behind her left shoulder, the glass roof runs overhead.
She stands with her weight on her back foot, one hand on a leather satchel, looking away into the open side; long black hair, a slate-grey sweater, a charcoal pleated skirt.
Cool daylight from the glass roof, one soft shadow to her left, the far platform fading into pale haze.
Focus on her eyes, edges softening outward, faint paper grain.
```

**交给 `r2i-prompt` 时不要照抄这几段。** 先压成一张决策单（记忆点 / 画幅 / 构图 / 裁切边界 / 线填 / 光），再按 `references/r2i-handoff.md` 落槽。三条硬规则：slot 1 只放介质与线填契约（40–70 词），分部位的线色进 slot 4–6；景别只写裁切边界，不写米数与头高百分比；两套"构图数"不是一套（aesthetic 的是机位高度 + 俯仰 + 位置 + 切点 + 景深结果句，r2i 的是位置 / 裁切边界 / 头身数 / 缺口）。

## 5. 出图前自检（逐条过）

- [ ] 记忆点只有一个，并由一处主对比承担？放大后仍有身份、材质或光影细节可读？
- [ ] 背景丰富度服务画面目标，而不是机械地与人物复杂度成反比？有没有真正形成第二焦点的大对比块？
- [ ] 背景是否按前、中、后三层组织，且有明确遮挡关系？丰富区域是否仍共享同一光路与色板？
- [ ] 景别写成了裁切边界（`head to toe` / `framed from the waist up` / `head and shoulders`）？全文没有米数、没有头高与肩宽百分比？
- [ ] 画幅、姿态、人物大小是一组自洽的描述？全身时容纳句 + 三层景写全了吗？眼线在 10–15%，没有写成上三分之一？
- [ ] 三层景各至少一件？前景没有挡脸、没有挡主体轮廓？
- [ ] 画风以介质词开头？脸、头发、衣物、其他物体各有一句？线与上色各写了一句？
- [ ] 只借线稿的 LoRA 是否把上色段写全？写了两色或三色色板时，点名了保留固有色的部位？
- [ ] 非赛璐璐介质补了五官句？2.5D 锁了比例？
- [ ] 要交给 r2i 时，决策单压好了？slot 1 只有契约、分部位的线色进了 4–6 段？
- [ ] 每段都服务同一组几何吗？有没有第二套构图或第二个主体？
- [ ] 全文没有点名要排除的物体？`without losing X` 这类保留质量的从句可以留，`no text / no watermark` 不行。
- [ ] 扩图时是否写了完整的人、没写保留契约、每个材质类都有机制句、收尾重申了介质？

## 6. 出图后：四眼 + 放大检查 + 五轴，只改一句

按 `references/evaluation-symptom.md` 走：缩略图眼、眯眼眼、灰度眼、镜像眼、放大保真，然后五轴打分（焦点 / 明度 / 色彩 / 空间 / 画风），低于 3 的轴对应"症状 → 改这一句"。缩略图看焦点，放大看身份与光影；前者合格不能抵消后者失败。

**一次只改一个变量，先改构图与明度，再改画风，最后改细节。三次没改善就换构图，不要在同一条提示词上磨。**

## 6.5 跨图画风一致性

同一角色、同一套图，画风必须一致。画风漂移是最常见的"套图不像一套"的原因。

1. **画风段文字逐字复用**，不要同义改写。把 `thick rough black ink contours` 改成 `bold dark ink lines` 也可能触发不同的画风解读。建议存成文本片段，每次复制粘贴。
2. **固定 seed 或相邻 seed**；套图用 1000–1010 这样的连续区间。不要每张图都随机 seed。
3. **固定 LoRA 强度**：只借线稿 0.6–0.8，整套介质 0.4–0.6，角色 LoRA 0.7–1.0。不要在套图中间"试试看"。
4. **固定采样参数**：采样器、步数、CFG、分辨率、Clip skip。要改就整套重跑。
5. **漂移诊断按顺序定位**：对比画风段文字 → 对比 seed → 对比 LoRA（文件、强度、触发词、版本） → 对比采样参数 → 统一参数重跑受影响的图。预防优于修复：建一张套图参数表，出图前核对。

## 7. 常用任务配方

| 任务 | 构图 | 画风 | 关键句 |
| --- | --- | --- | --- |
| 氛围大片 | 8 负空间 | 3 高调空气刷 | 主体小在角落 + 大面积空场 + 一个朱红强调 |
| 角色海报 | 3 低机位 | 4 物理 2.5D + 比例锁（或换 3D 工作流） | `from below, tilted slightly up` + 边缘光 + 3D 身体 / 2D 脸 |
| 私密特写 | 12 极近特写 | 5 水彩或 2 现代赛璐璐 | 切在眉与下巴 + 只给一个器官焦点 + 边缘向外变软 |
| 借线换色 | 按内容选 | 线：粗墨 / 铅笔；色：双色或水彩洗 | 线一句、色一句分开写；LoRA 只当线稿，上色段写全 |
| 动态抓拍 | 6 前景遮挡 / 9 对角线 | 1 九十年代赛璐璐 | 前景虚化占一侧 + 荷兰角 10° + 单档硬阴影 |

## 8. 出图参数

步数、cfg、采样器、分辨率由工作流决定，不在 skill 里写死；同一段提示词换工作流就是另一张图。参数与接线见 `comfy-workflow-guide` / `krea-2`。

## 9. 八条最硬的结论

1. **构图能被引导到原型，锁不住坐标。** 裁切边界、位置、景层物写清，大多数能出那个构图原型；精确取景不在提示词范围内。
2. **换的是介质，不是形容词。** 线材、填充画法、色板任一换掉，一眼就是另一套画面；airbrushed / soft 只是把赛璐璐调柔。
3. **近景保脸靠显式细节，不靠背景让路。** 五官、局部受光、发丝与服装材质要分别写；逆光剪影才主动把脸降级，非赛璐璐介质要补五官句。
4. **线与上色可以分开定，LoRA 不必整套接受。** 同一个 LoRA 下只换线、只换上色都成立。
5. **画幅定预算，容纳句只帮助引导裁切。** 高瘦姿态在竖幅里占画宽更大；横幅里同一具身体占画宽小、余量小、更容易裁。镜头 mm、光圈 f/x、拍摄距离的米数全部无效，不写。
6. **数字只有头身数有用，百分比与米数不用。** 头高 / 肩宽百分比、`4 m away`、`at 1.15 m` 都不动裁切；头身数（`seven and a half heads tall`）管的是身体比例，防止身体被拉长去凑画框。
7. **焦点不等于低信息量。** 丰富背景可以成立；用局部对比、面积、遮挡和光路组织注意力。
8. **扩图写完整的图，不写"新增区"，介质靠每段挂机制词。** 纯提示词就能扩图，不需要蒙版。跨图成立的三条：人物写全、不写保留契约、每个材质类第一次出现处挂一句机制并在收尾重申。
