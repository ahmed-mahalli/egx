# -*- coding: utf-8 -*-
"""Write /downloads/egx/last-close.json — the small file the Door app reads.

Shape (agreed with Main, 18 Dec 2026):
{"last_close":"YYYY-MM-DD","published_at":"ISO+02:00","stocks_with_price":N,"source":"yahoo+fallback"}

last_close is the data close date of the page being published, never the run date.
"""
import datetime
import json
import sys

try:
    from zoneinfo import ZoneInfo
    NOW = datetime.datetime.now(ZoneInfo("Africa/Cairo"))
except Exception:
    NOW = datetime.datetime.now()

OUT = "/downloads/egx"
PAGE = OUT + "/index.html"


def read_payload():
    h = open(PAGE, encoding="utf-8").read()
    i = h.index("window.DATA=") + len("window.DATA=")
    depth = 0
    for j in range(i, len(h)):
        if h[j] == "[":
            depth += 1
        elif h[j] == "]":
            depth -= 1
            if depth == 0:
                break
    return json.loads(h[i:j + 1])


def main():
    rows = read_payload()
    dates = sorted(r["pdi"] for r in rows if r.get("pdi"))
    if not dates:
        sys.exit("no price dates in the page — refusing to write last-close.json")
    last_close = dates[-1]
    priced = sum(1 for r in rows if r.get("p") is not None)
    offset = NOW.strftime("%z")
    offset = offset[:3] + ":" + offset[3:] if offset else "+02:00"
    doc = {
        "last_close": last_close,
        "published_at": NOW.strftime("%Y-%m-%dT%H:%M:%S") + offset,
        "stocks_with_price": priced,
        "source": "yahoo+fallback",
    }
    path = OUT + "/last-close.json"
    open(path, "w", encoding="utf-8").write(json.dumps(doc, ensure_ascii=False, separators=(",", ":")) + "\n")
    print(path, json.dumps(doc, ensure_ascii=False))


main()
