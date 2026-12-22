# -*- coding: utf-8 -*-
"""Write /downloads/egx/levels.json — public market data for the Door app.

Prices and technical levels for every stock on the page. Never contains units,
cost, P/L or anything that points at a particular portfolio.

Rule (Main, 18 Dec): if a stock's price date and its indicator date disagree,
the stock is left out of "items" and named in "skipped" instead.
"""
import json
import sys

OUT = "/downloads/egx"
PAGE = OUT + "/index.html"


def payload():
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


def series_last(row):
    ser = row.get("series") or []
    if not ser:
        return None
    s = ser[-1][0]
    return "20%s-%s-%s" % (s[0:2], s[2:4], s[4:6])


def main():
    rows = payload()
    dates = sorted(r["pdi"] for r in rows if r.get("pdi"))
    if not dates:
        sys.exit("no price dates in the page — refusing to write levels.json")
    updated = dates[-1]

    items, skipped = {}, []
    for r in sorted(rows, key=lambda x: x["t"]):
        t = r["t"]
        if r.get("p") is None:
            skipped.append({"t": t, "why": "مفيش سعر", "code": "no-price"})
            continue
        has_ind = any(r.get(k) is not None for k in ("m50", "m100", "m200", "rsi"))
        if not has_ind:
            skipped.append({"t": t, "why": "مفيش مؤشرات", "code": "no-indicators"})
            continue
        last = series_last(r)
        if r.get("isrc") == "sa":
            last = r.get("idate")
        if not last or (r.get("pdi") and last != r["pdi"]):
            skipped.append({"t": t, "why": "تاريخ المؤشر مختلف", "code": "indicator-date-mismatch", "price_date": r.get("pdi"), "levels_date": last})
            continue
        items[t] = {
            "src": r.get("isrc") or "yahoo",
            "p": r["p"],
            "pd": r.get("pdi"),
            "m50": r.get("m50"),
            "m100": r.get("m100"),
            "m200": r.get("m200"),
            "rsi": r.get("rsi"),
            "hi": r.get("hi"),
            "lo": r.get("lo"),
        }

    doc = {
        "updated": updated,
        "source": "EGX close + Yahoo daily series",
        "count": len(items),
        "items": items,
        "skipped": skipped,
    }
    text = json.dumps(doc, ensure_ascii=False, separators=(",", ":"))
    open(OUT + "/levels.json", "w", encoding="utf-8").write(text + "\n")
    print("levels.json", len(text) + 1, "bytes |", len(items), "items |", len(skipped), "skipped")
    for s in skipped:
        print("  skipped", s["t"], s["why"])


main()
