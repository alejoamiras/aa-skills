# python3 -I limit.py [--codex-rows <codex-usage --json --cached output>] <lead log>...: one "<key> <epoch|-> <UTC
# time|unknown>" line per log whose lead stopped at a usage limit. A Claude lead's log ends in a usage-limit result: only
# Claude Code sets is_error, and a lead's own words reach the log only inside an escaped event or as a result without
# it, so no text a lead writes can end the log as one. A Codex lead (its .started record's ninth field) stopped at one
# when the last turn end after the log's last invocation is a top-level failure naming a usage limit; its reset is
# the latest reset among its account's spent windows in a reading taken since, never the message's text, and a
# reading since with no window spent means the limit has passed.
import json, os, re, sys
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo

MON = "jan feb mar apr may jun jul aug sep oct nov dec".split()
EPOCH = re.compile(r"\blimit reached\|(\d{10})\b", re.I)
WHEN = re.compile(r"\bresets\s+(?:at\s+)?(?:(?P<mon>[a-z]{3})[a-z]*\.?\s+(?P<day>\d{1,2}),?\s+(?:at\s+)?)?"
                  r"(?P<h>\d{1,2})(?::(?P<mi>\d{2}))?\s*(?P<ap>[ap]m)?\b(?:\s*\((?P<tz>[A-Za-z_]+(?:/[A-Za-z0-9_+-]+)*)\))?", re.I)

def last_line(p):
    with open(p, "rb") as f:
        end = f.seek(0, 2); f.seek(max(0, end - 65536)); lines = f.read().rstrip(b"\r\n").split(b"\n")
    return lines[-1] if len(lines) > 1 or end <= 65536 else b""

def reset(text, anchor):
    m = EPOCH.search(text)
    if m: t = int(m.group(1))
    else:
        m = WHEN.search(text)
        if not m or not (m["ap"] or m["mi"]): return None
        h, mi = int(m["h"]), int(m["mi"] or 0)
        if m["ap"]:
            if not 1 <= h <= 12: return None
            h = h % 12 + (12 if m["ap"].lower() == "pm" else 0)
        if h > 23 or mi > 59 or (m["mon"] and m["mon"].lower() not in MON): return None
        try:
            # naive without a zone: timestamp() then applies the local offset of the reset's own date, not the anchor's
            a = datetime.fromtimestamp(anchor, ZoneInfo(m["tz"])) if m["tz"] else datetime.fromtimestamp(anchor)
            d = a.replace(hour=h, minute=mi, second=0, microsecond=0)
            if m["mon"]:
                d = d.replace(month=MON.index(m["mon"].lower()) + 1, day=int(m["day"]))
                if d.timestamp() < anchor - 86400: d = d.replace(year=d.year + 1)
            # a bare clock time is its next occurrence after the log's last write, so a later read never rolls a due
            # reset forward; one under an hour back is a rounded reset already due
            elif d.timestamp() < anchor - 3600: d += timedelta(days=1)
        except (ValueError, KeyError, OSError): return None
        t = int(d.timestamp())
    # no limit outlasts a week: a later date is not a reset, so it holds nothing
    return t if t <= anchor + 7 * 86400 + 3600 else None

def started(p):  # (account, harness) from the lead's record beside its log
    try:
        with open(p[:-4] + ".started") as f: w = f.read().split()
    except OSError: return None, "claude"
    return (w[2] if len(w) > 2 else None), (w[8] if len(w) > 8 else "claude")

def codex_limited(p):  # the last turn end after the last invocation is a failure naming a usage limit
    with open(p, "rb") as f:
        end = f.seek(0, 2); f.seek(max(0, end - (4 << 20))); lines = f.read().split(b"\n")
    if end > 4 << 20: lines = lines[1:]   # a partial first line; the window holds the whole run when no invocation is in it
    last = None
    for l in lines:
        try: ev = json.loads(l)
        except ValueError: continue
        if not isinstance(ev, dict): continue
        if ev.get("type") == "orchy_invocation": last = None
        elif ev.get("type") in ("turn.completed", "turn.failed", "error"): last = ev
    if not last or last.get("type") == "turn.completed": return False
    e = last.get("error")
    m = last.get("message") if last.get("type") == "error" else e.get("message") if isinstance(e, dict) else None
    return isinstance(m, str) and re.search(r"\busage limit\b", m, re.I) is not None

def num(x): return isinstance(x, (int, float)) and not isinstance(x, bool)

def codex_reset(rows, acct, anchor):  # an epoch, None (unknown), or False (a reading since shows headroom: passed)
    r = next((x for x in rows if isinstance(x, dict) and (x.get("key") or x.get("account")) == acct), None)
    if r is None or not num(r.get("seen_at")) or r["seen_at"] < anchor: return None
    spent = [r.get(w + "_resets_at") for w in ("week", "rolling") if r.get(w + "_left_pct") == 0]
    if spent:   # every spent window must say when it resets
        return int(max(spent)) if all(map(num, spent)) and max(spent) <= anchor + 7 * 86400 + 3600 else None
    left = lambda w: num(r.get(w + "_left_pct")) and r[w + "_left_pct"] > 0
    return False if left("week") and (left("rolling") or r.get("rolling_window") == "none") else None

def out(p, t):
    print(os.path.basename(p)[:-4], "-" if t is None else t,
          "unknown" if t is None else datetime.fromtimestamp(t, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))

args, rows = sys.argv[1:], None
if args[:1] == ["--codex-rows"]:
    try:
        with open(args[1]) as f: rows = json.load(f)
    except (OSError, ValueError, IndexError): rows = None
    args = args[2:]
    if not isinstance(rows, list): rows = []
for p in args:
    acct, harness = started(p)
    if harness == "codex":
        try:
            if codex_limited(p):
                t = codex_reset(rows or [], acct, os.stat(p).st_mtime)
                if t is not False: out(p, t)
        except OSError: pass
        continue
    try: ev, anchor = json.loads(last_line(p) or b"null"), os.stat(p).st_mtime
    except (OSError, ValueError): continue
    if not (isinstance(ev, dict) and ev.get("type") == "result" and ev.get("is_error") is True
            and isinstance(ev.get("result"), str) and re.search(r"\blimit\b", ev["result"], re.I)): continue
    out(p, reset(ev["result"], anchor))
