import sys, collections
import xml.etree.ElementTree as ET
tp, hangs = sys.argv[1], sys.argv[2]
ids = {}
def reg(e):
    if e.get("id"): ids[e.get("id")] = e
    for c in e: reg(c)
def R(e): return ids.get(e.get("ref")) if e is not None and e.get("ref") else e
root = ET.parse(tp).getroot()
buckets = collections.Counter(); times = collections.defaultdict(list)
for row in root.iter("row"):
    reg(row)
    th = R(row.find("thread"))
    if th is None or "Main Thread" not in th.get("fmt", "") or "bench" not in th.get("fmt", ""): continue
    w = R(row.find("weight")); weight = int(w.text)
    t = R(row.find("sample-time")); ts = int(t.text)/1e9
    bt = row.find("tagged-backtrace")
    if bt is None: bt = row.find("backtrace")
    bt = R(bt)
    names = []
    if bt is not None:
        for fr in bt.iter("frame"):
            fr = R(fr); names.append(fr.get("name", ""))
    s = " ".join(names)
    if "renderFrame" in s: b = "renderFrame (per-frame draw)"
    elif "applyOpacity" in s or "setActive" in s or "animateFocus" in s: b = "setActive/applyOpacity (entry/exit)"
    elif "buildDotGrid" in s or "uploadDots" in s or "rebuildContext" in s or "Host.init" in s or "attach" in s: b = "setup (grid, panels)"
    else: b = "other (app runloop, CA commit, idle)"
    buckets[b] += weight; times[b].append(ts)
for b, w in buckets.most_common():
    ts = times[b]
    print("%-40s %7.1f ms  (t=%.1fs..%.1fs)" % (b, w/1e6, min(ts), max(ts)))
h = ET.parse(hangs).getroot()
for row in h.iter("row"):
    reg(row)
    d = R(row.find("duration")); s = R(row.find("start-time"))
    print("hang start=%s duration=%s" % (s.get("fmt"), d.get("fmt")))
