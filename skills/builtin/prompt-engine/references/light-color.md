# 光、色、明度、边缘：四个"审美条款"的实测效力

结论先说：**这四样里，色板最灵，光次之，明度再次，边缘最不灵。** 一句话条款只能微调，
不能把一张构图平庸的图救成好图。

## 一、明度：先分三档，再谈细节

分析时先把明度归成三档：**亮部 / 中间调 / 暗部**。好看的前提不是"层次多"，是**主体占住最有辨识度的局部对比**。

| 画风族 | 明暗档位 | 写法 |
| --- | --- | --- |
| 赛璐璐 2D | 2 档（亮 + 一档硬阴影） | `two-tone shading with a single hard shadow edge` |
| 现代动画 | 2 档 + 窄边缘光 | `cel shading in two soft steps plus a narrow rim` |
| 厚涂 / 2.5D | 3–4 档连续过渡 | `forms modelled by airbrushed gradients, shadows lifted off black` |
| 水彩 / 水墨 | 2–3 档，靠留白 | `two pale washes, bare paper as the highlight` |

条款（实测弱–中）：

```text
The frame holds three values — the pale [亮场], the mid-grey [中场], and her dark [暗物]; the strongest local contrast sits on her eyes and cheek, and no background area forms an equally strong second focal mass.
```

判据：眯眼只剩明度块时，主体应占住最有辨识度的局部对比，背景不应出现同等级的大块第二焦点。窗户等光源可以比脸更亮；不要为了追求"全图最亮的必须是脸"而抹掉环境光。到处都是中间灰、脸部也没有局部明暗差 = 没有主对比。

## 二、色板：最有效的审美开关

三条就够：**主色 + 辅色 + 一个强调色**；阴影统一偏向一个色相；暗部不要压到纯黑。

```text
The palette is three colours: [主色], [辅色], and one small [强调色] accent at [位置]; every shadow shifts toward [阴影色相] and stays lifted off black.
```

实测：加这一句以后色板肉眼可见地收窄，朱红围巾成为唯一的暖点，画面从"彩色照片"变成"有配色"。

配套规则：

- **皮肤是画面里最暖的一档**，背景再冷也要给脸留一点暖，否则人像会像贴上去的。
- **阴影不要用"更深的固有色"**：写"阴影偏紫 / 偏蓝绿"，比写"暗红色"有效。
- **强调色只设一个色彩家族，可以小面积呼应**：丝带、耳坠与几朵小花可以共享紫色；避免的是同强度、同面积的大色块形成第二焦点，不是禁止颜色重复。
- **色板会吃固有色**：写"两色 / 三色"时，肤色、包、鞋都被拉进色板；要保留就点名，例如
  `her skin keeps its own warm tone`。
- **色板默认管整张图**：只压背景就写 `the background is reduced to two colours, she keeps her own palette`。
- 赛璐璐族可以用纯黑；厚涂族暗部要"离黑"（`lifted off black`），否则脏。

## 三、光：一个主光源，一条可见的因果链

```text
One [冷/暖] light from the [方向]; it passes through / is blocked by [物件], lands on [部位] as [亮斑形状], and leaves [暗部] filled with [环境补光色].
```

实测：投影方向与暗面颜色会跟着变，脸的光也统一；比"电影感光线"有效得多。**不要停在"一个光源 + 一个方向 + 一个投影"**：那只是布光清单。要保留 1999 这类局部光影，必须继续写清"穿过什么、落在哪里、亮斑什么形状、向哪里衰减"。

```text
The sunlight enters from the upper right through the lace brim, printing crisp small openings across her cheek, dense at the brow and thinning toward the jaw; the shadow side keeps a soft rose-to-violet transition.
```

丰富环境可以共享这同一个主光源：叶片透光、玻璃反光、金属亮边都应指向它。弱暖壁灯这类实际光源可以存在，但只给低强度、局部作用，不能另起一套主光方向。

四种常用布光（选一种）：

| 布光 | 效果 | 关键句 |
| --- | --- | --- |
| 侧逆光 | 轮廓、空气感 | `a low sun behind her left shoulder, a rim along the hair and jaw` |
| 窗光 | 安静、日常 | `soft window light from the left, the shadow side filled with cool grey` |
| 顶光 | 压抑、戏剧 | `one hard light from above, the eyes in shadow` |
| 霓虹双色 | 城市、夜 | `cyan from the left, magenta from the right, wet ground carrying both` |

三条纪律：

1. **一个主光源。** 写两个同等级、不同方向的主光，脸容易变平；实际存在的小壁灯可以保留为低强度局部补光，但不能另起主光方向。
2. **投影是接触证据。** 没有投影，人就浮在背景上；至少写"脚下一条短投影"。
3. **逆光要压脸。** 想保脸就会得到正面光；要剪影就把脸写成"看不清的形状"（见 `compositions.md` 第 7 条）。

## 四、边缘：分级最难，但不是没用

```text
Focus sits on her eyes; edges soften outward from her face, the [前景物] loses its edge entirely, and the [远景] dissolves into a single pale tone.
```

实测：**最弱的一条**。模型会给背景加虚化，但前景该丢的边往往还在；它更听"失焦 / 溶解"这种**画面结果**词，不太听"边缘分级"这种绘画词，也不听 mm / f 值（实测无效）。

实用替代：

- 想要前景虚：写 `an out-of-focus [物] fills the near left fifth as a soft band`（实测有效）。
- 想要脸实背景虚：写 `the background melted into one pale grey tone, every far shape reading as one quiet plane`。
- 想要"丢边"的水彩感：换介质（水彩/水墨），比写边缘词有效。

## 五、四条的效力排序（同底稿同种子的 A/B）

| 条款 | 肉眼变化 | 建议 |
| --- | --- | --- |
| 色板三色 + 强调色 | **大** | 每张都写 |
| 主光源 + 穿透 / 遮挡 + 落点 + 亮斑形状 + 环境补光 | 中–大 | 每张都写；近景人像尤其要保留局部光影机制 |
| 三档明度 + 主体最强对比 | 小–中 | 画面发灰时写 |
| 边缘分级 | 小 | 用画面结果词或换介质替代 |

## 五之二、细节预算：焦点靠对比组织，不靠清空背景

背景的信息量不必与主体复杂度成反比。先选画面目标，再分配细节：

- **保留能产生画面的细节，删掉只增加名词的细节。** 身份细节、光影机制、空间与材质三类都要有；不要为了简短把空间与材质一律删成剪影。
- **焦点看局部对比与面积，不看全图极值排名。** 窗户可以比脸亮；背景只要不形成同等级的大块第二焦点，就可以有可读细节。
- **层次是"遮挡 + 光路 + 清晰度分区"，不是越远越糊。** 三层景每层都可以有可读细节，关键是相邻物体分得开前后、细节强度有分区。
- **近景人像保真另算一条契约。** 五官结构、局部受光、发丝与服装材质要分别写；背景简化不能替代这四项，远景的"脸降级"也不能反向套用。

## 六、和画风的关系

- 赛璐璐族：色板与硬阴影决定一切，别写"柔和过渡"。
- 厚涂 / 2.5D：明度档位与边缘过渡决定质感，色板反而要收。
- 水彩 / 水墨：留白就是明度，纸纹就是边缘，写太多光色会把介质压掉。

## 七、近景人像与扩图：分开验收

近景人像至少保留四组信息：**五官结构、局部受光、发丝、服装材质**。背景简化不能替代这些句子；远景的"脸是浅色形状"也不能反向套用。

扩图优先保留原图像素，只生成新增区域；需要重画时，把脸与关键光影交给局部 i2i / inpaint，不做整图翻新。验收分四项：原图区域有没有被改、人物是否完整入镜、新区域是否延续主光方向、脸与局部光影是否仍在。2002 的提示词要求全身与上下留边，成片却仍是膝上取景，说明构图文字和扩图结果必须分别验收，不能看到提示词写了就算完成。

一句话：**先定画风族，再按族的规则写光色；不要用厚涂的光去要求赛璐璐。**
