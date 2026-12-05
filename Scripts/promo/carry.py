"""Carries the promo's edit onto a take: usage carry.py <take promo.timeline.json> <out edit.json> <out sync.json>

The edit (promo.edit.timeline.json) and the typing sync (promo.sync.json) next to this script were made by hand on the
take whose timeline is promo.take.timeline.json. A new take of the same scenario has the same events a little earlier
or later: every edited time moves by as much as its nearest event (beat edge, click, move, key) moved. The typing is
measured frame by frame, so on a new take its taps are only as close as that event; on the edit's own take nothing
moves.
"""
import json
import os
import sys

here = os.path.dirname(os.path.abspath(__file__))


def load(name):
    with open(os.path.join(here, name)) as f:
        return json.load(f)


old_raw = load("promo.take.timeline.json")
old_edit = load("promo.edit.timeline.json")
old_sync = load("promo.sync.json")
with open(sys.argv[1]) as f:
    new_raw = json.load(f)


def events(t):
    found = []
    for b in t["beats"]:
        found.append((f"beat-start-{b['name']}", b["start"]))
        found.append((f"beat-end-{b['name']}", b["end"]))
    for kind in ("clicks", "moves", "keys"):
        for i, e in enumerate(t[kind]):
            found.append((f"{kind}-{i}", e["time"]))
    return found


# The take's end runs on until the recorder stops; the edit cuts it shorter.
old_events = [e for e in events(old_raw) if e[0] != "beat-end-end"]
new_by_name = dict(events(new_raw))
missing = sorted({name for name, _ in events(old_raw)} ^ set(new_by_name))
if missing:
    sys.exit(f"the take's events differ from the edit's take ({', '.join(missing[:6])}): edit it by hand")


def carry(time):
    name, at = min(old_events, key=lambda e: abs(e[1] - time))
    return round(new_by_name[name] + (time - at), 3)


edit = json.loads(json.dumps(new_raw))
edit["beats"] = [dict(b, start=carry(b["start"]), end=carry(b["end"])) for b in old_edit["beats"]]
edit["readme"] = [[carry(a), carry(b)] for a, b in old_edit["readme"]]
edit["holds"] = [[carry(a), carry(b)] for a, b in old_edit["holds"]]
edit["pauses"] = [[carry(a), s] for a, s in old_edit["pauses"]]
for old_click, new_click in zip(old_edit["clicks"], edit["clicks"]):
    if "ends" in old_click:
        new_click["ends"] = round(new_click["time"] + old_click["ends"] - old_click["time"], 3)
edit["duration"] = edit["beats"][-1]["end"]
sync = {
    "typed": [[text, [[carry(t), n] for t, n in frames]] for text, frames in old_sync["typed"]],
    "returns": [carry(t) for t in old_sync["returns"]],
}
with open(sys.argv[2], "w") as f:
    json.dump(edit, f, indent=1, ensure_ascii=False)
with open(sys.argv[3], "w") as f:
    json.dump(sync, f, indent=1, ensure_ascii=False)
