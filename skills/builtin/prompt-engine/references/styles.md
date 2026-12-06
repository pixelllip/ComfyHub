# 12 套画风配方

从 `../SKILL.md` §3 展开。每套都是一组**可执行条款**：介质与笔触、上色与明暗、色板与光、分部位材质、收尾。写的时候按这个顺序落，不写"电影感 / 高级感"这类形容词。

**同族里换形容词，画面不会换族。** 线材、填充画法、色板任一换掉，一眼就是另一套画面。

## 六个介质族

| 族 | 一句话判据 | 英文主句 |
| --- | --- | --- |
| 赛璐璐 | 阴影能数出 2–4 档，边缘硬，线稿闭合 | `cel shading with discrete tonal steps and clean closed lineart` |
| 半厚涂 | 色阶仍可读但边缘柔化，线稿部分溶解 | `softly modelled forms, lineart breaking where light strikes` |
| 真厚涂 | 连续渐变数不清档，线稿被颜色吃掉 | `continuous airbrushed gradients with no countable tone steps` |
| 2.5D 混合 | 脸是 2D 动画，身体有 3D 体积，头发成片 | `a 2D face on a 3D body, hair built from broad glossy plates` |
| 3D 渲染 | 次表面、布料厚度、接触阴影齐全 | `rendered 3D forms with subsurface skin and cloth thickness` |
| 平面印刷 / 传统媒介 | 网点、丝网叠色、纸纹、水痕 | `screen-printed ink on paper with visible halftone dots` |

## 12 套配方

| # | 配方 | 族 | 线 | 上色与明暗 | 色板与光 | 收尾 |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | 九十年代赛璐璐 | 赛璐璐 | `thin dark-grey closed contours` | 两档硬阴影 | `warm cream field, one red accent, flat frontal light` | `faint film grain` |
| 2 | 现代赛璐璐 | 赛璐璐 | `clean even lineart of medium weight` | 三档，暗部偏蓝紫 | `cool blue-grey, small warm accents, shadows lifted off black` | `creamy bokeh on the background only` |
| 3 | 高调空气刷 | 半厚涂 | `no lineart, forms by colour masses` | 连续渐变 | `pale ivory field, one vermilion accent, soft daylight from above` | `everything fading into one pale tone` |
| 4 | 物理 2.5D | 2.5D 混合 | 脸有线，身体无线 | 脸平涂，身体次表面 + 布料厚度 | `低彩度主色 + 一个暖强调，单侧边缘光` | `adult proportions, seven and a half heads tall` |
| 5 | 水彩淡洗 | 传统媒介 | `pencil underdrawing with a soft broken contour` | 透明叠色、积边 | `indigo, ochre and warm grey; shadows kept warm` | `cold-press paper grain` |
| 6 | 粗墨 | 传统媒介 | `thick rough black ink contours with dry-brush breaks` | 平涂 + 一处实黑 | `bone white, ink black, one cinnabar seal` | `paper texture visible in the large empties` |
| 7 | 复古 OVA | 赛璐璐 | `slightly thick, uneven hand-inked contours` | 两档，暗部褐 | `muted green, dusty rose, ochre; single hard key light` | `soft vignette at the corners` |
| 8 | 卡通 3D | 3D 渲染 | 无 | 大块明暗，塑料感 | `saturated primaries, studio three-point light` | `clean antialiased edges, no grain` |
| 9 | 平面海报 | 平面印刷 | 无，靠色块边界 | 平涂双色 | `two inks plus paper white, high-key` | `halftone dot pattern on the midtones` |
| 10 | 水墨 / 墨染 | 传统媒介 | `wet ink edges thinning to dry brush` | 墨分五色 | `paper white, ink gradients, one seal red` | `large empty field lower left` |
| 11 | 铅笔素描 | 传统媒介 | `graphite hatching with visible stroke direction` | 明度靠排线 | `single grey, one warm paper tone` | `erased highlights at the edges` |
| 12 | 像素 / 复古游戏 | 平面印刷 | 无，硬边像素块 | 4–6 色阶梯 | `fixed 16-colour ramp, one high-saturation accent` | `no antialiasing, crisp pixel grid` |

## 2.5D 的三段式（不是给整张图一个"2.5D"）

```text
脸：2D 动画画法（五官、虹膜、睫毛、腮红都写清）
身体：3D 体积（次表面、布料厚度、褶皱自阴影、接触阴影）
头发：2.5D（成束发片 + 宽高光带 + 轮廓处少量细发丝）
比例：adult proportions, seven and a half heads tall
```

漏了补五官（非赛璐璐介质）或漏了锁比例（2.5D），前者得到空白色块，后者折中成 chibi。

## 线与上色分两条轨道

```text
line: thick rough black ink contours with dry-brush breaks
fill: two-tone soft airbrush, shadows tinted violet and lifted off black,
      palette of slate blue, bone white and one vermilion accent
```

LoRA 也按两条轨道判：只借线稿 → 保留 LoRA、上色段自己写，强度 0.6–0.8；锁整套介质 → 提示词里写另一种介质会出半张，降到 0–0.4 或不混写。
