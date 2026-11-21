# 实验：按画风卡格式重写 2042（颜文字 <@_@> 改成圈圈眼几何）

原始输入（2026-11-21 15:06，conv 8b3900e6）：画风卡「琥珀灰蓝 · 哑光细线 2.5D」+ 角色卡「御崎澪」+ 用户一句「花园场景，<@_@>的表情。（眼睛类似@的形状）」。

原提示词的两个毛病：

1. 结构失衡：1350 词，脸 562 + 头发 210 + 衣物 359，场景只有 108；脸和头发把镜头拽成胸像。
2. 颜文字处理错：正文写了 `drawn as two at-signs`、`the shape of the at-sign`，`<@_@>` 还留在句子里 —— 模型把 `@` 当成字符画，眼睛成了印刷体字母。

改写版（726 词，分节顺序照那张卡：总述 → 色彩与光 → 姿态与取景 → 脸 → 头发 → 衣物 → 场景 → 收尾；颜文字只留几何，不留符号）：

```text
A 2.5D anime illustration in a 3:4 portrait frame cut a hand's span above the knee, her head about a fifth of the frame height, the figure a little right of centre so gravel path and garden stay visible beneath her: forms built from layered flat colour with hand-painted gradients rather than cel steps, volume read through painted mass while every edge stays hand-drawn. A thin warm-gray contour line runs the silhouette and the inner creases — jaw, nose bridge, lid edge, collar rim, sleeve folds — thinning out where light lands. Matte throughout, no gloss on skin, cloth or hair.

Colour stays low-chroma: a grey-blue field cut by warm amber sunset light from the right and one or two darker accents, mid-values dusty, darks lifted off black and hue-shifted cool. One low sun rakes across her cheek, her shoulder and the lit panel of the waistcoat, cool ambient fill on the shadow side, shadows painted as soft-edged shapes that harden where two surfaces meet.

She stands square to the lens on the pale gravel, weight on her left leg, one shoulder a touch lower, arms loose and hands half-curled, her face turned straight to the viewer in a dizzy, wide-eyed alarm.

Her face is one flat 2D plane inside the volumised image: cool pale ivory where the thin line does the modelling, a soft low-saturation blush on each cheek, a faint tinted shadow under the chin, no sculpted cheekbones and no pores. Her eyes carry the expression — each iris drawn as flat concentric rings, a thin outer band enclosing a second band whose inner stroke spirals inward to a tight curl at the centre, every band matte and the same saturated amber-gold, deepening to dark umber at the top and clearing to pale honey below, one small hard catchlight on the outer band, a crisp dark lash line above with one short flick at the outer corner and short scattered lashes below; the rings are the iris itself, drawn with the contour line that draws the lid. Lids pulled wide and held clear of the top ring, brows thin and ash-brown set low and lifted at the inner ends, nose straight with a low bridge, mouth closed to one level line with the cupid's bow cut in, a cool rose-grey, neither corner lifted. One small round mole sits just outside the outer corner of her left eye; the other side stays clean.

Her hair is a short bob to just below the jaw, shortest at the nape, every end flicked outward in one continuous line from behind one ear to the other, close to the skull at the crown, parted three-quarters to her left with the fringe sweeping across the forehead to stop level with her right brow. Near-black dark blue taking cool slate highlights and never warming into brown: intermediate 2.5D, dense clumps layered over one another, fine strands only at the silhouette and tips, broad painterly highlight bands following each lock.

Her clothes are layered flat planes with painted thickness: an ivory cotton shirt, long-sleeved, pointed collar open at the throat, cuffs turned back once; a charcoal sleeveless wool waistcoat cut close and ending just below the waistline, four matte brass buttons in one row; a narrow deep olive satin ribbon knotted at the collar, both ends falling to mid-chest; a knee-length narrow A-line skirt in a fine dark olive check. Matte cotton and linen, deep folds with soft self-shadow and a narrow occlusion line in the deepest creases, gradients running down the lit panels. Only the silver hoop on her right ear, the square plate at her throat and the leather cord at her wrist carry a sharp specular.

The garden runs behind and beneath her: a pale gravel path from the bottom edge back under a wooden pergola at the upper left, climbing roses along the pergola beam, borders of pale pink roses and lavender spikes at both sides, a clipped hedge closing the far end, one dark tree canopy at the upper right, the sky a pale warm haze. The low sun throws her shadow and the pergola's shadow across the gravel toward the lower left.

Finish: mild bloom on the brightest band, one thin haze layer, dust in the light, depth carried by softening detail with distance rather than a hard lens blur. Restrained, quiet, a little nostalgic.
```

改动对照：

| | 原 2042 | 改写版 |
| --- | --- | --- |
| 词数 | 1350 | 726 |
| 脸 / 头发 / 衣物 / 场景 | 562 / 210 / 359 / 108 | 202 / 91 / 119 / 79（另有取景 101、光 64、姿态 37、收尾 33） |
| 取景 | 只写 cut across legs + 腰高机位，没有人物占高 | 3:4 + 裁到膝上一掌 + 头高约占五分之一 + 人物略偏右 |
| 颜文字 | `drawn as two at-signs`，`<@_@>` 还在正文 | 同心环 + 向内收的螺旋，不提字符、不留 `<@_@>` |
| 结构 | 一大段 | 照卡的分节：总述 → 色彩与光 → 姿态 → 脸 → 头发 → 衣物 → 场景 → 收尾 |

## 用之前注意

- 角色卡里写死的站姿（`weight on her left leg, one shoulder lower, arms loose`）我照着写了；要别的姿势得在需求里点名，或改卡。
- 跑的时候如果挂了 tanihara 那条 LoRA，成功版里带过触发词 `@tanihara natsuki`，这一版没加，需要的话放最前面一行。
