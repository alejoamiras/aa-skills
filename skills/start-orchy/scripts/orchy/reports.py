# orchy.sh state's report reader: python3 -I reports.py <reports dir> [<leads dir>] prints {"reports": [...], "progress": {...}}
import sys, os, re, json, glob, hashlib, stat
d = sys.argv[1]; leads = sys.argv[2] if len(sys.argv) > 2 else None; out = {"reports": [], "progress": {}}
def harness(key):  # the ninth field of the key's .started record; a record without one is a Claude lead's
    try:
        with open(os.path.join(leads, key + ".started")) as f: w = f.read().split()
    except (OSError, TypeError): return "claude"
    return w[8] if len(w) > 8 else "claude"
# codex_rounds holds the foreign review's rounds: a lead's own family's pass never stands in for it
FOREIGN = {"codex": rb"CLAUDE: converged in (\d+) round"}
def num(b): return int(b) if len(b) <= 9 else None   # a lead's number: past nine digits it names nothing, never an older line
MARK = re.compile(rb"(LEAD_DONE|LEAD_BLOCKED:.*|ARC_FAILED:.*|SHOTS_READY.*|SHOTS_BLOCKED:.*)")
KEY = re.compile(r"([A-Za-z0-9_][A-Za-z0-9._-]*)-([A-Za-z0-9._]+)")   # <lane>-<arc>, the arc its last "-" segment, as marker_rx reads it
def text(b, n): return b.decode("utf-8", "replace")[:n]
def regular(p): return os.path.isfile(p) and not os.path.islink(p)
# A lead's file, read through one descriptor opened nonblocking, so a swapped-in FIFO is not waited on: OSError for a
# link, (None, None) for a FIFO or dir, (st, None) past cap; reading cap+1 bytes tells a file at the cap from one that
# grew past it. tail reads the last bytes.
def bounded(p, cap=4 << 20, tail=0):
    fd = os.open(p, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode): return None, None
        if tail: os.lseek(fd, max(0, st.st_size - tail), os.SEEK_SET); return st, os.read(fd, tail)
        if st.st_size > cap: return st, None
        b = b""
        while len(b) <= cap:
            c = os.read(fd, cap + 1 - len(b))
            if not c: break
            b += c
        return st, (b if len(b) <= cap else None)
    finally: os.close(fd)
for p in sorted(glob.glob(os.path.join(d, "*.md"))):
    key = os.path.basename(p)[:-3]
    if not regular(p): out["reports"].append({"key": key, "error": "not a regular file"}); continue
    try: st, data = bounded(p)
    except OSError: out["reports"].append({"key": key, "error": "unreadable"}); continue
    if st is None: out["reports"].append({"key": key, "error": "not a regular file"}); continue
    if data is None: out["reports"].append({"key": key, "error": "larger than 4 MiB"}); continue
    mtime = int(st.st_mtime)
    k = KEY.fullmatch(key); own = b"LEAD_DONE %s %s" % (k[1].encode(), k[2].encode()) if k else None
    lines = data.split(b"\n"); marks = [l for l in lines if MARK.fullmatch(l) or l == own]
    failed = [l for l in lines if l.startswith(b"ARC_FAILED:")]
    last = marks[-1] if marks else None; marker = detail = None
    if last is not None:
        marker = re.match(rb"[A-Z_]+", last).group(0).decode()
        rest = b"" if last == own else last[len(marker):].lstrip(b":").strip(); detail = text(rest, 80) if rest else None
    def lastm(rx, conv):
        m = [re.match(rx, l) for l in lines]; m = [x for x in m if x]
        return conv(m[-1].group(1)) if m else None
    out["reports"].append({"key": key, "mtime": mtime, "marker": marker, "detail": detail,
        "pr": lastm(rb"PR #(\d+)(?: |$)", num), "head": lastm(rb"HEAD ([0-9a-f]{40})$", bytes.decode),
        "codex_rounds": lastm(FOREIGN.get(harness(key), rb"CODEX: converged in (\d+) round"), num), "arc_failed_lines": len(failed),
        "last_failed_sha": hashlib.sha256(failed[-1]).hexdigest() if failed else None})
for p in sorted(glob.glob(os.path.join(d, "*.progress"))):
    if not regular(p): continue
    try: st, data = bounded(p, tail=200)
    except OSError: continue
    if data is not None: out["progress"][os.path.basename(p)[:-9]] = text(data.replace(b"\n", b" "), 200)
print(json.dumps(out))
