import json
import sys

sys.path.append(r"D:\myProject\FlutterProject\viewer\.tmp\blender_comfy")
import blender_io  # noqa: E402

# 1. 上传：拿一张现成的 ComfyUI 输入图当替身（真实场景里这里是 Blender 渲染出来的 PNG）
remote = blender_io.upload_image(
    r"D:\tmp\t010.png", "blender_probe_upload.png"
)
print("uploaded as:", remote)

names = json.loads(blender_io._request("/object_info/LoadImage"))
choices = names["LoadImage"]["input"]["required"]["image"][0]
print("LoadImage 认得这个名字:", remote in choices)
print("候选前两个:", choices[:2])

