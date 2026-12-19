"""Local stand-in for POST /v1/messages. Scripted by what the request is: look / tidy / help / hands.
Writes a line per request to LOG: what kind, model, sizes, shape checks. Never forwards anything."""
import json, sys, threading, http.server, time, hashlib
PORT, LOG, SCRIPT = int(sys.argv[1]), sys.argv[2], json.load(open(sys.argv[3], encoding="utf-8"))
state = {"look": 0, "look:haiku": 0, "look:sonnet": 0, "help": 0, "hands": 0, "tidy": 0}; lock = threading.Lock(); seen = {}
def log(o):
    with open(LOG, "a", encoding="utf-8") as f: f.write(json.dumps(o, ensure_ascii=False) + "\n")
def check(body):
    """What the real API would turn down."""
    bad = []
    m = body["messages"]
    if m[0]["role"] != "user": bad.append("first not user")
    open_calls = {}
    for i, t in enumerate(m):
        c = t["content"] if isinstance(t["content"], list) else [{"type": "text", "text": t["content"]}]
        if not c: bad.append(f"empty content {i}")
        for b in c:
            if b["type"] == "text" and not b["text"].strip(): bad.append(f"blank text {i}")
            if b["type"] == "image" and not b["source"]["data"]: bad.append("empty image")
        results = {b["tool_use_id"]: b for b in c if b["type"] == "tool_result"}
        if open_calls:
            if t["role"] != "user" or set(results) != set(open_calls): bad.append(f"unanswered calls at {i}")
            for k, b in results.items():
                if b.get("toolset_name") != open_calls.get(k): bad.append("toolset_name mismatch")
        elif results: bad.append(f"orphan results {i}")
        open_calls = {b["id"]: b.get("toolset_name") for b in c if b["type"] == "tool_use"} if t["role"] == "assistant" else {}
    if open_calls: bad.append("ends in unanswered calls")
    if body.get("tool_choice"): bad.append("tool_choice")
    if body["thinking"] != {"type": "adaptive"}: bad.append("thinking")
    if "haiku" in body["model"] and "fallbacks" in body: bad.append("fallbacks on haiku")
    if "haiku" not in body["model"] and body.get("fallbacks") != "default": bad.append("no fallbacks")
    # every picture has a line of its own right before it, and the pictures come before the words
    c = m[0]["content"] if isinstance(m[0]["content"], list) else []
    pics = [i for i, b in enumerate(c) if b["type"] == "image"]
    if len(pics) > 1 and any(i == 0 or c[i - 1]["type"] != "text" for i in pics): bad.append("picture without a label")
    if pics and c[-1]["type"] != "text": bad.append("words not last")
    return bad
def sizes(body):
    """(label, width x height, tokens) of every picture in the first message."""
    import base64, struct
    out = []
    c = body["messages"][0]["content"] if isinstance(body["messages"][0]["content"], list) else []
    for i, b in enumerate(c):
        if b["type"] != "image": continue
        raw = base64.b64decode(b["source"]["data"]); w = h = 0; k = 2
        while k < len(raw) - 9:                         # JPEG: find the frame header
            if raw[k] != 0xFF: break
            mark = raw[k + 1]; size = struct.unpack(">H", raw[k + 2:k + 4])[0]
            if 0xC0 <= mark <= 0xCF and mark not in (0xC4, 0xC8, 0xCC): h, w = struct.unpack(">HH", raw[k + 5:k + 9]); break
            k += 2 + size
        label = c[i - 1]["text"] if i and c[i - 1]["type"] == "text" else ""
        out.append([label, f"{w}x{h}", -(-w // 28) * -(-h // 28), len(raw) // 1024])
    return out
import os
NEEDLES = [n for n in os.environ.get("STUB_NEEDLES", "").split("|") if n]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        props = (body.get("output_config", {}).get("format") or {}).get("schema", {}).get("properties", {})
        tools = [t.get("name") or t["type"] for t in body.get("tools", [])]
        kind = "look" if "needs_help" in props else "tidy" if "day_summary" in props else "hands" if any(t.startswith("computer_toolset") for t in tools) else "help"
        own = kind + (":haiku" if "haiku" in body["model"] else ":sonnet") if kind == "look" else kind
        if own not in SCRIPT: own = kind
        with lock:
            n = state[own]; state[own] += 1
        steps = SCRIPT.get(own, []); step = steps[min(n, len(steps) - 1)] if steps else {"status": 500}
        sysm = body["system"][0]["text"]
        first = hashlib.sha1(json.dumps([body["system"], body.get("tools"), body["messages"][0]], sort_keys=True).encode()).hexdigest()[:8]
        imgs = sum(1 for t in body["messages"] if isinstance(t["content"], list) for b in t["content"] for x in ([b] + (b["content"] if b["type"] == "tool_result" and isinstance(b["content"], list) else [])) if x["type"] == "image")
        last = body["messages"][-1]["content"]
        tail = last if isinstance(last, str) else " | ".join(b.get("text") or (json.dumps(b.get("content"), ensure_ascii=False)[:160] if b["type"] == "tool_result" else f"<{b['type']}>") for b in last)
        log({"t": round(time.time(), 3), "kind": kind, "n": n, "model": body["model"], "effort": body["output_config"]["effort"], "version": self.headers.get("anthropic-version"), "beta": self.headers.get("anthropic-beta"),
             "key": self.headers.get("x-api-key"), "messages": len(body["messages"]), "images": imgs, "kb": int(self.headers["Content-Length"]) // 1024, "prefix": first, "tools": tools, "system": len(sysm), "has": [n for n in NEEDLES if n in json.dumps(body, ensure_ascii=False)], "bad": check(body), "pics": sizes(body) if kind == "look" else None, "cached": sum(1 for b in body["system"] if b.get("cache_control")), "tail": tail[-1400:]})
        if step.get("delay"): time.sleep(step["delay"])
        if step.get("status", 200) != 200:
            data = json.dumps({"type": "error", "error": {"type": step.get("error", "api_error"), "message": "stub"}}).encode()
            self.send_response(step["status"]); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data); return
        self.send_response(200); self.send_header("Content-Type", "text/event-stream"); self.end_headers()
        def ev(o):
            self.wfile.write(f"event: {o['type']}\ndata: {json.dumps(o, ensure_ascii=False)}\n\n".encode()); self.wfile.flush()
        try:
            ev({"type": "message_start", "message": {"id": "m", "model": body["model"], "role": "assistant", "content": [], "usage": {"input_tokens": 400, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 1500, "output_tokens": 1}}})
            blocks = step.get("blocks") or [{"type": "text", "text": json.dumps(step["json"], ensure_ascii=False)}]
            for i, b in enumerate(blocks):
                b = dict(b)
                if b["type"] == "text":
                    cites = b.pop("citations", [])
                    ev({"type": "content_block_start", "index": i, "content_block": {"type": "text", "text": ""}})
                    for k in range(0, len(b["text"]), 9):
                        ev({"type": "content_block_delta", "index": i, "delta": {"type": "text_delta", "text": b["text"][k:k + 9]}})
                        if step.get("slow"): time.sleep(step["slow"])
                    for c in cites: ev({"type": "content_block_delta", "index": i, "delta": {"type": "citations_delta", "citation": c}})
                elif b["type"] in ("tool_use", "server_tool_use"):
                    inp = b.pop("input"); ev({"type": "content_block_start", "index": i, "content_block": {**b, "input": {}}})
                    raw = json.dumps(inp, ensure_ascii=False)
                    for k in range(0, len(raw), 11): ev({"type": "content_block_delta", "index": i, "delta": {"type": "input_json_delta", "partial_json": raw[k:k + 11]}})
                elif b["type"] == "thinking":
                    ev({"type": "content_block_start", "index": i, "content_block": {"type": "thinking", "thinking": "", "signature": ""}})
                    ev({"type": "content_block_delta", "index": i, "delta": {"type": "signature_delta", "signature": b["signature"]}})
                else: ev({"type": "content_block_start", "index": i, "content_block": b})
                ev({"type": "content_block_stop", "index": i})
            stop = step.get("stop") or ("tool_use" if any(b["type"] == "tool_use" for b in blocks) else "end_turn")
            ev({"type": "message_delta", "delta": {"stop_reason": stop}, "usage": {"output_tokens": 300, "server_tool_use": {"web_search_requests": step.get("searches", 0)}}})
            ev({"type": "message_stop"})
        except BrokenPipeError: log({"kind": kind, "n": n, "hung_up": True})
http.server.ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
