//! `workflow/` —— 工作流。
//!
//! 界面格式 ↔ API 节点图、跑之前体检、摘/拼节点、配方（学/列/绑）、提交（R10 的落点）、
//! 蓝图（可绘制的节点-连线模型 + 接线体检）、参考图（`LoadImage` 指向的真实文件）、
//! 节点说明书（[`node_catalog`]：`/object_info` 里"人看得懂的那一半"）、
//! 注释框（[`workflow_notes`]：作者写给"怎么用这份图的人"的话）。

pub mod auto_select;
pub mod graph_parse;
pub mod node_catalog;
pub mod object_info_cache;
pub mod prompt_recover;
pub mod reference_images;
pub mod workflow_audit;
pub mod workflow_blueprint;
pub mod workflow_convert;
pub mod workflow_fit;
pub mod workflow_frontend;
pub mod workflow_load;
pub mod workflow_notes;
pub mod workflow_params;
pub mod workflow_prune;
pub mod workflow_recipe;
pub mod workflow_search;
pub mod workflow_submit;
