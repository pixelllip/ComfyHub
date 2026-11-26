# Blender ⇄ ComfyUI 串联：三条线，按"要不要人守着"选

> 现场核对：本机 ComfyUI **0.46.2** 在 `http://127.0.0.1:8188` 上跑着，显卡 RTX 4060 Laptop（8 GB），
> 装了 2967 个节点类，`LoadImage` / `SaveImage` / `VHS_LoadImagePath` / `LoadImageBase64` 都在。
> 你最近的用法是 **Krea2 Turbo 的图生图 / 参考图编辑**（`krea2TurboInt8` + Lora Stack + `ResolutionSelector`），
> 这决定了下面第一条建议的重心是把**渲染图送进 LoadImage**，而不是让 ComfyUI 去读磁盘上任意路径。

---

## 0. 先认清一件事实：两边唯一的公共接头是三个 HTTP 调用

ComfyUI 与 Blender 之间没有一个"官方桥"，能稳定成立的只有这三条：

| 动作 | 接口 | 说明 |
| --- | --- | --- |
| 把 Blender 的图交给 ComfyUI | `POST /upload/image`（multipart） | ComfyUI **自己**写进它的 `input/`，回一个 `LoadImage` 认得的裸文件名 |
| 让 ComfyUI 跑 | `POST /prompt`（API 格式图 + `client_id`） | 只会跑 API 图；界面图（`nodes`/`links`）它不认 |
| 把结果拿回来 | `GET /history/{prompt_id}` → `GET /view?filename=…` | `history` 里给 `filename` + `subfolder` + `type`，`/view` 原样下载 |

**为什么不让 ComfyUI 直接读 Blender 的输出路径**：
`LoadImage` 只认 `input/` 里的文件名，它**不是**一条路径输入，填 `D:\...\render.png` 会被当成一个叫这个名字的文件去找，
然后在"值不在候选列表里"这一步报错。要读任意路径得额外装 `VHS_LoadImagePath` 这类自定义节点，
而那台机器上的路径还得是 **ComfyUI 那台**能看到的 —— ComfyUI 一旦搬到别的机器或容器，这条路当场断。
上传接口没有这个问题，所以它是唯一推荐的入口。

**盘符只出现在注释里**：本机 ComfyUI Desktop 的共享目录是 `ComfyUI-Shared\{input,models,output}`，
而 `input/` 里已经有 155 个文件 —— 也就是说这条上传路今天就在被用，不是你新开的口子。

---

## 1. 三条线，按场景选

| 线 | 谁发起 | 人工介入 | 适合做什么 |
| --- | --- | --- | --- |
| **A. Blender 主导（推送—拉回）** | Blender 里的一个 Python 操作符 | 点一下 | 把当前帧渲染送去 i2i / 风格化 / 补图，再把结果贴回视口当参考底图。**最省心，推荐先落这条** |
| **B. ComfyUI 主导（Blender 当渲染器）** | ComfyUI 的一个自定义节点 | 不用 | 在图里点一下"渲染这个机位"，拿到图接着往下采样。适合批量：一次出 20 个角度 |
| **C. 中间人对接** | 不管是 Blender 还是这个 App | 不用 | 两边都在 `.tmp`/输出目录里落文件，由一方轮询新文件。最脆，但不用改任何一边的代码 |

### A. Blender 主导（我已经写好，能跑）

脚本在 [blender_io.py](D:/myProject/FlutterProject/viewer/.tmp/blender_comfy/blender_io.py)。已实测通过的部分：
上传后用 `/object_info/LoadImage` 的候选列表核对过 —— **上传返回的名字确实在 `LoadImage` 的候选项里**，
不是"看起来像成功"。还没跑的部分：Blender 那一侧（本机没有 Blender 的 Python 环境，`bpy` 只在 Blender 里存在），
所以 `render_frame_to_png` 与视口背景图那两段属于"写好待实测"，你得在 Blender 里点一次才知道路径对不对。

装配步骤：

1. 在 ComfyUI 里把你常用的那份工作流整理成"一头一尾"：**头是 `LoadImage`，尾是 `SaveImage`**，
   中间是 Krea2 那条链。然后菜单 `Workflow → Export (API)` 存成 `.json`。
2. 打开那张 API 图，记下三个节点的 id：`LoadImage`、`SaveImage`、以及要写提示词的那个节点。
3. 改脚本顶部三个常量：

```python
COMFY_API_JSON = r"D:\path\to\your_api_workflow.json"   # 也可以走环境变量
NODE_LOAD_IMAGE = "1"      # 你的 LoadImage 节点 id
NODE_SAVE_IMAGE = "9"      # 你的 SaveImage 节点 id
NODE_PROMPT_TEXT = "55"    # 你这个图里是 PrimitiveStringMultiline，键名是 value
```

4. Blender → Scripting → 打开脚本 → Run Script，然后在控制台里：

```python
bpy.ops.scene.blender_comfy_to_image(workflow_name="s1_toon", prompt="ink outline, flat colors")
bpy.ops.scene.blender_comfy_from_image()
```

5. 想做成一键按钮，把 `bl_idname` 挂到 `VIEW3D_PT_` 面板或者 `bpy.types.Scene` 的菜单里即可。

脚本里几个**故意写死**的判断，别改回去：

- 提示词节点的键名两种都试（`text` / `value`）：新版 ComfyUI 的 `PrimitiveStringMultiline` 用的是 `value`，
  而 `CLIPTextEncode` 用的是 `text`。你那台机器的图里两种都在。
- `history` 里 `status_str == "error"` 要**当失败抛出来**：出错的任务同样会进 `history`，
  只判断"有没有 outputs"的写法会把失败当成"还在跑"，然后一直轮询到超时。
- `PreviewImage` 也能当预览，但它落在 `temp` 目录：落盘产物（`output`）才是能反复打开的，
  脚本里按 `type` 挑，避免把临时预览当成最终图。
- `write_still` 的文件名不一定是你给的那个（Blender 会补帧号），所以按"最新写出的 PNG"找回来，
  而不是硬拼文件名。

### B. ComfyUI 主导（Blender 当渲染器）

这条路要写一个 ComfyUI 自定义节点，核心代码就这么几行（不用 UI）：

```python
# ComfyUI/custom_nodes/blender_render/nodes.py
import os, subprocess, tempfile, uuid

class BlenderRender:
    CATEGORY = "blender"
    RETURN_TYPES = ("IMAGE",)
    FUNCTION = "run"

    @classmethod
    def INPUT_TYPES(cls):
        return {"required": {
            "blend_file": ("STRING", {"default": ""}),
            "frame": ("INT", {"default": 1, "min": 0, "max": 100000}),
        }}

    def run(self, blend_file, frame):
        out = os.path.join(tempfile.gettempdir(), f"bl_{uuid.uuid4().hex}.png")
        # --background：无界面启动；最关键的是结尾的机位/帧与输出路径
        subprocess.run(
            [BLENDER_EXE, "-b", blend_file, "-o", out[:-8] + "####",
             "-F", "PNG", "-f", str(frame)],
            check=True, timeout=1800,
        )
        from PIL import Image, ImageOps
        import numpy as np, torch
        img = ImageOps.exif_transpose(Image.open(out)).convert("RGB")
        arr = np.asarray(img).astype("float32") / 255.0
        return (torch.from_numpy(arr)[None,],)
```

要点：

- `-b`（background）必须加，否则 Blender 会试着开窗口。
- 输出路径用 `-o 前缀####` 让它按帧号补全，然后按"最新写出的文件"找回来（和 A 里同一条坑）。
- 同一台机器上 ComfyUI 与 Blender 要都能看到 `blend_file`。跨机器时不成立，
  这条路就只能当"两边同机"的方案用。
- 官方 0.46 里**没有**内置 Blender 节点；社区里有人在写（`NExT-Vultr/ComfyUI-Blender`、`denismr/ComfyUI-Blender`），
  成熟度都不够，不建议把日常流程压在它们身上。

### C. 文件对接触发式

最简单、也最容易被误认为成功的一条：Blender 那边渲染到 `D:\...\share\in\*.png`，
ComfyUI 用 `LoadImage` 从 `input/` 读（`save_render` 的输出目录设成 ComfyUI 的 `input/` 时才有意义，
否则又回到"读路径"那条断路上），或者用 `VHS_LoadImages` 监视一个目录。
**判据**：ComfyUI 那边跑完了没，你只能靠"output 目录里多了文件"来判断 —— 这是个弱判据，
ComfyUI 报错的时候 output 里一个文件也不会多，你会以为"还在跑"。只建议做原型。

---

## 2. 你的 App 在这条链里的位置

这个仓库（viewer）**已经有了** ComfyUI 的客户端能力，Blender 不需要另起一套：

| 需求 | 现有东西 |
| --- | --- |
| Blender 图送进去 | `comfy_use_attachment` / `comfy_use_media` / `comfy_make_mask` —— 都是走 `POST /upload/image`，和上面 A 里同一个接口 |
| 改参数跑 | `comfy_submit`（审批 → 提交 → 等 → `captureRun()` 入库） |
| 输出目录 | 设置 → ComfyUI 自动捕获 → 输出目录，认 `input` 的兄弟 `output` |
| 看到的产物 | 自动捕获把"提示词 + 参数 + 工作流 + 图/视频/音频"整条收进库并关联 |

所以更省事的做法是：**Blender 只管渲染 PNG，剩下的让 App 的 AI 去做**。你说一句
"把这张渲染图送去 Krea2 编辑工作流，换成水彩"，它就会走 `comfy_use_attachment` → `comfy_submit`，
产物自动进画廊。Blender 那边只需要一个"导出当前帧"的快捷键，不需要写 ComfyUI 交互代码。

反过来，ComfyUI 的产物要回 Blender，也只需要一个文件路径 —— 也就是 A 的第 ② 步要做的事：
把 `/view` 下回来的 PNG 设成 `scene.camera.data.background_images`。

---

## 3. 建议的落地顺序

1. **今天**：按 A 把一份 Krea2 i2i 图跑通一次，确认渲染图 → ComfyUI → 回到视口这条闭环。
2. **这周**：把 A 里的两个操作符包成面板按钮；同时把"导出当前帧到指定目录"做成快捷键，
   和 App 里的 AI 流程并行用，比较哪条更顺手。
3. **需要批量角度时**再上 B：先拿一份最简单的 Eevee 场景测 `-b` 那条命令能不能在 20 秒内跑完一帧，
   能跑通再写节点。8 GB 显存上不要同时开 Blender 渲染和 ComfyUI 采样，会互相抢显存。

---

## 4. 已经踩到的坑（写进你的脚本注释里）

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `LoadImage` 报"值不在候选列表" | 填的是磁盘路径，不是 `input/` 里的文件名 | 走 `/upload/image`，用返回的名字 |
| 提交 400 / 图不完整 | 提交了界面格式（带 `nodes`/`links`） | 只能提交 `Export (API)` 的那份 |
| 轮询直到超时，其实早就失败了 | 出错的任务一样进 `history` | 看 `status.status_str == "error"` |
| 拿回来的是模糊的预览 | `PreviewImage` 落在 `temp` | 按 `type` 过滤，只认 `output` |
| 找不到渲染文件 | Blender 按帧号补了后缀 | 按最新修改的 PNG 找回来 |
| ComfyUI 那边没反应 | 上传成功的名字和 `LoadImage` 的候选对不上（大小写、子目录） | 用 `/object_info/LoadImage` 的候选列表核对，不要看返回值猜 |
