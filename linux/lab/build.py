#!/usr/bin/env python3
"""Builds resources/lab.html: the lab page (index.html template + sketch.js + p5.min.js + the
portrait's data), one file, no network. Run from linux/:  python3 lab/build.py [path/to/p5.min.js]"""
import json, sys, os
here = os.path.dirname(os.path.abspath(__file__)); res = os.path.join(here, '..', 'resources')
p5 = open(sys.argv[1] if len(sys.argv) > 1 else os.path.join(here, 'p5.min.js'), encoding='utf-8').read()
def art(name):
    r = lambda ext: open(os.path.join(res, f'ascii-hero-{name}.{ext}')).read().split('\n')[:-1]
    return {'txt': r('txt'), 'cls': r('cls'), 'pal': open(os.path.join(res, f'ascii-hero-{name}.pal')).read().split()}
data = {'cols': 230, 'rows': 124, 'light': art('light'), 'dark': art('dark')}
sketch = open(os.path.join(here, 'sketch.js'), encoding='utf-8').read()
html = f'''<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><title>Iris Lab</title>
<meta name="viewport" content="width=device-width,initial-scale=1">
<style>html,body{{margin:0;height:100%;overflow:hidden;background:#0b0405}}canvas{{display:block}}</style>
<!-- p5.js 1.11.2, LGPL-2.1, https://p5js.org, unmodified and minified below -->
<script>{p5}</script>
<script>const DATA = {json.dumps(data, separators=(',', ':'))};</script>
<script>{sketch}</script>
</head><body></body></html>
'''
open(os.path.join(res, 'lab.html'), 'w', encoding='utf-8').write(html)
print('lab.html', len(html), 'bytes')
