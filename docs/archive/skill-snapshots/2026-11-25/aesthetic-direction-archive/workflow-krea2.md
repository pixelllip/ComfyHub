# 本机工作流契约（Krea2 Turbo t2i，2026-11-24 实测）

这份不是通用教程，是**这台机器上那份工作流的现状**。换工作流时按 `krea-2` / `comfy-workflow-guide`
重新认节点，不要把这里的节点 id 当永久事实。

## 一、工作流

文件：`ComfyUI\user\default\workflows\krea2 t2i workflow.json`（17 个节点，t2i）。
提交后的 API 图与它一一对应；一次 2.0MP 的 8 步出图约 **80–90 秒**。

| 环节 | 节点 | 值 | 能不能动 |
| --- | --- | --- | --- |
| 底模 | `UNETLoader` | `krea2TurboOfficialComfy_krea2TurboInt8.safetensors` | 不动 |
| 文本编码器 | `CLIPLoader` | `qwen3VL4BAbliteratedComfyui_v10_full_bf16.safetensors`，type `krea2` | 不动 |
| VAE | `VAELoader` | `qwen_image_vae.safetensors` | 不动 |
| LoRA 栈 | `Lora Loader Stack (rgthree)` | 4 槽 | 只改槽位与强度 |
| 增强器 | `ComfyUI-Krea2T-Enhancer` | `strength 1.25` | 0–2，默认 1.25 |
| 步数 | `Krea2TurboReferenceSigmaSchedulerFromLatent` | `steps 8`, `denoise 1.0` | 8 是官方 Turbo 档；加到 12 只会变慢 |
| 采样器 | `KSamplerSelect` | `er_sde` | 不动 |
| 引导 | `BasicGuider` | cfg 0（Turbo 无负分支） | 负向提示词**没有作用** |
| 分辨率 | `ResolutionSelector` | `2:3 (Portrait Photo)` + `2.0 MP` + multiple 16 → **1184×1776** | 可改画幅/像素 |
| 提示词 | `PrimitiveStringMultiline` → `CLIPTextEncode` | 单段自然语言 | 改这里 |
| 种子 | `RandomNoise` | 整数 | 改这里 |
| 输出 | `SaveImage` | `filename_prefix` | 建议带批次名 |

## 二、提示词怎么写（Krea2 的脾气）

1. **自然语言，不是 tag 堆。** 官方推荐长而具体的描述；`masterpiece, best quality` 一律无效。
2. **不打负面提示词。** cfg 0 没有负分支；要排除什么就写"那个位置放什么"（肯定句）。
3. **介质词放在句首。** `A watercolour illustration:` / `A 2D anime cel:` / `A 3D toon render:`；
   介质词埋在从句里会被稀释（R2 实测）。
4. **一个部位一个介质词。** 2.5D 要写"2D 脸 / 3D 身体 / 2.5D 头发"，整张图只给一个 "2.5D" 会落回赛璐璐。
5. **构图用数字与方位。** 机位高度、镜头、主体位置、画框切点、前景/中景/背景各一件；形容词不驱动构图（R1）。
6. **脸是第一优先级。** 模型会主动保脸；要剪影/背影/俯视，必须把脸写成"看不清的形状"。
7. **文字要加引号**（要画面里有字时），例如 `a sign that says "LAST TRAIN"`。
8. **长提示词不是分数。** 600–850 词是 r2i 的骨架预算；纯画风 + 单图实验 100–250 词就够。
9. **线与上色分两句写。** 线那句管宽度 / 工具 / 断连，上色那句管填充 / 明暗 / 色板 / 暗部色相；
   混成一句时常只执行一半（R6）。

## 三、LoRA 栈的现状

| 槽 | 文件 | 实测作用 |
| --- | --- | --- |
| 01 | `KNP_000003000.safetensors`（= `krea2_nsfw_v3.safetensors`，同一文件） | 0.8 时把画面压向扁平赛璐璐、大眼、紫暗部；1.25 更重。R6 实测它**不锁上色**：同样 0.8 下把上色段换成双色或水彩洗，色跟着提示词变，线稿不动 |
| 02 | `takano_krea2_..._step00001800` | 0（关） |
| 03 | `krea2_nsfw_v3.safetensors` | 0.8（与 01 同一文件，等于双份，慎用） |
| 04 | `tanihara_natsuki_krea2_r264_r32_1024_framed` | 1.0，角色 LoRA，自带脸/发型先验与触发词 `@tanihara natsuki` |

纪律：

- **同一个文件不要占两槽**（当前 01 与 03 是同一份，实际强度相加）。
- 做画风/构图实验时把角色 LoRA 关掉，做角色图时再开；否则量到的是角色先验，不是你的提示词。
- **先分清 LoRA 锁的是线还是整套介质（R6）**：只锁线的可以保 0.6–0.8，上色由提示词写；锁整套介质的降到 0–0.4，否则两边打架、出图一半一半。
- **只借线稿时上色段要写全**：填充方式、明暗档数、色板、暗部色相、保留固有色的部位，少一项它的配色就从缝里回来。
- **线不是 LoRA 给的**：关掉 LoRA 粗墨线仍成立（`r6_thick_ink_nolora`）；它改的是脸型与比例，做风格对比时别把这份变化记到线的头上。
- 触发词只覆盖 LoRA 训过的那部分，不代表角色设定；角色细节仍按角色卡写。

## 四、分辨率与画幅

- `ResolutionSelector` 的 `megapixels` 是总像素：2:3 + 2.0MP ≈ 1184×1776；1.5MP ≈ 1024×1536。
- 宽高必须是 16 的倍数（节点自动取整）。
- **改分辨率会改构图**，A/B 必须固定；同一提示词换画幅不是"放大"，是另一张图。
- **画幅先按姿态定，再谈分辨率**：站姿、跳跃这类高瘦姿态用竖幅（2:3 / 3:4 / 4:5，宽高比 ≤ 0.8）；
  横幅留给坐卧、群像与远景。本机实测（R7）：同一条提示词 3:2 裁到膝上，2:3 才全身完整。

## 五、批量实验纪律

1. **一个变量**：构图、画风、LoRA、种子，一次只动一个；其余逐字复制。
2. **固定种子与画幅**，否则分不清差异来自提示词还是随机。
3. **每次都记**：`id / prompt_id / seed / 画幅 / LoRA / 文件名 / 一句话结果`。
4. **先小样后成批**：先 1 张验证图能跑通，再排 8–12 张的矩阵；一张失败不要排下一轮。
5. **读图顺序**：整图看构图与光 → 裁局部看脸/手/材质（`read_image` 支持局部）→ 再决定改哪一句。
6. **失败也要留档**：翻车的图（空白脸、chibi、剪影失败）是最有信息量的样本，写进实验记录。
7. **线与上色分轨测**：一轮只动线（宽度 / 工具 / 断连 / 有无），一轮只动上色（填充 / 色板），
   否则分不清是线在起作用还是配色在起作用（R6 的排法）。

## 六、这台机器上的已知坑

- `Anything Everywhere` 只在前端生效；从历史里克隆的 API 图里它可能还在，但服务端不执行，**不要依赖它接线**。
- `ResolutionSelector` 输出的宽高会覆盖 `EmptyLatentImage` 的控件值；改宽高要改选择器，不要改空 latent。
- 文件名前缀带 `/` 会建子目录（`aesthetic/r1_center`），方便按批次归档。
- 出图落在 `D:\Comfy-Desktop\ComfyUI-Shared\output\`；这是共享输出目录，不在仓库里。
