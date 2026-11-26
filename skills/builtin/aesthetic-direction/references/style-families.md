# 画风：按"介质族"选，不按形容词选

实测里最硬的一条：**同属"anime illustration"的形容词换不掉画面质感，换介质词才换得掉。**
写 "airbrushed / soft / painterly" 仍然出赛璐璐；写 "watercolour on cold-press paper" 或
"sumi-e ink" 才真的换了一套画面。选画风时先选**介质族**，再选技法，最后才是颜色和形容词。

## 一、六个介质族

| 族 | 介质词（写进第一句） | 出来的画面 | 适合 |
| --- | --- | --- | --- |
| **A 赛璐璐 2D** | `TV anime cel` / `anime key frame` | 平涂、硬边、线稿清楚 | 角色、动作、日常 |
| **B 厚涂/绘画 2D** | `painted illustration` / `gouache` / `oil` | 笔触、体积、边缘可丢 | 氛围、情绪、概念图 |
| **C 2.5D 混合** | `2D anime face + 3D body + 2.5D hair` | 二次元脸 + 有体积的身体 | 角色海报、立绘 |
| **D 3D 渲染** | `3D toon-shaded render` / `3D character render` | 真体积、真材质、镜头感 | 2.5D、游戏 CG |
| **E 平面/印刷** | `screenprint poster` / `vector flat` | 硬边色块、网点、套色错位 | 海报、封面、图形 |
| **F 传统媒介** | `watercolour` / `sumi-e ink` / `pencil` | 纸纹、渗化、笔痕 | 文艺、留白、单色 |

## 二、写一套画风的五层（顺序固定）

1. **介质与笔触**：什么纸/什么笔/什么渲染器，线是粗是细、有没有笔痕。
2. **上色与明暗**：平涂几档、有没有渐变、硬边还是柔边、暗部怎么处理。
3. **色板与光**：主色 + 辅色 + 强调色；主光方向、色温、阴影色相、暗部是否离黑。
4. **材质按部位**：脸 / 头发 / 衣物 / 其他物体分开写，同一材质在不同部位不一样要明说。
5. **收尾**：完成度（高调/低调）、颗粒、暗角、景深、边缘处理。

**每一句都要给出一个可执行的视觉决策**。"高质量 / 电影感 / masterpiece" 不算内容，只会加锐化。

## 二点五、线是四个开关，不是形容词

实测：同 seed、同上色，只换线这一句，细暖灰 / 粗墨 / 铅笔三种成立，"无轮廓"部分成立；填充与光几乎不动。写线时从四个开关里各选一个值：

| 开关 | 可选值（直接抄） |
| --- | --- |
| **宽度** | `hairline warm-grey contour` / `semi-thick line work` / `thick rough black ink contours` |
| **工具** | `ink with visible brush pressure` / `pencil with graphite grain` / `clean digital pen` |
| **断连** | `clean closed contour` / `dry-brush breaks at the folds` / `double contour, hand-drawn` |
| **有无** | `no outlines, edges defined by value and colour masses`（做不到绝对无线，见坑） |

判据：换掉其中一句，画面应该只有线在变，填充方式与光位大体不动。若整张配色都跟着换，说明这句话里混进了上色词；
反过来，换线时色相轻微漂移是正常的，别把它当成线没生效。
坑：「无轮廓」仍会在裙褶、睫毛这类高对比处留硬边，模型靠明度差补形；要更彻底的软边得连明度一起压。

## 三、十二套配方（可直接抄，带实测备注）

### 1. 90 年代 TV 赛璐璐

```text
A 1990s TV anime cel: flat opaque fills, two-tone shading with a single hard shadow edge, thick dark-brown ink contours, no gradients and no bloom; a muted retro palette of dusty teal, brick red, cream and charcoal; skin flat with one blush patch, hair a solid mass with a single angular highlight band, cloth folds drawn as hard shapes; faint film grain and a slightly soft, low-contrast scan.
```

实测：平涂与硬边成立，颜色会自己往复古色偏。坑：只写 "90s" 不够，要写"单档硬阴影 + 厚轮廓 + 无渐变"。

### 2. 现代 TV 动画

```text
A 2020s TV anime key frame: thin warm-grey line work with the line weight dropping on lit edges, cel shading in two soft steps plus a narrow rim, a saturated but low-chroma palette of slate blue, warm sand and off-white; eyes built in layered iris rings with two small catchlights, hair in separated ribbon locks with a hard band highlight, fabric with crisp painted folds; clean digital finish, mild bloom, no grain.
```

实测：最"安全"的一套，脸最完整。适合当默认，但不容易出记忆点。

### 3. 高调空气刷 2.5D

```text
A 2.5D anime illustration painted semi-thick: thin warm-grey line work that dissolves where light lands, forms modelled by airbrushed gradients rather than cel steps, a low-chroma blue-grey field cut by small warm accents, shadows hue-shifted violet and lifted off black, tinted ice-white key, clipped-white bloom on hair strands and collar ridges, creamy circular bokeh, faint film grain, a luminous high-key finish.
```

实测：比 1/2 柔、亮、有空气感，但**仍是赛璐璐家族**——它换的是光与色，不是介质。要真正的 2.5D 用第 4 套。

### 4. 物理感 2.5D：2D 脸 + 3D 身体 + 2.5D 头发

这是"2.5D"真正的写法：**分部位给不同的介质词**，不是给整张图一个形容词。

```text
Physically based 2.5D anime rendering: the face is a clean 2D anime illustration with simplified contours, wide-set eyes holding a layered iris and one small catchlight, one soft blush low on each cheek and no sculpted skin; the body and clothing are fully three-dimensional with real volume, subsurface scattering in the skin, cloth thickness, fold self-shadowing and contact shadows; the hair is 2.5D, dense overlapping locks with broad painterly highlight bands and a few fine lifted strands along the silhouette; hard mirror reflections appear only on metal, glass and lacquer; one light source governs all three rendering modes.
```

写 2.5D 时永远按这个顺序：脸（2D）→ 身体（3D）→ 头发（2.5D）→ 材质例外（只有硬表面给镜面反射）→ 统一光。

实测：这一套是**最难**的一套。把脸写成 2D 之后，整张图会滑向 chibi，身体也没有真的 3D 体积；
真正出 3D 体积的是第 7 套 toon 3D（但那一套会把脸丢掉）。所以 2.5D 不要当默认：先按第 3 套出图，
需要更强体积时再叠 3D 系工作流或专用 2.5D LoRA，而不是靠一段文字。

**比例是弱把手**：即使写了 `adult proportions, seven and a half heads tall`，实测仍会出 5–6 头身。
文字能保证的是"2D 的脸 + 分部位的处理逻辑"，不是体积与比例；要成人比例得换工作流或 LoRA。

### 5. 传统水彩

```text
A traditional watercolour illustration on cold-press paper: transparent washes with pooled edges and granulation, pencil underdrawing showing through, lost edges where the wash runs out, no hard cel shadows; a limited palette of indigo, ochre, sap green and warm grey; the face modelled with two pale washes and a dry-brush cheek, hair as broad wet strokes with bare paper kept for highlights, cloth as flat washes with darker seams; deckled paper edge, soft bloom, visible paper tooth.
```

实测：最强的一套，几乎不会被拉回赛璐璐。坑：会把人画大、画居中；构图段要跟着重写。

### 6. 80/90 年代 OVA

```text
A 1980s OVA cel with airbrushed backgrounds: high-contrast saturated colours, deep blue-violet shadows, magenta rim light, hot bloom on every specular, hand-painted gradient sky and glass, crisp ink line on the figure against a soft painted background, star-shaped catchlights in the eyes, visible film grain and a faint chromatic fringe at the edges, a dramatic low-key finish.
```

实测：色温与边缘色差一眼可辨。适合夜景、怀旧、情绪片。

### 7. 卡通渲染 3D

```text
A stylised 3D toon-shaded render: smooth sculpted forms, soft subsurface scattering in the skin, hair as translucent strand cards catching a rim light, cloth with deep folds and a soft sheen, metal with anisotropic highlights; a two-tone toon ramp over the body, ambient occlusion in the folds, a physically plausible key and rim, subtle depth of field.
```

**实测会翻车**：身体与布料很立体，但脸变成没有五官的粉色块。必须补一句：
`Her face stays a drawn anime face: large almond eyes with a layered iris, a small nose and a closed mouth, lashes in short strokes.`
不然不要用这一套。

### 8. 平面海报 / 丝网印

```text
A flat graphic poster print: solid vector shapes, no gradients, four spot colours of ink black, bone white, vermilion and teal, halftone dot shading in the mid-tones, hard clean edges, a slight misregistration of the colour plates, paper grain, a high-contrast silhouette-first design.
```

实测：网点与套色成立，脸同样会丢五官（侧脸只剩轮廓）。补一句：
`The face is drawn in flat ink shapes: a black lash line, two white eye shapes with black pupils, a small red mouth.`
这一套适合做封面、标题图，不适合做表情。

### 9. 水墨

```text
A sumi-e ink illustration: brush strokes with dry-brush texture and wet bleeding, black ink graded by dilution, one vermilion accent, generous unpainted paper, calligraphic line varying from hairline to heavy, forms suggested rather than filled, faint paper fibre and a red seal mark at the lower corner.
```

实测：笔触、飞白、墨滴、印章都出得来；会与写实背景混搭（半张照片半张水墨），想要纯水墨要加 `the whole frame is ink on paper`。

### 10. 霓虹夜景

```text
A neon-noir anime illustration: night, hard cyan and magenta practicals as the only light, wet asphalt carrying long vertical reflections, deep blue-black shadows, high-contrast flat cel fills, one soft bloom around each light, thin white rim lines on wet edges, rain streaks as fine bright dashes, faint chromatic fringing and film grain.
```

实测成立：青/品红双色、透明伞、雨丝、地面长反射一次出片。必写"湿地面 + 反射"两件，否则只是紫色调；要画面里的字就加引号写短语（实测长串仍会糊成乱码）。

### 11. 柔光少女漫（待测）

```text
A soft shojo manga illustration: a pale pastel palette of blush pink, powder blue and cream, thin delicate warm-brown line work, screentone dots in the shadows, large sparkling eyes with star catchlights, hair as fine parallel strands with white gaps, a few floating petals, a dreamy low-contrast finish with faint paper grain.
```

适合：校园、心动、回忆。坑：低对比容易灰，最后补一句"one warm note on the cheeks"。

### 12. 平涂线描（ligne claire，未测）

```text
A ligne claire illustration: one even black contour of constant weight around every form, flat unmixed colour fills, no shading and no gradients, a pale sky and clean white paper, a precise architectural background.
```

适合：干净、插画感、儿童/绘本。人物动作要简单，否则线会打架。

## 四、LoRA 分两条轨道：线稿可以只借，上色另定

把 LoRA 当成"整套方言"（文字只能改光与色）只对**同时锁线和色**的 LoRA 成立。
实测：同一个 LoRA、同一强度不变，只换线的写法，细暖灰 / 粗墨 / 铅笔三种都成立；只换上色段，
"双色"与"线稿内水彩"也能整套换掉，而轮廓没动；关掉 LoRA 粗墨线仍在，变的只是脸型与比例。

所以换风格 LoRA 之前先问一句：**它锁的是线，还是整套介质？**

| 它锁的 | 现象 | 怎么用 |
| --- | --- | --- |
| 只锁线稿 | 保留强度、换掉上色段，线还在，色跟着提示词走 | 当线稿用：0.6–0.8，上色段写全 |
| 锁整套介质 | 写了别的介质就出半张，色不听 | 降到 0–0.4，或干脆不在提示词里写另一种介质 |
| 锁脸与比例 | 线不变，脸型、身材、暗部跟着变 | 做风格实验时关掉；只借线就要接受它的脸 |

三步探针（拿到任何一个风格 LoRA，先跑 3 张再决定）：

1. 用它的原生风格词出一张基准；
2. 保留 LoRA 不变，把上色段整段换成另一套显式色板与填充方式，例如 `The palette is two colours: vermilion and deep teal.`；
3. 线在、色跟着变 → 可以只借它的线稿；色不听 → 它是整套介质 LoRA，按旧规则降强度或换介质词。

写法纪律：

- **线与上色分两句写。** 线那句管宽度 / 工具 / 断连；上色那句管填充方式 / 明暗档数 / 色板 / 暗部色相。混在一句里，模型常只执行其中一半。
- **只借线稿时，上色段必须写全。** 填充方式、明暗档数、色板、暗部色相、哪些部位保留固有色，少一项 LoRA 的配色就从缝里回来。
- **色板会吃固有色。** 写"两色 / 三色"时点名保留处，例如 `her skin keeps its own warm tone`，否则肤色也进色板。
- **只借线仍借脸。** 线是提示词给的，脸型与比例是 LoRA 给的；要连脸都换，把强度降到 0.2–0.4 或换 LoRA。
- **同一文件不要占两槽**，否则实际强度相加。

角色 LoRA 仍按老规则：做风格实验时关掉，做角色图时再开；
触发词只覆盖它训过的那部分，不代表角色设定。

## 五、风格会改构图（必须复核）

同一个构图段，换风格后主体大小会变：水彩与 OVA 把人物画大、画居中；水墨与负空间风格会留更多空。
所以顺序是：**先定构图 → 再定画风 → 回头复核主体大小与留白**；反过来做，风格会把构图吃掉。

### 构图与画风互相干扰补偿表

不同介质族对构图的干扰不同，需要在构图段预先补偿：

| 介质族 / 画风 | 对构图的干扰 | 构图段补偿方法 |
| --- | --- | --- |
| **水彩 / OVA** | 把人画大、画居中，远景变中景 | 头高预写小一档（如要 1/8 写成 1/10）；补 `the wide frame stays wide: the figure remains small` |
| **水墨 / 负空间** | 留更多空，主体更小 | 构图段预先补景层物（前景 + 中景 + 背景各加一件）；或把头高写大半档 |
| **3D 渲染** | 体积感强，主体显大 | 头高预写小半档；补 `the figure occupies only one fifth of the frame width` |
| **平面 / 印刷** | 色块化，空间压缩 | 补 `deep space with three distinct layers`；前景写 `out-of-focus` 防扁平 |
| **厚涂 / 油画** | 笔触覆盖，边缘模糊 | 补 `sharp focus on the face, edges softening outward`；防止主体融进背景 |
| **赛璐璐** | 最稳定，干扰最小 | 无需补偿，按标准四个数字写 |
| **2.5D 混合** | 脸与身体比例可能失调 | 必须锁比例 `adult proportions, seven and a half heads tall`；头高与头身数配对校验 |
| **霓虹夜景** | 高对比，主体突出 | 无需补偿，但注意背景光斑不要抢焦点 |
| **柔光少女漫** | 低对比，主体可能不突出 | 补 `her face is the brightest and sharpest note`；背景压进中间调 |

### 补偿写法示例

**水彩 + 远景**（水彩会把人画大，需要预补偿）：

```text
A traditional watercolour illustration on cold-press paper: transparent washes with pooled edges and granulation...
The camera stands at eye level, 1.55 m, five metres away, 50 mm; she is small in the lower left third, head one tenth of the frame height, the platform edge on the lower third; an out-of-focus iron column fills the near left fifth, a bench sits behind her left shoulder, the glass roof runs overhead.
The wide frame stays wide: the figure remains small, and the empty platform keeps three quarters of the frame.
```

**水墨 + 负空间**（水墨会留更多空，需要补景层物）：

```text
A sumi-e ink illustration: brush strokes with dry-brush texture and wet bleeding...
A negative-space composition: 24 mm, camera at 1.2 m, level; she is small in the lower left corner, head one twelfth of the frame height, and three quarters of the frame is the empty sky above her.
The near left foreground holds a bamboo stalk with visible ink texture; a distant mountain ridge sits behind her right shoulder; the sky contains faint cloud strokes.
```

**3D 渲染 + 中景**（3D 体积感强，主体显大）：

```text
A stylised 3D toon-shaded render: smooth sculpted forms...
The camera stands at eye level, 1.55 m, four metres away, 50 mm; she is on the right third, head one ninth of the frame height, the frame cut across both thighs; the figure occupies only one fifth of the frame width.
```

## 六、长度预算

- 单一介质 + 单一上色：**80–150 词**够（第 1、2、5、9 套都在这个量级）。
- 2.5D 或材质分部位：**150–300 词**，每个部位一句。
- 超过 300 词还没有"脸 / 头发 / 衣物"各一句，说明在堆形容词，不是在定画风。
