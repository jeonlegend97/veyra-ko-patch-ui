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
    work = [n for n in notes if n['type'] != '결정']
    counts = {
        '진행 중': sum(COLUMN[n['status']] == '진행 중' for n in work),
        '할 일': sum(COLUMN[n['status']] == '할 일' for n in work),
        '확인 대기': sum(COLUMN[n['status']] == '확인 대기' for n in work),
        '열린 버그 · 이슈': sum(n['type'] in ('버그', '이슈') and COLUMN[n['status']] != '완료' for n in notes),
    }
    stat_key = {'진행 중': 'status=진행 중', '할 일': 'status=할 일', '확인 대기': 'status=확인 대기', '열린 버그 · 이슈': 'open=1'}
    stats = ''.join(f'<a class="stat" href="#{stat_key[k]}"><b>{v}</b><span>{k}</span></a>' for k, v in counts.items())
    type_chips = '<button data-type="" class="on">전체</button>' + ''.join(
        f'<button data-type="{t}"><i style="color:{TYPE_TONE[t]}">{TYPE_ICON[t]}</i>{t}</button>' for t in TYPES)
    rows = ''.join(
        f'<tr><td>{type_tag(n["type"])}</td><td><a href="notes/{n["slug"]}.html">{esc(n["title"])}</a><small>{esc(n["summary"])}</small></td>'
        f'<td>{status_pill(n["status"])}</td><td>{esc(n["area"])}</td><td>{short_date(n["updated"])}</td></tr>'
        for n in sorted(notes, key=lambda n: n['updated'], reverse=True))
    body = f'''<header class="page"><div class="wrap">
<div class="eyebrow">Work log</div><h1>작업 기록</h1>
<p class="lead">진행 중인 작업, 버그와 이슈, 개선, 결정, 문서를 한곳에서 봅니다. 항목을 누르면 문서로 열립니다.</p>
<div class="stats">{stats}</div></div></header>
<main class="board"><div class="wrap">
<div class="bar"><div class="views" role="tablist"><button data-view="board" class="on">보드</button><button data-view="table">표</button><button data-view="log">로그</button><button data-view="docs">문서</button></div>
<input id="q" type="search" placeholder="검색 (제목 · 내용 · 영역)" aria-label="기록 검색"></div>
<div class="types">{type_chips}</div>
<div id="out"><div class="table"><table><thead><tr><th>유형</th><th>제목</th><th>상태</th><th>영역</th><th>수정</th></tr></thead><tbody>{rows}</tbody></table></div></div>
</div></main>'''
    js = '''<script>
const N=__DATA__;
const ICON=__ICON__,TONE=__TONE__,COLS=__COLS__;
const esc=s=>String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const tag=t=>`<span class="type" style="--t:${TONE[t]}"><i>${ICON[t]}</i>${t}</span>`;
const pill=n=>`<span class="status s-${n.tone}">${n.status}</span>`;
const sd=d=>d.slice(5).replace('-','/');
const prog=n=>n.checks[1]?`<span class="prog"><i style="width:${Math.round(n.checks[0]/n.checks[1]*100)}%"></i></span><small class="pc">${n.checks[0]}/${n.checks[1]}</small>`:'';
let st={view:'board',type:'',status:'',open:'',q:''};
function readHash(){const h=new URLSearchParams(location.hash.slice(1));for(const k of ['view','type','status','open','q'])st[k]=h.get(k)||(k==='view'?'board':'');}
function writeHash(){const h=new URLSearchParams();for(const[k,v]of Object.entries(st))if(v&&!(k==='view'&&v==='board'))h.set(k,v);history.replaceState(null,'','#'+h.toString());}
function pick(){const q=st.q.toLowerCase();return N.filter(n=>(!st.type||n.type===st.type)&&(!st.status||n.column===st.status)&&(!st.open||(['버그','이슈'].includes(n.type)&&n.column!=='완료'))&&(!q||(n.title+' '+n.summary+' '+n.area).toLowerCase().includes(q)));}
const link=n=>`notes/${n.slug}.html`;
function card(n){return `<a class="kcard" href="${link(n)}"><div class="row">${tag(n.type)}<small>${sd(n.updated)}</small></div><b>${esc(n.title)}</b><p>${esc(n.summary)}</p><div class="row">${n.area?`<small class="area">${esc(n.area)}</small>`:'<span></span>'}${prog(n)}</div></a>`;}
function render(){
 document.querySelectorAll('.views button').forEach(b=>b.classList.toggle('on',b.dataset.view===st.view));
 document.querySelectorAll('.types button').forEach(b=>b.classList.toggle('on',b.dataset.type===st.type));
 document.getElementById('q').value=st.q;
 let list=pick(),out='';
 const filt=(st.status||st.open)?`<div class="filt">${st.open?'열린 버그 · 이슈':st.status} <button data-clear aria-label="필터 지우기">×</button></div>`:'';
 if(st.view==='board'){
  const items=st.type?list:list.filter(n=>n.type!=='결정');
  out=`<div class="kanban">${COLS.map(c=>{const it=items.filter(n=>n.column===c).sort((a,b)=>b.updated.localeCompare(a.updated));return `<section class="col"><h3>${c}<span>${it.length}</span></h3>${it.map(card).join('')||'<p class="empty">없음</p>'}</section>`}).join('')}</div>`;
 }else if(st.view==='table'){
  out=`<div class="table"><table><thead><tr><th>유형</th><th>제목</th><th>상태</th><th>영역</th><th>수정</th></tr></thead><tbody>${list.sort((a,b)=>b.updated.localeCompare(a.updated)).map(n=>`<tr><td>${tag(n.type)}</td><td><a href="${link(n)}">${esc(n.title)}</a><small>${esc(n.summary)}</small></td><td>${pill(n)}</td><td>${esc(n.area)}</td><td>${sd(n.updated)}</td></tr>`).join('')||'<tr><td colspan="5" class="empty">없음</td></tr>'}</tbody></table></div>`;
 }else if(st.view==='log'){
  const days=[...new Set(list.map(n=>n.date))].sort().reverse();
  out=`<div class="log">${days.map(d=>`<section><h3>${sd(d)}</h3>${list.filter(n=>n.date===d).map(n=>`<a class="lrow" href="${link(n)}">${tag(n.type)}<b>${esc(n.title)}</b>${pill(n)}<small>${esc(n.summary)}</small></a>`).join('')}</section>`).join('')||'<p class="empty">없음</p>'}</div>`;
 }else{
  const docs=list.filter(n=>n.type==='문서');
  out=`<div class="docs">${docs.map(n=>`<a class="dcard" href="${link(n)}"><i>▤</i><b>${esc(n.title)}</b><p>${esc(n.summary)}</p><div class="row">${pill(n)}<small>${sd(n.updated)}</small></div></a>`).join('')||'<p class="empty">없음</p>'}</div>`;
 }
 document.getElementById('out').innerHTML=filt+out;writeHash();
}
document.querySelector('.views').addEventListener('click',e=>{const b=e.target.closest('button');if(b){st.view=b.dataset.view;render();}});
document.querySelector('.types').addEventListener('click',e=>{const b=e.target.closest('button');if(b){st.type=b.dataset.type;render();}});
document.getElementById('out').addEventListener('click',e=>{if(e.target.matches('[data-clear]')){st.status='';st.open='';render();}});
document.getElementById('q').addEventListener('input',e=>{st.q=e.target.value;render();});
window.addEventListener('hashchange',()=>{readHash();render();});
readHash();render();
</script>'''
    js = (js.replace('__DATA__', json.dumps(data, ensure_ascii=False)).replace('__ICON__', json.dumps(TYPE_ICON, ensure_ascii=False))
            .replace('__TONE__', json.dumps(TYPE_TONE)).replace('__COLS__', json.dumps(COLUMNS, ensure_ascii=False)))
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
