#!/usr/bin/env python3
"""M0 spike: kiểm chứng `claude` CLI trên máy công ty trước khi viết app.

Chỉ dùng thư viện chuẩn Python 3. Chạy:
    python3 spike/spike.py --repo ~/code/some-company-repo
Kết quả: spike-report-<giờ>.json và .md trong thư mục hiện tại.
Báo cáo không chứa nội dung code hay chat, chỉ ok/lỗi, thời gian, chi phí.
"""
import argparse
import datetime as dt
import glob
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import uuid

HERE = os.path.dirname(os.path.abspath(__file__))
MCP_SCRIPT = os.path.join(HERE, "claudeteam_mcp.py")


def find_claude(explicit=None):
    if explicit:
        return explicit
    for p in [shutil.which("claude"),
              os.path.expanduser("~/.local/bin/claude"),
              os.path.expanduser("~/.claude/local/claude"),
              "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]:
        if p and os.path.exists(p):
            return p
    return None


class Session:
    """Một process `claude -p` stream-json giữ sống, gửi nhiều lượt."""

    def __init__(self, claude, cwd, extra_args=None, env=None, resume=None):
        args = [claude, "-p", "--input-format", "stream-json",
                "--output-format", "stream-json", "--verbose"]
        if resume:
            args += ["--resume", resume]
        args += extra_args or []
        self.proc = subprocess.Popen(args, cwd=cwd, env=env, stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                     text=True, bufsize=1)
        self.events = []
        self.session_id = resume
        self.init = None
        self._cv = threading.Condition()
        self._results = 0
        self.stderr = []
        threading.Thread(target=self._read, daemon=True).start()
        threading.Thread(target=self._read_err, daemon=True).start()

    def _read(self):
        for line in self.proc.stdout:
            try:
                ev = json.loads(line)
            except json.JSONDecodeError:
                continue
            with self._cv:
                self.events.append(ev)
                if ev.get("type") == "system" and ev.get("subtype") == "init":
                    self.init = ev
                if ev.get("session_id"):
                    self.session_id = ev["session_id"]
                if ev.get("type") == "result":
                    self._results += 1
                self._cv.notify_all()
        with self._cv:
            self._cv.notify_all()

    def _read_err(self):
        for line in self.proc.stderr:
            self.stderr.append(line.rstrip()[:300])

    def send(self, text, timeout=180):
        """Gửi một tin, chờ event `result` của lượt đó. Trả (result_event, giây)."""
        want = self._results + 1
        msg = {"type": "user", "message": {"role": "user", "content": text}}
        t0 = time.time()
        self.proc.stdin.write(json.dumps(msg) + "\n")
        self.proc.stdin.flush()
        with self._cv:
            ok = self._cv.wait_for(lambda: self._results >= want or self.proc.poll() is not None,
                                   timeout=timeout)
            res = [e for e in self.events if e.get("type") == "result"]
        if not ok or len(res) < want:
            return None, time.time() - t0
        return res[want - 1], time.time() - t0

    def retries(self):
        return [e for e in self.events if e.get("type") == "system" and e.get("subtype") == "api_retry"]

    def close(self, sig=None):
        if self.proc.poll() is None:
            if sig:
                self.proc.send_signal(sig)
            else:
                self.proc.stdin.close()
            try:
                self.proc.wait(timeout=30)
            except subprocess.TimeoutExpired:
                self.proc.kill()


def summarize_result(res, secs):
    if res is None:
        return {"ok": False, "error": "no_result", "secs": round(secs, 1)}
    ok = res.get("subtype") == "success" and not res.get("is_error")
    text = res.get("result") or ""
    u = res.get("usage") or {}
    cc = u.get("cache_creation") or {}
    out = {"ok": ok,
            "subtype": res.get("subtype"), "secs": round(secs, 1),
            "cost_usd": res.get("total_cost_usd"),
            "text": text[:80],
            "tokens": {"input": u.get("input_tokens", 0),
                       "cache_read": u.get("cache_read_input_tokens", 0),
                       "cache_write": u.get("cache_creation_input_tokens", 0),
                       "cache_write_1h": cc.get("ephemeral_1h_input_tokens", 0),
                       "cache_write_5m": cc.get("ephemeral_5m_input_tokens", 0)}}
    if not ok:
        out["error"] = text[:160] or res.get("subtype")
    return out


# ---------- Unix socket giả lập app ----------

class FakeApp:
    """Đóng vai app: nhận lời gọi từ claudeteam_mcp.py qua Unix socket."""

    def __init__(self, policy="allow"):
        self.dir = tempfile.mkdtemp(prefix="ct-sock-")
        os.chmod(self.dir, 0o700)
        self.path = os.path.join(self.dir, "app.sock")
        self.token = uuid.uuid4().hex
        self.policy = policy
        self.calls = []
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.bind(self.path)
        os.chmod(self.path, 0o600)
        self.sock.listen(8)
        threading.Thread(target=self._serve, daemon=True).start()

    def _serve(self):
        while True:
            try:
                conn, _ = self.sock.accept()
            except OSError:
                return
            threading.Thread(target=self._one, args=(conn,), daemon=True).start()

    def _one(self, conn):
        with conn:
            buf = b""
            while not buf.endswith(b"\n"):
                chunk = conn.recv(65536)
                if not chunk:
                    return
                buf += chunk
            req = json.loads(buf.decode())
            if req.get("token") != self.token:
                resp = {"id": req.get("id"), "ok": False, "error": "bad_token"}
            else:
                self.calls.append({"method": req.get("method"),
                                   "tool_name": (req.get("params") or {}).get("tool_name")})
                resp = {"id": req["id"], "ok": True, "result": self._answer(req)}
            conn.sendall((json.dumps(resp) + "\n").encode())

    def _answer(self, req):
        m, p = req.get("method"), req.get("params") or {}
        if m == "ping_app":
            return "pong from app: " + str(p.get("note", ""))
        if m == "permission_prompt":
            if self.policy == "allow":
                return {"behavior": "allow", "updatedInput": p.get("input") or {}}
            return {"behavior": "deny", "message": "spike: denied by policy"}
        return None

    def mcp_args(self, env_extra=None):
        cfg = {"mcpServers": {"claudeteam": {
            "command": sys.executable, "args": [MCP_SCRIPT],
            "env": {"CLAUDETEAM_SOCK": self.path, "CLAUDETEAM_TOKEN": self.token,
                    "CLAUDETEAM_THREAD_ID": "spike", **(env_extra or {})}}}}
        return ["--strict-mcp-config", "--mcp-config", json.dumps(cfg)]

    def close(self):
        self.sock.close()
        shutil.rmtree(self.dir, ignore_errors=True)


# ---------- Các bài kiểm tra ----------

def t_version(claude, **_):
    out = subprocess.run([claude, "--version"], capture_output=True, text=True, timeout=60)
    return {"ok": out.returncode == 0, "version": out.stdout.strip()}


def t_multiturn(claude, workdir, env=None, **_):
    s = Session(claude, workdir, env=env)
    turns = []
    for i, prompt in enumerate(["Reply with exactly: one",
                                "Reply with exactly: two",
                                "What were your two previous replies? Answer in 5 words max."]):
        turns.append(summarize_result(*s.send(prompt)))
    s.close()
    init = s.init or {}
    return {"ok": all(t["ok"] for t in turns), "turns": turns,
            "model": init.get("model"), "apiKeySource": init.get("apiKeySource"),
            "retries": len(s.retries()), "stderr_tail": s.stderr[-5:]}


def t_parallel(claude, workdir, n=3, **_):
    results = [None] * n

    def run(i):
        results[i] = t_multiturn(claude, workdir)

    t0 = time.time()
    ths = [threading.Thread(target=run, args=(i,)) for i in range(n)]
    for t in ths:
        t.start()
    for t in ths:
        t.join()
    return {"ok": all(r and r["ok"] for r in results), "n": n,
            "wall_secs": round(time.time() - t0, 1),
            "sessions": [{"ok": r["ok"], "retries": r["retries"],
                          "secs": [t["secs"] for t in r["turns"]]} for r in results]}


def t_mcp(claude, workdir, policy="allow", **_):
    """MCP qua Unix socket + --permission-prompt-tool, giống kiến trúc app."""
    app = FakeApp(policy=policy)
    env = dict(os.environ, ENABLE_TOOL_SEARCH="false")
    args = app.mcp_args() + [
        "--permission-prompt-tool", "mcp__claudeteam__permission_prompt",
        "--allowedTools", "mcp__claudeteam__ping_app",
        "--permission-mode", "default",
        # Rule "ask" thắng "allow" trong settings của người dùng, nên lệnh này luôn phải hỏi quyền
        # (lần chạy đầu trên máy công ty: settings đã cho phép Bash nên không hề gọi permission_prompt).
        "--settings", json.dumps({"permissions": {"ask": ["Bash(echo ct-spike:*)", "Bash(echo ct-spike*)"]}})]
    s = Session(claude, workdir, extra_args=args, env=env)
    r1 = summarize_result(*s.send("Call the ping_app tool with note 'spike', then reply with the tool result only."))
    r2 = summarize_result(*s.send("Run this exact shell command with the Bash tool: echo ct-spike-$((40+2)) ; then reply with its output only."))
    s.close()
    app.close()
    init = s.init or {}
    servers = init.get("mcp_servers") or []
    methods = [c["method"] for c in app.calls]
    perm_tools = [c["tool_name"] for c in app.calls if c["method"] == "permission_prompt"]
    ok = ("ping_app" in methods and "permission_prompt" in methods
          and (policy != "allow" or "ct-spike-42" in (r2.get("text") or "")))
    missing = []
    if "ping_app" not in methods:
        missing.append("không gọi ping_app (MCP có kết nối? xem mcp_servers)")
    if "permission_prompt" not in methods:
        missing.append("không gọi permission_prompt (rule ask trong --settings không có tác dụng?)")
    if policy == "allow" and "ct-spike-42" not in (r2.get("text") or ""):
        missing.append("lượt Bash không trả ct-spike-42: " + str(r2.get("text") or r2.get("error"))[:120])
    return {"ok": ok, "hint": "; ".join(missing) or None, "mcp_servers": servers,
            "tool_listed": "mcp__claudeteam__ping_app" in (init.get("tools") or []),
            "app_calls": methods, "permission_for": perm_tools,
            "ping_turn": r1, "bash_turn": r2}


def t_resume(claude, workdir, **_):
    word = "zebra" + uuid.uuid4().hex[:4]
    s = Session(claude, workdir)
    r1 = summarize_result(*s.send(f"Remember this code word: {word}. Reply with exactly: ok"))
    sid = s.session_id
    s.close(sig=signal.SIGTERM)
    files = glob.glob(os.path.expanduser(f"~/.claude/projects/*/{sid}.jsonl")) if sid else []
    s2 = Session(claude, workdir, resume=sid)
    r2 = summarize_result(*s2.send("What was the code word? Reply with the word only."))
    s2.close()
    return {"ok": r1["ok"] and r2["ok"] and word in (r2.get("text") or ""),
            "session_id_found": bool(sid), "transcript_found": bool(files),
            "same_session_id": s2.session_id == sid, "first": r1, "after_resume": r2}


def t_clean_env(claude, workdir, **_):
    """Giả lập app mở từ Finder: không có env của .zshrc."""
    env = {"HOME": os.environ["HOME"], "USER": os.environ.get("USER", ""),
           "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"}
    s = Session(claude, workdir, env=env)
    r = summarize_result(*s.send("Reply with exactly: pong"))
    s.close()
    shell_vars = [k for k in ("HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "NODE_EXTRA_CA_CERTS",
                              "ANTHROPIC_BASE_URL", "ANTHROPIC_API_KEY") if os.environ.get(k)]
    return {"ok": r["ok"], "turn": r, "vars_only_in_shell": shell_vars,
            "hint": None if r["ok"] else
            "Chuyển các biến trong vars_only_in_shell vào khối env của ~/.claude/settings.json",
            "stderr_tail": s.stderr[-5:]}


def t_worktree(claude, workdir, repo=None, **_):
    if not repo:
        return {"ok": None, "skipped": "không có --repo"}
    repo = os.path.abspath(os.path.expanduser(repo))

    def git(*a, cwd=repo):
        return subprocess.run(["git", *a], cwd=cwd, capture_output=True, text=True, timeout=300)

    info = {
        "submodules": os.path.exists(os.path.join(repo, ".gitmodules")),
        "lfs": "filter=lfs" in (open(os.path.join(repo, ".gitattributes")).read()
                                if os.path.exists(os.path.join(repo, ".gitattributes")) else ""),
        "hooks": [h for h in os.listdir(os.path.join(repo, ".git", "hooks"))
                  if not h.endswith(".sample")] if os.path.isdir(os.path.join(repo, ".git", "hooks")) else [],
    }
    branch = "claude-team/spike-" + uuid.uuid4().hex[:6]
    wt = tempfile.mkdtemp(prefix="ct-wt-")
    os.rmdir(wt)
    t0 = time.time()
    add = git("worktree", "add", "-b", branch, wt)
    info["add_secs"] = round(time.time() - t0, 1)
    info["add_ok"] = add.returncode == 0
    info["add_err"] = add.stderr.strip()[-300:] if add.returncode else None
    if info["add_ok"]:
        st = git("status", "--porcelain", cwd=wt)
        info["clean"] = st.returncode == 0 and st.stdout.strip() == ""
    git("worktree", "remove", "--force", wt)
    git("branch", "-D", branch)
    info["ok"] = info["add_ok"] and info.get("clean", False)
    return info


SHARED_PROMPT = ("You are part of ClaudeTeam. Follow the role and task given in the first user message. "
                 "This text must be identical in every session so the prompt cache is shared.")


def t_cache(claude, workdir, **_):
    """Cache có dùng chung giữa các phiên không (giống orchestrator và thread con ở worktree khác)."""
    base = ["--append-system-prompt", SHARED_PROMPT]
    env = dict(os.environ, ENABLE_TOOL_SEARCH="false", CLAUDE_CODE_PROMPT_CACHE_TTL="1h")
    other = tempfile.mkdtemp(prefix="ct-spike-other-")
    out = {}

    def first_turn(cwd, extra, label, prompt):
        s = Session(claude, cwd, extra_args=base + extra, env=env)
        r1 = summarize_result(*s.send(prompt))
        r2 = summarize_result(*s.send("Reply with exactly: again"))
        sid = s.session_id
        s.close()
        out[label] = {"first": r1, "second": r2}
        return sid

    excl = ["--exclude-dynamic-system-prompt-sections"]
    # A: "orchestrator" ở thư mục project. Hai lượt: lượt 2 phải đọc cache của lượt 1.
    sid_a = first_turn(workdir, excl, "a_same_session", "[role: orchestrator] Reply with exactly: a")
    # B: "thread con" ở thư mục khác, cùng cấu hình. Lượt đầu nên đọc cache system prompt của A.
    first_turn(other, excl, "b_other_dir_shared_prompt", "[role: thread t1] Reply with exactly: b")
    # C: như B nhưng không có --exclude-dynamic-system-prompt-sections, để so sánh.
    first_turn(other, [], "c_other_dir_no_exclude", "[role: thread t2] Reply with exactly: c")
    # D: fork phiên A (cùng thư mục): nên đọc gần như toàn bộ cache của A.
    if sid_a:
        s = Session(claude, workdir, extra_args=base + excl + ["--fork-session"], env=env, resume=sid_a)
        out["d_fork_of_a"] = {"first": summarize_result(*s.send("Reply with exactly: d"))}
        s.close()
    shutil.rmtree(other, ignore_errors=True)
    a2 = out["a_same_session"]["second"]["tokens"]
    b1 = out["b_other_dir_shared_prompt"]["first"]["tokens"]
    out["within_session_hit"] = a2["cache_read"] > 0
    out["cross_session_hit"] = b1["cache_read"] > 0
    out["one_hour_ttl_honored"] = any(
        v.get("first", {}).get("tokens", {}).get("cache_write_1h", 0) > 0 for v in out.values() if isinstance(v, dict))
    out["ok"] = out["within_session_hit"] and out["cross_session_hit"]
    if not out["ok"]:
        out["hint"] = ("cache_read = 0: proxy/gateway có thể đang bỏ cache_control hoặc header anthropic-beta"
                       if not out["within_session_hit"] else
                       "Không dùng chung cache giữa các phiên: so sánh b và c, kiểm tra phiên bản claude")
    return out


TESTS = [("version", t_version), ("multiturn", t_multiturn), ("parallel", t_parallel),
         ("mcp_permission", t_mcp), ("resume", t_resume), ("cache", t_cache), ("clean_env", t_clean_env),
         ("worktree", t_worktree)]


def first_error(r):
    """Lỗi đầu tiên tìm thấy trong kết quả lồng nhau, để ghi vào bảng."""
    if isinstance(r, dict):
        if r.get("error"):
            return r["error"]
        for v in r.values():
            e = first_error(v)
            if e:
                return e
    if isinstance(r, list):
        for v in r:
            e = first_error(v)
            if e:
                return e
    return None


def write_report(report, outdir):
    stamp = dt.datetime.now().strftime("%Y%m%d-%H%M%S")
    jpath = os.path.join(outdir, f"spike-report-{stamp}.json")
    with open(jpath, "w") as f:
        json.dump(report, f, indent=2, ensure_ascii=False)
    lines = [f"# Spike report {stamp}", "", f"claude: `{report.get('claude')}`", "",
             "| Test | Kết quả | Ghi chú |", "| --- | --- | --- |"]
    for name, r in report["tests"].items():
        mark = {True: "OK", False: "LỖI", None: "bỏ qua"}[r.get("ok")]
        note = (r.get("hint") or first_error(r) or r.get("skipped") or "") if r.get("ok") is not True else ""
        note = str(note).replace("|", "/").replace("\n", " ")
        lines.append(f"| {name} | {mark} | {note} |")
    mpath = jpath[:-5] + ".md"
    with open(mpath, "w") as f:
        f.write("\n".join(lines) + "\n")
    return jpath, mpath


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--claude", help="đường dẫn binary claude (mặc định tự dò)")
    ap.add_argument("--repo", help="repo git thật để thử git worktree")
    ap.add_argument("--only", help="chỉ chạy các test này, phân cách bằng dấu phẩy")
    ap.add_argument("--parallel", type=int, default=3)
    ap.add_argument("--out", default=".")
    a = ap.parse_args(argv)
    claude = find_claude(a.claude)
    if not claude:
        print("Không tìm thấy claude. Dùng --claude /đường/dẫn/claude", file=sys.stderr)
        return 2
    only = set(a.only.split(",")) if a.only else None
    workdir = tempfile.mkdtemp(prefix="ct-spike-")
    report = {"claude": claude, "started": dt.datetime.now().astimezone().isoformat(), "tests": {}}
    for name, fn in TESTS:
        if only and name not in only:
            continue
        print(f"[spike] {name} …", flush=True)
        try:
            r = fn(claude=claude, workdir=workdir, repo=a.repo, n=a.parallel)
        except Exception as e:
            r = {"ok": False, "error": f"{type(e).__name__}: {e}"[:300]}
        report["tests"][name] = r
        print(f"[spike] {name}: {'OK' if r.get('ok') else ('bỏ qua' if r.get('ok') is None else 'LỖI')}", flush=True)
    shutil.rmtree(workdir, ignore_errors=True)
    j, m = write_report(report, a.out)
    print(f"[spike] báo cáo: {m}")
    return 0 if all(r.get("ok") is not False for r in report["tests"].values()) else 1


if __name__ == "__main__":
    sys.exit(main())
