#!/usr/bin/env python3
"""claude giả lập cho test: nói stream-json như `claude -p`, gọi MCP server thật
từ --mcp-config. Không gọi mạng. Chỉ đủ để test spike.py và claudeteam_mcp.py."""
import json, os, re, subprocess, sys, time, uuid

args = sys.argv[1:]
if args == ["--version"]:
    print("9.9.9 (Fake Claude)")
    sys.exit(0)

def opt(name):
    return args[args.index(name) + 1] if name in args else None

sid = opt("--resume") or opt("--session-id") or str(uuid.uuid4())
store = os.path.expanduser(f"~/.claude/projects/-fake/{sid}.jsonl")
os.makedirs(os.path.dirname(store), exist_ok=True)
if opt("--resume") and not os.path.exists(store):
    sys.stderr.write(f"No conversation found with session ID: {sid}\n")
    sys.exit(1)
history = [json.loads(l) for l in open(store)] if os.path.exists(store) else []

mcp = None
tools = ["Bash", "Read"]
cfg = opt("--mcp-config")
if cfg:
    srv = json.loads(cfg)["mcpServers"]["claudeteam"]
    env = dict(os.environ, **srv.get("env", {}))
    mcp = subprocess.Popen([srv["command"], *srv["args"]], stdin=subprocess.PIPE,
                           stdout=subprocess.PIPE, text=True, env=env)
    _n = [0]
    def rpc(method, params=None):
        _n[0] += 1
        mcp.stdin.write(json.dumps({"jsonrpc": "2.0", "id": _n[0], "method": method, "params": params or {}}) + "\n")
        mcp.stdin.flush()
        return json.loads(mcp.stdout.readline())
    rpc("initialize", {"protocolVersion": "2025-06-18"})
    tools += ["mcp__claudeteam__" + t["name"] for t in rpc("tools/list")["result"]["tools"]]

def emit(ev):
    ev.setdefault("session_id", sid)
    sys.stdout.write(json.dumps(ev) + "\n")
    sys.stdout.flush()

emit({"type": "system", "subtype": "init", "tools": tools, "model": "fake",
      "apiKeySource": "none", "mcp_servers": [{"name": "claudeteam", "status": "connected"}] if mcp else []})

def call(name, arguments):
    r = rpc("tools/call", {"name": name, "arguments": arguments})["result"]
    return r["content"][0]["text"]

def answer(text):
    m = re.search(r"Reply with exactly: (\S+)", text)
    if "ping_app" in text and mcp:
        return call("ping_app", {"note": "spike"})
    if "Bash" in text:
        if mcp and opt("--permission-prompt-tool"):
            d = json.loads(call("permission_prompt", {"tool_name": "Bash", "input": {"command": "touch ct-spike"}}))
            return "ct-spike-42" if d.get("behavior") == "allow" else "denied"
        return "denied"
    if "code word" in text and "What" in text:
        for h in history:
            w = re.search(r"code word: (\w+)", h["u"])
            if w:
                return w.group(1)
        return "unknown"
    if "previous replies" in text:
        return " ".join(h["a"] for h in history[-2:])
    return m.group(1).rstrip(".") if m else "ok"

for line in sys.stdin:
    msg = json.loads(line)
    if msg.get("type") == "control_request":
        emit({"type": "control_response", "response": {"subtype": "success", "request_id": msg.get("request_id")}})
        continue
    if msg.get("type") != "user":
        continue
    text = msg["message"]["content"]
    if text == "CRASH":
        sys.exit(3)
    if text.startswith("SLOW"):
        time.sleep(1.0)
    a = answer(text)
    history.append({"u": text, "a": a})
    with open(store, "a") as f:
        f.write(json.dumps({"u": text, "a": a}) + "\n")
    if "TOOL LOOP" in text:
        # One turn with 6 API calls: each assistant message has its own usage (context ~300), result.usage sums them.
        for i in range(6):
            emit({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": a if i == 5 else ""}],
                  "usage": {"input_tokens": 10, "output_tokens": 5, "cache_read_input_tokens": 280 + i,
                            "cache_creation_input_tokens": 0}}})
        emit({"type": "result", "subtype": "success", "is_error": False, "result": a, "total_cost_usd": 0.0, "num_turns": 6,
              "usage": {"input_tokens": 60, "output_tokens": 30, "cache_read_input_tokens": 1695,
                        "cache_creation_input_tokens": 0}})
        continue
    emit({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": a}]}})
    emit({"type": "result", "subtype": "success", "is_error": False, "result": a, "total_cost_usd": 0.0,
          "usage": {"input_tokens": 10, "output_tokens": 5, "cache_read_input_tokens": 900,
                    "cache_creation_input_tokens": 90,
                    "cache_creation": {"ephemeral_1h_input_tokens": 90, "ephemeral_5m_input_tokens": 0}}})
