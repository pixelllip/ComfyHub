# r2i 通用输出模板（草案，待审核）

从三次成图里提出来的结构：`1573`（11-10 教室，1280×848）、`2042` 改写的 v1（726 词，分节但半身）、v2（全身、头高九分之一、站直，效果确认）。三张的共同点只有一句：**先定机位与场景，再写姿势，最后按距离写人**。模板就是把这句固定成七段。

## 七段结构（顺序固定，段间空一行）

| # | 段 | 写什么 | 目标长度 |
| --- | --- | --- | --- |
| 1 | STYLE + OPTICS | 画风一句话（照画风卡的总述）+ 画幅 + 焦距 / 景深 | 40–70 词 |
| 2 | FRAME + SCENE | 主体在画面哪里、头高占几分之几、肩宽占几分之几、前景留白；场景锚点 3–6 个，每个带左右与前后 | 120–180 词 |
| 3 | POSTURE | 重心、脊柱、肩、下巴、手臂与手、视线朝向 | 35–60 词 |
| 4 | FACE | 开头写 `at this distance`；轮廓线 / 肤色 / 腮红 / 眼睛几何 / 眉 / 鼻 / 嘴 / 标记 | ≤ 260 词 |
| 5 | HAIR | 长度与轮廓、分缝与刘海、颜色、渲染方式（按卡的介质词） | 70–110 词 |
| 6 | CLOTHES | 件数、每件的位置与闭合、边缘、材料、高光规则 | 110–150 词 |
| 7 | LIGHT + FINISH | 一灯方向与色温、影子、雾 / 尘、景深与完成度 | 60–90 词 |

合计 600–850 词。脸超过 260 词，模型就开始往脸上推；场景低于 120 词，画面就没有东西撑住画幅。

## 其他人（可选段，插在 CLOTHES 与 LIGHT 之间）

成功版 1573 里后排有三四个同学，处理方式是四件事，一句身份细节都没给他们：

| 做法 | 1573 原文 | 为什么 |
| --- | --- | --- |
| 数量用范围、位置相对主体、带距离缩放 | `Three or four other students occupy the rearmost desks and the same row` / `smaller with distance` | 范围不逼模型数人头；距离缩放顺手给出景深层次 |
| 眼睛一颗都不画，只给"头往哪偏" | `every head is turned away, tipped down over a desk, or seen from behind, so the eye area leaves the frame or disappears behind hair` | 背景脸画眼睛必崩；转头/低头/背影是唯一稳的解法 |
| 只写嘴和下颌，证明"活的" | `one jaw seen in profile open mid-word … one cheek lifted in a small smile, one mouth pressed flat in boredom` | 一张画里有一两处动作就够，多了抢主体 |
| 衣物共用主角那句 | `Their grey-blue and white sailor uniforms match hers, matte cotton and linen …` | 一套材质句管一群人，不逐人写 |

另外还有一条排他规则：`No pair of eyes anywhere in the room but hers` —— 眼睛预算只给主角。这条要翻成肯定句（模板第 6 条不允许 `no ...`），写成 `every other head turns away or tips down`。

放进七段结构就多一段：

```text
[6.5] OTHERS（可选，40–80 词）
    <二到五个> other <身份> occupy <相对主体的位置>, smaller with distance.
    Every other head turns away, tips down or is seen from behind.
    <一两处可见动作：下颌、嘴、肩线>.
    Their <衣物> matches hers, <材质词>, softening against <背景>.
```

加不加看两件事：用户点名要"后排有人 / 街上有路人 / 热闹一点"，或者场景本身就带人（教室、商店街、祭典）。纯角色图不加；但空场景会把画面写薄，这时补两三个背影比补花更有效。

## 取景三档（第 2 段里的数字就是档位）

| 档 | 头高占画面 | 取景 | 肩宽占画面 | 用在 |
| --- | --- | --- | --- | --- |
| 远景 | 1/12 – 1/10 | 全身 + 环境为主 | 1/8 – 1/6 | 场景叙事、多人同框 |
| 中景（默认） | 1/9 – 1/7 | 七分身到膝上 | 1/6 – 1/5 | 常规角色图 |
| 近景 | 1/5 – 1/4 | 腰上 | 1/4 – 1/3 | 表情、服装细节 |

三档之外不写"半身 / 特写"这种词，直接写分数 —— 分数是模型能读回的读数，"半身"不是。

## 六条硬规则

1. **段序不合并**：七段一段都不能省、不能并；场景段永远在脸段之前。
2. **第 2 段必须有数字**：主体位置（`a little right of centre`）、头高、肩宽、以及一条前景缺口（`clear gravel running between her shoes and the bottom edge` 这类）。缺了数字，机位就会滑回默认。
3. **第 3 段必须写重心 / 脊柱 / 肩 / 下巴**：`weight even on both feet, spine straight, shoulders level and open, chin level`。这四项决定站直还是前倾；只写 `square to the lens` 会被人往镜头推。
4. **第 4 段用距离语气**：开头 `Her face at this distance ...`，远档只写轮廓与一条明暗，近档才写虹膜层次。
5. **颜文字只写几何**：`concentric rings, the inner stroke spiralling inward to a curl` 可以；`at-sign`、`glyph`、`symbol`、`letter` 和 `<@_@>` 本体一律不进正文。
6. **画风句只在第 1 段出现**：结尾不再补 ≤25 词风格总括；第 7 段只写光与完成度。

## 从卡里取的三个值

| 卡里有 | 就照它写 | 卡里没有 |
| --- | --- | --- |
| Camera 段（焦距 / 光圈 / 景深） | 直接用它（成功版 1573 的 `50mm at f/2.8` 就是这么来的） | 50mm、f/2.8、medium depth of field |
| 介质词（分层平涂 / 线描 / 体积 / 哑光） | 第 1、4、5、6 段各用一次，按部位分配 | 只写 `2.5D anime illustration`，不编质感 |
| 固定姿势（角色卡末尾常写） | 第 3 段照写；用户这一轮点名了姿势才改 | 按用户要求或场景定，不自己编 |

## 和现有正文的冲突点（审核时重点看这几条）

1. 现在正文章节顺序是 `CAMERA AND FRAME` → `IDENTITY TRANSFER` → `KAOMOJI` → 输出纪律，模板要把"七段 = 输出结构"写进 `Length and Priority` 那一段所在的位置。
2. 现在要求"结尾一句 ≤25 词风格总括"，模板要求风格句在最前面、结尾不再总括。
3. 现在允许"用户点名机位就当判据"，模板改成"数字锚点无论如何都要写"——两者不冲突，但要写明优先级。
4. 现在的长度是"按条目累加、750 词上限"，模板改成"600–850，脸 ≤260、场景 ≥120"，是区间不是累加。

## 验收

同一组输入（画风卡 + 角色卡 + 一句需求），跑三档各一张：
- 中景档：头高是否落在 1/9–1/7、是否站直、场景是否有 3 个以上锚点；
- 远景档：人物是否退到 1/10 之后、脸是否只读轮廓；
- 近景档：眼睛几何是否成立（环 / 螺旋），是否没有字符。
