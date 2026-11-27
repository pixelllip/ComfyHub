# 12 种构图配方

从 `../SKILL.md` §2 展开。一种构图只选一种；四个数字（机位高度 + 距离 + 俯仰、主体位置、主体多大、画框切点）每次都要写，三层景每层至少一件。

镜头 mm 与光圈 f/x 不写进提示词（同 seed 实测换 mm / f 后机位、透视、景深全不变，见 SKILL §2 的实测注）。

判据统一是这一条：**删掉这组描述，画面应该变空、机位应该变近。** 没这个反应，写的是形容词，不是构图。

| # | 构图 | 一句话配方 | 关键句（英文，可直接落进提示词） | 常见翻车 |
| --- | --- | --- | --- | --- |
| 1 | 中轴对称 | 机位落在主体中轴上，背景向一个消失点收 | `the camera sits on her centre axis at 1.5 m, level, four metres away; the colonnade on both sides converges behind her head` | 对称与三分叠写，模型取平均成正面半身 |
| 2 | 三分偏移 | 主体压在一条三分线上，另一侧留空给人看 | `she stands on the right third line, her body turned three-quarters toward the open left side` | 只写"偏右"，模型放回中间 |
| 3 | 低机位 | 机位低于腰，压缩地面、抬高主体 | `the camera sits at knee height, two and a half metres away, tilted slightly up` | 只写 `low angle`，机位高度没变 |
| 4 | 高机位 | 机位高于头顶，把地面铺开成图案 | `the camera sits above her head, five metres away, tilted down so the tiled floor fills the lower two thirds` | 高机位又写平视，人物被压扁 |
| 5 | 框中框 | 近处一个实框把中景圈住 | `a dark doorway frames her from the near left, its edge cutting the left fifth of the frame` | 框变成压在脸上的前景物 |
| 6 | 前景遮挡 | 一大块失焦前景压在画面一角 | `an out-of-focus iron column fills the near left fifth` | 前景挡住脸或主体轮廓 |
| 7 | 逆光剪影 | 主光从主体背后进来，主体压成暗形 | `one hard backlight from the upper right edge; her figure reads as a dark silhouette with a rim of light` | 剪影档仍写近景五官细节，脸被拉大 |
| 8 | 负空间 | 主体小而偏，大面积空场由一件有走势的景物撑住 | `she sits small in the lower left third; two steel rails run from the lower left corner deep into the distance` | 空场没有走势物，漂成风景画 |
| 9 | 对角线 | 主体沿画面对角线排布 | `her body runs along the diagonal from the lower left to the upper right` | 只写 `diagonal`，方向反了 |
| 10 | 引导线 | 场景线条把视线汇到主体 | `the platform edge and the rows of seating converge on her shoulder` | 引线汇到空处，焦点落空 |
| 11 | 三角群像 | 三人或三件物构成三角站位 | `three figures form a triangle, the tall one at the apex on the left, the other two lower and right` | 三角摊平成一排 |
| 12 | 极近特写 | 只给一个器官焦点，切在眉与下巴之间 | `the frame is cut from just above her eyebrows to her chin; focus sits on the eyes only` | 极近特写仍写全身服装清单 |

## 写满四条时的检查

- 机位那一组**必须带距离**：只写高度与俯仰时，头高只是档位，裁切只能靠猜。
- 画框切点写"切在哪"：`the frame is cut across both thighs`，不写"半身""胸像"。
- 头高与头身数同句绑定：`her head about one tenth of the frame height, her full figure about seven and a half heads tall`。
- 三层景各一件，写方位与前后关系，不写坐标百分比。

## 什么时候这些配方不够用

构图能被引导到原型，锁不住精确坐标。要可复现的精确构图，走工作流侧（ControlNet / OpenPose / Depth / i2i），见 SKILL §2.5 第三层。
