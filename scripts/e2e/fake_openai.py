#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
假的 OpenAI 兼容网关（流式 + 工具调用），用来端到端验证 ComfyHub 的
「AI 工具循环（M4）+ Skills（M5）」链路。**不需要真实 API Key，也不出网。**

它只实现三件事：

    GET  /v1/models                -> 一个模型：fake-tools-model
    POST /v1/chat/completions      -> SSE；**按请求内容决定回什么**
    GET  /__log                    -> 收到过的请求记录（测试脚本据此断言"工具结果被喂回去了"）

分流规则（看 `messages`）：

    · 最后一条是 role=tool           -> 回一句中文正文（循环终止）
    · 最后一条 user 文本含「注册」    -> register_skill
    · 含「加载」                     -> load_skill
    · 含「越界」                     -> write_file（storage/e2e-hack.txt，应被权限策略拒绝）
    · 含「目录内」                    -> write_file（comfyui/e2e-ok.txt，应成功）
    · 含「同步」                     -> comfy_sync_history（需要审批）
    · 含「状态」                     -> comfy_get_status（只读）
    · 含「回声标题」且还没调过工具    -> 正文（带 `[标题]…[/标题]`）+ comfy_get_status
    · 含「回声标题」且已经调过工具    -> 正文里**再吐一遍**标题标记（回声，后端必须摘掉且不改会话名）
    · 含「轮数收尾」且请求里**没有** tools -> 把工具调用语法当正文吐出来（真机的翻车形态）
    · 含「轮数收尾」且请求里有 tools  -> 正常发起工具调用
    · 含「续写测试」且没有续写指令     -> 正文 + finish_reason=length（**模拟被长度上限截断**）
    · 带着续写指令（"紧接中断处继续写"）-> 接着写的后半段 + finish_reason=stop
    · 含「限流截断」且是第一轮         -> 正文 + comfy_get_status 工具调用（**有内容的半截回复**）
    · 含「限流截断」且工具结果已回填   -> **第一次**回 HTTP 429（模拟限流打断），之后正常收尾
    · 含「中途断流」且是第一轮         -> 正文 + comfy_get_status 工具调用
    · 含「中途断流」且工具结果已回填   -> 吐一半正文后**掐断连接**（模拟流中间被截断）
    · 其它                          -> 普通正文

SSE 线格式刻意做成**真网关的样子**：第一片带 index/id/type/function.name +
空 `function.arguments`，之后只带 index + `function.arguments` 片段，
并且把参数 JSON 拆成 4 段（一定有一段切在某个 value 中间），
用来验证后端的 ToolCallAccumulator 能正确拼回去。

用法：
    python fake_openai.py [--port 8799]
"""

import argparse
import json
import re
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse

MODEL_ID = "fake-tools-model"

# --- 「接着写」用例（用户建议 ②）---------------------------------------------
# TRUNCATE_ASK 出现在提问里 → 第一轮只吐 HEAD_TEXT 且 finish_reason=length（模拟被长度上限截断）；
# 紧接着后端会带着 CONTINUE_MARKER（HarnessRunner.CONTINUE_INSTRUCTION 里的标志句）再来一轮，
# 那时才吐 TAIL_TEXT。两段拼起来必须正好等于 HEAD_TEXT + TAIL_TEXT，一个字都不能重复。
TRUNCATE_ASK = "续写测试"
CONTINUE_MARKER = "紧接中断处继续写"
HEAD_TEXT = "第一段正文：这段话写到一半就被上游的输出长度上限切断了，"
TAIL_TEXT = "第二段正文：这里是接着写下去的部分。"

# --- 「起标题」用例（用户 bug⑤：AI 回答首尾疑似又被截断）----------------------
# 第一轮：带标题标记的正文 + 一次工具调用（标题被后端摘掉、写进会话名）；
# 第二轮：模型自己**又把标记吐一遍**（真机实测过）。
# 后端必须把这一遍也摘掉（回声），且**不能改**已经定下来的会话名。
TITLE_ECHO_ASK = "回声标题"
TITLE_FIRST_TEXT = "[标题]E2E 回声标题[/标题]\n\n先看一眼状态。"
TITLE_ECHO_TEXT = "[标题]E2E 回声标题二号[/标题]\n\n回执来了，正文在这里。"

# --- 「工具轮数用尽」用例（用户 bug⑤：回答尾部变成一段原始的调用语法）----------
# 真实事故（会话 ab487605 的 10:12 回复）：最后一轮**没有工具可用**时，
# DeepSeek 系模型把工具调用语法当正文吐了出来，尾巴上就是一段调用标记，看起来像被截断。
# 假网关照样复现：请求里没有 tools 就吐那段标记，有 tools 就正常发起工具调用。
WRAPUP_ASK = "轮数收尾"
RAW_TOOLCALL_TEXT = (
    "查一下产物落盘位置，好让你直接去看：\n\n"
    "<||DSML|| invoke name=\"comfy_get_status\">\n"
    "<||DSML|| parameter name=\"x\" string=\"true\">1</||DSML|| parameter>\n"
    "</||DSML|| invoke>"
)

# --- 每个场景要发出的工具调用（arguments 是 JSON 字符串） ----------------------

SKILL_ARGS = {
    "name": "e2e-tool-demo",
    "description": "E2E 测试用 skill",
    "whenToUse": "只在自动化测试里",
    "content": "# 演示\n步骤一\n步骤二",
}

# --- 「限流打断，但已经说的内容不能丢」用例（用户 bug，2026-09-19 的 429 现场）------
# 真机实据（会话 9b6d01af 的 seq12）：那次 Run 跑了 4 分钟、成功调了 3 次 comfy_submit，
# 最后一轮撞上 HTTP 429 —— 失败之后用户点了一次「重试」，结果**整条回复连同工具卡一起消失**
# （库里 text=''、一个 part 都没有），也就是用户说的"我直接看不到它已经回复完的内容"。
# 这里复现同一形状：第一轮吐正文 + 一次工具调用（内容已经不空了），工具结果回填的那一轮返回 429；
# 之后（重试）同样的请求要能正常收尾 —— 于是"失败时内容还在不在""重试会不会把它抹掉"都能断言。
FAILKEEP_ASK = "限流截断"
FAILKEEP_TEXT = "先把本机状态查出来，再动手："

# --- 「流中间被掐断」用例（同一类用户 bug 的另一半：**这一轮的内容还没落块**）---------
# 上一幕是"请求级"的 429（这一轮一个字都没吐）；真机上更常见的是**流到一半**被掐断：
# 后端这时已经把半段正文写进了 `message.text`，但有序块要等这一轮跑完才落
# （落块时机 = 一轮的边界）。不补落的话，前端在 parts 非空时**只渲染 parts**，
# 那半段正文就"看不见"了。这里第一轮先跑完一次工具（于是 parts 非空），
# 第二轮吐一半正文再把连接掐掉。
BREAK_ASK = "中途断流"
BREAK_FIRST_TEXT = "先查一下当前状态："
BREAK_TAIL_TEXT = "状态查完了，接下来这一步其实是：这段话还没来得及说完，连接就断了。"


def _args(obj) -> str:
    return json.dumps(obj, ensure_ascii=False)


SCENARIOS = [
    # (关键词, 工具名, arguments JSON 字符串)
    ("注册", "register_skill", _args(SKILL_ARGS)),
    ("加载", "load_skill", _args({"name": "e2e-tool-demo"})),
    ("记住", "remember", _args({"content": "E2E 记一条：用户偏好 4:3 画幅", "kind": "preference", "evidence": "用户偏好 4:3 画幅"})),
    ("越界", "write_file", _args({"path": "storage/e2e-hack.txt", "content": "should be denied"})),
    ("目录内", "write_file", _args({"path": "comfyui/e2e-ok.txt", "content": "hello from tool"})),
    ("同步", "comfy_sync_history", _args({})),
    ("状态", "comfy_get_status", _args({})),
]


def split_arguments(payload: str, parts: int = 4):
    """把参数 JSON 切成 parts 段（至少 3 段），故意在 value 中间断开。"""
    n = len(payload)
    if n < parts:
        return [payload] if payload else []
    cuts = sorted({round(n * i / parts) for i in range(1, parts)})
    out, prev = [], 0
    for c in cuts:
        out.append(payload[prev:c])
        prev = c
    out.append(payload[prev:])
    return [p for p in out if p != ""]


def one_line(text: str, limit: int = 60) -> str:
    flat = re.sub(r"\s+", " ", text or "").strip()
    return flat if len(flat) <= limit else flat[:limit] + "…"


def text_of(content) -> str:
    """取出一轮消息的文本。

    M3 之后带图片的用户轮 `content` 是**有序块数组**（`[{type:text},{type:image_url}]`），
    这里必须把文字块拼出来，否则下游 `"注册" in user_text` 会直接抛 TypeError。
    """
    if isinstance(content, list):
        return "".join(
            (p.get("text") or "")
            for p in content
            if isinstance(p, dict) and p.get("type") in ("text", "input_text")
        )
    return content or ""


def images_of(content):
    """取出这一轮带的图片（OpenAI 的 `image_url` 与 Responses 的 `input_image`）。"""
    if not isinstance(content, list):
        return []
    out = []
    for p in content:
        if not isinstance(p, dict):
            continue
        if p.get("type") == "image_url":
            url = (p.get("image_url") or {}).get("url") or ""
            if url:
                out.append(url)
        elif p.get("type") == "input_image":
            url = p.get("image_url") or ""
            if url:
                out.append(url)
    return out


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    log_entries = []
    log_lock = threading.Lock()
    call_seq = 0
    call_lock = threading.Lock()
    # 「限流截断」用例：只打断**第一次**（工具结果回填的那一轮），重试时正常收尾
    failkeep_limited = False

    # ------------------------------------------------------------------ 工具

    def log_message(self, *args):
        pass

    def _json(self, payload, status=200):
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
        self.wfile.flush()

    def _record(self, entry):
        with Handler.log_lock:
            entry["seq"] = len(Handler.log_entries) + 1
            Handler.log_entries.append(entry)

    def _next_call_id(self, tool: str) -> str:
        with Handler.call_lock:
            Handler.call_seq += 1
            n = Handler.call_seq
        return "call_%s_%d" % (tool, n)

    # ------------------------------------------------------------------- GET

    def do_GET(self):
        path = urlparse(self.path).path
        if path == "/v1/models":
            self._record({"method": "GET", "path": path, "kind": "models"})
            self._json({"object": "list", "data": [{"id": MODEL_ID, "object": "model",
                                                    "owned_by": "fake"}]})
        elif path == "/__log":
            with Handler.log_lock:
                self._json(list(Handler.log_entries))
        elif path in ("/", "/health"):
            self._json({"app": "fake-openai", "model": MODEL_ID,
                        "requests": len(Handler.log_entries)})
        else:
            self._json({"error": "not found"}, 404)

    # ------------------------------------------------------------------ POST

    def do_POST(self):
        path = urlparse(self.path).path
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b""
        if path == "/__reset":
            with Handler.log_lock:
                Handler.log_entries.clear()
            Handler.failkeep_limited = False
            self._json({"ok": True})
            return
        if path != "/v1/chat/completions":
            self._json({"error": "not found: " + path}, 404)
            return

        try:
            body = json.loads(raw.decode("utf-8"))
        except Exception as exc:  # noqa: BLE001
            self._json({"error": "bad json: %s" % exc}, 400)
            return

        messages = body.get("messages") or []
        tools = body.get("tools") or []
        roles = [m.get("role") for m in messages]
        last = messages[-1] if messages else {}
        assistant_tool_calls = any(m.get("role") == "assistant" and m.get("tool_calls")
                                   for m in messages)
        tool_results = [m for m in messages if m.get("role") == "tool"]
        system_text = "\n".join(text_of(m.get("content")) for m in messages
                                if m.get("role") == "system")
        # 「长期记忆」是每次 Run 现渲染进系统提示的：这里把是否带上、带没带上某条记进日志，
        # 测试脚本据此断言"AI 记得住、也看得到"（不用去猜后端实现）。
        memory_marker = "长期记忆"
        # 「起标题」的指令长这样（HarnessRunner.SystemPrompt.TITLE_INSTRUCTION）；取中间那句当指纹
        title_ask_marker = "为这个对话起标题"
        tool_names = [((t.get("function") or {}).get("name")) for t in tools]
        # 附件（M3）：图片是不是真的以内联 data URL 发过来了，只看这一条日志
        last_user = next((m for m in reversed(messages) if m.get("role") == "user"), {})
        last_images = images_of(last_user.get("content"))

        entry = {
            "method": "POST",
            "path": path,
            "kind": "chat",
            "model": body.get("model"),
            "stream": bool(body.get("stream")),
            "roles": roles,
            "toolsPresent": bool(tools),
            "toolCount": len(tools),
            "toolNames": tool_names,
            "hasRememberTool": "remember" in tool_names,
            "systemHasMemorySection": memory_marker in system_text,
            "systemMemoryHasProbe": "E2E 记一条" in system_text,
            # 「起标题」的指令这一轮到底有没有带上（用户 bug⑤：它只能出现在第一轮）
            "systemHasTitleAsk": title_ask_marker in system_text,
            "assistantHasToolCall": assistant_tool_calls,
            "toolResultCount": len(tool_results),
            "lastRole": last.get("role"),
            "imageCount": len(last_images),
            "imageUrlPrefix": (last_images[0][:32] if last_images else None),
            "imagePayloadChars": (len(last_images[0]) if last_images else 0),
            "userContentIsBlocks": isinstance(last_user.get("content"), list),
        }

        # 最后一条 user 正文（下面几处分流都看它）
        user_text = ""
        for m in reversed(messages):
            if m.get("role") == "user":
                user_text = text_of(m.get("content"))
                break
        entry["userText"] = user_text
        # 最后一条 assistant 正文（"接着写"那一幕要断言：续写请求里真的带上了已经说过的那半段）
        last_assistant = next(
            (text_of(m.get("content")) for m in reversed(messages) if m.get("role") == "assistant"),
            "",
        )
        entry["lastAssistantText"] = last_assistant[:200]

        # 0) 跨轮次的场景要先分流（它们要看"这是第几轮"，不能在下面"最后一条是 tool"处就收尾）
        if TITLE_ECHO_ASK in user_text:
            if assistant_tool_calls:
                entry["decision"] = "title_echo"
                self._record(entry)
                self._stream_text(TITLE_ECHO_TEXT)
            else:
                entry["decision"] = "title_first"
                self._record(entry)
                self._stream_text_and_tool(TITLE_FIRST_TEXT, "comfy_get_status", _args({}))
            return
        if WRAPUP_ASK in user_text:
            if not tools:
                # 没有工具可用：把调用写成正文（真机就是这么吐的）
                entry["decision"] = "wrapup_no_tools"
                self._record(entry)
                self._stream_text(RAW_TOOLCALL_TEXT)
            else:
                entry["decision"] = "wrapup_tool"
                self._record(entry)
                self._stream_tool("comfy_get_status", _args({}))
            return
        # 「限流截断」：第一轮正常说话 + 调工具；工具结果回填的那一轮**第一次**回 429（限流打断），
        # 之后（用户点重试）同样的请求正常收尾 —— 后端必须把第一轮已经说出去的内容留住。
        if FAILKEEP_ASK in user_text:
            if last.get("role") == "tool":
                if Handler.failkeep_limited:
                    entry["decision"] = "failkeep_final"
                    self._record(entry)
                    self._stream_text("重试之后把话说完：状态已查到，可以动手了。")
                else:
                    Handler.failkeep_limited = True
                    entry["decision"] = "failkeep_429"
                    self._record(entry)
                    # 限流是 **HTTP 状态码**（真机实据就是这么回来的），不是流里的错误帧
                    self._json({"error": {"message": "Upstream model provider is temporarily "
                                                     "unavailable. Please try again in a moment.",
                                          "type": "rate_limit_error"}}, 429)
            else:
                entry["decision"] = "failkeep_tool"
                self._record(entry)
                self._stream_text_and_tool(FAILKEEP_TEXT, "comfy_get_status", _args({}))
            return
        # 「中途断流」：第一轮跑一次工具（让 parts 非空），第二轮吐一半正文就掐断连接。
        if BREAK_ASK in user_text:
            if last.get("role") == "tool":
                entry["decision"] = "break_midstream"
                self._record(entry)
                self._stream_text_then_abort(BREAK_TAIL_TEXT)
            else:
                entry["decision"] = "break_tool"
                self._record(entry)
                self._stream_text_and_tool(BREAK_FIRST_TEXT, "comfy_get_status", _args({}))
            return

        # 1) 工具结果已回填 -> 用正文收尾（循环终止）
        if last.get("role") == "tool":
            replied = one_line(last.get("content"))
            entry["decision"] = "final_text"
            entry["replyPreview"] = replied
            self._record(entry)
            text = "工具已返回：%s。" % replied
            self._stream_text(text, prompt_tokens=sum(len(m.get("content") or "") for m in messages))
            return

        # 2.5) 输出被长度上限截断 → 后端应当**接着写**（用户建议 ②）：
        #      第二次请求的最后一条 user 就是那句"紧接中断处继续写"。
        if CONTINUE_MARKER in user_text:
            entry["decision"] = "continue"
            self._record(entry)
            self._stream_text(TAIL_TEXT, finish_reason="stop")
            return
        if TRUNCATE_ASK in user_text:
            entry["decision"] = "truncated"
            self._record(entry)
            self._stream_text(HEAD_TEXT, finish_reason="length")
            return

        for keyword, tool_name, arguments in SCENARIOS:
            if keyword in user_text:
                entry["decision"] = "tool:" + tool_name
                self._record(entry)
                self._stream_tool(tool_name, arguments)
                return

        entry["decision"] = "text"
        self._record(entry)
        self._stream_text("（假网关）收到：%s" % one_line(user_text, 40))

    # ------------------------------------------------------------------- SSE

    def _sse_start(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "keep-alive")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()

    def _chunk(self, text: str):
        data = text.encode("utf-8")
        self.wfile.write(b"%x\r\n" % len(data) + data + b"\r\n")
        self.wfile.flush()

    def _data(self, payload):
        self._chunk("data: " + json.dumps(payload, ensure_ascii=False) + "\n\n")

    def _sse_end(self):
        self._chunk("data: [DONE]\n\n")
        self.wfile.write(b"0\r\n\r\n")
        self.wfile.flush()

    def _envelope(self, delta, finish_reason=None, usage=None, response_id="chatcmpl-fake"):
        payload = {
            "id": response_id,
            "object": "chat.completion.chunk",
            "created": 0,
            "model": MODEL_ID,
            "choices": [{"index": 0, "delta": delta, "finish_reason": finish_reason}],
        }
        if usage is not None:
            payload["usage"] = usage
        return payload

    def _usage(self, prompt_tokens, completion_tokens):
        return {
            "prompt_tokens": prompt_tokens,
            "completion_tokens": completion_tokens,
            "total_tokens": prompt_tokens + completion_tokens,
        }

    def _stream_text(self, text: str, prompt_tokens: int = 12, finish_reason: str = "stop"):
        self._sse_start()
        self._data(self._envelope({"role": "assistant", "content": ""}))
        # 正文也切成两片，顺便覆盖 text.delta 的拼接
        mid = max(1, len(text) // 2)
        for piece in (text[:mid], text[mid:]):
            if piece:
                self._data(self._envelope({"content": piece}))
        self._data(self._envelope({}, finish_reason=finish_reason,
                                  usage=self._usage(prompt_tokens, len(text))))
        self._sse_end()

    def _stream_tool(self, name: str, arguments: str):
        call_id = self._next_call_id(name)
        pieces = split_arguments(arguments, 4)
        self._sse_start()
        self._data(self._envelope({"role": "assistant", "content": ""}))
        # 第一片：index + id + type + function.name + 空 arguments
        self._data(self._envelope({"tool_calls": [{
            "index": 0,
            "id": call_id,
            "type": "function",
            "function": {"name": name, "arguments": ""},
        }]}))
        # 后续片：只有 index + arguments 片段
        for piece in pieces:
            self._data(self._envelope({"tool_calls": [{
                "index": 0,
                "function": {"arguments": piece},
            }]}))
        self._data(self._envelope({}, finish_reason="tool_calls",
                                  usage=self._usage(24, len(arguments))))
        self._sse_end()

    def _stream_text_then_abort(self, text: str):
        """吐一片正文之后**掐断连接**（不写 [DONE]、也不收尾 chunked）—— 模拟"流到一半被截断"。

        真机上是网关 / 网络在流中间断掉。后端这时候必须把已经流出去的那半段保住
        （正文 + 有序块都要），否则前端在 parts 非空时只渲染 parts，
        用户就是"直接看不到它已经回复完的内容"。
        """
        self._sse_start()
        self._data(self._envelope({"role": "assistant", "content": ""}))
        mid = max(1, len(text) // 2)
        for piece in (text[:mid], text[mid:]):
            if piece:
                self._data(self._envelope({"content": piece}))
        self.wfile.flush()
        # 不写终结块（`0\r\n\r\n`）就断开 → 客户端的 chunked 读取会遇到"传输提前结束"
        self.close_connection = True

    def _stream_text_and_tool(self, text: str, name: str, arguments: str):
        """一轮里**既有正文又有工具调用**（真机常见：先说一句再调工具）。"""
        call_id = self._next_call_id(name)
        pieces = split_arguments(arguments, 4)
        self._sse_start()
        self._data(self._envelope({"role": "assistant", "content": ""}))
        mid = max(1, len(text) // 2)
        for piece in (text[:mid], text[mid:]):
            if piece:
                self._data(self._envelope({"content": piece}))
        self._data(self._envelope({"tool_calls": [{
            "index": 0,
            "id": call_id,
            "type": "function",
            "function": {"name": name, "arguments": ""},
        }]}))
        for piece in pieces:
            self._data(self._envelope({"tool_calls": [{
                "index": 0,
                "function": {"arguments": piece},
            }]}))
        self._data(self._envelope({}, finish_reason="tool_calls",
                                  usage=self._usage(24, len(arguments))))
        self._sse_end()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=8799)
    parser.add_argument("--host", default="127.0.0.1")
    args = parser.parse_args()

    ThreadingHTTPServer.daemon_threads = True
    server = ThreadingHTTPServer((args.host, args.port), Handler)
    print("[fake-openai] listening on http://%s:%d/v1 (model=%s)"
          % (args.host, args.port, MODEL_ID), flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
