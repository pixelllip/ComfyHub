# 光、色、明度、边缘：四个"审美条款"的实测效力

结论先说：**这四样里，色板最灵，光次之，明度再次，边缘最不灵。** 一句话条款只能微调，
不能把一张构图平庸的图救成好图。

## 一、明度：先分三档，再谈细节

任何一张图都只有三档：**亮部 / 中间调 / 暗部**。好看的前提不是"层次多"，是**主体占住最强的那一组对比**。

| 画风族 | 明暗档位 | 写法 |
| --- | --- | --- |
| 赛璐璐 2D | 2 档（亮 + 一档硬阴影） | `two-tone shading with a single hard shadow edge` |
| 现代动画 | 2 档 + 窄边缘光 | `cel shading in two soft steps plus a narrow rim` |
| 厚涂 / 2.5D | 3–4 档连续过渡 | `forms modelled by airbrushed gradients, shadows lifted off black` |
| 水彩 / 水墨 | 2–3 档，靠留白 | `two pale washes, bare paper as the highlight` |

条款（实测弱–中）：

```text
The frame holds three values — the pale [亮场], the mid-grey [中场], and her dark [暗物]; her face is the brightest and sharpest note, and every other area stays inside one quiet mid value.
```

判据：眯眼只剩明度块时，画面应该是"一大块安静 + 一小块最亮/最黑"。到处都是中间灰 = 没有主对比。

## 二、色板：最有效的审美开关

三条就够：**主色 + 辅色 + 一个强调色**；阴影统一偏向一个色相；暗部不要压到纯黑。

```text
The palette is three colours: [主色], [辅色], and one small [强调色] accent at [位置]; every shadow shifts toward [阴影色相] and stays lifted off black.
```

实测：加这一句以后色板肉眼可见地收窄，朱红围巾成为唯一的暖点，画面从"彩色照片"变成"有配色"。

配套规则：

- **皮肤是画面里最暖的一档**，背景再冷也要给脸留一点暖，否则人像会像贴上去的。
- **阴影不要用"更深的固有色"**：写"阴影偏紫 / 偏蓝绿"，比写"暗红色"有效。
- **强调色只给一处**：两处以上就是两个焦点，记忆点消失。
- **色板会吃固有色**：写"两色 / 三色"时，肤色、包、鞋都被拉进色板；要保留就点名，例如
  `her skin keeps its own warm tone`。
- **色板默认管整张图**：只压背景就写 `the background is reduced to two colours, she keeps her own palette`。
- 赛璐璐族可以用纯黑；厚涂族暗部要"离黑"（`lifted off black`），否则脏。

## 三、光：一个光源，一个方向，一个投影

```text
One [冷/暖] light from the [方向]; a single [软/硬] shadow runs to the [反方向]; [补光色] ambient fill on the shadow side.
```

实测：投影方向与暗面颜色会跟着变，脸的光也统一；比"电影感光线"有效得多。

四种常用布光（选一种）：

| 布光 | 效果 | 关键句 |
| --- | --- | --- |
| 侧逆光 | 轮廓、空气感 | `a low sun behind her left shoulder, a rim along the hair and jaw` |
| 窗光 | 安静、日常 | `soft window light from the left, the shadow side filled with cool grey` |
| 顶光 | 压抑、戏剧 | `one hard light from above, the eyes in shadow` |
| 霓虹双色 | 城市、夜 | `cyan from the left, magenta from the right, wet ground carrying both` |

三条纪律：

1. **一个光源。** 写两个方向的光，模型会把两个都画，然后脸变成平的。
2. **投影是接触证据。** 没有投影，人就浮在背景上；至少写"脚下一条短投影"。
3. **逆光要压脸。** 想保脸就会得到正面光；要剪影就把脸写成"看不清的形状"（见 `compositions.md` 第 7 条）。

## 四、边缘：分级最难，但不是没用

```text
Focus sits on her eyes; edges soften outward from her face, the [前景物] loses its edge entirely, and the [远景] dissolves into a single pale tone.
```

实测：**最弱的一条**。模型会给背景加虚化，但前景该丢的边往往还在；它更听"景深/失焦"这种镜头词，不太听"边缘分级"这种绘画词。

实用替代：

- 想要前景虚：写 `an out-of-focus [物] fills the near left fifth as a soft band`（实测有效）。
- 想要脸实背景虚：写 `85 mm at f/2.0, the background melted into pale grey`。
- 想要"丢边"的水彩感：换介质（水彩/水墨），比写边缘词有效。

## 五、四条的效力排序（同底稿同种子的 A/B）

| 条款 | 肉眼变化 | 建议 |
| --- | --- | --- |
| 色板三色 + 强调色 | **大** | 每张都写 |
| 单光源 + 投影 + 环境补光 | 中–大 | 每张都写 |
| 三档明度 + 主体最强对比 | 小–中 | 画面发灰时写 |
| 边缘分级 | 小 | 用镜头词或换介质替代 |

## 六、和画风的关系

- 赛璐璐族：色板与硬阴影决定一切，别写"柔和过渡"。
- 厚涂 / 2.5D：明度档位与边缘过渡决定质感，色板反而要收。
- 水彩 / 水墨：留白就是明度，纸纹就是边缘，写太多光色会把介质压掉。

一句话：**先定画风族，再按族的规则写光色；不要用厚涂的光去要求赛璐璐。**
