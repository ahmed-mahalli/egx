EGX dashboard - sharia compliant stocks

## بناء من الصفر / Build from scratch

```bash
git clone https://github.com/ahmed-mahalli/egx.git && cd egx
bash build/pipeline.sh          # writes every build script + derived files (compliant91.json, tickers.txt, levels.json, last-close.json) from index.html
```

A full price refresh also needs the raw source pages in `build/{yh2,sa2,sas,eb}/<TICKER>.txt` (stockanalysis + Yahoo + EastBridge) — those are fetched with the agent's `web_fetch`, not curl — and then `bash build/pipeline.sh --build`, which runs `refresh.sh` and `validate.py` (exit 0 = safe to publish).

`build/mkpos.py` (the private portfolio) needs `build/positions.basis.json`, which is never in this repo.
