#!/usr/bin/env python3
"""Fake `codex exec --json` for CodexHost tests: prints the JSONL events of one turn.

Prompt from stdin (`-`). `resume <id>` continues a session stored in $HOME/codex-sessions/<id>.
Prompts:
  "say X"     -> agent message X
  "run"       -> a command_execution item, then "ran"
  "sleep"     -> sleeps 30 s (for interrupt tests)
  "fail"      -> turn.failed
  "history"   -> agent message with the earlier prompts joined by "|"
Resume of an unknown id: exit 1 with no output (like a missing session).
"""
import json, os, sys, time, uuid

args = sys.argv[1:]
home = os.environ.get("HOME", "/tmp")
store = os.path.join(home, "codex-sessions")
os.makedirs(store, exist_ok=True)

resume = None
if "resume" in args:
    i = args.index("resume")
    resume = args[i + 1]

prompt = sys.stdin.read().strip()
# Drop the app's [now …] line and role block.
lines = [l for l in prompt.splitlines() if not l.startswith("[now ")]
prompt = "\n".join(lines)
if "</claudeteam-role>" in prompt:
    prompt = prompt.split("</claudeteam-role>", 1)[1]
prompt = prompt.strip()

def emit(o):
    print(json.dumps(o), flush=True)

if resume:
    path = os.path.join(store, resume)
    if not os.path.exists(path):
        print("Error: no session found", file=sys.stderr)
        sys.exit(1)
    tid = resume
else:
    tid = str(uuid.uuid4())
    path = os.path.join(store, tid)
    open(path, "w").close()

with open(path) as f:
    history = [l.rstrip("\n") for l in f if l.strip()]
with open(path, "a") as f:
    f.write(prompt + "\n")

with open(os.path.join(home, "codex-args.json"), "w") as f:
    json.dump(args, f)

emit({"type": "thread.started", "thread_id": tid})
emit({"type": "turn.started"})
usage = {"input_tokens": 1000, "cached_input_tokens": 600, "output_tokens": 50, "reasoning_output_tokens": 10}

if prompt == "fail":
    emit({"type": "turn.failed", "error": {"message": "model unavailable"}})
    sys.exit(1)
if prompt == "sleep":
    time.sleep(30)
    sys.exit(0)
if prompt == "run":
    emit({"type": "item.started", "item": {"id": "item_0", "type": "command_execution", "command": "ls", "aggregated_output": "", "exit_code": None, "status": "in_progress"}})
    emit({"type": "item.completed", "item": {"id": "item_0", "type": "command_execution", "command": "ls", "aggregated_output": "a\nb\n", "exit_code": 0, "status": "completed"}})
    emit({"type": "item.completed", "item": {"id": "item_1", "type": "file_change", "changes": [{"path": "notes.md", "kind": "add"}], "status": "completed"}})
    text = "ran"
elif prompt.startswith("say "):
    text = prompt[4:]
elif prompt == "history":
    text = "|".join(history)
else:
    text = "ok: " + prompt
emit({"type": "item.completed", "item": {"id": "item_9", "type": "agent_message", "text": text}})
emit({"type": "turn.completed", "usage": usage})
