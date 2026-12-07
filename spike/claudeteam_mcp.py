#!/usr/bin/env python3
"""Bản thử của claudeteam-mcp: MCP server stdio, không giữ dữ liệu.

Mỗi lời gọi tool được chuyển nguyên sang app qua Unix socket
($CLAUDETEAM_SOCK), giao thức JSON từng dòng:
    -> {"id", "token", "method", "params"}
    <- {"id", "ok", "result" | "error"}
Bản Swift thật ở M1 sẽ giữ đúng giao thức này.
Chỉ dùng thư viện chuẩn của Python 3.
"""
import json
import os
import socket
import sys
import uuid

TOOLS = [
    {
        "name": "ping_app",
        "description": "Kiểm tra kết nối tới app ClaudeTeam. Gọi khi được yêu cầu ping app.",
        "inputSchema": {
            "type": "object",
            "properties": {"note": {"type": "string"}},
        },
    },
    {
        "name": "permission_prompt",
        "description": "Đích của --permission-prompt-tool: hỏi người dùng qua app.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "tool_name": {"type": "string"},
                "input": {"type": "object"},
                "tool_use_id": {"type": "string"},
            },
            "required": ["tool_name", "input"],
        },
    },
]


def call_app(method, params, timeout=300):
    path = os.environ.get("CLAUDETEAM_SOCK")
    if not path:
        raise RuntimeError("CLAUDETEAM_SOCK chưa đặt")
    req = {
        "id": str(uuid.uuid4()),
        "token": os.environ.get("CLAUDETEAM_TOKEN", ""),
        "method": method,
        "params": params,
        "thread_id": os.environ.get("CLAUDETEAM_THREAD_ID", ""),
    }
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(timeout)
        s.connect(path)
        s.sendall((json.dumps(req) + "\n").encode())
        buf = b""
        while not buf.endswith(b"\n"):
            chunk = s.recv(65536)
            if not chunk:
                break
            buf += chunk
    resp = json.loads(buf.decode() or "{}")
    if not resp.get("ok"):
        raise RuntimeError(resp.get("error") or "app_error")
    return resp.get("result")


def handle(msg):
    method = msg.get("method")
    params = msg.get("params") or {}
    if method == "initialize":
        return {
            "protocolVersion": params.get("protocolVersion", "2025-06-18"),
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "claudeteam", "version": "0.0.1-spike"},
        }
    if method == "ping":
        return {}
    if method == "tools/list":
        return {"tools": TOOLS}
    if method == "tools/call":
        name = params.get("name")
        args = params.get("arguments") or {}
        try:
            result = call_app(name, args)
        except Exception as e:  # lỗi trả về cho model đọc, không làm chết server
            return {"content": [{"type": "text", "text": f"error: {e}"}], "isError": True}
        if name == "permission_prompt":
            # Claude Code đọc chuỗi JSON {"behavior": "allow"|"deny", ...}
            text = json.dumps(result)
        else:
            text = result if isinstance(result, str) else json.dumps(result, ensure_ascii=False)
        return {"content": [{"type": "text", "text": text}]}
    raise KeyError(method)


def main():
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except json.JSONDecodeError:
            continue
        if "id" not in msg:  # notification, ví dụ notifications/initialized
            continue
        try:
            out = {"jsonrpc": "2.0", "id": msg["id"], "result": handle(msg)}
        except KeyError:
            out = {"jsonrpc": "2.0", "id": msg["id"],
                   "error": {"code": -32601, "message": f"method not found: {msg.get('method')}"}}
        sys.stdout.write(json.dumps(out) + "\n")
        sys.stdout.flush()


if __name__ == "__main__":
    main()
