"""Build docs/notes.html (작업 기록 · 핸드오프) from site-src/notes.md.

Usage: python3 site-src/build_notes.py
Needs: pip install markdown fonttools brotli
"""
import base64, os, re, subprocess, sys, tempfile
import markdown

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, 'notes.md')
OUT = os.path.join(HERE, '..', 'docs', 'notes.html')
SUIT = os.path.join(HERE, 'assets', 'suit')

md = open(SRC, encoding='utf-8').read()
body = markdown.markdown(md, extensions=['tables', 'fenced_code', 'sane_lists'])
# task lists
body = body.replace('<li>[ ] ', '<li class="task"><span class="box"></span>').replace('<li>[x] ', '<li class="task done"><span class="box"></span>')
# bare links
body = re.sub(r'(?<![">])(https://[^\s<]+)', r'<a href="\1">\1</a>', body)
# status words in tables
for word, cls in [('적용 (인게임 확인 대기)', 'wait'), ('초안 작성 중', 'wait'), ('적용 (한국어만, PR 제외)', 'ok'), ('적용', 'ok'), ('유지', 'ok'), ('PR #4', 'wait')]:
    body = body.replace(f'<td>{word}</td>', f'<td><span class="tag {cls}">{word}</span></td>')
body = re.sub(r'<td>([^<]*대체)</td>', r'<td><span class="tag old">\1</span></td>', body)
title = re.search(r'<h1>(.*?)</h1>', body).group(1)
body = re.sub(r'<h1>.*?</h1>\s*', '', body, count=1)
lead, body = re.match(r'\s*(<p>.*?</p>)(.*)', body, re.S).groups()

# SUIT subset for the glyphs on this page
tmp = tempfile.mkdtemp()
chars = set(re.sub(r'<[^>]+>', '', title + lead + body)) | set(map(chr, range(0x20, 0x7f))) | set('·→—–')
open(os.path.join(tmp, 'g.txt'), 'w', encoding='utf-8').write(''.join(sorted(c for c in chars if c >= ' ')))
faces = []
for weight, name in [(400, 'Regular'), (500, 'Medium'), (700, 'Bold'), (800, 'ExtraBold')]:
    out = os.path.join(tmp, f'{name}.woff2')
    subprocess.run([sys.executable, '-m', 'fontTools.subset', os.path.join(SUIT, f'SUIT-{name}.ttf'),
                    '--text-file=' + os.path.join(tmp, 'g.txt'), '--flavor=woff2', '--output-file=' + out,
                    '--layout-features=*', '--no-hinting'], check=True)
    b = base64.b64encode(open(out, 'rb').read()).decode()
    faces.append(f'@font-face{{font-family:"SUIT";font-weight:{weight};src:url(data:font/woff2;base64,{b}) format("woff2")}}')

CSS = ''.join(faces) + '''
:root{--bg:#000;--s1:#0d0d0e;--s2:#151517;--s3:#1d1d20;--ink:#fff;--mute:#9b9ba1;--faint:#5c5c63;--line:rgba(255,255,255,.08);--acc:linear-gradient(90deg,#ff3d8b,#ff9a3c);--accent:#ff5f73}
*{box-sizing:border-box}
html{scroll-behavior:smooth;scroll-padding-top:72px}
body{margin:0;background:var(--bg);color:var(--ink);font:15px/1.7 "SUIT","Malgun Gothic",sans-serif;-webkit-font-smoothing:antialiased}
.wrap{max-width:1040px;margin:0 auto;padding:0 max(4vw,20px)}
.topbar{position:sticky;top:0;z-index:20;background:rgba(0,0,0,.72);-webkit-backdrop-filter:blur(14px);backdrop-filter:blur(14px)}
.topbar .wrap{max-width:1440px;display:flex;align-items:center;justify-content:space-between;height:60px;gap:16px}
.brand{font:800 15px/1 "SUIT",sans-serif;letter-spacing:.02em;white-space:nowrap;color:#fff;text-decoration:none}.brand em{font-style:normal;font-weight:500;color:var(--mute);margin-left:8px}
.links{display:flex;gap:4px;overflow-x:auto}.links a{flex:none;color:var(--mute);text-decoration:none;font-size:13px;padding:8px 12px;border-radius:999px}.links a:hover{color:#fff;background:var(--s2)}.links a.on{color:#fff;background:var(--s2)}
header.page{padding:72px 0 32px;border-bottom:1px solid var(--line)}
.eyebrow{font-size:12px;font-weight:700;letter-spacing:.12em;text-transform:uppercase;background:var(--acc);-webkit-background-clip:text;background-clip:text;color:transparent}
h1{font-size:clamp(30px,4vw,44px);line-height:1.2;margin:10px 0 12px;font-weight:800}
.lead{color:var(--mute);margin:0;max-width:680px}
nav.toc{display:flex;flex-wrap:wrap;gap:8px;margin-top:24px}nav.toc a{color:#ddd;text-decoration:none;font-size:13px;padding:6px 12px;border-radius:999px;background:var(--s2)}nav.toc a:hover{background:var(--s3)}
main{padding:16px 0 96px}
h2{font-size:22px;margin:56px 0 16px;font-weight:700}
h3{font-size:16px;margin:28px 0 8px;font-weight:700;color:#fff}
p,li{color:#d4d4d8}
a{color:#ff8fa0}
code{font-family:ui-monospace,Menlo,Consolas,monospace;font-size:.88em;background:var(--s2);padding:2px 6px;border-radius:6px;color:#fff}
.table{overflow-x:auto;border:1px solid var(--line);border-radius:12px;background:var(--s1)}
table{width:100%;border-collapse:collapse;font-size:14px}
th{text-align:left;font-weight:600;color:var(--mute);font-size:12px;letter-spacing:.04em;padding:12px 14px;border-bottom:1px solid var(--line);white-space:nowrap}
td{padding:12px 14px;border-bottom:1px solid var(--line);vertical-align:top;color:#e4e4e7}
tr:last-child td{border-bottom:0}
td:first-child{white-space:nowrap;color:var(--mute)}
.tag{display:inline-block;font-size:12px;font-weight:600;padding:2px 8px;border-radius:999px;white-space:nowrap}
.tag.ok{background:rgba(95,214,190,.14);color:#5fd6be}.tag.wait{background:rgba(255,154,60,.14);color:#ffb067}.tag.old{background:var(--s2);color:var(--faint);text-decoration:line-through}
ul{padding-left:20px}li{margin:4px 0}
li.task{list-style:none;margin-left:-20px;display:flex;gap:10px;align-items:flex-start}
li.task .box{flex:none;width:16px;height:16px;border:1.5px solid var(--faint);border-radius:4px;margin-top:5px}
li.task.done{color:var(--faint);text-decoration:line-through}li.task.done .box{background:var(--accent);border-color:var(--accent)}
footer{border-top:1px solid var(--line);padding:24px 0 48px;color:var(--faint);font-size:13px}
@media(max-width:640px){.brand em{display:none}td,th{padding:10px}}
'''

# wrap tables, build the section index
body = body.replace('<table>', '<div class="table"><table>').replace('</table>', '</table></div>')
toc = []
def anchor(m):
    text = m.group(1)
    slug = 's' + str(len(toc) + 1)
    toc.append((slug, re.sub(r'<[^>]+>', '', text)))
    return f'<h2 id="{slug}">{text}</h2>'
body = re.sub(r'<h2>(.*?)</h2>', anchor, body)
toc_html = ''.join(f'<a href="#{s}">{t}</a>' for s, t in toc)

html = f'''<!DOCTYPE html>
<html lang="ko"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>{title} · Veyra 경찰 HUD</title><style>{CSS}</style></head>
<body>
<nav class="topbar"><div class="wrap"><a class="brand" href="index.html">VEYRA<em>한국어 패치 · 경찰 HUD</em></a><div class="links"><a href="index.html#compare">비교</a><a href="index.html#langs">다국어</a><a href="index.html#changes">변경점</a><a href="index.html#system">컴포넌트</a><a href="index.html#icons">아이콘</a><a href="notes.html" class="on">기록</a></div></div></nav>
<header class="page"><div class="wrap"><div class="eyebrow">Docs</div><h1>{title}</h1><div class="lead">{lead}</div><nav class="toc">{toc_html}</nav></div></header>
<main><div class="wrap">{body}</div></main>
<footer><div class="wrap">원본 프로그램 <a href="https://github.com/liusihang/Veyra-LocalizationPlus">Veyra · liusihang</a> · 한국어 패치 송그릴 (<a href="https://github.com/sogngrylls/GTA6-Veyra-Korean-Patch">GitHub</a> · <a href="https://www.youtube.com/@SongGrylls">YouTube</a>) · HUD 디자인 <a href="https://github.com/jeonlegend97/veyra-ko-patch-ui">Jeonlegend97 (UI/UX Designer)</a><br>이 페이지 원본: site-src/notes.md</div></footer>
</body></html>'''
open(OUT, 'w', encoding='utf-8').write(html)
print('written', os.path.normpath(OUT), len(html) // 1024, 'KB')
