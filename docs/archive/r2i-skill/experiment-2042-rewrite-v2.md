# 实验二：按成功版 1573 的写法重写花园那张

成功版 `prompt 1573`（11-10 教室那张，1280×848）的结构，逐段拆开是这样的：

| 段 | 词数 | 干了什么 |
| --- | --- | --- |
| 1 | 49 | 画风一句话 + 镜头参数（`3:2 landscape, 50mm lens at f/2.8, medium depth of field`） |
| 2 | 135 | 场景总述 + 定量锚点：`The classroom fills the frame and she sits left of centre, her shoulders spanning about a tenth of the frame width, her chair legs and the underside of her desk both visible above the floor edge`，再接天花线 / 地板 / 窗 / 黑板 / 挂钟 / 海报，每件都带方位 |
| 3 | 28 | 姿势与动作（正对课桌、前倾、笔尖接触纸面） |
| 4–8 | 406 | 脸 → 刘海 → 视线 → 手与笔 → 头发渲染，按"这个距离看得见什么"来写 |
| 9–10 | 176 | 后排同学与制服，材料统一 |
| 11 | 47 | 光与氛围收尾 |

三条和现在正文不一样的地方：

1. **画风句在最前面，不是最后一句 25 词总括**；
2. **场景段紧跟画风句**，人物在场景之后出场；
3. **人和画幅的比例先写死**（肩宽占几成、头顶离上缘多少、椅腿在底边之上），脸再按这个距离写细节。

照这个骨架改写花园那张（画幅 3:4 竖，全身，人再往后退一档、站直）：

```text
A 2.5D anime illustration built from layered flat colour with hand-painted gradients rather than cel steps: volume reads through painted mass while every edge stays hand-drawn, a thin warm-gray contour line running the silhouette and the inner creases and thinning out where light lands. Matte throughout, no gloss on skin, cloth or hair. 3:4 portrait, 50mm lens at f/2.8, medium depth of field.

The garden fills the frame and she stands a step back on the path, a little right of centre, framed from the crown of her head to the gravel under her shoes, her head about a ninth of the frame height and her shoulders about a sixth of the frame width, clear gravel running between her shoes and the bottom edge. A wooden pergola crosses the upper left, its beam carrying climbing roses, and the pale gravel path sweeps from the bottom edge back under it. A clipped hedge closes the far end on the right beneath one dark tree canopy, borders of pale pink roses and lavender spikes run down both sides of the path, and the sky above the hedge is a pale warm haze.

She stands upright a step back from the lens, her weight even on both feet, her spine straight, her shoulders level and open, her chin level, her arms hanging relaxed at her sides with the elbows a little away from her body and her hands half-curled, her face turned straight to the lens in a dizzy, wide-eyed alarm.

Her face at this distance is a flat 2D plane of cool pale ivory inside the otherwise volumised image, modelled by the thin warm-gray line along her jaw and her nose bridge, with a soft low-saturation blush on each cheek and a faint tinted shadow under the chin. Each eye is a large almond whose iris is drawn as flat concentric rings, the inner stroke spiralling inward to a curl at the centre, all of it matte amber-gold, deepening to dark umber at the top and clearing to pale honey below, one small hard catchlight on the outer ring and a crisp dark lash line above. Her brows are thin and ash-brown, set low and lifted at their inner ends, and her mouth is closed to one level line with the cupid's bow cut in, a cool rose-grey, neither corner lifted. One small round mole sits just outside the outer corner of her left eye.

Her hair is a short bob to just below the jaw, shortest at the nape, every end flicked outward in one continuous line from behind one ear to the other, close to the skull at the crown, parted three-quarters to her left with the fringe sweeping across the forehead to stop level with her right brow. It is a near-black dark blue taking cool slate highlights and never warming into brown: dense clumps layered over one another, fine strands only at the silhouette and the tips, broad painterly highlight bands following each lock, cool shadow in the under-layers.

Her clothes are layered flat planes with painted thickness: an ivory cotton shirt with the pointed collar open at the throat and the cuffs turned back once; a charcoal sleeveless wool waistcoat cut close to the waist with four matte brass buttons in one row; a narrow deep olive satin ribbon knotted at the collar, its ends falling to mid-chest; a knee-length narrow A-line skirt in a fine dark olive check, its hem just below the knee. Deep folds carry soft self-shadow and a narrow occlusion line in the deepest creases, and only the silver hoop at her right ear, the square plate at her throat and the leather cord at her wrist carry a sharp specular.

The low sun sits off to the right, raking across her cheek, her shoulder and the lit panel of the waistcoat while the gravel and the hedge fall into cool shadow; her shadow and the pergola's run across the path toward the lower left. Mild bloom on the brightest band, one thin haze layer, dust suspended in the light, depth carried by softening detail with distance rather than by a hard lens blur.
```

和上一个实验版（726 词那版）的差别：画风句从最后挪到最前；场景段从第七段挪到第二段；人物比例从"头高五分之一、裁到膝上"改成"全身、头高九分之一、肩宽六分之一、鞋与底边之间留出砾石"；姿势写死成"退后一步、站直、双肩打开"；脸按这个距离写，颜文字仍是同心环 + 向内收的螺旋，不出现 `@`。

已知代价：全身构图下眼睛只有十几像素，环能看出是环，"向内收的螺旋"基本看不清；要看清就得回到半身，两者不能同时要。

上一张会弯腰前倾，是两头挤出来的：脸写得比场景重（562 词对 108 词），又写了"square to the lens"却没写重心和脊柱，模型就把人往镜头推。这一版把"退后一步、脊柱直、双肩平开、下巴平"写在姿势段里，同时把人物缩小到九分之一，前后都松开了。
