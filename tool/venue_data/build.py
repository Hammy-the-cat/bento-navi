"""Build the offline ODbL sports venue list. Run from the repository root."""
import json
import re
import sys
from collections import defaultdict
from pathlib import Path

def read(path):
    return json.loads(path.read_text(encoding='utf8'))

def boundaries(features):
    grid = defaultdict(list)
    for feature in features:
        p, g = feature['properties'], feature['geometry']
        if not p.get('N03_004') or p['N03_004'] == '所属未定地':
            continue
        region = p['N03_001'] + (p['N03_003'] or '') + p['N03_004']
        for polygon in ([g['coordinates']] if g['type']=='Polygon' else g['coordinates']):
            xs, ys = zip(*polygon[0])
            for x in range(int(min(xs)*10), int(max(xs)*10)+1):
                for y in range(int(min(ys)*10), int(max(ys)*10)+1):
                    grid[x,y].append((region,polygon))
    return grid

def inside(x, y, ring):
    result = False
    a,b = ring[-1]
    for c,d in ring:
        if (b > y) != (d > y) and x < (c-a)*(y-b)/(d-b)+a:
            result = not result
        a,b = c,d
    return result

def locate(grid, lat, lon):
    for region, rings in grid[int(lon*10),int(lat*10)]:
        if inside(lon,lat,rings[0]) and not any(inside(lon,lat,r) for r in rings[1:]):
            return region

def build(folder):
    features = read(folder/'municipalities.json')['features']
    grid = boundaries(features)
    cities = defaultdict(set)
    for feature in features:
        p = feature['properties']
        if not p.get('N03_007') or not p.get('N03_004'):
            continue
        parent = p['N03_003'] or ''
        # Group designated cities together, including wards renamed since 2021.
        city = parent if parent.endswith('市') else parent + p['N03_004']
        cities[p['N03_001']].add(city)
    Path('assets/municipalities.json').write_text(json.dumps(
        {pref: sorted(names) for pref, names in cities.items()},
        ensure_ascii=False, indent=1) + '\n', encoding='utf8')
    aliases = read(Path(__file__).with_name('aliases.json'))
    items = {}
    for src in ['japan','buildings']:
        data = read(folder/f'venues-{src}.json')
        if data.get('remark'):
            raise ValueError(data['remark'])
        for el in data['elements']:
            items[el['type'][0]+str(el['id'])] = el
    output = []
    by_name = defaultdict(list)
    # Prefer curated entries over redundant pitch, roof and relation geometry.
    for key in sorted(items, key=lambda k: (k not in aliases,k)):
        if key in ('n6503007963','w363934381'):
            continue  # same locations as w48179162 and w669942789
        e = items[key]
        t, pt = e['tags'], e.get('center', e)
        lat,lon = pt['lat'],pt['lon']
        region = locate(grid, lat, lon)
        if not region or t.get('disused')=='yes' or t.get('demolished')=='yes':
            continue
        name = ' '.join((t.get('name:ja') or t['name']).split()).split(';')[0]
        if re.search('バッティング|ゲートボール場|ゴルフ練習場|駐車場|前広場|駐輪場|トイレ|室内練習場|屋内投球場',name):
            continue
        if re.fullmatch(r'(第?[一二三四五0-9ABＡＢ]*|多目的|補助|メイン|サブ|軟式|硬式|少年|小|大|屋内|屋外)(球場|野球場|体育館|テニスコート|球技場|競技場|陸上競技場|グラウ?ンド|運動場|運動公園|庭球場|多目的広場|運動広場|ソフトボール場|サッカー場|武道館|アリーナ|スタジアム|野球場[A-Z])',name):
            continue
        names = set(aliases.get(key,[]))
        for field in ['name','name:ja-Hira','official_name','alt_name','loc_name','short_name','old_name','name:en']:
            names.update(t.get(field,'').split(';'))
        if t.get('wikipedia','').startswith('ja:'):
            names.add(t['wikipedia'][3:])
        names = {a.strip() for a in names if 2<=len(a.strip())<=80} - {name}
        baseball = 'baseball' in t.get('sport','') or any(
            re.search(r'野球|(?<![庭卓送蹴排籠投])球場',n) for n in [name,*names])
        if key in {'w88515419','w617646765','w663912122','w200703488','r2116085','w88515418'}:
            baseball = True
        similar = by_name[region,re.sub(r'\s','',name).lower()]
        match = next((r for r in similar if abs(r['lat']-lat)<.00065 and abs(r['lon']-lon)<.0008),None)
        if match:
            match['aliases'] = sorted(set(match['aliases']) | names)
            match['baseball'] |= baseball
            continue
        row = dict(id=key,name=name,region=region,lat=round(lat,6),lon=round(lon,6),
                   aliases=sorted(names),baseball=baseball)
        similar.append(row)
        output.append(row)
    missing = aliases.keys() - {r['id'] for r in output}
    if missing or len(output)<6000:
        raise ValueError((missing,len(output)))
    print(len(output), 'venues,',sum(r['baseball'] for r in output),'baseball')
    Path('assets/sports.json').write_text('[\n'+',\n'.join(
        json.dumps(r,ensure_ascii=False,separators=(',',':')) for r in output)+'\n]\n',encoding='utf8')

if __name__ == '__main__':
    build(Path(sys.argv[1]))
