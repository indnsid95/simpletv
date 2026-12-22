"""Builds the single-file web version.

    python web/build_web.py [build_number] [owner/repo] [output_path]
"""
import ast
import pathlib
import re
import sys

here = pathlib.Path(__file__).resolve().parent
build = int(sys.argv[1]) if len(sys.argv) > 1 else 0
repo = sys.argv[2] if len(sys.argv) > 2 else ""
out = pathlib.Path(sys.argv[3]) if len(sys.argv) > 3 else here / "dist" / "simpletv_web.py"

src = (here / "simpletv_web.py").read_text(encoding="utf-8")
html = (here / "index.html").read_text(encoding="utf-8")
assert '"""' not in html, "index.html must not contain triple quotes"
if not re.match(r"^[\w.-]*/?[\w.-]*$", repo):
    raise SystemExit("bad repo name")

src = src.replace("__INDEX_HTML__", html)
src = re.sub(r"^WEB_BUILD = 0  # @@BUILD@@$", "WEB_BUILD = %d  # @@BUILD@@" % build, src, flags=re.M)
src = re.sub(r'^DEFAULT_REPO = ""  # @@REPO@@$', 'DEFAULT_REPO = "%s"  # @@REPO@@' % repo, src, flags=re.M)
ast.parse(src)
out.parent.mkdir(parents=True, exist_ok=True)
out.write_text(src, encoding="utf-8")
print("wrote", out, "build", build)
