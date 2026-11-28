"""역·지역 검색용 장소 데이터 생성 → assets/data/places.json

- 역: OpenStreetMap railway=station (지하철·전철·기차역). 같은 이름 노드(호선별)는 1.5km 안이면 하나로 합침.
- 동·읍·면·리 등: OpenStreetMap place=city/town/suburb/quarter/neighbourhood/village.
- 시·도 / 시·군·구: 내장 판매점 주소(assets/data/stores.json)에서 직접 만든다 (영역 = 판매점 좌표 범위).

데이터 출처: © OpenStreetMap contributors (ODbL) — 앱 설정 화면 '출처'에 표기한다.
무료 Overpass API 사용. 결과는 tool/cache/osm_places.json 에 캐시 (다시 받으려면 지우고 실행).

사용: python tool/fetch_places.py
"""
import json
import math
import os
import sys
import time
import urllib.parse
import urllib.request
from datetime import date

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STORES = os.path.join(ROOT, 'assets', 'data', 'stores.json')
OUT = os.path.join(ROOT, 'assets', 'data', 'places.json')
CACHE = os.path.join(ROOT, 'tool', 'cache', 'osm_places.json')

ENDPOINTS = [
    'https://overpass-api.de/api/interpreter',
    'https://overpass.kumi.systems/api/interpreter',
    'https://overpass.private.coffee/api/interpreter',
]
QUERY = """[out:json][timeout:240];
area["ISO3166-1"="KR"][admin_level=2]->.a;
(
  node["railway"~"^(station|halt)$"](area.a);
  node["place"~"^(city|town|suburb|quarter|neighbourhood|village|borough)$"](area.a);
);
out body;"""

SIDO_ALIASES = {
    '서울': ['서울특별시', '서울시'], '부산': ['부산광역시', '부산시'], '대구': ['대구광역시', '대구시'],
    '인천': ['인천광역시', '인천시'], '광주': ['광주광역시', '광주시'], '대전': ['대전광역시', '대전시'],
    '울산': ['울산광역시', '울산시'], '세종': ['세종특별자치시', '세종시'], '경기': ['경기도'],
    '강원': ['강원도', '강원특별자치도'], '충북': ['충청북도'], '충남': ['충청남도'],
    '전북': ['전라북도', '전북특별자치도'], '전남': ['전라남도'], '경북': ['경상북도'],
    '경남': ['경상남도'], '제주': ['제주도', '제주특별자치도'],
}

PARENT_OVERRIDE = {
    ('강남', '서울 서초구'): '서울 강남구',
}


def fetch_osm():
    if os.path.exists(CACHE):
        with open(CACHE, encoding='utf-8') as f:
            return json.load(f)
    body = urllib.parse.urlencode({'data': QUERY}).encode()
    last = None
    for ep in ENDPOINTS:
        for attempt in range(2):
            try:
                print('Overpass', ep, 'try', attempt + 1, flush=True)
                req = urllib.request.Request(ep, data=body, headers={'User-Agent': 'lotto_map-data-builder/1.0'})
                with urllib.request.urlopen(req, timeout=300) as r:
                    j = json.loads(r.read().decode('utf-8'))
                os.makedirs(os.path.dirname(CACHE), exist_ok=True)
                with open(CACHE, 'w', encoding='utf-8') as f:
                    json.dump(j, f, ensure_ascii=False)
                return j
            except Exception as e:  # noqa: BLE001
                last = e
                print('  failed:', e, flush=True)
                time.sleep(10)
    sys.exit(f'Overpass 실패: {last}')


def km(a, b):
    dlat = (a[0] - b[0]) * 111.0
    dlng = (a[1] - b[1]) * 111.0 * math.cos(math.radians(a[0]))
    return math.hypot(dlat, dlng)


def ko_name(tags):
    n = tags.get('name:ko') or tags.get('name') or ''
    n = n.strip()
    # 한글이 없는 이름은 버린다
    if not any('가' <= ch <= '힣' for ch in n):
        return ''
    # "강남 Gangnam" 같은 병기 제거
    parts = n.split(' ')
    if len(parts) > 1 and not any('가' <= ch <= '힣' for ch in parts[-1]):
        n = ' '.join(p for p in parts if any('가' <= ch <= '힣' for ch in p))
    return n


def admin_of(addr):
    t = addr.split()
    if len(t) < 2:
        return None, None
    sido = t[0]
    gu = t[1]
    if len(t) >= 3 and gu.endswith('시') and t[2].endswith('구'):
        gu = f'{gu} {t[2]}'
    if not (gu.endswith(('시', '군', '구')) or ' ' in gu):
        gu = None
    return sido, gu


def main():
    with open(STORES, encoding='utf-8') as f:
        stores = json.load(f)['stores']

    # ---- 판매점 주소 → 시·도, 시·군·구 (영역 포함)
    sido_pts, gu_pts = {}, {}
    grid = {}  # 근처 판매점 찾기용 (0.05도 격자)
    for s in stores:
        sido, gu = admin_of(s['addr'])
        if not sido:
            continue
        p = (s['lat'], s['lng'])
        sido_pts.setdefault(sido, []).append(p)
        if gu:
            gu_pts.setdefault((sido, gu), []).append(p)
        grid.setdefault((int(p[0] / .05), int(p[1] / .05)), []).append((p, sido, gu))

    def robust_bounds(pts):
        la = sorted(p[0] for p in pts)
        ln = sorted(p[1] for p in pts)
        k = len(pts) // 50  # 좌표 오류 몇 개가 영역을 망치지 않게 양끝 2% 버림
        la, ln = la[k:len(la) - k], ln[k:len(ln) - k]
        return [round(la[0], 5), round(ln[0], 5), round(la[-1], 5), round(ln[-1], 5)]

    def center(pts):
        la = sorted(p[0] for p in pts)
        ln = sorted(p[1] for p in pts)
        return round(la[len(la) // 2], 6), round(ln[len(ln) // 2], 6)

    places = []
    for sido, pts in sido_pts.items():
        if len(pts) < 5:
            continue
        c = center(pts)
        places.append({'n': sido, 'k': 'si', 'a': c[0], 'o': c[1], 'p': '', 'b': robust_bounds(pts),
                       'al': SIDO_ALIASES.get(sido, [])})
    for (sido, gu), pts in gu_pts.items():
        if len(pts) < 2:
            continue
        c = center(pts)
        al = []
        if ' ' in gu:  # "수원시 팔달구" → "팔달구"도 검색되게
            al.append(gu.split()[1])
        places.append({'n': gu, 'k': 'gu', 'a': c[0], 'o': c[1], 'p': sido, 'b': robust_bounds(pts), 'al': al})

    def parent_of(lat, lng):
        # 가장 가까운 판매점 하나만 보면 구 경계 근처에서 틀리기 쉬워서, 가까운 7곳의 다수결(거리 가중)로 정한다.
        gx, gy = int(lat / .05), int(lng / .05)
        cand = []
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for p, sido, gu in grid.get((gx + dx, gy + dy), ()):
                    cand.append((km(p, (lat, lng)), sido, gu))
        if not cand:
            return ''
        cand.sort(key=lambda x: x[0])
        if cand[0][0] > 8:
            return ''
        votes = {}
        for d, sido, gu in cand[:7]:
            if d > cand[0][0] + 2:
                break
            votes[(sido, gu)] = votes.get((sido, gu), 0) + 1 / (d + 0.2)
        best = max(votes, key=votes.get)
        return ' '.join(x for x in best if x)

    # ---- OSM
    osm = fetch_osm()
    stations = {}  # name -> list of [lat, lng]
    others = []
    seen_other = set()
    for el in osm.get('elements', []):
        tags = el.get('tags', {})
        name = ko_name(tags)
        if not name or 'lat' not in el:
            continue
        lat, lng = el['lat'], el['lon']
        if not (33 <= lat <= 39 and 124 <= lng <= 132):
            continue
        if 'railway' in tags:
            base = name[:-1] if name.endswith('역') and len(name) > 1 else name
            # "강남(신논현)" 처럼 괄호 부역명은 따로 별칭으로
            groups = stations.setdefault(base, [])
            for g in groups:
                if km(g['c'], (lat, lng)) < 1.5:
                    g['pts'].append((lat, lng))
                    break
            else:
                groups.append({'c': (lat, lng), 'pts': [(lat, lng)]})
        else:
            key = (name, round(lat, 2), round(lng, 2))
            if key in seen_other:
                continue
            seen_other.add(key)
            others.append((name, lat, lng))

    gu_names = {p['n'] for p in places}
    for base, groups in stations.items():
        for g in groups:
            lat = sum(p[0] for p in g['pts']) / len(g['pts'])
            lng = sum(p[1] for p in g['pts']) / len(g['pts'])
            al, n = [], base
            if '(' in base:  # "강남(신논현)" → 이름 "강남", 별칭 "신논현"
                main_, sub = base.split('(', 1)
                n = main_.strip()
                sub = sub.rstrip(')').strip()
                al = [sub[:-1] if sub.endswith('역') else sub]
            parent = parent_of(lat, lng)
            # 구 경계 위에 있는 역은 공식 주소 기준으로 고정 (강남역 = 서울 강남구 강남대로 396)
            parent = PARENT_OVERRIDE.get((n, parent), parent)
            places.append({'n': n, 'k': 'st', 'a': round(lat, 6), 'o': round(lng, 6),
                           'p': parent, 'al': [a for a in al if a]})
    for name, lat, lng in others:
        if name in gu_names:
            continue
        places.append({'n': name, 'k': 'dong', 'a': round(lat, 6), 'o': round(lng, 6),
                       'p': parent_of(lat, lng), 'al': []})

    # 압축 형식: [이름, 종류, 위도, 경도, 상위지역, 별칭들, 영역?]
    rows = []
    for p in places:
        row = [p['n'], p['k'], p['a'], p['o'], p['p'], p['al']]
        if 'b' in p:
            row.append(p['b'])
        rows.append(row)
    out = {'source': '© OpenStreetMap contributors (ODbL) + 동행복권 판매점 주소',
           'fetchedAt': date.today().isoformat(), 'places': rows}
    with open(OUT, 'w', encoding='utf-8') as f:
        json.dump(out, f, ensure_ascii=False, separators=(',', ':'))
    kinds = {}
    for p in places:
        kinds[p['k']] = kinds.get(p['k'], 0) + 1
    print('places', len(rows), kinds, f'{os.path.getsize(OUT) / 1024:.0f}KB')


if __name__ == '__main__':
    main()
