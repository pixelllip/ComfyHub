"""Blender <-> ComfyUI 最小闭环。

用法（Blender 的 Scripting 页签里打开本文件后点 Run Script）：

    # ① 渲染当前帧 → 上传到 ComfyUI 的 input → 写一份"把这份渲染换成涂鸦风格"的 API 图
    bpy.ops.scene.blender_comfy_to_image(workflow_name="s1_toon", prompt="ink outline, flat colors")

    # ② 把 ComfyUI 最新一次的产物拉回来，铺在视口后面的背景图上
    bpy.ops.scene.blender_comfy_from_image()

配置走环境变量，也可以直接在安装说明里改常量：
    COMFY_URL       默认 http://127.0.0.1:8188
    COMFY_API_JSON  一份 API 格式工作流（ComfyUI 里「导出（API）」得到的），
                    里面 LoadImage 与 SaveImage 的节点由下面的常量决定
"""

import json
import os
import tempfile
import urllib.request

import bpy

COMFY_URL = os.environ.get("COMFY_URL", "http://127.0.0.1:8188").rstrip("/")
COMFY_API_JSON = os.environ.get("COMFY_API_JSON", "")

# 以下三个 id 按你自己的 API 图改（在 ComfyUI 里点节点看 id 号）
NODE_LOAD_IMAGE = "1"
NODE_SAVE_IMAGE = "9"
NODE_PROMPT_TEXT = "6"  # 可选：文本编码节点里的 text，留空则不改


def _request(path, data=None, headers=None, timeout=600):
    url = COMFY_URL + path
    body = None
    if data is not None:
        body = json.dumps(data).encode("utf-8")
        headers = {"Content-Type": "application/json", **(headers or {})}
    req = urllib.request.Request(url, data=body, headers=headers or {})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read()


def upload_image(path, name):
    """把文件交给 ComfyUI 自己写进它的 input，返回 LoadImage 认得的那串名字。"""
    boundary = "----blendercomfy"
    with open(path, "rb") as fh:
        payload = fh.read()
    parts = [
        f"--{boundary}\r\n".encode(),
        f'Content-Disposition: form-data; name="image"; filename="{name}"\r\n'.encode(),
        b"Content-Type: image/png\r\n\r\n",
        payload,
        b"\r\n",
        f"--{boundary}\r\n".encode(),
        b'Content-Disposition: form-data; name="overwrite"\r\n\r\ntrue\r\n',
        f"--{boundary}--\r\n".encode(),
    ]
    req = urllib.request.Request(
        COMFY_URL + "/upload/image",
        data=b"".join(parts),
        headers={"Content-Type": f"multipart/form-data; boundary={boundary}"},
    )
    with urllib.request.urlopen(req, timeout=120) as resp:
        info = json.loads(resp.read())
    sub = (info.get("subfolder") or "").strip()
    return f"{sub}/{info['name']}" if sub else info["name"]


def load_api_graph():
    if not COMFY_API_JSON or not os.path.isfile(COMFY_API_JSON):
        raise RuntimeError(
            "没有设置 COMFY_API_JSON：把 ComfyUI 里「导出（API）」得到的 .json 路径填进来"
        )
    with open(COMFY_API_JSON, "r", encoding="utf-8") as fh:
        graph = json.load(fh)
    # 「导出（API）」有新旧两种形状：纯 {id: node} 或 {"prompt": {...}, "client_id": ...}
    return graph.get("prompt", graph)


def submit(graph, client_id="blender"):
    out = json.loads(_request("/prompt", {"prompt": graph, "client_id": client_id}))
    return out["prompt_id"]


def wait_outputs(prompt_id, timeout=1200):
    """轮询 /history，直到这一条出现且 outputs 非空。"""
    import time

    deadline = time.time() + timeout
    while time.time() < deadline:
        hist = json.loads(_request(f"/history/{prompt_id}"))
        entry = hist.get(prompt_id)
        # ⚠ 出错的任务也会进 history：status 为 error 时要如实说出来，不能当作"还在跑"
        status = (entry or {}).get("status") or {}
        if status.get("status_str") == "error":
            messages = status.get("messages") or []
            raise RuntimeError(f"ComfyUI 执行失败：{messages[-1][-1] if messages else status}")
        if entry and entry.get("outputs"):
            return entry["outputs"]
        time.sleep(1.0)
    raise RuntimeError(f"等了 {timeout} 秒还没出结果：{prompt_id}")


def image_items(outputs):
    """从一次运行的 outputs 里挑出**真正落盘**的图片。

    `SaveImage` 与 `PreviewImage` 在 /history 里长得一样（都叫 images），
    但 Preview 只是临时文件；顺手排掉显式标成 temp 的那些。
    """
    items = []
    for node_out in outputs.values():
        for item in node_out.get("images", []):
            if (item.get("type") or "output") == "temp":
                continue
            items.append(item)
    return items


def download_image(item, dest):
    """按 /history 给的 filename + subfolder 走 /view 下载。"""
    import urllib.parse

    query = urllib.parse.urlencode(
        {
            "filename": item["filename"],
            "subfolder": item.get("subfolder") or "",
            "type": item.get("type") or "output",
        }
    )
    with urllib.request.urlopen(f"{COMFY_URL}/view?{query}", timeout=120) as resp:
        with open(dest, "wb") as fh:
            fh.write(resp.read())
    return dest


def render_frame_to_png(tag="s1"):
    scene = bpy.context.scene
    scene.render.image_settings.file_format = "PNG"
    tmp = os.path.join(tempfile.gettempdir(), f"blender_comfy_{tag}.png")
    scene.render.filepath = tmp
    bpy.ops.render.render(write_still=True)
    # ⚠ Blender 的 write_still 会按帧号补序号（`..._0001.png`），原路径不一定真的存在；
    # 所以这里按"刚写出来的那个文件"找回来，而不是假设文件名就是我们给的那个。
    produced = scene.render.filepath
    if not os.path.isfile(produced):
        folder, stem = os.path.dirname(produced), os.path.splitext(os.path.basename(produced))[0]
        candidates = [
            os.path.join(folder, name)
            for name in os.listdir(folder)
            if name.startswith(stem) and name.endswith(".png")
        ]
        if not candidates:
            raise RuntimeError(f"渲染完了却没找到 PNG：{produced}")
        produced = max(candidates, key=os.path.getmtime)
    return produced


class BLENDERCOM_OT_to_image(bpy.types.Operator):
    bl_idname = "scene.blender_comfy_to_image"
    bl_label = "渲染并送去 ComfyUI"
    bl_options = {"REGISTER"}

    workflow_name: bpy.props.StringProperty(name="文件名前缀", default="blender")
    prompt: bpy.props.StringProperty(name="提示词", default="")

    def execute(self, context):
        rendered = render_frame_to_png(self.workflow_name)
        remote = upload_image(rendered, f"blender_{self.workflow_name}.png")
        graph = load_api_graph()
        graph[NODE_LOAD_IMAGE]["inputs"]["image"] = remote
        graph[NODE_SAVE_IMAGE]["inputs"]["filename_prefix"] = f"blender_{self.workflow_name}"
        if self.prompt and NODE_PROMPT_TEXT in graph:
            node = graph[NODE_PROMPT_TEXT]
            key = "text" if "text" in node["inputs"] else "value"
            node["inputs"][key] = self.prompt
        pid = submit(graph)
        outputs = wait_outputs(pid)
        dest = os.path.join(tempfile.gettempdir(), f"blender_{self.workflow_name}_out.png")
        items = image_items(outputs)
        if items:
            download_image(items[-1], dest)
            self.report({"INFO"}, f"产物：{dest}")
            context.scene["blender_comfy_last_output"] = dest
            return {"FINISHED"}
        self.report({"ERROR"}, "ComfyUI 跑完了但没有图片产物")
        return {"CANCELLED"}


class BLENDERCOM_OT_from_image(bpy.types.Operator):
    bl_idname = "scene.blender_comfy_from_image"
    bl_label = "取 ComfyUI 最新产物铺到视口"

    def execute(self, context):
        dest = context.scene.get("blender_comfy_last_output")
        if not dest or not os.path.isfile(dest):
            self.report({"ERROR"}, "还没有拿过产物，先跑一次「渲染并送去 ComfyUI」")
            return {"CANCELLED"}
        scene = context.scene
        if scene.camera is None:
            self.report({"ERROR"}, "这个场景没有相机，视口背景图只对相机视图有意义")
            return {"CANCELLED"}
        img = bpy.data.images.load(dest, check_existing=False)
        scene.camera.data.show_background_images = True
        for bg in list(scene.camera.data.background_images):
            scene.camera.data.background_images.remove(bg)
        bg = scene.camera.data.background_images.new()
        bg.image = img
        bg.display_depth = "BACK"  # BACK = 在渲染层后面，当参考图用
        bg.alpha = 1.0
        self.report({"INFO"}, f"背景图已设置：{dest}")
        return {"FINISHED"}


def register():
    bpy.utils.register_class(BLENDERCOM_OT_to_image)
    bpy.utils.register_class(BLENDERCOM_OT_from_image)


def unregister():
    bpy.utils.unregister_class(BLENDERCOM_OT_from_image)
    bpy.utils.unregister_class(BLENDERCOM_OT_to_image)


if __name__ == "__main__":
    register()
    print("blender_comfy 已注册：bpy.ops.scene.blender_comfy_to_image / from_image")
