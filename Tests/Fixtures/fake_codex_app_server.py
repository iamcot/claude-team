#!/usr/bin/env python3
"""Fake `codex app-server` (JSON-RPC over stdio, no "jsonrpc" field) for CodexHost tests.

Threads are stored as files in $HOME/codex-threads/<id> (one prompt per line).
Prompts (after the app's [now …] line and role block):
  "say X"    -> streams X as deltas, then the agent message X
  "run"      -> asks approval for `rm -rf build`, runs it if accepted, answers "ran:<decision>"
  "sleep"    -> waits; turn/steer adds "steered:<text>" messages; turn/interrupt ends the turn as interrupted
  "fail"     -> turn fails with "model unavailable"
  "history"  -> agent message with the earlier prompts joined by "|"
"""
import json, os, sys, uuid

home = os.environ.get("HOME", "/tmp")
store = os.path.join(home, "codex-threads")
os.makedirs(store, exist_ok=True)
with open(os.path.join(home, "codex-args.json"), "w") as f:
    json.dump(sys.argv[1:], f)

def send(o):
    sys.stdout.write(json.dumps(o) + "\n")
    sys.stdout.flush()

def read():
    line = sys.stdin.readline()
    if not line:
        sys.exit(0)
    return json.loads(line)

def clean(text):
    lines = [l for l in text.splitlines() if not l.startswith("[now ")]
    t = "\n".join(lines)
    if "</claudeteam-role>" in t:
        t = t.split("</claudeteam-role>", 1)[1]
    return t.strip()

total = {"totalTokens": 0, "inputTokens": 0, "cachedInputTokens": 0, "outputTokens": 0, "reasoningOutputTokens": 0}
turn_n = 0

def usage(tid, turn):
    total["inputTokens"] += 1000
    total["cachedInputTokens"] += 600
    total["outputTokens"] += 50
    send({"method": "thread/tokenUsage/updated", "params": {"threadId": tid, "turnId": turn,
          "tokenUsage": {"total": dict(total), "last": dict(total), "modelContextWindow": None}}})

def agent(tid, turn, text, item="msg"):
    send({"method": "item/started", "params": {"threadId": tid, "turnId": turn, "startedAtMs": 0,
          "item": {"type": "agentMessage", "id": item, "text": ""}}})
    for i in range(0, len(text), 3):
        send({"method": "item/agentMessage/delta", "params": {"threadId": tid, "turnId": turn, "itemId": item, "delta": text[i:i+3]}})
    send({"method": "item/completed", "params": {"threadId": tid, "turnId": turn, "completedAtMs": 0,
          "item": {"type": "agentMessage", "id": item, "text": text}}})

def complete(tid, turn, status="completed", error=None):
    usage(tid, turn)
    send({"method": "turn/completed", "params": {"threadId": tid,
          "turn": {"id": turn, "items": [], "status": status, "error": error, "durationMs": 5}}})

def record(tid, text):
    with open(os.path.join(store, tid), "a") as f:
        f.write(text.replace("\n", " ") + "\n")

def history(tid):
    with open(os.path.join(store, tid)) as f:
        return [l.rstrip("\n") for l in f if l.strip()]

while True:
    msg = read()
    method, rid, params = msg.get("method"), msg.get("id"), msg.get("params") or {}
    if method == "initialize":
        send({"id": rid, "result": {"userAgent": "fake"}})
    elif method == "initialized":
        pass
    elif method == "thread/start":
        tid = str(uuid.uuid4())
        open(os.path.join(store, tid), "w").close()
        with open(os.path.join(home, "thread-start.json"), "w") as f:
            json.dump(params, f)
        send({"id": rid, "result": {"thread": {"id": tid}, "model": params.get("model") or "fake-model",
              "approvalPolicy": params.get("approvalPolicy")}})
        send({"method": "thread/started", "params": {"thread": {"id": tid}}})
    elif method == "thread/resume":
        tid = params.get("threadId")
        if not os.path.exists(os.path.join(store, tid)):
            send({"id": rid, "error": {"code": -32600, "message": "no rollout found for thread id " + tid}})
        else:
            send({"id": rid, "result": {"thread": {"id": tid}, "model": "fake-model"}})
    elif method == "turn/start":
        tid = params["threadId"]
        text = clean(params["input"][0]["text"])
        before = history(tid)
        record(tid, text)
        turn_n += 1
        turn = "turn-%d" % turn_n
        send({"id": rid, "result": {"turn": {"id": turn, "items": [], "status": "inProgress"}}})
        send({"method": "turn/started", "params": {"threadId": tid, "turn": {"id": turn, "items": [], "status": "inProgress"}}})
        if text.startswith("say "):
            agent(tid, turn, text[4:])
            complete(tid, turn)
        elif text == "history":
            agent(tid, turn, "|".join(before))
            complete(tid, turn)
        elif text == "fail":
            complete(tid, turn, "failed", {"message": "model unavailable"})
        elif text == "run":
            item = {"type": "commandExecution", "id": "cmd1", "command": "rm -rf build", "cwd": "/", "status": "inProgress",
                    "commandActions": [], "aggregatedOutput": None, "exitCode": None}
            send({"method": "item/started", "params": {"threadId": tid, "turnId": turn, "startedAtMs": 0, "item": item}})
            send({"id": "srv-1", "method": "item/commandExecution/requestApproval",
                  "params": {"threadId": tid, "turnId": turn, "itemId": "cmd1", "startedAtMs": 0, "command": "rm -rf build"}})
            while True:
                r = read()
                if r.get("id") == "srv-1" and "method" not in r:
                    decision = r["result"]["decision"]
                    break
            done = dict(item)
            if decision == "accept":
                done.update(status="completed", aggregatedOutput="", exitCode=0)
            else:
                done.update(status="declined")
            send({"method": "item/completed", "params": {"threadId": tid, "turnId": turn, "completedAtMs": 0, "item": done}})
            agent(tid, turn, "ran:" + decision)
            complete(tid, turn)
        elif text == "sleep":
            n = 0
            while True:
                r = read()
                if r.get("method") == "turn/steer":
                    n += 1
                    s = clean(r["params"]["input"][0]["text"])
                    record(tid, s)
                    send({"id": r["id"], "result": {"turnId": turn}})
                    agent(tid, turn, "steered:" + s, item="steer%d" % n)
                elif r.get("method") == "turn/interrupt":
                    send({"id": r["id"], "result": {}})
                    complete(tid, turn, "interrupted")
                    break
        else:
            agent(tid, turn, "ok: " + text)
            complete(tid, turn)
    elif rid is not None and method:
        send({"id": rid, "error": {"code": -32601, "message": "unknown method " + method}})
