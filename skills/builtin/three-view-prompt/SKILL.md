---
name: three-view-prompt
description: 把角色 / 角色卡写成一张三视图（character sheet / turnaround）提示词：同一角色从左到右三次 —— 正面、左侧面、背面，三份同高同比例、同一套服装，朝向与近侧严格对应（她的左肩在正面画面右、左侧面近侧、背面画面左）。结构是「默认按正面写全身 + 最后一段锁侧面/背面」；关键细节量化、单侧写可见性、叠穿写边线、反漂移贴部件；单次做不到 90 度与像素级一致时给分图退路。只用于三视图，单张插画走 r2i-prompt。
whenToUse: 用户要三视图 / 转面图 / 角色设定参考图 / 角色三面图 / turnaround / character sheet；或要把角色卡、参考图扩写成三视图提示词；或查三视图的朝向、比例、左右细节是否自洽。单图、多角色同框、漫画分镜不要用。
version: 1
---

# 三视图提示词（character turnaround / reference sheet）

## 0. 边界

- 这是**写提示词**的 skill，不是出图 skill。要出图时按 `comfy-workflow-guide` 选工作流，用横画幅。
- 一张图里画同一个角色三次，本质是**一次采样**：提示词能强约束朝向、比例和左右关系，但**不能保证** 90 度、像素级等高、细节零漂移。所以第 6 节有验收与修词，第 7 节有退路。不要向用户承诺"一次就完全一致"。
- 只用于三视图。单张插画走 `r2i-prompt`；多角色同框也走 `r2i-prompt`（它可以多张卡）；漫画分镜走对应 skill。

## 1. 输入

- `[CHARACTER CARD]`：最高优先，逐字读。卡里的脸、发型、体型、服装层次、饰品、鞋都算既定事实。多张卡时只取这一张 —— 三视图是一个人。（下面用 she/her 举例；角色是男性就换代词；非人角色把 person 换成 creature。规则不变。）
- `[卡片来源]` 是应用自动加的一行，说明这张卡来自本机库；它不是卡片正文，**不要**写进成品。
- 参考图：能看图才读；看不到就明说，按卡写，不编像素。
- `[STYLE SPEC]`：画风规格，三份**同一套**。画风只写在收尾或共用段里一小段，不要每份各写一个版本，否则三份会像三种画风。
- `[STYLE NEGATIVE]` / `[CHARACTER NEGATIVE]` 是固定排除表，只用来挑正面措辞；目标工作流有负向通道时原样给，**不要**抄进成品、不要改写成 no ...。
- 用户这一轮的要求：换装、表情、要不要拿道具、背景。**三视图默认不拿手持道具**（挡轮廓，三份也难一致）；用户明确要才加，并写清哪只手、同一侧、三份都一致。**卡里既定的佩戴物**（武器、包、挂件、披风）不算临时道具，不能省。
- 用户明确要 T/A-pose 做绑定：照做，三份一致；本 skill 的默认是自然站姿。
- 缺信息时**先问再写**：三视图会把设定钉死。只问 1~3 个真正影响成图的决定（发型与长度、上衣与下装、鞋），不要问能从卡里推出来的东西。缺小饰物不算缺信息 —— 不点名即可（见"点名即入画"）。

## 2. 先锁不变量（写正文之前，内部做，不进成品）

### 2.1 身体基线

身高、头身比、肩宽、躯干长度、腰位、胯宽、腿长、脚码。三份逐项相同；**不许**为了横向排版把腿写短、头写大、躯干写扁。卡里没写就按卡的整体印象定一个，再用 "identical height / head size / head-to-body ratio / torso length / waist position / hip width / leg length" 在成品里钉住。对齐的是**头骨与眼睛的高度**，不是头发、帽子、角的最高点；发量与头饰可以高出，不能为了"头顶等高"把身体缩短或把头画小。

### 2.2 左右侧表（这份 skill 的核心）

三视图最容易错的是**把不对称细节镜像**。动笔前把每个不对称项写清"在她自己的左边还是右边"：

| 项 | 在她哪一侧 | 正面图 | 左侧面（近侧） | 背面图 |
| --- | --- | --- | --- | --- |
| 分缝 / 刘海走向 | 例：左 | 画面右 | 近侧 | 画面左 |
| 发饰 / 耳饰 |  |  |  |  |
| 异色瞳 / 单眼瞳色 |  |  |  |  |
| 单侧虎牙 / 酒窝 / 挑眉 |  |  |  |  |
| 眼罩 / 面罩的绑带 |  |  |  |  |
| 单肩带 / 斜挎带 / 包 |  |  |  |  |
| 武器 / 挂件 / 腰饰 |  |  |  |  |
| 袖长差 / 单侧露肩 |  |  |  |  |
| 疤 / 痣 / 纹身 |  |  |  |  |
| 裙摆开衩 / 不对称下摆 |  |  |  |  |
| 手表 / 手链 / 戒指 |  |  |  |  |

固定映射（不要每次重推）：

- 她的**左**侧：正面图 → 画面**右**；左侧面 → **近侧、可见**；背面图 → 画面**左**。
- 她的**右**侧：正面图 → 画面**左**；左侧面 → **远侧、被挡住**；背面图 → 画面**右**。

为什么：正面镜头在她前方，左右互换；背面镜头在她后方，画面左右与她的身体一致；左侧面镜头在她左边，她的左侧是近侧，右侧整个被躯干挡住。

每个不对称项只放进**看得见它的那几份**；看不见的那份不用点名（需要时写"那一侧被挡住"），不要把它挪到近侧。例：

- 左耳上方一枚银色发夹：正面在画面右侧、侧面在近侧、背面在画面左侧，三份都要写出"她的左耳上方"。
- 右颊一道疤：正面在画面左侧；左侧面**看不到**，要写"她的右颊被挡在远侧"；背面也看不到。
- 左手腕一块表：正面画面右、侧面近侧手腕、背面画面左。

异色瞳、单侧虎牙、单侧酒窝：按她的左 / 右眼或左 / 右嘴角写，不要按画面左右。

非人特征（翅膀、尾巴、兽耳、角、机械肢）也进这张表：写清左 / 右、前 / 后、在每份里被什么挡住；不要因为"三视图"默认人形就省掉，也不要把中央的尾巴画到正面正中。

眼罩 / 面罩的绑带如果绕到耳后或后脑勺，侧面和背面也要画出来；只在正面画一段、后面凭空消失，是错。

### 2.3 中间那张到底朝哪

"左侧面" = **镜头在她的左侧**：她面朝画面**左边**，肩、胯、膝盖、脚尖都朝左。**远侧**（右眼、右耳、右臂、右腿）一律不能画到近侧；**近侧**（左眼、左耳、左颊）是否露出，取决于发型、帽子、发饰、眼罩、耳饰这些既定造型 —— 挡住就照挡，不要为了"侧面必须露一只眼 / 一只耳"去改设计。三视图不是解剖图，被挡住的部位不要求画出来。

提示词里写 "presenting her left side to the viewer / left profile / facing the left edge"；**不要只写角度** —— "turn 90 degrees to her left" 单独出现会被画成右视图。角度和结果一起写（`turned a strict ninety degrees, presenting her left side to the viewer`）才稳。

### 2.4 近侧的眼和耳不一定露出来

先把正面能看到的近侧状态定下来，再写侧面。不要用"露一只眼 / 一只耳"当默认值：

| 正面事实 | 侧面写什么 |
| --- | --- |
| 左眼露出 | `only her left eye is visible, the far eye hidden behind the bridge of her nose` |
| 刘海 / 侧发 / 帽檐 / 发饰盖住左眼 | `her hair, hat brim or hair ornament covers her left eye; no eye is visible in profile` |
| 眼罩 / 绷带盖住左眼 | `the eyepatch covers her left eye; no eye is visible` |
| 左耳露出 | `her left ear is visible` |
| 长发 / 帽子 / 耳罩 / 大发饰盖住左耳 | `her hair, hat or hair ornament covers her left ear; no ear is drawn` |
| 左耳有耳饰，但被头发挡住 | 从发丝下面露出来才写；整只被盖住就不写，不要让它"浮"在头发外面 |
| 面罩 / 面纱盖住下半脸 | 侧影只画实际露出的额、鼻、眼；下巴与嘴按遮挡画 |

只露出一部分（半只耳、眼尾、耳饰的一截）就按实际露出的部分写，不要补全整只眼或整只耳。

卡里没写遮挡，就按"两眼都露、耳朵按发型自然可见或盖住"写，不要凭空加眼罩或改刘海。

判据只有一条：**近侧按正面事实，远侧一律不画**。侧面出现第二只眼、第二只耳，或者被刘海盖住的眼突然露出来，都算错。

## 3. 结构：默认的她 + 差异视图（推荐骨架）

高质量三视图提示词的核心不是"共用句 + 正面/侧面/背面各写一遍完整服装"，而是 **"默认的她 + 两个差异视图 + 收尾"**。值得抄的 8 个手法：

1. **开场锁数量与位置**：one single character → exactly three times → same scale/outfit → three evenly spaced columns + wide gaps → 左正面、中左侧面、右背面。
2. **姿态句锁一致性**：same height、build、hairstyle、hair length、clothing、face。
3. **默认按正面写全身**：只在正面/背面不同处用 "in the front view / in the back view" 补一句，不把整套服装写三遍。
4. **最后一段专门锁侧面/背面**：模型对结尾最敏感；把最容易错的视图放最后。
5. **能量化就量化**：cm / mm / 次数 / 件数（发长、痣的偏移、鞋跟高度、耳饰数量）。
6. **单侧细节写"哪几份可见 + 只有这一个 + 另一侧是空的"**。
7. **连续形状写起点/路径/末端/露出的部位**（发尾外翻、披风、尾巴）。
8. **叠穿写"谁压谁、哪条边必须露出、哪块内层留白"**，再补反漂移。

### 3.1 开场（一段，先锁数量/位置/比例）

模板：

```text
A character reference sheet for one single character — [name], [age] — who appears exactly three times at the same scale and in the same outfit, lined up across the frame in three evenly spaced columns with wide gaps of empty background between them: the full-length front view on the left, the full-length left profile in the middle, and the full-length back view on the right.
```

- 名字可写可不写：认识的 IP 名能帮身份；原创名对模型没有语义，但能当"一个人"的锚，别让它变成画面上的文字。
- 年龄/体型写进开场（`seventeen-year-old girl` / `slender`），它会影响头身比与脸型。
- "columns / wide gaps / evenly spaced" 比 "three figures" 更能压住布局。

### 3.2 姿态与一致性（一段）

```text
All three figures stand straight and still, arms hanging loosely at their sides, feet a little apart, framed head to toe with clear room above the head and below the shoes, identical in height, build, hairstyle, hair length and clothing, and the same face in every view.
```

- 这句是**一致性总锁**：身高、体型、发型、发长、服装、脸各一次。
- 不要在这里写具体服装细节；那是下一段的事。

### 3.3 角色本体（按正面写，占最大篇幅）

按系统分段，每段只写一个系统：

1. **头发**：长度（cm）、分缝、刘海走向、发尾走向、发色 + 反漂移、发量/质感、被头发遮住/露出的部位。分缝与刘海要互相一致：分缝在她左，长刘海就扫到右眉；不要写"分缝在左、刘海也垂在左"。
2. **脸**：脸型、眉、眼（形状 + 虹膜分区 + 外环，不要只写 amber eyes）、鼻、嘴、耳、皮肤（脸到脚一致）、单侧标记（痣/疤）。
3. **皮肤与身体**：肤色、体型、腰/胯/腿比例、腿从裙摆下连续到脚、膝盖/脚踝对齐。
4. **内层**：领口、袖长、下摆、面料。
5. **外层**：披/裹/系的方向、结的位置、下摆停在哪、哪一侧的内层露出、反漂移。
6. **下装**：腰位、轮廓、长度、褶、与上层的遮挡关系。
7. **鞋袜**：鞋型、鞋头、鞋面、鞋跟高度、鞋底、袜子、三视图一致。
8. **配饰**：左右侧、数量、位置、尺寸、哪一侧是空的。

只在哪件衣服正/背面不同时，才在那一件里补 "in the front view / in the back view"；不要把整套服装按三个视图各写一遍。

### 3.4 视图段（最后写，锁侧面/背面）

```text
In the middle column she is turned a strict ninety degrees, presenting her left side to the viewer: only one eye, one eyebrow, one nostril and one unbroken nose profile line are visible, the far eye fully hidden behind the near cheek, her head held straight forward rather than turned toward the lens, with [单侧标记] on the visible side of her face.

In the right-hand column she is seen square from behind: the back of the hair and the nape fully shown, the back collar, the [外层] diagonal and hem, the skirt's back panel, and the backs of the socks and shoes all clearly shown and consistent.
```

- 侧面**数可见特征**：one eye / one eyebrow / one nostril / one unbroken nose line；远侧眼藏在近侧颊后；头朝前，不转向镜头。
- 背面写 "square from behind"，并把背面可见物逐个数出来；最后加 "all clearly shown and consistent"。
- 单侧细节（痣、耳饰、表）在这段再点一次"在哪份可见"；正面段已经写过它，这里只补可见性。

### 3.5 收尾（光/背景/画风）

```text
Lighting is flat and even: one soft frontal key with no hard shadow, the same exposure on all three figures so every seam, cuff and fold stays readable. The background is one uniform [colour] field with nothing in it — no scenery, no furniture, no props, no lettering, no labels, no panel borders — and only a faint soft contact shadow under each pair of feet. Clean flat 2.5D anime illustration with crisp unbroken contour lines and soft edges.
```

- 光是 "one soft frontal key" + "same exposure" + "seams/cuffs/folds readable"，不是泛泛的 "good lighting"。
- 背景**写死颜色**（`pale warm-grey` / `mid-grey`），并列出不要什么；允许脚下一点接触阴影。
- 没有画风卡时，用这句具体的默认画风；有画风卡就按卡，别把默认句叠上去。

### 3.6 构图约束（开场/姿态/收尾必须覆盖）

1. **一张横向设定图**：无缝中性背景（按角色明度选：白衣用中灰，深色衣用浅灰，别和主色撞），无场景、无家具、无道具、默认无文字、无边框、无分格线；用户明确要标注时按第 9 节。
2. **同一角色三次**，从左到右：正面 → 左侧面 → 背面；等距、等大、同一地平线；脚底同高、头骨同高（发量与帽子可以高出）；三份之间留**清楚的背景空隙**，不重叠。
3. **全身**：头顶到鞋底都在画面内，头顶与脚下留**窄而相等**的边距；三份都约占画面高度 85~90%。这个比例是**验收标准**，不要写进提示词 —— 模型不量百分比，写 "fill most of the frame height with narrow equal margins" 就够。"全身"指画框不裁切，不是硬把被长裙 / 长袍盖住的鞋露出来；盖住就照盖，露出鞋尖就画鞋尖。有高帽、角、呆毛时按整体轮廓留边，别为了凑 85~90% 切掉它们。
4. **正交感**：平视、镜头光轴在胸口高度、长焦远距离、几乎无透视收缩；平光、无强投影、无广角。"orthographic" 单独一个词不够 —— 它是工程术语，插画模型容易理解成 3D/CAD 或工程图；把意思写出来：straight-on、long-lens、almost no perspective。
5. **同一套**：同一张脸、同一发型与长度、同一套服装与配件、同一双鞋；三份同高、同头身比。表情默认平静中性，三份同一个；卡里固定了惯用表情就沿用，但不要每份换一个。正面视线按卡（没写就看镜头）；侧面脸朝画面左方（露眼时视线与脸同向）；背面看不到眼睛。
6. **姿态**：自然站直、肩放松、手臂自然垂在身侧、双脚略分开（约一掌宽、脚尖朝前）；三份完全一致；不是 T/A-pose、不是人偶（用户明确要 T/A-pose 除外）。侧面里远侧那只脚被近脚挡住是**对的**，不要为了"两只脚都露出来"把站姿改成外八。
7. **画幅按最宽的轮廓算**：大裙摆、翅膀、披风三份并排可能放不下；先加宽（如 21:9）或分图，不要把角色压窄。

### 3.7 英文骨架（多段式，可套）

```text
[Opening] A character reference sheet for one single character — [name], [age] — who appears exactly three times at the same scale and in the same outfit, lined up across the frame in three evenly spaced columns with wide gaps of empty background between them: the full-length front view on the left, the full-length left profile in the middle, and the full-length back view on the right.

[Pose] All three figures stand straight and still, arms hanging loosely at their sides, feet a little apart, framed head to toe with clear room above the head and below the shoes, identical in height, build, hairstyle, hair length and clothing, and the same face in every view.

[Hair] [length + parting + fringe + flick + colour + texture + what it leaves visible].

[Face] [face shape; brows; eyes with iris zones and ring; nose; mouth; ears; skin; one-sided mark with size/offset and which views show it].

[Clothing] [underlayer; outer layer with drape path, knot, hem, exposed inner side, anti-drift; lower body; skirt with waist/hem/folds and layer edge].

[Shoes] [type; toe; vamp/strap; heel height; outsole; socks; consistency across views].

[Accessories] [right/left, count, size, location; the bare side].

[Views] In the middle column she is turned a strict ninety degrees, presenting her left side to the viewer: only one eye, one eyebrow, one nostril and one unbroken nose profile line; the far eye fully hidden behind the near cheek; her head held straight forward rather than turned toward the lens, with the one-sided mark on the visible side of the face. In the right-hand column she is seen square from behind: the back of the hair and the nape, the back collar, the outer layer's diagonal and hem, the skirt's back panel, and the backs of the socks and shoes all clearly shown and consistent.

[Close] Lighting is flat and even: one soft frontal key, the same exposure on all three figures, every seam, cuff and fold readable. The background is one uniform [colour] field with nothing in it — no scenery, no furniture, no props, no lettering, no labels, no panel borders — and only a faint soft contact shadow under each pair of feet. Clean flat 2.5D anime illustration with crisp unbroken contour lines and soft edges.
```

方括号是槽位，`[Opening]` 这类块名只是给你核对结构，不要留在成品里。

## 4. 三个位置各写什么

这张表是**查漏**用的，不是让你按三个视图各写一遍完整服装。按第 3 节：正面写在角色本体段，侧面/背面写在最后一段；只有正/背面不同的那一件，才在它自己的段落里补 "in the front view / in the back view"。

| 位置 | 必写 | 常见错 |
| --- | --- | --- |
| 正面 | 脸（眉、眼、鼻、嘴、脸型；眼被刘海 / 发饰 / 眼罩挡住就照挡）、刘海与分缝、帽子 / 头饰、领口、前襟闭合方式（扣 / 拉链 / 系带 / 交叉）、前摆长度、正面可见的饰品、手的位置（补 `both hands visible`）、鞋头朝镜头 | 只写"正面"没写朝向；前襟没写闭合方式（会被画成开襟） |
| 左侧面 | 侧影线（额 — 鼻 — 唇 — 下巴 — 下颌）、近侧眼与耳**按正面事实**（露出才画，被刘海 / 眼罩 / 帽子 / 长发 / 发饰挡住就照挡）、发量如何落在肩背、帽子 / 发饰的侧面、肩胯膝盖脚尖都朝左、鞋尖朝左、近侧肩臂胯腿、袖侧缝 / 侧摆、**近侧的**不对称细节；远侧眼耳臂腿被挡住 | 画成 3/4；脸转向镜头；两只眼都露；两条眉 / 两个鼻孔 / 鼻侧影断开；把被遮住的近侧眼或耳改出来；远侧的手臂、腿或耳饰跑到近侧 |
| 背面 | 后脑勺、发缝 / 发旋、帽子 / 发饰的背面、后颈与颈线、发尾落在背上的位置、后领口、后背闭合（中缝 / 拉链 / 系带 / 背扣）、肩胛、后摆、鞋跟朝镜头（脚尖被脚掌挡住）；**没有脸**，不能回头 | 画成正面或回眸；后领与前领不一致；把鞋头画成正面的；把长发撩起来"为了露出后背 / 后颈"（头发挡住的就让它挡住，不要改发型） |

近侧任何部位被头发、发饰、面罩或衣领挡住，都照挡；不要为了"侧影完整"补出被挡住的线条。

每份都要**重新说朝向**，尤其侧面和背面：

- 正面：`the leftmost figure faces the viewer, her head and body facing forward`
- 侧面（近侧眼露出）：`the middle figure is turned a strict ninety degrees, presenting her left side; only one eye, one eyebrow, one nostril and one unbroken nose profile line are visible, the far eye fully hidden behind the near cheek`
- 侧面（刘海盖住左眼）：`the middle figure is turned a strict ninety degrees, presenting her left side; her hair falls over her left eye, no eye is visible, the far eye fully hidden`
- 背面：`the rightmost figure is seen square from behind, her head and body facing away, the back of her head toward the viewer, no face, no over-the-shoulder glance`

背面不要凭空加正面没有的系带、镂空、拉链；看不出来就写 `the back is plain and closed, with a center seam`，并在围栏外说明这是按正面推的。

眼和耳的顺序都按正面解决：如果刘海、发饰、眼罩、帽子或长发在正面就遮住她的左眼或左耳，侧面也照遮 —— 不要为了"侧面必须露一只眼 / 一只耳"把造型改掉。被遮住时写的是遮挡物（刘海、发饰、眼罩、头发），不是一只凭空出现的眼或耳。

不对称细节用"她的左肩 / 左耳"这种**身体侧词**，不要只用"画面左 / 右"（模型会混）。在**看得见它的每份**里各说一次（看不见的那份写远侧被挡住）：

- 正面：`a silver clip above her left ear, on the right side of the front figure`
- 侧面：`the same clip above her left ear, on the near side of her head`
- 背面：`the clip above her left ear, on the left side of the back figure`

不要只写 "same clip" 就让模型自己推。

## 5. 写法规则

- **位置从句，不写标签**：用 `the leftmost figure / the middle figure / the rightmost figure`、`in the middle column / in the right-hand column`。不要写 `Front view:`、`Left profile:`、`Back view:` —— 标题式标签很容易被画成画面上的文字；`in the front view` 这种介词短语可以。
- **默认正面措辞，但允许"反漂移"**：写她有什么；对最容易画错的那一个具体结果，可以贴着部件否定 —— `never warms into brown`、`without turning into a thin belt / corset / waist sash`、`without chunky platforms`、`rather than shortened or compressed limbs`。这类否定必须**具体、一次一个、贴部件**；不要写 `no bad anatomy` / `no extra objects` 这种泛否定，也不要把整件东西否定掉。
- **量化**：长度用 cm、偏移用 mm、鞋跟用 cm、配件用 "one / two turns"；数量写死（one mole、one hoop）。能数的都数，尤其是发长、痣的位置、鞋跟高度、单侧饰物。
- **层次 / 遮挡**：叠穿写"谁压谁、哪条边或下摆必须露出来、哪块内层或皮肤必须留白"；再补反漂移（不要变成薄腰带 / 束腰 / 裹布）。例：外层下摆停在腰位，原下摆清楚可见，不盖过胯、不垂到裙上。
- **连续形状**：头发、披风、尾巴这类写"从哪到哪、怎么走、末端朝哪、把什么露出来"。例：发尾外翻从一只耳后绕到另一只耳后，停在领口上方，所以后颈和领子可见。
- **单侧细节**：在它自己的句子里写"哪几份可见 + 只有这一个 + 另一侧是空的"（`visible in the front and profile, not in the back`；`one only, nothing on the other side`）。例：一颗 2 mm 深棕痣，在外眼角外 3 mm、略低于眼角线，front / profile 可见、back 不可见，只此一颗，右眼旁没有。不要只靠左右侧表。
- **点名即入画**：三视图里出现任何具体物体都会被画出来，而且三份都要处理它。默认不写手持道具、不写场景、不写前景遮挡。披风、长发、大裙摆会挡结构：如实写它挡住哪里，不要为了露结构改设计。
- **既定特征至少出现一次**：卡里的每个特征都要在看得见它的那份里写一次；装不下就合并同义句，不要整项省略。辨识特征（发型、脸、服装轮廓、标志性配饰）优先于装饰花纹。
- **手臂挡住就照挡**：手臂垂在身侧会挡住腰、胯或侧缝；不要为了露结构把手臂摆开（用户要 T/A-pose 除外），写清楚挡住哪里。
- **视线**：卡里固定了视线方向就沿用；没有就正面看镜头，侧面与脸同向，背面看不到眼睛。
- **少同义反复**：开场和姿态句各说一次"同一角色 / 同一套 / 同脸"是有意的重复；不要重复整段服装细节。每份只写这一份看得见的东西，三遍完整服装描述是浪费。
- **不抄卡**：卡是素材，不是成品。把卡拆成"共用事实 / 正面可见 / 侧面可见 / 背面可见 / 不对称项"，再按上面的结构重写。整段照抄卡会被画成三个人或一张插画。
- **字数与分段**：三视图允许比单张插画长 —— 600~1000 词是正常的，细节密度高的角色可到 1100；低于 600 容易漏，高于 1100 先合并同义句。按系统分 5~9 段（开场/姿态、头发、脸、服装、下装/鞋、配饰、视图、收尾），不要写成标题或分点；工作流只吃一段时再合并。**不能砍**三个朝向、左右映射、三份同高同比例、全身入画、每个既定特征至少一次、单侧细节的可见性。
- **画风**：`[STYLE SPEC]` 只写在收尾或共用段里，或交给工作流的画风卡槽位；三份的光、色、笔触必须一致。

## 6. 出图后验收（先看，再改词）

### 6.1 用户让你审一张现成的三视图

先确认你看得到图（用户附图，或用 `comfy_view_outputs` 取画廊产物）；看不到就直说，不要凭文件名或描述猜。按 6.2 的 10 条逐条报"过 / 不过 + 最小改法"，不要输出新提示词；用户要你修，再按第 9 节写一份。审图的输出不走第 9 节的成品围栏。一次最多列 5 条最严重的，顺序：朝向 → 比例 → 左右映射 → 构图。

### 6.2 硬验收（出图后逐条打勾）

1. 正好三份，从左到右是正面、左侧面、背面，顺序不能反。
2. 正面：头、肩、胯正对镜头（不是 3/4 侧身）。侧面：朝画面左，只数得出一只眼、一条眉、一个鼻孔、一条不间断的鼻侧影线；远侧眼、耳、手臂、腿都不出现，近侧眼 / 耳按造型（可能被遮）；头朝前，不转向镜头。背面：square from behind，头、肩、胯正对远处，没有脸，脚跟朝镜头、脚尖不露。
3. 三份同脸、同身体、同高、同头身比、同躯干长度、同腰位、同胯宽、同腿长。
4. 三份同服装、同发型、同配饰、同鞋。
5. 全身入画，头脚留边，人物约占画面高度 85~90%，三份边距一致；长裙 / 长袍盖住的鞋不硬露。
6. 三份等距、有空隙、不重叠。
7. 正交感、平光、无透视、无场景、无文字、无分格线、无边框、无地平线 / 地面。
8. 不对称细节按左右映射，看得见的地方位置正确；没有镜像、没有整项消失、没有把单侧画成两侧。
9. 姿态自然，手臂垂放，双脚略分，不是人偶。
10. 侧面鼻子、嘴唇、下巴按实际露出的部分形成真正的侧影（被面罩 / 面纱挡住就照挡）；背面是真正的后脑勺。

不合格先改提示词；同一处改两次还不行，走第 7 节。

| 症状 | 先改哪句 |
| --- | --- |
| 中间那张是 3/4 或脸朝镜头 | 加 "full left profile, facing the left edge, her head and body in profile, nose and toes point left"；删掉任何 "turned toward the viewer"；标签版加 `profile` |
| 背面露脸 / 回眸 | 加 "back view, facing away, the back of her head only, no face visible, no over-the-shoulder glance"；标签版 `from behind` |
| 背面是正面身体、只把头转开 | 加 "her back and the back of her clothes face the viewer, no chest, no collarbones" |
| 背面出现正面才有的前襟 / 纽扣 / 拉链 | 写 "the front placket and buttons stay on the front; the back is plain or has only its own closure" |
| 三份高矮或头大小不一 | 加 "identical scale on one ground line, skull tops level (hair and hats may rise above), feet level, identical head size and head-to-body ratio" |
| 三份服装、发型或配饰不同 | 加 "the same outfit, hairstyle and accessories in all three"；把变化项写成"只有朝向不同" |
| 三份鞋子不同 | 姿态句或共用段写 "the same shoes in all three"；鞋头 / 鞋跟按视角分别写 |
| 三张脸不一样 | 加 "the same face and the same body in all three; only the viewing angle changes" |
| 只画了两份或四份 | 加 "exactly three figures, a three-view sheet: front, left side, back, equal size"；画幅按三份算 |
| 三份顺序反了 | 改成 "left to right: front, left side, back"；顺序跟画幅对不上就重排 |
| 正 / 背面身体侧成 3/4 | 正面加 "her shoulders and hips square to the viewer, her head, chest and hips facing forward"；背面加 "her shoulders and hips square to the viewer, her back facing the viewer, no chest" |
| 中间那张朝画面右（镜像） | 加 "she faces the left edge, her nose and toes point left"；已经朝右说明整张左右反了，按 2.2 重写映射，不要只改朝向 |
| 侧面露出远侧手臂 / 腿 | 加 "the far arm and far leg are hidden behind the near ones, only one arm and one leg silhouette" |
| 背面露出脚尖 | 加 "heels toward the viewer, toes hidden behind the soles" |
| 不对称细节被镜像 | 按 2.2 的表，把那一项在看得见它的每份里各写一次，并写出她的哪一侧 |
| 单侧细节整项消失，或被画成两侧 | 按 2.2 在看得见它的每份里补写；单侧的加 "only on her left; her right side is plain"（按实际侧改） |
| 头脚被裁 | 加 "full body, head and shoes fully inside the frame, narrow equal margin"；检查工作流分辨率是否太窄 |
| 三份粘在一起或重叠 | 加 "wide even gaps of empty background between the figures, no overlap"；画幅不够宽就加宽（21:9）或分图，别压窄角色 |
| 多出人或多出手 | 加 "only this one person, shown three times, no other people"；别写 "three women / girls" |
| 画面出现文字或标签 | 删掉提示词里的 "front view:" 类标签；加 "no text, no labels, no watermark"；负面通道加 text / watermark |
| 画面出现分格线 / 边框 / 地平线 | 加 "no panel lines, no border, no horizon line, no cast shadow, one seamless background" |
| 侧面出现两只眼 / 两条眉 / 两个鼻孔 / 鼻侧影断开 | 加 "only one eye, one eyebrow, one nostril and one unbroken nose profile line; the far eye fully hidden behind the near cheek"；近侧眼露出时才写 "only her left eye is visible"，被遮住就写遮挡物 |
| 被刘海 / 发饰 / 眼罩盖住的近侧眼被改成露眼 | 按 2.4 写回遮挡物："her hair or hair ornament covers her left eye; no eye is visible"，删掉 "only her left eye is visible" |
| 被长发 / 帽子 / 发饰盖住的左耳被画出来 | 写 "her hair, hat or hair ornament covers her left ear; no ear is drawn"；耳饰也别浮在头发外 |
| 面罩 / 面纱盖住的下半脸被补出嘴和下巴 | 写 "the mask covers her mouth and chin; only her nose and eyes are visible" |
| 长发被撩起或被剪短 | 写 "her long hair falls over her back and covers [被挡住的部分]"，明确不要为了露背改发型 |
| 长裙被改短 / 鞋硬露出来 | 写 "the hem falls to [长度] and covers the shoes"；不要为了露鞋改裙长 |
| 帽子 / 发量被压平以对齐头顶 | 加 "align the skull and eye line, not the top of the hair or hat" |

如果工作流有负面通道，负面只放**三份都不该有**的：`3/4 view, three-quarter view, cropped, out of frame, text, watermark, signature, extra people, different outfits, mirrored design, perspective distortion`。

不要把 `looking at viewer` 放进负面 —— 正面那张本来就该看镜头。

## 7. 单次出图做不到时

一张图三次采样，模型能力不够时不要硬修到第十版。按顺序退：

1. **先出正面单图**，挑质量最高的一版当"设定基准"。
2. **用它当参考图**生成左侧面与背面：`comfy_use_attachment`（或 `comfy_use_media`）投放，选一个带 LoadImage 的图生图或参考图工作流，提示词只写 "the same character, left profile, facing left, …" / "back view, facing away, …"。
3. **拼成一张**：三张等高等距拼横图（外部工具或合成工作流）。拼图不是模型画的，比例和背景可以做到完全一致。
4. 用户要的是"一张图"就如实说是拼的，不要假装单次生成能做到。

另外两条路：换一个擅长 character sheet 的 LoRA 或底模；或者用带三路提示词或区域控制的工作流（regional / multi-prompt），一张图里给三个区域各一段。两条都比硬堆自然语言可靠。

## 8. Anima / 标签模型（可选，弱路径）

Anima 这类 Danbooru tag 模型对"多视图"只能靠少数几个 tag 碰运气，**不能**像自然语言那样逐份约束。要用就先接受这一点：

```text
character sheet, reference sheet, multiple views, front view, side view, from behind, profile, full body, standing, arms at sides, white background, simple background, [角色 tag 栈]
```

- `character sheet` 是主力；`multiple views` / `turnaround` 是辅助；`front view`、`side view`、`from behind` 同时出现会互相打架，模型经常只画一个视图，或把三份画成三个人。
- `profile` 默认会补一只眼：角色有眼罩、遮眼刘海时带对应 tag（如 `eyepatch`、`hair over one eye`），否则它会画出一只不存在的眼。耳朵被长发盖住没有稳定的 tag 可依赖，别硬套 profile。
- 背景 tag 按角色明度选：`white background` / `grey background`；白衣不要用 `white background`，会和角色糊在一起。
- 三份等高、左右映射、不对称细节**基本管不住**。要严格三视图，优先第 7 节的分图路线，或找 character-sheet LoRA。
- 负面：`3/4 view, cropped, text, watermark, signature, extra people, different outfits`。不要放 `multiple views` 的否定，也不要把 `looking at viewer` 放进去。

## 9. 交付格式（本产品）

- 成品是**提示词正文**，可以 5~9 段（开场/姿态、头发、脸、服装、下装/鞋、配饰、视图、收尾），放进三反引号 `text` 围栏；围栏里只有提示词（不要标题、不要分点、不要注释、不要"以下是提示词"）。不要把段落压成一大坨；换行不会破坏提示词，工作流只吃一段时再合并。
- 围栏外最多一句：用了哪张卡、你替用户定的假设、下一步（要不要直接出图）。假设要具体，例如"鞋未指定，按朴素黑色乐福鞋写"。
- 出图后用 `comfy_view_outputs` 看结果（能看图的模型会自动附图）；看不到图就按 6.1 处理。
- 用户要直接出图：按 `comfy-workflow-guide` 选工作流，**横画幅**（优先 3:2，如 1536×1024；或工作流支持的宽幅桶。别用竖幅或 1:1 硬塞三份），每个角色至少约 500px 高。出图后按第 6 节验收，把不合格项对应的那句改掉再跑，不要只调 denoise 或 CFG。
- 用户要三张分开的：每张只写一个位置，开场/姿态/共用段逐字相同，参数一致；不要在一张里硬塞。
- 底模是 Krea 2 / MOSS：先按 `krea-2` / `moss-image` 的提示词规则写，再套本 skill 的结构；Anima 的 tag 栈不要拿去跑自然语言模型。
- 用户要文字标注：把要写的字写清楚，并接受模型可能写错；默认不写。
- 用户只给了模糊想法（还没有角色卡）：先按 `card-writer` 把角色卡写出来，至少把脸、发型、服装、鞋定下来，再回来写三视图。不要在一个模糊人设上直接锁三视图 —— 三视图会把每一个临时决定都钉死。
- 手机上只交付提示词：不要承诺在手机上出图，也不要引用手机没有的 ComfyUI 工具。

## 10. 发送前自检

- [ ] 三个位置都写了朝向？正面 "faces the viewer"、侧面 "presenting her left side"、背面 "square from behind"。
- [ ] 开场 / 姿态 / 角色本体 / 视图段 / 收尾五块都在？视图段是不是放在最后？
- [ ] 写角度时有没有配 "presenting her left side to the viewer"？只有角度就补结果。
- [ ] 有没有 "Front view:" / "Left profile:" 这类标题式标签？有就换成位置从句或 `in the middle column`。
- [ ] 近侧眼 / 耳被遮住的，写的是遮挡物而不是凭空补出来的眼 / 耳？
- [ ] 侧面数得出"一只眼、一条眉、一个鼻孔、一条不间断的鼻侧影线"吗？
- [ ] 每个不对称项都在看得见它的每份里写了一次，并写了她的哪一侧？
- [ ] 单侧细节有没有整项消失，或被画成两侧？有没有写"另一侧是空的"？
- [ ] 能量化的（发长 / 痣的偏移 / 鞋跟 / 饰物数量）量化了吗？
- [ ] 容易跑偏的颜色 / 轮廓 / 鞋型补了具体反漂移吗（never warms into brown / without chunky platforms）？
- [ ] 叠穿的边线 / 下摆 / 内层留白写了吗？
- [ ] 正面 / 背面是不是正对镜头，不是 3/4？侧面是不是朝左，不是镜像朝右？
- [ ] 远侧手臂 / 腿、背面脚尖有没有露出来？
- [ ] 三份同脸、同身体、同高、同头身比、同服装、同发型、同鞋写了吗？
- [ ] 全身入画、头脚留边、三份之间有空隙写了吗？
- [ ] 有没有多写道具、场景、文字、其他人？（点名即入画）
- [ ] 画幅是横的、够宽吗？背景和角色主色有没有撞？长裙 / 帽子 / 发量有没有被为了构图改掉？
- [ ] 用户要审图时，有没有走 6.1 而不是硬写新提示词？
- [ ] 成品是提示词正文（可分段，但没有标题 / 分点 / 注释）、在 `text` 围栏里、围栏外不超过一句吗？
