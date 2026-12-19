"""Summary of suite.sh runs: times from the app's own trace lines, what reached the model from the stand-in server's log."""
import json, sys, os, re, glob, datetime, statistics
B = os.environ.get("ATFM_BENCH_OUT") or os.path.join(os.environ.get("TMPDIR", "/tmp"), "atfm-assistant-bench"); tag = sys.argv[1]
LINE = re.compile(r'^(\d{4}-\d\d-\d\d) (\d\d:\d\d:\d\d\.\d{3}) ATFM\[[^\]]*\] ATFM assistant: (.*)$')
def trace(run):
    out = []
    for l in open(os.path.join(run, "app.log"), encoding="utf-8", errors="replace"):
        m = LINE.match(l.rstrip("\n"))
        if m: out.append((datetime.datetime.strptime(m.group(1) + " " + m.group(2), "%Y-%m-%d %H:%M:%S.%f").timestamp(), m.group(3)))
    return out
def reqs(run):
    p = os.path.join(run, "req.log")
    return [json.loads(l) for l in open(p, encoding="utf-8")] if os.path.exists(p) else []
def first(tr, start, t0=0): return next((t for t, m in tr if t >= t0 and m.startswith(start)), None)
def pct(v, q):
    v = sorted(v); k = (len(v) - 1) * q; lo = int(k); hi = min(lo + 1, len(v) - 1)
    return v[lo] + (v[hi] - v[lo]) * (k - lo)
def show(name, values, unit="s"):
    values = [v for v in values if v is not None]
    if not values: return print(f"  {name}: no samples")
    print(f"  {name}: n={len(values)} p50={pct(values, .5):.3f}{unit} p95={pct(values, .95):.3f}{unit} min={min(values):.3f} max={max(values):.3f}")
runs = lambda s: sorted(glob.glob(os.path.join(B, tag, s + "-*")))
for scen in ("A-old", "A-new"):
    rs = runs(scen)
    if not rs: continue
    print(f"[{scen}] one action per turn, look after each ({len(rs)} runs)")
    dur, n, bad = [], [], 0
    for r in rs:
        tr = trace(r); a = first(tr, "control begin"); b = first(tr, "control end: done")
        dur.append(b - a if a and b else None); q = reqs(r); n.append(sum(1 for x in q if x["kind"] == "hands")); bad += sum(len([e for e in (x.get("bad") or []) if e != "words not last"]) for x in q)
    show("permission → task finished", dur); print(f"  requests to the model per task: {n}   shape errors: {bad}")
rs = runs("B")
if rs:
    print(f"[B] a touch while the model is thinking ({len(rs)} runs)")
    lag, late = [], 0
    for r in rs:
        tr = trace(r); p = first(tr, "PLAY idle:0")
        if p is None: lag.append(None); continue
        touch = p - 0.05                                   # the play logs its step 50 ms after doing it
        end = first(tr, "control end", touch - 0.2); lag.append(end - touch if end else None)
        late += sum(1 for t, m in tr if t > touch and re.match(r"(down|up|drag|key|type|scroll)", m))
    show("touch → control stopped", lag); print(f"  input events posted after the touch: {late}")
rs = runs("C")
if rs:
    print(f"[C] stopped while the left button is held ({len(rs)} runs)")
    for r in rs:
        tr = trace(r); d = sum(1 for _, m in tr if m.startswith("down ")); u = sum(1 for _, m in tr if m.startswith("up "))
        s = first(tr, "PLAY stop"); rel = next((t for t, m in tr if s and t > s - 0.1 and m.startswith("up ")), None)
        print(f"  downs={d} ups={u} left held at the end={d - u}" + (f"  released {rel - (s - 0.05):.3f}s after stop" if rel and s else ""))
rs = runs("D")
if rs:
    print(f"[D] the front app changes while the model decides where to click ({len(rs)} runs)")
    for r in rs:
        tr = trace(r); c = first(tr, "PLAY scene:")
        clicks = sum(1 for t, m in tr if c and t > c - 0.05 and m.startswith("down "))
        refused = sum(1 for x in reqs(r) if x["kind"] == "hands" and "no longer what you last saw" in x["tail"])
        print(f"  clicks posted on the changed screen={clicks}  told the model the screen changed={refused}  hands requests={sum(1 for x in reqs(r) if x['kind'] == 'hands')}")
rs = runs("E")
if rs:
    print(f"[E] new words while an answer is coming ({len(rs)} runs)")
    lag = []
    for r in rs:
        tr = trace(r); s = first(tr, "PLAY say:둘째")
        got = next((x["t"] for x in reqs(r) if x["kind"] == "help" and "둘째 질문" in x["tail"]), None)
        lag.append(got - (s - 0.05) if got and s else None)
    print(f"  delivered to the model: {sum(1 for v in lag if v is not None)}/{len(lag)}"); show("said → in a request", lag)

def has(tr, word): return sum(1 for _, m in tr if word in m)
for scen, title, words in (("F0", "[F0] the watcher reads a screen that stays", ["offer (", "not offered", "stale:"]),
                           ("F", "[F] the app in front changes while the watcher is reading", ["offer (", "not offered", "stale:"]),
                           ("G", "[G] new words while the permission card is up", ["said while busy", "control begin"]),
                           ("H", "[H] marks on the screen, then the app in front changes", ["marks shown 2", "mark dropped (window gone)", "marks cleared"]),
                           ("I", "[I] the service is busy once for the conversation and once for the hands", ["help request failed; trying again", "request failed; trying again (1)", "control end: done"])):
    rs = runs(scen)
    if not rs: continue
    print(f"{title} ({len(rs)} runs)")
    for r in rs:
        tr = trace(r); q = reqs(r)
        extra = ""
        if scen == "G": extra = "  model got the words with the refusal=" + str(any(x["kind"] == "help" and "새로 말함" in x["tail"] and "메모장에" in x["tail"] for x in q))
        if scen == "H": extra = "  tool result=" + str(next((x["tail"][:40] for x in q if x["kind"] == "help" and "표시함" in x["tail"]), None))
        print("  " + "  ".join(f"{w!r}={has(tr, w)}" for w in words) + extra)
for scen in ("A-old", "A-new"):
    for r in runs(scen)[:1]:
        st = [m for _, m in trace(r) if m.startswith("hands stats")]
        if st: print(f"[{scen}] {st[-1]}")
