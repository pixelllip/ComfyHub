# 12 种构图配方

从 `../SKILL.md` §2 展开。一种构图只选一种；**裁切边界**每次都要写（`head to toe` / `framed from the waist up` / `head and shoulders`），三层景每层至少一件。

**不写的东西**：镜头 mm、光圈 f/x（同 seed 实测机位、透视、景深全不变）、拍摄距离的米数（`four metres away`）、头高与肩宽的百分比（`her head one eighth of the frame height`）。后两类实测都不动裁切；只写头高百分比的那一版比什么都不写还近。下面的关键句已经把这几类词全部换掉。

判据统一是这一条：**删掉这组描述，画面应该变空、人物应该变大。** 没这个反应，写的是形容词，不是构图。

| # | 构图 | 一句话配方 | 关键句（英文，可直接落进提示词） | 常见翻车 |
| --- | --- | --- | --- | --- |
| 1 | 中轴对称 | 主体落在画面中轴上，背景向一个消失点收 | `she stands on the centre axis, the full figure head to toe inside the frame; the colonnade on both sides converges behind her head` | 对称与三分叠写，模型取平均成正面半身 |
| 2 | 三分偏移 | 主体压在一条三分线上，另一侧留空给人看 | `she stands on the right third line, her body turned three-quarters toward the open left side` | 只写"偏右"，模型放回中间 |
| 3 | 低机位 | 镜头低于腰，压缩地面、抬高主体 | `from below, tilted slightly up; the ground is compressed to a thin strip behind her and the columns rise past the top edge` | 只写 `low angle`，地面没有任何变化 |
| 4 | 高机位 | 镜头高于头顶，把地面铺开成图案 | `from above, looking down; the tiled floor fills the lower two thirds as a wide grid and the crown of her head is nearest the lens` | 高机位又写平视，人物被压扁 |
| 5 | 框中框 | 近处一个实框把中景圈住 | `a dark doorway frames her from the near left, its edge cutting the left fifth of the frame` | 框变成压在脸上的前景物 |
| 6 | 前景遮挡 | 一大块失焦前景压在画面一角 | `an out-of-focus iron column fills the near left fifth` | 前景挡住脸或主体轮廓 |
| 7 | 逆光剪影 | 主光从主体背后进来，主体压成暗形 | `one hard backlight from the upper right edge; her figure reads as a dark silhouette with a rim of light` | 剪影档仍写近景五官细节，脸被拉大 |
| 8 | 负空间 | 主体小而偏，大面积空场由一件有走势的景物撑住 | `she is a small figure in the lower left third; two steel rails run from the lower left corner deep into the distance and the frame around her stays empty` | 空场没有走势物，漂成风景画 |
| 9 | 对角线 | 主体沿画面对角线排布 | `her body runs along the diagonal from the lower left to the upper right` | 只写 `diagonal`，方向反了 |
| 10 | 引导线 | 场景线条把视线汇到主体 | `the platform edge and the rows of seating converge on her shoulder` | 引线汇到空处，焦点落空 |
| 11 | 三角群像 | 三人或三件物构成三角站位 | `three figures form a triangle, the tall one at the apex on the left, the other two lower and right` | 三角摊平成一排 |
| 12 | 极近特写 | 只给一个器官焦点，切在眉与下巴之间 | `extreme close-up, tightly framed from just above her eyebrows to her chin; focus sits on the eyes only` | 极近特写仍写全身服装清单 |

## 写满时的检查

- **裁切边界写了**：全身 `head to toe, both feet fully visible, contained within the frame`；七分身 `framed from the top of her head to mid-thigh`；半身 `framed from the waist up`；头像 `head and shoulders`。
- 景别名（`full-body shot`）只作引导，**必须配边界句**——单独写 `full-body shot` 仍然出半身。
- 全文没有米数、没有头高 / 肩宽百分比。
- **头身数照写**：`her whole figure about seven and a half heads tall`。它管身体比例，不写时模型会把身体拉长去凑画框。
- 三层景各一件，写方位与前后关系，不写坐标百分比。

## 什么时候这些配方不够用

构图能被引导到原型，锁不住精确坐标。要可复现的精确构图，走工作流侧（ControlNet / OpenPose / Depth / i2i），见 SKILL §2.5 第三层。
