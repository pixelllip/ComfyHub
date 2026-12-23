# 裁切边界：景别唯一真能执行的写法

写任何成品前读这里。景别只有一样东西会被执行——**画框从哪切到哪**。

## 一、景别表（按主体入镜程度，从远到近）

| 景别 | 裁切边界（写进提示词的就是这列） | 可选的软占比短语 |
| --- | --- | --- |
| Extreme Long Shot | `the character appears as a small figure in the vast environment` | `small figure with ample negative space` |
| Long Shot | `full-body shot, head to toe, both feet fully visible, the entire figure contained within the frame` | `figure fills most of the frame` |
| Medium Long Shot | `three-quarter body shot, framed from the top of her head to mid-thigh` | `generous space around the subject` |
| Medium Shot | `medium shot, framed from the waist up, both shoulders fully visible` | `tightly framed composition` |
| Medium Close-Up | `medium close-up, framed from the chest up` | — |
| Close-Up | `close-up portrait, head and shoulders, the face occupying a substantial portion of the frame` | — |
| Extreme Close-Up | `extreme close-up, tightly framed on her eyes` | — |

补充边界，按需取用：`head to knees`、`head to hips`、`shoulders-up`、`face-only portrait`、`cropped at the waist`、`cropped at mid-thigh`、`legs partially out of frame`。

**景别名单独写不住**：`full-body shot` 单独出现时仍然出半身。景别名与裁切边界必须成对写。
软占比短语是引导用的，**永远不参与**和边界争当第二个测量值。

景物 / 空镜 / 只看环境写"有什么，不写长什么样"：物件、方位、遮挡、光落在哪、色锚在哪；不写材质的渲染机制与笔触形容。每样长什么材质、笔触怎么走，属于画风约束，见 `styles.md`。

## 二、三类实测无效的写法

同 seed、只换这一句、其余逐字相同：

| 写法 | 实测结果 |
| --- | --- |
| 拍摄距离米数 —— `four metres away`、`just under two metres back`、`at 1.15 m` | 裁切不动 |
| 头高百分比 —— `her head one eighth of the frame height` | 裁切不动；**单独写比什么都不写还近** |
| 占比百分比 —— `the figure occupies 80% of the frame height` | 裁切不动 |
| 焦距 / 光圈 —— `85 mm at f/1.8`、`24 mm at f/8` | 人物占画高、透视、背景糊化全不变 |

这四类都白占词，还会和段落里真正起作用的子句抢注意力。**一律不写。**

要表达它们本来想表达的效果，改写画面结果：

| 想要 | 写成 |
| --- | --- |
| 浅景深 | `the background melts into one pale grey tone` |
| 广角 | `the near wall runs close and wide at the frame edge` |
| 压缩 | `the far ground stacks tight behind her shoulders` |
| 全身且人小 | 给场景加重量（三层景写厚、物件占进画面）、收边界，不压百分比 |
| 身体比例 | `her whole figure about seven heads tall` —— 这是身体事实，不是取景档位 |

## 三、把镜头拉远（远景引导）

按效力从高到低：

1. **边界 + 容纳句**（最强）：`full-body shot, head to toe, both feet fully visible, the entire figure contained within the frame, with empty floor below her shoes and empty roof above her head`。
2. **三层景各就位**：前景 1–2 件挡住画面边缘，中景 1 件在人前或人后，背景 2 件有方位。删掉景层物，人物立刻变大——它们才是把镜头往后推的东西。
3. **位置**：`small in the lower left third`。位置只管重心，不改人多大。
4. **脸去细节**（抗拉近）：`at this distance her face is a pale shape with no readable features`。脸一"可读"，模型就把镜头拉近。
5. **画幅**：人小的远景横幅 3:2 更自然；站姿全身反过来用 2:3。
6. **画风别抢**：水彩 / OVA 会把人画大；先写一句 `the wide frame stays wide: the figure remains small`，再写给画风。

**空场要有走势。** 人小 + 一片空背景 = 空洞；远景的信息量在景层：屋顶的弧线、轨道的斜线、柱子的重复。

## 四、平视机位的四个事实（按效力排）

没点名机位时默认平视。光写"at eye level"不执行——三个独立轮次的实测里，写着这句话，高机位照旧。

1. **地面**：地板只在底边占一条窄带，画面里没有任何地面线从近处向纵深延伸。大面积地面只能从上方看见，所以地面占了下半张图就是一条俯视指令：`paving running from the bottom edge up to the soles of both shoes`、砖缝、盲道条、站台边缘、脚踏杆——每一样都抬高机位（五种写法实测）。
2. **灭点**：放在她的眼睛高度并说出来；把灭点写高的，就是俯视的语言。
3. **同框高度事实**：门楣高于她头顶一掌、天花板条离她头顶一前臂、墙顶在画面内——高度以她为基准说出来的物件，把机位按住（实测：形容词全失败的第四轮，靠这一条才把高机位压下来）。
4. **人不在镜头怀里**：靠写米数买不到距离；靠缩小人物对画框的索取——边界收到鞋为止、脚下地面只留一条窄带、纵深交给景层锚点而不是远去的板面。

## 五、全身与平视的冲突，按这个梯子解

3:2 画幅里，站在可见地面上的全身**不可能**平视：头顶、脚底、地面窄带三者装不下，不仰视就得裁。

1. 换竖幅（2:3 或 3:4），其余字段不动；
2. 裁到膝下，保住平视；
3. 抬高地面——坡、台阶、矮墙，让她的脚碰到竖向的东西；
4. 把人写小，差额给场景。

**永远不要用"多写地面"来解决**——那正是被抱怨的俯视。也不要把地面家具加回来填空：盲道条、脚踏杆、站台边缘每一样都会把地面板面和机位一起带回来（实测两次）。

## 六、画幅与像素：细节由目标实际占的像素决定

画面内容的精度由它实际占用的像素决定，不是整张画布的像素。质量词、`highres` 换不来目标像素。目标高度像素 ≈ 画布高度像素 × 目标在画面高度里的占比；画布和镜头画幅一起决定这笔账。

- **没有 Layout JSON 这类精确位置控制的模型**：把像素预算放进景别与画幅设计里。先定目标要占多少像素（站姿人物按站立身高 ≥ 1500 px 起算；非站姿按下面经验值那条换算），再同时选画布分辨率、裁切边界和主体占比：固定分辨率时，收紧景别、让人物占更多画幅能增加目标像素；固定景别时，提高画布能按比例增加目标像素；既要全身又要更多像素，就提高画布，或把该细节另出一张更近的图。不要等成图出来发现人物只有几百像素高，再去加细节词。
- **有 Layout JSON 精确控制的模型**（如 MOSS-Image）：全局画布与局部内容的像素尺寸可以分开调——画布变大时，保持目标 bbox 的像素宽高不变，目标分辨率就不变；要加细节，就放大它 bbox 的像素尺寸（见 `moss-image` §3.4）。
- **经验值**：MOSS-Image 里**站姿**人物高度至少 1500 px（1.5k）时细节保留较好；这是站姿全身的阈值，不要直接套到所有姿势。非站姿先按站姿的头身比锁定头部的占用像素：**头部像素 ≈ 1500 ÷ 头身比**，再按当前姿势在画面里的可见比例（合几个头高，含透视缩短）推算全身占用像素。例：7.5 头身 → 每头约 200 px；某姿势合 4 个头高 → 整个人约按 800 px 高设计。其它模型没有统一的实测数，但同一笔账照样要算：看目标最终占多少像素，出图后放大验真。
- 像素预算不是提示词句子：景别仍只写裁切边界，不写"人物 1500 px 高"、占比百分比或距离。这些词不执行；它们只是选画布和选裁切边界的依据。
