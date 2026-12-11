from pathlib import Path
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED
p = Path(__file__).resolve().parent
source = '// 画风蒸馏器。仅供非商业使用，见 NOTICE.txt。\nconst LIBRARY = '+(p/'library.json').read_text().strip()+';\n'+(p/'weight-tools.js').read_text()+(p/'adapter.js').read_text()
with ZipFile(p/'HuaPiDistiller.zip','w') as z:
    for name in ['manifest.json','distiller.js','library.json','NOTICE.txt']:
        data = source.encode() if name == 'distiller.js' else (p/name).read_bytes()
        info = ZipInfo(name,(2026,12,11,0,0,0))
        info.compress_type = ZIP_DEFLATED
        z.writestr(info,data)
