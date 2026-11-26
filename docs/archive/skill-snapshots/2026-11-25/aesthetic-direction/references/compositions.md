# 构图：把"好看"拆成可以写进提示词的几何

构图不是形容词，是**四个数字 + 三层景**。写清这几样的图大多能出那个**原型**（低机位 / 对称 / 负空间），但精确坐标锁不住；只写"电影感构图 / 戏剧性角度"的，全部退回安全半身。精确取景不在提示词范围内（§二点八）。

## 一、四个数字（每次都要有）

| 数字 | 写法 | 作用 |
| --- | --- | --- |
| **机位高度** | `camera at 1.5 m` / `0.7 m` / `4 m above the floor` | 决定俯仰与"谁强谁弱"；不写就落回眼位半身 |
| **镜头** | `24 mm` / `35 mm` / `50 mm` / `85 mm` | 24 拉开空间、35 环境人像、50 中性、85 压缩背景 |
| **主体位置** | `on the right third` / `dead centre` / `small in the lower left corner` | 决定画面重心与留白方向 |
| **画框切点** | `cut across both thighs` / `feet on the platform edge` / `cut a hand's width below the waistband` | 决定景别；写"全身/半身/特写"这种词会被忽略 |

再补两个可选数字，需要时写：

- **头高 / 肩宽**：`head one ninth of the frame height, shoulders one seventh of the width`。实测只有档位意义（远景 1/12、中景 1/8、近景 1/5），不是像素精度；它的真实作用是告诉模型"人在画面里多大"。**头高不能单独写**，必须和头身数、脚线配对（§二点七）。
- **地平线**：`the horizon sits a quarter up from the bottom edge`。只在用户点名机位、或要跨图保持同一机位时写；每张都写会把构图压成一条腰线横杆。

## 二、三层景（构图真正的把手）

只写主体，模型会把人放大到填满画面。要它退远、要空间感，靠的是**点名景层物**：

1. **前景**：至少一件，写清在画面哪一侧、挡住什么。`an out-of-focus iron column fills the near left fifth`；`the near desk cuts the bottom edge`。
2. **中景**：主体所在层，写一件与主体有前后关系的物件。`a bench two steps behind her left shoulder`。
3. **背景**：写两件有方位、有前后关系的锚点。`the glass roof overhead, bare tracks beyond the platform edge`。

判据：把这三层各删掉一件，画面应该变空、机位应该变近。没这个反应，说明写的是形容词不是景。

## 二点五、远景锁定（far tier）

"远景"不是一个词，是一组**互相咬合的约束**。只写 `wide shot / full body / far away` 会落回中景；
`85 mm` 更糟（压缩背景、把人拉近）。按下面的顺序写，缺一条镜头就会往前挪一档：

1. **画框容纳句**（最强）：`the whole figure from hair to shoes sits inside the frame, with empty floor below her shoes and empty roof above her head`。
   这句同时在说"人有多小"和"画框从哪切"，比任何"wide shot"都硬。
2. **前景 + 中景 + 背景各就位**：前景 1–2 件挡住画面边缘（`a luggage cart in the near left foreground`），
   中景 1 件在人前或人后（`a bench two steps behind her`），背景 2 件有方位（`the glass roof overhead, the platform edge across the bottom sixth`）。
   实测：删掉景层物，机位立刻变近——它们才是把镜头往后推的东西。
3. **占比数字**：`head one fourteenth of the frame height, shoulders one sixteenth of the width`，位置写 `small in the lower left third`。
   远景档用 1/12–1/20；写 1/8 就是中景。**但数字单写会反噬**：只写头高数字，比不写还近，
   它只是档位开关，必须配前两条才有用。
4. **脸去细节**（抗拉近）：`at this distance her face is a pale shape with no readable features`。
   模型默认保脸，脸一"可读"它就把镜头拉近；把脸降级成形状，它才肯留在远景。
5. **画幅与镜头**：24–28 mm、机位 1.2 m 平视；人小的远景横幅 3:2 更自然，站姿全身反过来用 2:3（§二点六）。
   改分辨率会改构图，跨图锁定必须固定画幅。
6. **画风别抢**：水彩 / OVA 这类会把人画大；非用不可时先写一句
   `the wide frame stays wide: the figure remains small, and the empty platform keeps three quarters of the frame`，再写给画风。

**空场要有走势。** 人小 + 一片空背景 = 空洞；远景的信息量在景层：屋顶的弧线、轨道的斜线、柱子的重复。
负空间那张之所以成立，是因为空的三分之二里有拱顶网格，不是一块白。

实测：只写 `wide shot / far away` 会退回中景；只写头高数字反而更近；画框容纳 + 三层景 + 脸降级才退得远。
锁到 1/14 的代价是脸变成没有五官的浅色形状——要可读的脸就退到 1/12，或分两步：
先锁远景出图，再细化脸。

跨图锁同一机位时：构图段**逐字复用**，只改主体与光；画幅固定；需要读数就写一条地平线
（`the platform edge runs level across the bottom sixth`），不需要就别每张都写。

## 二点六、画幅由姿态定：高瘦姿态用竖幅

画幅不是容器，是构图的一半。同一段文字换一张画幅，就是另一张图。判据是**姿态的包围盒**，与模型无关：

- 站姿全身的包围盒约 **1:3**（宽:高，按 6 头身、双臂自然下垂算）；坐姿约 1:1.5–1:2；群像接近方形；风景是横向。
- 画框越扁，同样高的全身在图里占的宽度越小。按"人占画高八成"估算，主体宽约占画宽的：

| 画幅（宽:高） | 站姿占画宽 | 读感 |
| --- | --- | --- |
| 2:3 / 3:4 | 约 4 成 | 人像，站姿自然 |
| 4:5 | 约 3.3 成 | 人像的下限 |
| 1:1 | 约 2.7 成 | 半环境，人开始变小 |
| 3:2 | 约 1.8 成 | 环境照，人成了场景的一部分 |
| 16:9 | 约 1.5 成 | 空镜 / 远景 |

由此得到一条能直接用的判据：**站姿要"人像感"，画框宽高比 ≤ 0.8（4:5 或更竖）；3:2 起就只能是环境照。**
想要人占画宽三分之一以上，更竖的画幅才给得起——这与分辨率、模型、提示词都无关。

| 要拍的 | 画幅 |
| --- | --- |
| 站姿、跳跃、悬吊（高瘦姿态，人要显眼） | 2:3 / 3:4 / 4:5 竖 |
| 坐姿、卧姿、群像、桌面 | 3:2 / 4:3 横 |
| 远景 / 负空间（人小是目的） | 3:2 / 16:9 横 |
| 全身站姿 + 横画幅 | 只在接受"人占画宽约 2 成、脸退到 1/12 以下"时成立 |

两条纪律：

1. **先定画幅，再定四个数字。** 画幅一改，同样的机位与距离就是另一张图；A/B 必须固定画幅。
2. **横幅里的站姿，模型会替你放大。** 它优先保脸，头高常占画高 1/5–1/4，纵向就装不下 5 个半头身，于是裁脚；
   写 `head 1/9` 也压不住——数字是弱把手。要横幅就明确写"人只占画宽约五分之一"，并接受脸小。

同一段文字换画幅会换裁切；上面那张"画宽占比"表是几何，不会变。

## 二点七、数字只能自洽，锁不住构图

头高、头身数、脚线三个数可以互相校验：

```text
头高 × 头身数 = 全身占画高 p
脚线 = 1 − p（头顶贴画框上沿时）
```

对不上时，模型会牺牲身体比例去凑：`1/12` 的头高配"头顶到鞋底"等于要求十二头身，身体被拉长、脚踩进地面。
对上了也只保证**描述不矛盾**，不保证模型按坐标落位。

**这不是修法。** 实测里反复加远景数字、三数配对、头发锁长度、细节预算，都救不回来——
不是某一条写错了，是提示词层面锁不住构图。同一组自洽数字换 seed 仍会偏；同一段文字换画幅会换裁切。

对照表（自洽检查用，不是落位承诺）：

| 头身数 | 头高 | 全身占画高 | 脚线（距底边） |
| --- | --- | --- | --- |
| 5.5 | 1/6 | 0.92 | 8% |
| 6 | 1/6.5 | 0.92 | 8% |
| 7 | 1/10 | 0.70 | 30% |
| 7.5 | 1/10.5 | 0.71 | 29% |
| 8 | 1/11 | 0.73 | 27% |

三条判据：

1. 数字成组是为了**让描述可读、可诊断**，不是为了让模型服从。
2. 脚线写"鞋在底边往上几分之几"，比"站在地上"可读；但它只影响读法，不锁位置。
3. 要可复现的构图，**不在本 skill 范围内**：走工作流侧的构图约束（`comfy-workflow-guide` / `krea-2`）。
   提示词只负责内容与气质。

## 二点八、构图能引导原型，锁不住坐标

实测里"能出这个原型"（低机位、对称、负空间）和"按坐标落位"是两件事，用的时候要说清：

| 能引导（提示词有效） | 锁不住（提示词无效） |
| --- | --- |
| 构图原型：低机位 / 高机位 / 对称 / 三分 / 框中框 / 负空间 | 精确头高、精确脚线、精确肩宽 |
| 主体大致在哪一侧、大致多大 | 主体在画面 37% 还是 42% 处 |
| 三层景有没有、各在哪一层 | 前景物体占画面左 1/5 还是 1/4 |
| 画风、光、色、表情、材质 | 多个人物的精确间距与视线几何 |

判据：**"像不像这个构图"用提示词；"是不是这个坐标"不在提示词范围内。** 把后者写成提示词，
只会得到一张"大概是那个意思"的图，然后反复重跑。

## 三、十二种构图（按"要什么情绪"选）

选一种，不要叠两种。叠了以后模型会折中成"正面半身 + 对称背景"。

| 构图 | 情绪 / 用途 | 核心几何 |
| --- | --- | --- |
| 1 中轴对称 | 仪式感、静止、压迫或安宁 | 机位在中轴、平视、35mm，灭点在主体正后方 |
| 2 三分偏移 | 平静的不平衡、呼吸感 | 主体在左/右三分线，视线朝向空的一侧 |
| 3 低机位 | 力量、崇高、压迫 | 机位 0.6–0.8m、仰 10–15°、24mm |
| 4 高机位 | 脆弱、被俯视、几何感 | 机位 3–5m、俯 30–45°、28mm，地面成网格 |
| 5 框中框 | 窥视、私密、层次 | 从门/窗/拱内拍，近黑边框包三面，亮口在中间 |
| 6 前景遮挡 | 抓拍、压缩、窥视 | 85mm，前景虚化物占一侧 1/5，主体在中景三分线 |
| 7 逆光剪影 | 神秘、告别、史诗 | 亮场在主体背后，主体近黑，边缘一条光 |
| 8 负空间 | 孤独、渺小、留白 | 24mm，主体极小（头高 1/14），空场占 2/3 以上 |
| 9 对角线 | 动感、失衡、青春 | 荷兰角 8–15°，主体与场景线成对角 |
| 10 引导线 | 纵深、进入画面 | 轨道/道路/走廊从底角收向主体 |
| 11 三角群像 | 关系、对话、等级 | 三人成三角，高低错落，一人背对镜头 |
| 12 极近特写 | 亲密、质感、情绪 | 85–100mm，脸占 1/3 以上，眼或唇为焦点 |

### 1 中轴对称

```text
A symmetrical one-point composition: the camera sits on the centre axis at 1.5 m, level, 35 mm; the [建筑线] converge to a vanishing point directly behind her head, and the [地面线] runs level across the lower third.
She stands dead centre, full figure, feet on the [edge].
```

注意：对称要靠场景本身有对称结构（拱廊、走廊、窗、站台）；场景不对称时写"对称"只会得到居中的半身像。

### 2 三分偏移

```text
The camera stands at eye level, 1.55 m, [3–4] m from her, 50 mm; she is placed on the right third line, turned three-quarters toward the empty left side, her eye line on the upper third and the [地线] on the lower third. The left two thirds stay open [空场].
```

注意：留白那一侧必须点名一到两件远景物，否则模型会用虚化糊住空白。

### 3 低机位

```text
The camera sits 0.7 m above the floor, tilted up fifteen degrees, 24 mm; the [竖线] converge upward, the [顶面] fills the upper half, and the [底边] cuts the bottom edge.
She stands on the left third, full figure, chin lifted, looking down at the lens.
```

注意：低机位要配"向上收"的竖线（柱、墙、树、楼梯），否则只是"从下往上拍的脸"。

### 4 高机位

```text
The camera is four metres above the floor, tilted down forty degrees, 28 mm; the [地面] fills the frame as a grid, the [边线] runs diagonally from the lower left to the upper right.
She stands on the right third, seen from above, the crown of her head and her shoulders dominant, her face tilted up toward the lens.
```

注意：俯视图最吃"地面图案"（地砖、草地、水面、斑马线）；没有图案就补一件投影很长的物件。

### 5 框中框

```text
The shot is made from inside a dark [拱/门/窗]: its edges shade the left, right and top of the frame as a deep near-black border, and a bright rectangle of [场景] opens in the middle. 50 mm, camera level at 1.5 m.
She stands in that lit opening on the centre line, full figure.
```

注意：框边要"占三面、留一面"，四边全包会变成暗角；框边占画面 15%–25% 最稳。

### 6 前景遮挡

```text
85 mm at f/2.0; an out-of-focus [柱/叶/帘] fills the near left fifth of the frame as a soft band, and she stands in the mid-ground on the right third, head one seventh of the frame height.
```

注意：实测焦距数字压不虚前景，必须写"out-of-focus ... soft band"；前景要占边，不要盖住脸。

### 7 逆光剪影

```text
A contre-jour composition: the [亮场] behind her is a flat bright field; she stands on the centre right, body almost black against the light, a thin cool rim along her hair, shoulder and calf, her face a dark unreadable shape.
```

注意：**只写"身体全黑"不够**，模型会把脸补亮。必须把脸写成"看不清的形状"，并且删掉脸部的五官细节。

### 8 负空间

```text
A negative-space composition: 24 mm, camera at 1.2 m, level; she is small in the lower left corner, head one fourteenth of the frame height, and three quarters of the frame is the empty [天空/屋顶/水面] above her.
```

注意：这是实测最稳的一种；主体给背影或侧影，留白区给一个有走势的边（屋顶弧线、海岸线）。

### 9 对角线

```text
A tilted composition: the camera is rolled twelve degrees, so the [地平线] runs as a diagonal from the lower left to the upper right; 35 mm, camera at 1.5 m; she stands on the lower-left third, weight on her front foot, one arm swinging.
```

注意：荷兰角超过 15° 会读成"拍歪了"；8–12° 最自然，且需要一个明确的水平参照物。
实测：12° 一次成立，屋顶与地面整体倾斜，人物沿对角线行走。

### 10 引导线

```text
A leading-line composition: the [轨道/道路/走廊] enters at the lower right corner and runs to her feet at the centre-left, 28 mm, camera at 1.4 m; she stands where the lines meet, full figure.
```

注意：线要真的"从画框边缘进来"，从画面中间开始的线不引导。
实测：部分成立——模型把"两条钢轨"换成了栏杆/走廊，但线仍从右下收向主体。要严格复现就把线的材质写死（"two steel rails with visible sleepers"）。

### 11 三角群像

```text
Three figures form a triangle: the tallest stands on the left third facing right, the shortest sits on the right third facing left, and a third stands behind between them with her head turned away; the camera is level at 1.5 m, 35 mm.
```

注意：群像只给"位置 + 朝向 + 一个可见线索"，不要给第二张脸的五官；背景人物写眼睛就会抢焦点。

### 12 极近特写

```text
An extreme close-up: 100 mm at f/2.8, the frame cut at the brow and the chin, her eyes on the upper third, the iris filling a quarter of the eye, one catchlight, the near cheek falling out of focus.
```

注意：特写要写"切在哪"，不写"特写"；焦点只给一个器官（眼、唇、耳），其余写柔。
实测：把"切在眉与下巴"写出来，才不会被带到肩膀。

## 四、组合纪律

- **一种构图 + 一种光**。两种构图叠（"对称又三分"）会让模型取平均。
- **构图先于内容**：先列必须入画的条目（身份、动作、景层锚点），再定景别；装不下就加宽画幅或补景层物，不先裁人。
- **画幅是工作流定的**，提示词里的画幅词要与它一致；A/B 测试必须固定画幅，否则分不清是构图还是分辨率的效果。
- **横构图不塞站姿全身**：横幅里站姿只占约两成画宽，模型为保脸放大后必然裁脚（§二点六）；要横画幅就接受人小。
