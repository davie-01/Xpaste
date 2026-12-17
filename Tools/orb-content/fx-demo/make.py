# 生成效果确认页：把各方案的帧图集（PNG）以 data URL 嵌进 template.html，
# 浏览器从本地文件打开时也能当 WebGL 贴图用。
# 用法：python3 Tools/orb-content/fx-demo/make.py 输出.html 名称=图集.png[=说明] ...
import base64
import json
import os
import sys

here = os.path.dirname(os.path.abspath(__file__))
out = sys.argv[1]
atlases, notes = {}, {}
for arg in sys.argv[2:]:
    parts = arg.split("=", 2)
    name, path = parts[0], parts[1]
    with open(path, "rb") as f:
        atlases[name] = "data:image/png;base64," + base64.b64encode(f.read()).decode()
    notes[name] = parts[2] if len(parts) > 2 else ""
html = open(os.path.join(here, "template.html"), encoding="utf-8").read()
html = html.replace("/*ATLASES*/{}", json.dumps(atlases)).replace("/*NOTES*/{}", json.dumps(notes, ensure_ascii=False))
open(out, "w", encoding="utf-8").write(html)
print("写好了：", out, f"{os.path.getsize(out) // 1024} KB")
