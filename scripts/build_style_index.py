"""Rebuild the checked-in style index. No images or remote JS execution."""
from pathlib import Path
import csv, hashlib, io, json, re, sys, urllib.request

ROOT = Path(__file__).resolve().parents[1]
THETA = 'https://raw.githubusercontent.com/ThetaCursed/Illustrious-NoobAI-Style-Explorer/ef220b46f2b67f5e7f82291e92a6a8ebac9fb781/'
MZ = 'https://raw.githubusercontent.com/MzMaXaM/Illustruous-Artists/a64960bf03f01538f77d852f0527ba8e7bea6583/'

def load(name, url, digest):
    if len(sys.argv) == 2:
        raw = (Path(sys.argv[1])/name).read_bytes()
    else:
        with urllib.request.urlopen(url, timeout=40) as r:
            raw = r.read(4_000_000)
    if hashlib.sha256(raw).hexdigest() != digest:
        raise ValueError('Unexpected upstream snapshot: ' + name)
    return raw.decode('utf-8-sig')

def norm(tag):
    tag = tag.lower().replace('\\(', '(').replace('\\)', ')')
    tag = '_'.join(tag.replace('_', ' ').split())
    if (len(tag.encode()) <= 100 and re.fullmatch(r"[\w.'!+()@~-]+", tag)
            and not tag.startswith(('-', '~')) and '..' not in tag
            and tag not in {'anonymous','unknown_artist','unknown','artist_request','no_artist','multiple_artists','original'}):
        return tag

index = {}
def add(name, col, count):
    k = norm(name)
    if not k: return
    values = index.setdefault(k, [0,0,0])
    values[col] = max(values[col], int(count))

for line in load('theta.txt',THETA+'Illustrious-NoobAI-33k-Compatible-Artists.txt','4227e69ef74bf5396ea13e142442475b555c6a6d0fed25eaebc34d1c110205dd').splitlines():
    add(line,0,1)
js = load('data.js',THETA+'app/data.js','a6e4be95ef791feaf4f56ff178581273a0e73bafe9c1e33dc5372ac5784a7fcd')
for row in json.loads(js.partition('const galleryData = ')[2].strip().removesuffix(';')):
    add(row['name'],1,row['post_count'])
for row in csv.DictReader(io.StringIO(load('mz.csv',MZ+'noobai-artists.csv','2503c193e27165c04f4b376d0d8aa71263a820b78797a530020d1d989db1840f'))):
    add(row['ARTIST'],2,row['COUNT'])
assert len(index)>32000
features=json.loads((ROOT/'App/StyleFeatures.json').read_text())
assert set(features)<=index.keys(), set(features)-index.keys()
assert all(len(set(v))==len(v) for v in features.values())
output=''.join(f'{k}\t{t}\t{a}\t{b}\n' for k,(t,a,b) in sorted(index.items()))
(ROOT/'App/StyleArtists.tsv').write_text(output,encoding='utf-8')
print(len(index),'names,',sum(a+b>0 for _,a,b in index.values()),'with counts,',len(features),'feature profiles')
