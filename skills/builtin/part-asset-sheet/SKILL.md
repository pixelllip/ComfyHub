---
name: part-asset-sheet
description: 一张图同时出「完整立绘」与「可裁成部件差分的资产」：左侧全身立绘，右侧每个部件单独成块（上衣、下装、鞋、发型、眼、饰物…），全部平铺、完整不裁切、彼此不重叠，按固定格位排开，裁完即用。含排料定列、颜色分离、零件透视、左右映射、隔离底、出图后验收与重切退路。只做这张图，镜头与景层走 r2i-prompt。
whenToUse: 用户要立绘+部件差分 / 拆件图 / 换装素材 / 游戏换装资产，或要一张图能切成部件图层、差分立绘、部件表、asset sheet、part sheet 时用。单图、三视图不用。
version: 1
---

# 立绘 + 部件差分资产图（part asset sheet）

## 0. 边界

- 这份管**一张图里同时有立绘和可裁部件**的排版、零件写法与验收。出图链路按 `comfy-workflow-guide` / `krea-2` / `moss-image` 走。
- **成品提示词的正文骨架仍归 `r2i-prompt`**：本 skill 只规定它写不进的部分——版面分栏、格位、部件清单、零件透视、隔离底、裁切边距。直接套 r2i 的七段会得到"一个人穿一套衣服"，不是部件表。
- 三视图（同一角色三个朝向）走 `three-view-prompt`；只画一个人不拆件走 `r2i-prompt`。
- 一次采样画十几块部件，**必须接受**部件尺寸不会像素级一致、细扣子与蕾丝会糊。这是重切与分图退路的理由（§6），不要向用户承诺"裁完完全对齐"。

## 1. 先问清三件事（只问真影响成图的）

1. **立绘给谁看**：整张立绘左侧占一条，还是只给半身？默认**左侧一条全身**——她要和右侧部件对得上。
2. **拆哪些件**：证件照级别的细件（扣子、缝线、蕾丝）画不出可用的差分，**不要拆**；默认拆"换装会换的层"（§2）。用户点名要拆的照拆，但要告诉他会糊的件。
3. **用什么底**：默认**纯色隔离底**（同一色，拉开与服装的明度）。抠图流程需要绿幕时说清是绿幕；用户没提就用纯色。

其余（风格、画风、比例、seed）按 `r2i-prompt` 的默认；用户说"你定"就不要反问。

## 2. 部件清单：先分层，再定件数

按**换装时要替换的层**列件，不按"身体部位"列。从上到下：

| 层 | 典型件 | 常折进来（不单独成块） |
| --- | --- | --- |
| 头 | 发型（含刘海、侧发、发尾）、脸（眼、眉、嘴可选） | 耳环折进发型块或单独小件 |
| 上身 | 上衣、外套 | 内搭领口、袖口折进上衣块 |
| 下身 | 下装（裙 / 裤） | 腰带、挂饰折进下装块 |
| 足 | 鞋（一双） | 袜子、鞋带折进鞋块 |
| 配件 | 披风、背包、武器、面具等大件 | 小饰物折进最近的大件 |

件数纪律：**6~12 块**最稳。少于 6 块不算差分图；多于 12 块每块变小、细节开始糊，先合并同类（同一件的内搭与外层合成一块）。用户点名"全拆"时照做，并说明小件会糊。

每一件都要回答三个问题，缺一个就会被画错：

- **完整件**：这件在原位时是什么样，就画什么样的完整件（上衣是合身的完整上衣，不是"扣住衣服的那一片"）。
- **左右**：成对件写清是一对（一双鞋、两只袖），除非用户只要单只。
- **遮挡处怎么补**：被外套盖住的腰线、被头发盖住的领口，**画成完整的**（补出被挡住的那一段），否则裁下来接不回去。

## 3. 版面：定列、定量、定边距

### 3.1 分栏

默认 **左立绘 / 右部件** 两栏，横向画幅：

- 左栏占约 **1/3 宽**，一块宽高比 3:4 的竖条，立绘全身入画、头顶与鞋底留窄而相等的边距。
- 右栏占约 **2/3 宽**，方向按件数选：

| 件数 | 右栏排布 |
| --- | --- |
| 4~6 | 2 × 2 或 2 × 3 |
| 7~9 | 3 × 3 |
| 10~12 | 4 × 3（每块偏小，细节件会更糊） |

- 格与格之间留**清楚的底颜色空隙**，不要边框、不要分格线、不要阴影框——分格线会被当成画面内容画出来，也拆不掉。
- 全图**只有一块立绘加 N 块部件**，没有第二个人，没有场景，没有桌面，没有摆拍。

### 3.2 画幅

按格数算，不按角色比例算。给足每块的像素后才谈细节：

| 排布 | 建议画幅 |
| --- | --- |
| 左 1 / 右 2×2 | 3:2（1536×1024） |
| 左 1 / 右 3×3 | 16:9 或更宽 |
| 左 1 / 右 4×3 | 21:9，或降到 3×3 合并件数 |

立绘那条要能站下全身：左栏 1/3 宽时，画幅高度至少 1024。挤不进全身就加高，不要把立绘改成半身——半身和右侧部件对不上。

### 3.3 裁切边距

每块部件离自己的格边留**清楚的空隙**，件与件之间**绝不重叠、绝不互相遮挡**。这是这张图唯一不能妥协的排版要求：重叠一块，裁的时候就要切到相邻那块。

## 4. 零件写法：和穿在她身上的状态不一样

这是本 skill 的核心，也是 r2i 七段没覆盖的地方。

1. **平铺，不上身**。每块部件画成"摊平、正面朝向"的完整件；鞋画侧面或正面摆好的一双；发型画成"从背后看完整的发型轮廓"，刘海、侧发、发尾一处不缺。
2. **同一套透视**：所有块都用近似正视、轻微俯角，不要一块俯视一块仰视。格位里的每件都摆在**同一地平线**上，底部对齐。
3. **颜色分离**：部件底色与隔离底必须是不同明度；深浅撞色的件（黑外套配深底）要换底色或加一点轮廓光，否则裁完边缘会糊在一起。浅色件不要放在白底上。
4. **允许每个格子空着**，不要为了填满而放大零件、加装饰、加反光。宁可小块留白，也不要让零件大到贴格边。
5. **不要给部件加人体**：上画画一块上身、裙子画成穿在假人身上，都会多出一个人。每一块就是一个衣服 / 物件，底下什么都没有，只有一点接触阴影。
6. **左右映射**：成对件（袖、鞋）在部件块里写成"一对，左与右分开放置"；单侧细节（单肩带、单边发饰）在部件块里写清是**她的哪一侧**，不要只按画面左右。

## 5. 英文骨架（多段式，可套）

把 `r2i-prompt` 的七段换成下面这块**版面段**，接在画风与镜头段之后、取景段之前。方括号是槽位，块名只是给你核对结构，不要留在成品里。

```text
[Opening] An asset sheet on one uniform [底色] field with nothing else in it: a full-length figure of [角色] standing on the left in a narrow vertical strip about one third of the frame width, head to shoes fully inside the frame with narrow equal margins, and on the right a grid of separate [N] clothing and prop pieces laid out flat, each piece in its own cell with clear empty gaps between them, nothing overlapping, nothing touching.

[Figure] [按 r2i-prompt 写立绘：姿势、脸、发、衣物；穿在身上的成套状态]

[Pieces] In the right-hand columns, from top to bottom and left to right: [件1，完整件描述] in its own cell; [件2] in its own cell; [件3，一对] in its own cell; …（每件一句：件名、颜色、款式、闭合方式、完整轮廓，写在格子里、正面朝向、平铺）

[Pieces layout] Every piece is drawn flat and facing the viewer in the same near-frontal view, resting on a common baseline with its bottom edge aligned, each one complete in silhouette with its full outline inside its own cell and clear space around it on all four sides; the paired pieces [袖子 / 鞋] are shown as a matched left and right set side by side; the [单侧配饰] is shown once, the one worn on her [左 / 右] side.

[Background] One flat uniform [底色] fills the entire frame behind the figure and every piece, with no border, no gridline, no panel frame, no shadow box, no scenery, no furniture, no second person, no lettering and no labels; only a faint soft contact shadow beneath the figure's feet and beneath each piece.

[Light] One soft even frontal light on all of them at the same exposure so every seam, cuff and fold stays readable, with no directional shadow that would cross from one cell into another.
```

写法要点：

- **[Opening] 先锁四件事**：一块立绘加 N 块部件、左 1/3 右 2/3、每块在自己的格、没有重叠。这四件事写不住，后面全塌。
- **[Pieces] 一件一句**，句首就是件名，不要写成"她穿着的上衣"——那是上身状态。每句必须带"完整轮廓 + 在自己的格里"。
- **[Pieces layout] 是唯一收拢排版的地方**，所有块共用这句；不要每件各写一遍"平铺"，会把底颜色写散。
- **计数写死**：`[N] pieces`、`a matched left and right set`、`shown once`。不写数量模型会自己加或减。
- **隔离底写具体色名**，例如 `flat warm-grey`、`flat pale blue-grey`；写 `plain background` 会被画成渐变或场景。
- 成品总长可以到 800~1000 词（部件越多越长），但**部件清单与版面段不能省**，能砍的是立绘段的渲染修辞。

## 6. 出图后验收与重切

### 6.1 硬验收（逐条打勾）

1. 左侧有**一块全身立绘**，头顶与鞋底都在画面内；右侧有**恰好 N 块**部件，格数与提示词一致。
2. 每块部件**完整**：看不见的边留了空隙，没有被切掉、没有被相邻块压住、没有一件跨两格。
3. 立绘上那套东西与右侧部件**件件对得上**（颜色、闭合方式、长度），不是两套不同的衣服。
4. 部件是**平铺的完整件**，不是穿在看不见的人身上，不是"贴着身体裁下来的一片"。
5. 底**一整片同色**，没有渐变、没有桌面、没有场景、没有边框、没有分格线、没有文字标签。
6. 只有一个人（立绘那块），部件块里没有脸、没有手、没有腿。
7. 立绘看得到的方向、格位顺序与提示词一致，左右件没有镜像。

不合格先改提示词，按症状表来；同一处改两次还不行，走 6.3。

| 症状 | 先改哪句 |
| --- | --- |
| 右侧只有三四块，或件数不对 | 在 [Opening] 写死 `exactly [N] separate pieces`；逐件在 [Pieces] 里点名，缺的那件单独写一句 |
| 部件互相重叠 / 有的件跨两格 | 加强 `each piece in its own cell with clear empty gaps between them, nothing overlapping`；件数降一档或画幅加宽 |
| 部件被格边切掉 | 加 `its full outline inside its cell with clear space on all four sides`；把件数减少或画幅加宽——**不要靠缩小部件描述** |
| 部件画成穿在人身上 / 多出半个人 | 每件句首改成 `flat [件名], front-facing, laid out flat`；负面加 `worn, mannequin, person, torso`；[Background] 补 `no second person` |
| 上衣是"扣住那片"，不是完整上衣 | 每件写完整件名与完整轮廓：`a complete [颜色] shirt with both sleeves, front placket and full hem` |
| 立绘的鞋被裁了 | [Figure] 写 `head to shoes fully inside the frame with narrow equal margins`；画幅加高 |
| 底是渐变 / 出现桌面 / 有边框分格线 | [Background] 写 `one flat uniform [具体色名] fills the entire frame, no border, no gridline, no panel line, no gradient` |
| 深浅件和底糊在一起 | 换底色的明度（黑外套就换浅底），并给每件一句边缘光 |
| 左右件镜像 | 用"她的左 / 右"写清，部件块里写 `shown once, the one worn on her [左/右] side` |
| 画面出现文字标签 | 删掉提示词里 `Top: / Bottom: / Shoes:` 这类标签；[Background] 加 `no lettering, no labels` |

### 6.2 负面通道

工作流有负面时才给，且只放**这张图不该有**的东西：

```text
other people, multiple views, three-quarter view, cropping, out of frame, overlapping objects, gridlines, panel borders, text, labels, watermark, signature, gradient background, scene, furniture, mannequin
```

不要把 `worn`、`clothing` 一类放进去——立绘那块本来就是穿着的。

### 6.3 重切与分图退路

一张图里立绘加满格部件，小件一定会糊。按顺序退，不要硬改到第十版：

1. **先收件数**：把"内搭 + 外衣"合成一块，把饰物折进最近的大件，回到 6~8 块再出一版。
2. **立绘单出**：先出一张干净的全身立绘当基准（按 `r2i-prompt` 写），这张图只用它锁人物与配色。
3. **部件分图出**：一张图 4~6 块，底颜色、光向、视角与立绘那张**逐字一致**；用户要"一张图"就如实说是拼的。
4. **重切**：拼好的图或单出的部件图，交给外部抠图 / 切图脚本按格裁；本 skill 不承诺模型把块对得像网格，裁之前先按 6.1 逐块看过。

## 7. 交付格式（本产品）

- 成品是**提示词正文**，放进三反引号 `text` 围栏；围栏里只有提示词（不要标题、不要分点、不要注释）。按 [Opening] → [Figure] → [Pieces] → [Pieces layout] → [Background] → [Light] 分段，段间空一行。
- 围栏外最多一句：用了哪个版式、几块部件、你替用户定的假设（例如"鞋未指定，按黑色短靴写"）、下一步。
- 用户要直接出图：按 `comfy-workflow-guide` 选工作流，**横画幅**（1536×1024 起步，件数多就加宽或降到 3×3），出图后按 §6.1 验收，改掉不合格项对应的那句再跑。
- 底模是 Krea 2 / MOSS 时先按 `krea-2` / `moss-image` 的规则写，再套本 skill 的版面段；Anima 那种 tag 模型做不了这张图，别把 tag 栈套上来。
- 用户只给了模糊人设：先按 `card-writer` 把脸、发型、服装、鞋定下来再回来——部件表会把每个临时决定都钉死。

## 8. 发送前自检

- [ ] 写明"一块立绘 + 恰好 N 块部件"了吗？件数在 6~12 之间吗？
- [ ] 每件都是一句、句首是件名、带"完整轮廓 + 在自己的格里"吗？
- [ ] 有没有哪件写成"她穿着的…"？有就改回平铺完整件。
- [ ] 成对件写了"一对"吗？单侧件写了"她的哪一侧"吗？
- [ ] 底写的是具体色名吗？有没有渐变 / 桌面 / 边框 / 分格线 / 文字？
- [ ] 立绘说了全身入画、头脚留边吗？
- [ ] 画幅够不够放下全部格？不够是加宽还是少拆几件？
- [ ] 成品在 `text` 围栏里、没有标签分点、围栏外不超过一句吗？
