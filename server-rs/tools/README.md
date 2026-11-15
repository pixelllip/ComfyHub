# `server-rs/tools/` —— 只剩一份历史参考

这里的脚本不参与构建、不参与运行，`cargo test` 也不会碰它们。这一目录原来是 P4
"把 Kotlin 侧搬到 Rust"的生成器集合。Kotlin 后端 2026-09-30 整体删除；2026-11-15
把四个依赖它的生成 / 比对脚本一起删了（`gen_mobile_tools.py`、`gen_capability_rules.py`、
`check_signature.py`、`compare_run_kit.py`）—— 它们的输入（`server/` 下的 Kotlin 源码、
`.run/runkit/` 下的基线响应）都不在仓库里，跑一次只会崩。

留下的只有 `gen_prompts.py`：它读不到源码时会**拒绝写并退出 2**。系统提示正文的真源是
`server-rs/src/ai/nsfw_prompt.rs`，改正文就改那个文件并 bump `PROMPT_VERSION`（红线 R12）。
跑这个脚本会把版本退回 v31 并删掉 §19 那批实测结论，所以它只作为"当年正文是怎么从
Kotlin 抠出来的"参考实现保留，不是生成入口。

`src/capability_rules.rs` 与 `src/tools/mobile_tools.rs` 现在是**手工维护**的，文件头
已经写明。要加 / 改条目就按表里的顺序改，没有"重新生成"这条路。
