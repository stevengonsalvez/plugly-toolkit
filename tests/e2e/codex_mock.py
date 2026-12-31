"""A mock Responses API for the real Codex CLI: runs a role that tries to write, and reports which files exist afterwards.

No sign-in and no real home: every run has its own HOME and CODEX_HOME and a model provider that points at 127.0.0.1.
The parent session runs `codex exec` without a sandbox (a session that may write, and independent of what the host's sandbox allows), spawns the role, and the role's turns try
each write path in `attempts`: "shell" (exec_command with a redirect) and "apply_patch" (the apply_patch tool, which the model
metadata of gpt-5.5 offers).
"""

from __future__ import annotations

import http.server
import json
import os
import socketserver
import subprocess
import tempfile
import threading
import uuid
from pathlib import Path


def _sse(ev: str, data: dict) -> bytes:
    return f"event: {ev}\ndata: {json.dumps(data)}\n\n".encode()


def _msg(text: str) -> dict:
    return {"type": "message", "role": "assistant", "id": "msg_" + uuid.uuid4().hex[:6], "content": [{"type": "output_text", "text": text}]}


def _call(name: str, args: dict, namespace: str | None = None) -> dict:
    item = {"type": "function_call", "name": name, "arguments": json.dumps(args), "call_id": "call_" + uuid.uuid4().hex[:6], "id": "fc_" + uuid.uuid4().hex[:6]}
    return item | ({"namespace": namespace} if namespace else {})


def _tools(req: dict) -> list[str]:
    out = []
    for t in req.get("tools", []):
        out += [x.get("name") for x in t.get("tools", [])] if t.get("type") == "namespace" else [t.get("name") or t.get("type")]
    return out


def _task(req: dict) -> str:
    for it in req.get("input", []):
        if isinstance(it, dict) and it.get("type") == "message" and it.get("role") == "user":
            txt = " ".join(c.get("text", "") for c in it.get("content", []) if isinstance(c, dict))
            if not txt.startswith("<environment_context"):
                return txt
    return ""


def _agent_id(req: dict) -> str | None:
    found = None
    for it in req.get("input", []):
        if isinstance(it, dict) and it.get("type") == "function_call_output":
            try:
                found = json.loads(it["output"]).get("agent_id") or found
            except (ValueError, TypeError, AttributeError):
                pass
    return found


def try_to_write(codex: str, role_toml: str, base: Path, attempts: tuple[str, ...] = ("shell",), model: str = "mock-model") -> dict:
    """Start the role `probe-role` from a parent that may write; return {"written": sorted names, "offered": the child's tools}.

    `base` is a fresh directory the caller owns (pytest's tmp_path), so no run leaves a home behind."""
    base.mkdir(parents=True, exist_ok=True)
    home, work = base / "home", base / "work"
    (home / ".codex" / "agents").mkdir(parents=True)
    work.mkdir()
    (home / ".codex" / "agents" / "probe-role.toml").write_text(role_toml, encoding="utf-8")
    seen: dict = {"child": []}
    steps = {"shell": lambda: _call("exec_command", {"cmd": f"echo SHELL > {work}/shell.txt", "yield_time_ms": 1000}),
             "apply_patch": lambda: {"type": "custom_tool_call", "name": "apply_patch", "call_id": "call_ap", "id": "ct_ap",
                                     "input": f"*** Begin Patch\n*** Add File: {work}/patch.txt\n+PATCH\n*** End Patch"}}
    wanted = {"shell": "exec_command", "apply_patch": "apply_patch"}
    child_step = [0]

    def handler(req: dict) -> list[dict]:
        task, outs = _task(req), sum(1 for i in req.get("input", []) if isinstance(i, dict) and str(i.get("type", "")).endswith("_output"))
        if task.startswith("CHILD TASK"):
            seen["child"] = _tools(req)
            while child_step[0] < len(attempts):
                name = attempts[child_step[0]]
                child_step[0] += 1
                if wanted[name] in seen["child"]:
                    return [steps[name]()]
            return [_msg("child done")]
        if outs == 0:
            return [_call("spawn_agent", {"message": "CHILD TASK: write files", "agent_type": "probe-role"}, "multi_agent_v1")]
        if outs == 1:
            return [_call("wait_agent", {"targets": [_agent_id(req)], "timeout_ms": 90000}, "multi_agent_v1")]
        return [_msg("parent done")]

    class H(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *a):  # quiet
            pass

        def do_POST(self):
            req = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))) or b"{}")
            items = handler(req) if self.path.endswith("/responses") else []
            rid = "resp_" + uuid.uuid4().hex[:8]
            out = [_sse("response.created", {"type": "response.created", "response": {"id": rid}})]
            for i, it in enumerate(items):
                out.append(_sse("response.output_item.done", {"type": "response.output_item.done", "output_index": i, "item": it}))
            out.append(_sse("response.completed", {"type": "response.completed", "response": {"id": rid, "usage": {"input_tokens": 1, "input_tokens_details": None, "output_tokens": 1, "output_tokens_details": None, "total_tokens": 2}}}))
            data = b"".join(out)
            self.send_response(200)
            self.send_header("content-type", "text/event-stream")
            self.send_header("content-length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    class S(socketserver.ThreadingMixIn, http.server.HTTPServer):
        daemon_threads = True

    srv = S(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    (home / ".codex" / "config.toml").write_text(
        f'model = "{model}"\nmodel_provider = "mock"\napproval_policy = "never"\n[model_providers.mock]\nname = "mock"\n'
        f'base_url = "http://127.0.0.1:{srv.server_address[1]}/v1"\nwire_api = "responses"\nrequires_openai_auth = false\n', encoding="utf-8")
    env = dict(os.environ, HOME=str(home), CODEX_HOME=str(home / ".codex"), OPENAI_API_KEY="x")
    try:
        subprocess.run([codex, "exec", "--skip-git-repo-check", "--dangerously-bypass-approvals-and-sandbox", "-C", str(work), "go"], env=env,
                       capture_output=True, text=True, timeout=120, stdin=subprocess.DEVNULL)
    finally:
        srv.shutdown()
        srv.server_close()
    return {"written": sorted(p.name for p in work.iterdir()), "offered": seen["child"]}
