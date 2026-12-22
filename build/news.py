#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Collect EGX company news from Google News RSS (Arabic, Egypt edition).

Rules:
 - one query per ticker, using the company's Arabic name in quotes
 - keep only items whose headline actually names the company
 - only items from the last WINDOW_DAYS days
 - items about the same story within a week are merged into one card:
   one headline, every publisher listed with its own link
 - the publisher's direct URL is resolved from the Google News link when possible;
   when it is not, the Google News link is kept and flagged as such
 - nothing is rewritten: the headline is stored exactly as the publisher wrote it
 - a local cache keeps the run short: at most MAX_FETCH companies are re-queried
   per run, so the whole list is covered every couple of days
"""
import json, os, re, sys, time, urllib.parse, urllib.request, xml.etree.ElementTree as ET
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone

BASE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(BASE)
CACHE = os.path.join(BASE, 'news_cache.json')
URLCACHE = os.path.join(BASE, 'news_urls.json')
WINDOW_DAYS = 30
MAX_PER_COMPANY = 8
CACHE_HOURS = 20
MAX_FETCH = 50
SPACING = 0.8
UA = {'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36'}
CAIRO = timezone(timedelta(hours=2))

CATS = [
    ('dividends', ['توزيعات', 'كوبون', 'أرباح نقدية', 'توزيع أرباح', 'توزيع نقدي']),
    ('results', ['نتائج أعمال', 'نتائج', 'أرباح', 'إيرادات', 'ايرادات', 'صافي ربح', 'قوائم مالية', 'ميزانية']),
    ('decisions', ['قرار', 'الجمعية العمومية', 'عمومية', 'مجلس الإدارة', 'زيادة رأس المال', 'رأس المال',
                   'استحواذ', 'شطب', 'تجزئة', 'تعيين', 'استقالة', 'موافقة', 'عرض شراء', 'إفصاح', 'افصاح']),
]
MARKET_WORDS = ['مؤشر', 'راس المال السوقي', 'الأكثر ربحية', 'الأكثر خسارة', 'تعاملات الاجانب',
                'تعاملات المصريين', 'تعاملات العرب', 'اغلاق الجلسة', 'جلسة اليوم', 'المتعاملون']
PROFILE_RE = re.compile(r'\([A-Z]{3,5}\)\s*-\s*Mubasher\s*$')
GENERIC = {'النيل', 'مصر', 'القاهره', 'الاسكندريه', 'العربيه', 'الوطنيه', 'الشرقيه', 'الغربيه', 'المتحده',
           'الصناعيه', 'الزراعيه', 'التجاريه', 'الماليه', 'الاستثمار', 'المشروعات', 'الخدمات', 'الطاقه',
           'السياحه', 'الاتصالات', 'الادويه', 'الغذائيه', 'الاسمنت', 'الحديد', 'البنك', 'للصناعات', 'للتنميه'}


def classify(title):
    t = norm(title)
    if any(m in t for m in MARKET_WORDS):
        return 'market'
    for cat, words in CATS:
        for w in words:
            if w in title:
                return cat
    return 'company'


def norm(s):
    s = (s or '').replace('أ', 'ا').replace('إ', 'ا').replace('آ', 'ا').replace('ة', 'ه').replace('ى', 'ي')
    s = re.sub(r'[^\w\s]', ' ', s)
    return re.sub(r'\s+', ' ', s).strip()


def terms_for(name):
    out = [query_for(name)]
    if ' - ' in name:
        tail = re.sub(r'\s+', ' ', name.split(' - ')[-1]).strip()
        if tail and tail not in out:
            out.append(tail)
    return out


def names_company(title, name, terms=None):
    t = norm(title)
    nw = [w for w in norm(name).split() if len(w) >= 4]
    ambiguous = bool(nw) and all(w in GENERIC for w in nw)
    if ambiguous and not any(m in t for m in MARKET_WORDS):
        return False
    if norm(name) and norm(name) in t:
        return True
    for term in (terms or []):
        nt = norm(term)
        if nt and nt not in GENERIC and len(nt) >= 5 and nt in t:
            return True
    words = [w for w in norm(name).split() if len(w) >= 4]
    if not words:
        return False
    if any(w in GENERIC for w in words):
        return False
    for w in words:
        core = w[2:] if w.startswith('ال') and len(w) > 5 else w
        if not core or core not in t:
            return False
    return True


def query_for(name):
    if ' - ' in name:
        head = re.sub(r'\s+', ' ', name.split(' - ')[0]).strip()
        if len(head.split()) <= 4:
            return head
        return ' '.join(head.split()[:3])
    return re.sub(r'\s+', ' ', name).strip()


def fetch(term):
    q = urllib.parse.quote('"%s"' % term)
    url = 'https://news.google.com/rss/search?q=%s&hl=ar&gl=EG&ceid=EG:ar' % q
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=25) as r:
        return r.read()


def parse(raw):
    root = ET.fromstring(raw)
    out = []
    for it in root.findall('.//item'):
        title = (it.findtext('title') or '').strip()
        link = (it.findtext('link') or '').strip()
        pub = it.findtext('pubDate') or ''
        src = it.find('source')
        srcname = (src.text or '').strip() if src is not None else ''
        if not title or not link or not pub or PROFILE_RE.search(title):
            continue
        try:
            dt = datetime.strptime(pub, '%a, %d %b %Y %H:%M:%S %Z').replace(tzinfo=timezone.utc)
        except Exception:
            continue
        out.append({'title': title, 'url': link, 'src': srcname, 'dt': dt.isoformat()})
    return out


def one(company):
    name = company['name']
    for attempt in (1, 2):
        try:
            items = []
            for term in terms_for(name):
                got = parse(fetch(term))
                items.extend(got)
                if got:
                    break
            return company['ticker'], items, None
        except urllib.error.HTTPError as e:
            if e.code == 429 and attempt == 1:
                time.sleep(4)
                continue
            return company['ticker'], None, 'HTTP %s' % e.code
        except Exception as e:
            return company['ticker'], None, str(e)[:80]
    return company['ticker'], None, 'throttled'


def resolve(google_url):
    """Ask Google News for the publisher's own URL behind an article link."""
    try:
        html = urllib.request.urlopen(urllib.request.Request(google_url, headers=UA), timeout=20).read().decode('utf-8', 'replace')
        sg = re.search(r'data-n-a-sg="([^"]+)"', html)
        ts = re.search(r'data-n-a-ts="([^"]+)"', html)
        if not (sg and ts) or '/articles/' not in google_url:
            return None
        aid = google_url.split('/articles/')[1].split('?')[0]
        payload = ["garturlreq", [["X", "X", ["X", "X"], None, None, 1, 1, "US:en", None, 1, None, None, None, None, None, 0, 1],
                                   "X", "X", 1, [1, 1, 1], 1, 1, None, 0, 0, None, 0],
                   aid, ts.group(1), sg.group(1)]
        freq = [[["Fbv4je", json.dumps(payload, separators=(',', ':')), None, "generic"]]]
        body = urllib.parse.urlencode({'f.req': json.dumps(freq)}).encode()
        req = urllib.request.Request('https://news.google.com/_/DotsSplashUi/data/batchexecute', data=body,
                                     headers={**UA, 'Content-Type': 'application/x-www-form-urlencoded;charset=UTF-8'})
        r = urllib.request.urlopen(req, timeout=20).read().decode('utf-8', 'replace')
        m = re.findall(r'https?://[^"\\\s]+', r)
        return m[0] if m else None
    except Exception:
        return None


def story_tokens(title):
    t = re.sub(r'\s*[-–|]\s*[^-–|]{2,30}$', '', title)
    return set(w for w in norm(t).split() if len(w) > 2)


def similar(a, b):
    if not a or not b:
        return False
    return len(a & b) / float(len(a | b)) >= 0.45


def merge_stories(rows):
    """rows: list of dicts with t,title,url,pub,d(datetime),cat. Merge same story per ticker."""
    groups = []
    for r in sorted(rows, key=lambda x: x['d']):
        toks = story_tokens(r['title'])
        placed = False
        for g in groups:
            if g['t'] != r['t']:
                continue
            if abs((r['d'] - g['d']).days) > 7:
                continue
            if similar(toks, g['toks']):
                g['pubs'].append({'n': r['pub'], 'u': r['url'], 'title': r['title']})
                placed = True
                break
        if not placed:
            groups.append({'t': r['t'], 'd': r['d'], 'toks': toks, 'cat': r['cat'],
                           'pubs': [{'n': r['pub'], 'u': r['url'], 'title': r['title']}]})
    return groups


def main():
    max_fetch = None
    if '--max' in sys.argv:
        max_fetch = int(sys.argv[sys.argv.index('--max') + 1])
    companies = json.load(open(os.path.join(BASE, 'compliant91.json'), encoding='utf-8'))
    seen, comps = set(), []
    for c in companies:
        t = c.get('ticker') or c.get('q')
        if t in seen:
            continue
        seen.add(t)
        comps.append({'ticker': t, 'name': c.get('name') or t})
    if max_fetch is None:
        max_fetch = len(comps)   # default: refresh every stock, so a cold cache fills in one run

    cache = {}
    if os.path.exists(CACHE):
        try:
            cache = json.load(open(CACHE, encoding='utf-8'))
        except Exception:
            cache = {}

    now = datetime.now(timezone.utc)
    stale = []
    for c in comps:
        rec = cache.get(c['ticker'])
        if not rec:
            stale.append((0, c))
            continue
        try:
            ts = datetime.fromisoformat(rec['ts'])
        except Exception:
            ts = datetime(1970, 1, 1, tzinfo=timezone.utc)
        if now - ts > timedelta(hours=CACHE_HOURS):
            stale.append((ts.timestamp(), c))
    stale.sort(key=lambda x: x[0])
    todo = [c for _, c in stale[:max_fetch]]

    errors = []
    for i, c in enumerate(todo):
        t, items, err = one(c)
        if err:
            errors.append('%s: %s' % (t, err))
        else:
            cache[t] = {'ts': now.isoformat(), 'items': items}
        if i < len(todo) - 1:
            time.sleep(SPACING)
    with open(CACHE, 'w', encoding='utf-8') as f:
        json.dump(cache, f, ensure_ascii=False)

    cutoff = now - timedelta(days=WINDOW_DAYS)
    rows = []
    for c in comps:
        rec = cache.get(c['ticker']) or {'items': []}
        fresh = []
        for g in rec['items']:
            if not names_company(g['title'], c['name'], terms_for(c['name'])):
                continue
            try:
                dt = datetime.fromisoformat(g['dt'])
            except Exception:
                continue
            if dt >= cutoff:
                fresh.append((dt, g))
        fresh.sort(key=lambda x: x[0], reverse=True)
        for dt, g in fresh[:MAX_PER_COMPANY]:
            rows.append({'t': c['ticker'], 'title': g['title'], 'url': g['url'], 'pub': g['src'],
                         'd': dt, 'cat': classify(g['title'])})

    groups = merge_stories(rows)

    # resolve publisher links (cached)
    urls = {}
    if os.path.exists(URLCACHE):
        try:
            urls = json.load(open(URLCACHE, encoding='utf-8'))
        except Exception:
            urls = {}
    pending = []
    for g in groups:
        for p in g['pubs']:
            if p['u'] not in urls and p['u'] not in [x for x in pending]:
                pending.append(p['u'])
    if pending:
        with ThreadPoolExecutor(max_workers=4) as ex:
            for u, direct in zip(pending, ex.map(resolve, pending)):
                urls[u] = {'direct': direct, 'ts': now.isoformat()}
        with open(URLCACHE, 'w', encoding='utf-8') as f:
            json.dump(urls, f, ensure_ascii=False)

    items = []
    for g in groups:
        pubs = []
        seenpub = set()
        for p in g['pubs']:
            rec = urls.get(p['u']) or {}
            direct = rec.get('direct')
            key = p['n']
            if key in seenpub:
                continue
            seenpub.add(key)
            pubs.append({'n': p['n'], 'u': direct or p['u'], 'via': 'direct' if direct else 'gn'})
        if not pubs:
            continue
        items.append({
            't': g['t'],
            'cat': g['cat'],
            'title': g['pubs'][0]['title'],
            'd': g['d'].astimezone(CAIRO).strftime('%Y-%m-%d'),
            'pub': pubs[0]['n'],
            'url': pubs[0]['u'],
            'via': pubs[0]['via'],
            'pubs': pubs,
        })

    items.sort(key=lambda x: (x['d'], x['t']), reverse=True)
    doc = {
        'generated': datetime.now(CAIRO).strftime('%Y-%m-%dT%H:%M:%S%z'),
        'generated_label': datetime.now(CAIRO).strftime('%d/%m/%Y %H:%M'),
        'source': 'Google News RSS (ar, EG)',
        'source_note': 'العنوان واسم الناشر والتاريخ زي ما هما من الخبر. الأخبار اللي هي قصة واحدة اتجمّعت في كارت واحد وكل ناشر جنبه رابطه. التصنيف تقريبي بكلمات مفتاحية.',
        'window_days': WINDOW_DAYS,
        'companies': len(comps),
        'refreshed_this_run': len(todo),
        'count': len(items),
        'raw_count': len(rows),
        'items': items,
    }
    half = (len(items) + 1) // 2
    parts = [items[:half], items[half:]]
    for n, part in enumerate(parts, 1):
        pdoc = dict(doc)
        pdoc['items'] = part
        pdoc['count'] = len(part)
        pdoc['part'] = n
        pdoc['parts'] = 2
        with open(os.path.join(ROOT, 'news-%d.json' % n), 'w', encoding='utf-8') as f:
            json.dump(pdoc, f, ensure_ascii=False, indent=1)
    with open(os.path.join(ROOT, 'news.json'), 'w', encoding='utf-8') as f:
        json.dump(doc, f, ensure_ascii=False, indent=1)
    per = {}
    for it in items:
        per[it['t']] = per.get(it['t'], 0) + 1
    direct = sum(1 for it in items for p in it['pubs'] if p['via'] == 'direct')
    total_pubs = sum(len(it['pubs']) for it in items)
    print('companies %d | refreshed %d | raw %d | merged cards %d | with news %d | errors %d'
          % (len(comps), len(todo), len(rows), len(items), len(per), len(errors)))
    print('publisher links: %d direct of %d' % (direct, total_pubs))
    for e in errors[:5]:
        print('  err', e)
    for t in ['ETEL', 'MBSC', 'SWDY', 'INFI', 'ETRS']:
        print('  %s: %d' % (t, per.get(t, 0)))


if __name__ == '__main__':
    main()
