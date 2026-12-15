---
name: moss-image
description: 用 MOSS-Image（文生图 / 原生布局控制）写提示词并检查合理性。含官方提示词规则（描述成品、不写指令、逐字引号文字、质量词分模式）、参数档，以及 Layout JSON 的 abs/xyxy 草稿到 abs_centralized/yxyx 编译格式。
whenToUse: 用户提到 MOSS / MOSS-Image / 布局生图 / Layout JSON / 原生排版 / 中文文字渲染，要写或改 MOSS 提示词、判断布局描述是否合理，或问它的步数 / CFG / SLG / 分辨率时。
version: 5
---

# MOSS-Image：提示词、参数与布局

## 0. 边界

MOSS-Image 是**文生图 / 布局引导文生图**模型，**不是图生图或参考图编辑模型**。模型本身不支持 `ref_image`；用户要按参考图改图、换背景保人物时，说清 MOSS 做不了，改用支持图片输入的工作流。实际跑哪份工作流由用户或应用决定，本 skill 不写工作流步骤。

## 1. 提示词怎么写

1. **描述成品，不要写请求**。模型学的是 caption：
   - 对：`A minimalist travel poster with a cream background...`
   - 错：`帮我做一张极简旅行海报`
2. **保留用户说的一切**：主体、数量、动作、关系、媒介、风格、情绪、颜色、排除项；没说的用具体视觉选择补全（场景、构图、视角、光线、材质、色板、媒介）。
3. **只写看得见的东西**：不要声音、气味、背景故事、人物意图。
4. **画面里的文字逐字引号**：`a sign that says "OPEN 24 HOURS"`。保留用户的语言、拼写、大小写、标点、换行，不要翻译。
5. **排版位置用文字说清**：left / right / top / bottom / foreground / background；要精确坐标就用 Layout JSON。
6. **质量词分模式，别混用**：
   - caption 模式（默认 / 扩写器）：不要堆 `masterpiece, best quality, 8k, highly detailed`。
   - tag 串模式（官方支持的 Base 口径）：顺序是 quality → score → meta → year → character → series → artist → general，例如 `best quality, highres, hatsune miku, vocaloid, @foo bar, 1girl, blue hair`。
   - 负面提示词保持短，模板默认是 `nsfw, worst quality, bad anatomy, watermark, jpeg artifact`。
7. **换行要自己控**：自动换行可能不在想要的位置；要精确换行就在文字里写真实换行或 `\n`。
8. **英文为主**；用户点名中文或日文文字时，按原文逐字保留，不要转拼音或英文。

提示词长度可以到约 4K token，**不设字数预算**：描述到够为止，不要按 80~200 词之类的硬指标删内容。

## 2. 参数

| | 官方 Python / Gradio | ComfyUI 官方模板 |
| --- | --- | --- |
| steps | **≥ 50** | 25 |
| cfg | 3.0（推荐区间 **3.0–6.0**） | 2.5 |
| sampler | Euler（flow-matching） | `er_sde` |
| scheduler | 默认 | `simple` |
| shift | 5 | 5（模型默认） |

- **CFG 别照抄 2.5**：官方区间是 3.0–6.0；长 prompt 用 3.0，短 prompt 要适当调高。2.5 是模板为提速选的，不是官方推荐值。
- **“官方效果”是 ≥50 步 + cfg 3 + Euler 这一组**，不是把步数单独拉到 50。
- **SLG（Skip Layer Guidance）**：官方是负分支跳过第 22 层（24 / 26 也可试）；模板里是 `SkipLayerGuidanceDiTSimple`（`single_layers="22"`，`start=0` / `end=0.5`）。关掉可能更“真实”，但细节会塌；动漫风格有时会被 SLG 过度锐化。
- 用户没要求就别动 steps / cfg / sampler / 分辨率。要更接近官方效果才建议 50 步 / cfg 3；要快可换 8 步 DMD 蒸馏档（社区档，不是官方档）。

## 3. 布局引导（Layout JSON）

只有一套 schema。判据是官方 prompt-enhancer skill 的 `references/layout.md` 与 `scripts/compile_prompt.py` 的校验（编译器会逐字段拒绝）。两个形态职责不同：

| | **草稿形态（你写这个）** | **编译形态（模型只吃这个）** |
| --- | --- | --- |
| 顶层 | 必须同时有 `width` / `height` | **不写** `width` / `height` |
| `bbox` 值 | `[x_min, y_min, x_max, y_max]` | `[y_min, x_min, y_max, x_max]` |
| 坐标系 | `"bbox_coord_space": "abs"`（左上原点、像素） | `"abs_centralized"`（画布中心原点） |
| 顺序 | `"bbox_format": "xyxy"` | `"yxyx"` |
| 形态 | 可读的多行 JSON | **一行紧凑 JSON** |

> 官方原话：这些中心坐标的算术不要模型自己算（"The model should never calculate these values itself"）。要么跑 `compile_prompt.py`，要么用 ComfyUI 的 `MOSS-Image Layout Prompt` 节点；实在要手推就照下面公式，并用官方那组数自检。

### 3.1 字段（多一个键就会被拒）

```json
{
  "width": 1536,
  "height": 1024,
  "bbox_coord_space": "abs",
  "bbox_format": "xyxy",
  "summary": {
    "meta": ["poster"],
    "canvas": "single",
    "caption": "整体场景与风格。"
  },
  "items": [
    {"label": "object", "caption": "一只象牙白陶瓷杯，三刻面角度，柔光。", "bbox": [176, 224, 800, 864]},
    {"label": "text", "caption": "深绿大字中文标题，无底板。", "text": "把日常，过成诗。", "bbox": [928, 272, 1408, 448]}
  ]
}
```

- `width` / `height`：正整数、**16 的倍数**，且必须等于最终出图尺寸；改画布要重排 box，不能只改这两个数。
- `bbox_coord_space` 只能是 `"abs"`，`bbox_format` 只能是 `"xyxy"`（草稿）。
- `summary` 是**对象**，不是字符串：`caption` 必填；`meta` / `canvas`（`single` / `multi_panel` / `collage`）/ `palette` 可选。
- `items` 是**扁平数组**，每项只有这些键：`label`（`object` / `character` / `text`）、`caption`（必填，写外观）、`bbox`（四个数的数组）、`text`（`label="text"` 时必填，逐字保留原文，换行写成 JSON 的 `\n`）、`tags` / `palette`（可选）。
- `bbox` 必须在 `0..width` / `0..height` 内，且 `x1<x2`、`y1<y2`；越界是拒绝，不是静默裁剪。
- **非法键一个都不许有**：`type`、`x_min` / `y_min` / `x_max` / `y_max`、`children` / `parent` / `id`、scene schema 的 `elements`、归一化坐标、百分比、编辑器编号。`type` 不是 `label` 的别名，`x_min…` 也不是 `bbox` 的别名。
- 位置是**全局画布坐标**（画在物体上的文字也用全局坐标）；多个 item 可以共框或重叠。

### 3.2 编译（草稿 → 模型输入）

```bash
python3 <skill>/scripts/compile_prompt.py draft.json --output prompt.txt
```

手推的话照这四步：

1. 小数边缘**向外取整**：`x_min` / `y_min` 向下取整，`x_max` / `y_max` 向上取整。
2. 再减中心：`x - width // 2`、`y - height // 2`。
3. 顺序换成 `[y_min, x_min, y_max, x_max]`。
4. 输出**一行**紧凑 JSON，删掉 `width` / `height`，`bbox_coord_space="abs_centralized"`、`bbox_format="yxyx"`，`summary` / `label` / `caption` / `text` 原样保留。

自检（官方文档给的那组数）：1536×1024 上茶杯 `[176, 224, 800, 864]` → `[-288, -592, 352, 32]`。

### 3.3 常见错法

- 外面套一层 Markdown 的 `json` 代码围栏。
- `summary` 写成字符串。
- 每个 item 用 `type`（`background` / `ui_element` / `text_block`）+ 四个 `x_min` / `y_min` / `x_max` / `y_max` 键。
- 没有 `bbox_coord_space` / `bbox_format`，或坐标越出画布。

以上都按 §3.1 / §3.2 重写；MOSS 只有一套 schema，照别人给的错误格式写等于没写布局。

## 4. 提示词合理性检查

- 描述的是成品画面，还是写成了请求或操作指令？
- 是否漏掉用户点名的数量、动作、关系、文字、语言、颜色或排除项？
- 文字是否逐字加引号，且没有被翻译或改写？
- 要精确坐标时是否用了 Layout JSON，并且字段、坐标空间、编译形态都正确？
- 是否把 MOSS 当成参考图编辑模型，硬写它做不到的“按这张图改”？
- caption 模式与 tag 模式是否被混在一条 prompt 里？
