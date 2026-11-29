import sys
from playwright.sync_api import sync_playwright
src, out = sys.argv[1], sys.argv[2]
w = int(sys.argv[3]) if len(sys.argv) > 3 else 600
h = int(sys.argv[4]) if len(sys.argv) > 4 else 750
with sync_playwright() as p:
    b = p.chromium.launch(); pg = b.new_page(viewport={'width': w, 'height': h})
    pg.goto('file://' + src); pg.screenshot(path=out); b.close()
