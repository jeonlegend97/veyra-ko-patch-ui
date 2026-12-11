"""Build the work log (board + documents) from site-src/notes/*.md.

Usage: python3 site-src/build_notes.py
Needs: pip install markdown fonttools brotli

Each note is one markdown file with a small header:

    ---
    title: ...
    type: 문서 | 작업 | 버그 | 이슈 | 개선 | 결정
    status: 할 일 | 진행 중 | 확인 대기 | 대기 | 보류 | 완료 | 적용 | 유지 | 일부 대체됨
    area: 상황판 · 무전 ...
    date: 2026-12-11
    updated: 2026-12-11        (optional)
    summary: one line shown on the board
    related: other-slug, ...   (optional)
    commits: c0d0caf, ...      (optional)
    ---

Output: docs/notes.html (board) and docs/notes/<slug>.html (one page per note).
"""
import base64, html, json, os, re, subprocess, sys, tempfile
import markdown
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from notes_diagrams import DIAGRAMS

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, 'notes')
DOCS = os.path.join(HERE, '..', 'docs')
OUTDIR = os.path.join(DOCS, 'notes')
SUIT = os.path.join(HERE, 'assets', 'suit')
REPO = 'https://github.com/jeonlegend97/veyra-ko-patch-ui/commit/'
FORK = 'https://github.com/jeonlegend97/Veyra-LocalizationPlus/commit/'
UPSTREAM = {'13d25e42', '66b39e44', '2dc6eb5b', '7048af78'}

TYPES = ['문서', '작업', '버그', '이슈', '개선', '결정']
TYPE_ICON = {'문서': '▤', '작업': '☐', '버그': '✕', '이슈': '!', '개선': '↑', '결정': '◆'}
TYPE_TONE = {'문서': '#8C74E0', '작업': '#5FD6BE', '버그': '#FF5F73', '이슈': '#FF9A3C', '개선': '#6FA8FF', '결정': '#9B9BA1'}
COLUMN = {'할 일': '할 일', '진행 중': '진행 중', '확인 대기': '확인 대기', '대기': '대기 · 보류', '보류': '대기 · 보류',
          '완료': '완료', '적용': '완료', '유지': '완료', '일부 대체됨': '완료'}
COLUMNS = ['할 일', '진행 중', '확인 대기', '대기 · 보류', '완료']
STATUS_TONE = {'할 일': 'todo', '진행 중': 'doing', '확인 대기': 'check', '대기': 'wait', '보류': 'wait',
               '완료': 'done', '적용': 'done', '유지': 'done', '일부 대체됨': 'partial'}

def read_notes():
    notes = []
    for f in sorted(os.listdir(SRC)):
        if not f.endswith('.md'): continue
        raw = open(os.path.join(SRC, f), encoding='utf-8').read()
        m = re.match(r'---\n(.*?)\n---\n(.*)', raw, re.S)
        if not m: raise SystemExit(f'{f}: missing header')
        meta = dict(line.split(': ', 1) for line in m.group(1).splitlines() if ': ' in line)
        for key in ('title', 'type', 'status', 'date', 'summary'):
            if key not in meta: raise SystemExit(f'{f}: missing {key}')
        if meta['type'] not in TYPES: raise SystemExit(f'{f}: unknown type {meta["type"]}')
        if meta['status'] not in COLUMN: raise SystemExit(f'{f}: unknown status {meta["status"]}')
        meta['slug'] = f[:-3]
        meta['body'] = m.group(2)
        meta['related'] = [s.strip() for s in meta.get('related', '').split(',') if s.strip()]
        meta['commits'] = [s.strip() for s in meta.get('commits', '').split(',') if s.strip()]
        meta.setdefault('area', '')
        meta.setdefault('updated', meta['date'])
        notes.append(meta)
    slugs = {n['slug'] for n in notes}
    for n in notes:
        for r in n['related']:
            if r not in slugs: raise SystemExit(f'{n["slug"]}: related note {r} not found')
        for link in re.findall(r'\]\(([a-z0-9-]+)\.html\)', n['body']):
            if link not in slugs: raise SystemExit(f'{n["slug"]}: link to {link}.html not found')
    return notes

def md_to_html(text):
    body = markdown.markdown(text, extensions=['tables', 'fenced_code', 'sane_lists'])
    body = body.replace('<li>[ ] ', '<li class="task"><span class="box"></span>').replace('<li>[x] ', '<li class="task done"><span class="box"></span>')
    body = re.sub(r'<p>\s*::diagram-(\w+)::\s*</p>', lambda m: DIAGRAMS[m.group(1)](), body)
    body = re.sub(r'(?<![">=])(https://[^\s<)]+)', r'<a href="\1">\1</a>', body)
    body = body.replace('<table>', '<div class="table"><table>').replace('</table>', '</table></div>')
    body = body.replace('<blockquote>', '<blockquote class="callout">')
    return body

def commit_link(h):
    base = FORK if h in UPSTREAM else REPO
    where = 'PR 브랜치' if h in UPSTREAM else '저장소'
    return f'<a class="commit" href="{base}{h}" title="{where}">{h}</a>'

def esc(s): return html.escape(s, quote=True)
def short_date(d): return d[5:].replace('-', '/')
def type_tag(t): return f'<span class="type" style="--t:{TYPE_TONE[t]}"><i>{TYPE_ICON[t]}</i>{t}</span>'
def status_pill(s): return f'<span class="status s-{STATUS_TONE[s]}">{s}</span>'

def topbar(prefix):
    return (f'<nav class="topbar"><div class="wrap"><a class="brand" href="{prefix}index.html">VEYRA<em>한국어 패치 · 경찰 HUD</em></a>'
            f'<div class="links"><a href="{prefix}index.html#compare">비교</a><a href="{prefix}index.html#changes">변경점</a>'
            f'<a href="{prefix}index.html#system">컴포넌트</a><a href="{prefix}notes.html" class="on">기록</a></div></div></nav>')

FOOTER = ('<footer><div class="wrap">원본 프로그램 <a href="https://github.com/liusihang/Veyra-LocalizationPlus">Veyra · liusihang</a> · '
          '한국어 패치 송그릴 (<a href="https://github.com/sogngrylls/GTA6-Veyra-Korean-Patch">GitHub</a> · <a href="https://www.youtube.com/@SongGrylls">YouTube</a>) · '
          'HUD 디자인 <a href="https://github.com/jeonlegend97/veyra-ko-patch-ui">Jeonlegend97 (UI/UX Designer)</a><br>기록 원본: site-src/notes/</div></footer>')

def page(title, prefix, body, script=''):
    return (f'<!DOCTYPE html>\n<html lang="ko"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
            f'<title>{esc(title)} · Veyra 경찰 HUD 기록</title><link rel="stylesheet" href="{prefix}notes/notes.css"></head>\n<body>'
            f'{topbar(prefix)}{body}{FOOTER}{script}</body></html>')

def note_page(n, notes):
    by = {x['slug']: x for x in notes}
    body = md_to_html(n['body'])
    toc = []
    def anchor(m):
        slug = f'h{len(toc) + 1}'
        toc.append((slug, re.sub(r'<[^>]+>', '', m.group(1))))
        return f'<h2 id="{slug}">{m.group(1)}</h2>'
    body = re.sub(r'<h2>(.*?)</h2>', anchor, body)
    props = [('유형', type_tag(n['type'])), ('상태', status_pill(n['status']))]
    if n['area']: props.append(('영역', esc(n['area'])))
    props.append(('작성', short_date(n['date'])))
    if n['updated'] != n['date']: props.append(('수정', short_date(n['updated'])))
    if n['commits']: props.append(('커밋', ' '.join(commit_link(h) for h in n['commits'])))
    props_html = ''.join(f'<div class="prop"><span class="k">{k}</span><span class="v">{v}</span></div>' for k, v in props)
    related = [by[r] for r in n['related']]
    backlinks = [x for x in notes if n['slug'] in x['related'] and x['slug'] not in n['related'] and x is not n]
    rel = related + backlinks
    rel_html = ''
    if rel:
        rel_html = '<section class="related"><h3>연결된 기록</h3><div class="cards">' + ''.join(
            f'<a class="card" href="{x["slug"]}.html">{type_tag(x["type"])}<b>{esc(x["title"])}</b>{status_pill(x["status"])}</a>' for x in rel) + '</div></section>'
    toc_html = ('<aside class="toc"><b>목차</b>' + ''.join(f'<a href="#{s}">{esc(t)}</a>' for s, t in toc) + '</aside>') if len(toc) > 1 else ''
    main = (f'<main class="doc"><div class="wrap doc-grid"><article>'
            f'<div class="crumbs"><a href="../notes.html">기록</a><span>›</span><a href="../notes.html#type={n["type"]}">{n["type"]}</a></div>'
            f'<h1>{esc(n["title"])}</h1><p class="summary">{esc(n["summary"])}</p><div class="props">{props_html}</div>'
            f'<div class="content">{body}</div>{rel_html}</article>{toc_html}</div></main>')
    return page(n['title'], '../', main)

def board(notes):
    data = [{k: n[k] for k in ('slug', 'title', 'type', 'status', 'area', 'date', 'updated', 'summary')} for n in notes]
    for d, n in zip(data, notes):
        d['column'] = COLUMN[n['status']]
        d['tone'] = STATUS_TONE[n['status']]
        d['checks'] = [len(re.findall(r'^\s*- \[x\]', n['body'], re.M)), len(re.findall(r'^\s*- \[[ x]\]', n['body'], re.M))]
    count = {c: sum(COLUMN[n['status']] == c for n in notes) for c in COLUMNS}
    chips = f'<button data-status="" class="on">전체<span>{len(notes)}</span></button>' + ''.join(
        f'<button data-status="{c}">{c}<span>{count[c]}</span></button>' for c in COLUMNS)
    tcount = {t: sum(n['type'] == t for n in notes) for t in TYPES}
    tchips = f'<button data-type="" class="on">전체<span>{len(notes)}</span></button>' + ''.join(
        f'<button data-type="{t}"><i style="color:{TYPE_TONE[t]}">{TYPE_ICON[t]}</i>{t}<span>{tcount[t]}</span></button>' for t in TYPES)
    # no-JS fallback: every card, newest first
    cards = ''.join(
        f'<a class="dcard" href="notes/{n["slug"]}.html"><div class="row">{type_tag(n["type"])}{status_pill(n["status"])}</div>'
        f'<b>{esc(n["title"])}</b><p>{esc(n["summary"])}</p><div class="row"><small class="area">{esc(n["area"])}</small><small>{short_date(n["updated"])}</small></div></a>'
        for n in sorted(notes, key=lambda n: (n['updated'], n['date']), reverse=True))
    body = f'''<header class="page"><div class="wrap">
<div class="eyebrow">Work log</div><h1>작업 기록</h1>
<p class="lead">작업, 버그와 이슈, 개선, 결정, 문서를 한곳에 모았습니다. 카드를 누르면 문서로 열립니다.</p></div></header>
<main class="board"><div class="wrap">
<div class="filters"><div class="frow"><span class="flabel">유형</span><div class="chips types" role="group" aria-label="유형">{tchips}</div></div>
<div class="frow"><span class="flabel">상태</span><div class="chips statuses" role="group" aria-label="진행 상태">{chips}</div></div></div>
<div id="out" class="docs">{cards}</div>
</div></main>'''
    js = '''<script>
const N=__DATA__;
const ICON=__ICON__,TONE=__TONE__;
const esc=s=>String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const tag=t=>`<span class="type" style="--t:${TONE[t]}"><i>${ICON[t]}</i>${t}</span>`;
const pill=n=>`<span class="status s-${n.tone}">${n.status}</span>`;
const sd=d=>d.slice(5).replace('-','/');
const prog=n=>n.checks[1]?`<span class="prog"><i style="width:${Math.round(n.checks[0]/n.checks[1]*100)}%"></i></span><small class="pc">${n.checks[0]}/${n.checks[1]}</small>`:'';
let status='',type='';
function render(){
 document.querySelectorAll('.statuses button').forEach(b=>{const on=b.dataset.status===status;b.classList.toggle('on',on);b.setAttribute('aria-pressed',on)});
 document.querySelectorAll('.types button').forEach(b=>{const on=b.dataset.type===type;b.classList.toggle('on',on);b.setAttribute('aria-pressed',on)});
 // type is the parent: its counts are fixed totals. status is the child:
 // its counts follow the chosen type, and statuses with no entries are hidden.
 document.querySelectorAll('.types button').forEach(b=>{b.querySelector('span').textContent=N.filter(n=>!b.dataset.type||n.type===b.dataset.type).length});
 document.querySelectorAll('.statuses button').forEach(b=>{const c=N.filter(n=>(!type||n.type===type)&&(!b.dataset.status||n.column===b.dataset.status)).length;b.querySelector('span').textContent=c;b.hidden=!!b.dataset.status&&!c});
 const list=N.filter(n=>(!status||n.column===status)&&(!type||n.type===type)).sort((a,b)=>(b.updated+b.date).localeCompare(a.updated+a.date));
 document.getElementById('out').innerHTML=list.map(n=>`<a class="dcard" href="notes/${n.slug}.html"><div class="row">${tag(n.type)}${pill(n)}</div><b>${esc(n.title)}</b><p>${esc(n.summary)}</p><div class="row"><small class="area">${esc(n.area)}</small>${prog(n)}<small>${sd(n.updated)}</small></div></a>`).join('')||'<p class="empty">없음</p>';
 const h=new URLSearchParams();if(type)h.set('type',type);if(status)h.set('status',status);history.replaceState(null,'',h.toString()?'#'+h.toString():location.pathname);
}
document.querySelector('.statuses').addEventListener('click',e=>{const b=e.target.closest('button');if(b){status=b.dataset.status;render();}});
document.querySelector('.types').addEventListener('click',e=>{const b=e.target.closest('button');if(b){type=b.dataset.type;status='';render();}});
{const h=new URLSearchParams(location.hash.slice(1));status=h.get('status')||'';type=h.get('type')||'';if(status&&!N.some(n=>(!type||n.type===type)&&n.column===status))status='';}
render();
</script>'''
    js = (js.replace('__DATA__', json.dumps(data, ensure_ascii=False)).replace('__ICON__', json.dumps(TYPE_ICON, ensure_ascii=False))
            .replace('__TONE__', json.dumps(TYPE_TONE)))
    return page('작업 기록', '', body, js)

CSS = open(os.path.join(HERE, 'notes.css'), encoding='utf-8').read() if os.path.exists(os.path.join(HERE, 'notes.css')) else ''

def font_faces(text):
    tmp = tempfile.mkdtemp()
    chars = set(text) | set(map(chr, range(0x20, 0x7f))) | set('·→—–▤☐✕↑◆›×')
    open(os.path.join(tmp, 'g.txt'), 'w', encoding='utf-8').write(''.join(sorted(c for c in chars if c >= ' ')))
    faces = []
    for weight, name in [(400, 'Regular'), (500, 'Medium'), (600, 'SemiBold'), (700, 'Bold'), (800, 'ExtraBold')]:
        out = os.path.join(tmp, f'{name}.woff2')
        subprocess.run([sys.executable, '-m', 'fontTools.subset', os.path.join(SUIT, f'SUIT-{name}.ttf'),
                        '--text-file=' + os.path.join(tmp, 'g.txt'), '--flavor=woff2', '--output-file=' + out,
                        '--layout-features=*', '--no-hinting'], check=True)
        b = base64.b64encode(open(out, 'rb').read()).decode()
        faces.append(f'@font-face{{font-family:"SUIT";font-weight:{weight};font-display:swap;src:url(data:font/woff2;base64,{b}) format("woff2")}}')
    return '\n'.join(faces)

def main():
    notes = read_notes()
    os.makedirs(OUTDIR, exist_ok=True)
    for f in os.listdir(OUTDIR):
        if f.endswith('.html'): os.remove(os.path.join(OUTDIR, f))
    pages = {'notes.html': board(notes)}
    for n in notes: pages[os.path.join('notes', n['slug'] + '.html')] = note_page(n, notes)
    for rel, text in pages.items(): open(os.path.join(DOCS, rel), 'w', encoding='utf-8').write(text)
    plain = re.sub(r'<[^>]+>', ' ', ''.join(pages.values()))
    open(os.path.join(OUTDIR, 'notes.css'), 'w', encoding='utf-8').write(font_faces(html.unescape(plain)) + '\n' + CSS)
    print(f'written board + {len(notes)} notes')

if __name__ == '__main__':
    main()
