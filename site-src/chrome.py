# Page chrome for the v1.1 comparison page: Rockstar-like minimal dark theme,
# design-system style sections. Runs inside build.py before the font subset.
import base64, io, re
from PIL import Image

def jpeg_uri(path, box=None, width=1600, q=72):
    im = Image.open(path).convert('RGB')
    if box: im = im.crop(box)
    h = round(im.height * width / im.width)
    im = im.resize((width, h), Image.LANCZOS)
    b = io.BytesIO(); im.save(b, 'JPEG', quality=q, optimize=True, progressive=True)
    return 'data:image/jpeg;base64,' + base64.b64encode(b.getvalue()).decode()

HERO = jpeg_uri(os.path.join(HERE, 'assets', 'bg', 'bg_72.jpg'), (0, 0, 1920, 820), 1600, 70)
GAME = jpeg_uri(os.path.join(HERE, 'assets', 'bg', 'bg_30.jpg'), (0, 0, 1200, 700), 1200, 62)
FRAME = jpeg_uri(os.path.join(HERE, 'assets', 'bg', 'bg_30.jpg'), None, 1920, 60)

CHROME_CSS = r'''
/* ---------- page chrome · v1.1 ----------
VOICE  calm product page, like a game studio's media site
IDEA   a design-system sheet for one HUD: specimen tiles over gameplay
PICTURE full-bleed gameplay hero, then live BEFORE/AFTER panels
COLOUR black ground, white type, one sunset accent (pink → orange)
TYPE   SUIT for all text (GTA VI UI font)
*/
:root{--bg:#000;--s1:#0d0d0e;--s2:#151517;--s3:#1d1d20;--ink:#fff;--mute:#9b9ba1;--faint:#5c5c63;--line:rgba(255,255,255,.07);--acc:linear-gradient(90deg,#ff3d8b,#ff9a3c);--accent:#ff5f73;--game:url(__GAME__)}
html{scroll-behavior:smooth;scroll-padding-top:72px}
body{background:var(--bg);color:var(--ink);font:15px/1.65 "SpoqaNeo","Malgun Gothic",sans-serif;-webkit-font-smoothing:antialiased}
.wrap{max-width:1440px;margin:0 auto;padding:0 max(4vw,20px)}
.topbar{position:sticky;top:0;z-index:20;background:rgba(0,0,0,.72);-webkit-backdrop-filter:blur(14px);backdrop-filter:blur(14px)}
.topbar .wrap{display:flex;align-items:center;justify-content:space-between;height:60px;gap:16px}
.brand{font:800 15px/1 "Archivo","SpoqaNeo",sans-serif;letter-spacing:.02em;white-space:nowrap}.brand em{font-style:normal;font-weight:500;color:var(--mute);margin-left:8px}
.langs{display:flex;flex:none;gap:2px;padding:3px;border-radius:999px;background:var(--s2)}.langs a{color:var(--mute);text-decoration:none;font-size:12px;padding:5px 10px;border-radius:999px;white-space:nowrap}.langs a:hover{color:#fff}.langs a.on{color:#000;background:#fff;font-weight:700}
@media(max-width:900px){.brand em{display:none}.links{flex:1;min-width:0}}
.links{display:flex;gap:4px;overflow-x:auto}.links a{flex:none;color:var(--mute);text-decoration:none;font-size:13px;padding:8px 12px;border-radius:999px}.links a:hover{color:#fff;background:var(--s2)}
.hero{position:relative;width:100%;min-height:80vh;display:flex;align-items:flex-end;background:#000}
.hero-slides{position:absolute;inset:0;overflow:hidden}
.hero-bg{position:absolute;inset:0;background:50% 30%/cover no-repeat;opacity:0;transform:scale(1.08);transform-origin:60% 45%;animation:heroKB 49s linear infinite;will-change:opacity,transform}
@keyframes heroKB{0%{opacity:0;transform:scale(1.08)}3.1%{opacity:1}14.3%{opacity:1}17.4%{opacity:0;transform:scale(1)}100%{opacity:0;transform:scale(1)}}
@media(prefers-reduced-motion:reduce){.hero-bg{animation:none;transform:none}.hero-bg:first-child{opacity:1}}
.hero-shade{position:absolute;inset:0;background:linear-gradient(180deg,rgba(0,0,0,.10) 0%,rgba(0,0,0,.18) 45%,#000 100%),linear-gradient(90deg,rgba(0,0,0,.55),transparent 60%)}
.hero-in{position:relative;padding-bottom:40px;padding-top:72px;width:100%}
.kicker{display:inline-block;font-size:13px;font-weight:700;letter-spacing:.02em;background:var(--acc);-webkit-background-clip:text;background-clip:text;color:transparent;margin:0 0 14px}
.hero h1{font:800 clamp(40px,min(6vw,9vh),84px)/.98 "Archivo","SpoqaNeo",sans-serif;letter-spacing:-.03em;margin:0 0 16px;text-wrap:balance}
.hero h1 span{color:var(--mute);font-weight:500}
.lead{max-width:none;font-size:16px;color:#d6d6da;margin:0 0 28px;word-break:keep-all}.lead span{display:block}
.stats{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:12px;margin:0;max-width:900px}
.stats div{background:rgba(20,20,22,.62);-webkit-backdrop-filter:blur(12px);backdrop-filter:blur(12px);border-radius:12px;padding:12px 16px}
.stats dt{font-size:12px;color:var(--mute)}.stats dd{margin:2px 0 0;font:800 26px/1.1 "Archivo","SpoqaNeo",sans-serif;letter-spacing:-.02em}.stats dd span{font-size:18px;color:var(--mute);font-weight:600}.stats small{display:block;font-size:11px;color:var(--faint);margin-top:4px}
main{max-width:none;margin:0;padding:0}
.sec{padding:clamp(64px,8vw,112px) 0}.sec+.sec{padding-top:0}
.sec-head{display:flex;align-items:flex-end;justify-content:space-between;gap:24px;margin-bottom:28px;flex-wrap:wrap}
.sec-head h2{font:800 clamp(28px,3.4vw,44px)/1.05 "Archivo","SpoqaNeo",sans-serif;letter-spacing:-.02em;margin:0}
.sec-head p{margin:0;color:var(--mute);max-width:520px;font-size:15px}
.eyebrow{font-size:12px;color:var(--accent);font-weight:700;margin:0 0 8px}
/* compare */
.toolbar{display:flex;flex-wrap:wrap;gap:10px;align-items:center;background:var(--s1);border-radius:14px;padding:12px;margin-bottom:12px}
.toolbar label{display:flex;align-items:center;gap:8px;color:var(--mute);font-size:13px;margin:0}
.toolbar .grow{flex:1 1 280px;min-width:0;max-width:100%}.toolbar .grow select{flex:1;min-width:0;max-width:100%;text-overflow:ellipsis}
.toolbar select{appearance:none;background:var(--s3) url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='10' height='6'%3E%3Cpath d='M1 1l4 4 4-4' stroke='%23999' fill='none' stroke-width='1.4'/%3E%3C/svg%3E") no-repeat right 12px center;color:#fff;border:0;border-radius:999px;padding:9px 32px 9px 14px;font:inherit;font-size:13px;min-height:38px}
.toolbar select:focus-visible,.toolbar input:focus-visible{outline:2px solid var(--accent);outline-offset:2px}
.toolbar .chk{background:var(--s3);border-radius:999px;padding:0 14px;min-height:38px;cursor:pointer;color:#ddd}
.toolbar input{accent-color:#ff5f73;width:15px;height:15px}
.scenario-description{color:var(--mute);font-size:13px;margin:0 0 16px;padding-left:4px}
.pair{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1fr);gap:12px}
.panel{background:var(--s1);border:0;border-radius:16px;overflow:hidden}
.panelhead{display:flex;align-items:baseline;justify-content:space-between;gap:12px;padding:16px 20px;border:0}
.panelhead b{font:700 15px/1.3 "Archivo","SpoqaNeo",sans-serif}.panelhead small{color:var(--mute);font-size:12px;text-align:right}
.pill{display:inline-block;font-size:11px;font-weight:700;padding:3px 8px;border-radius:999px;margin-right:8px;vertical-align:2px;background:var(--s3);color:var(--mute)}.pill.new{background:var(--acc);color:#111}
.viewport{height:520px;background:#111}
.stage.old,.stage.new{background:url(__FRAME__) 0 0/1920px 1080px no-repeat}
.viewport:before{content:'';position:absolute;inset:0;background:rgba(0,0,0,.18);pointer-events:none}
.note{border:0;padding:14px 20px;color:var(--faint);font-size:12px}
/* changes */
.groups{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1fr);gap:12px}
.group{background:var(--s1);border-radius:16px;padding:22px 22px 8px}
.group h3{font:700 16px/1.3 "Archivo","SpoqaNeo",sans-serif;margin:0 0 14px}
.cmp{width:100%;min-width:0;border-collapse:collapse;font-size:13px}
.cmp th{font-weight:500;color:var(--faint);font-size:11px;background:none;padding:0 0 8px;border:0;text-align:left}
.cmp td{padding:11px 0;border:0;border-top:1px solid var(--line);vertical-align:top}
.cmp td:first-child{color:var(--mute);width:28%;padding-right:12px}.cmp td:nth-child(2){color:#8d8d93;width:30%;padding-right:12px}.cmp td:last-child{color:#fff}
/* system */
.sys{display:grid;grid-template-columns:repeat(12,minmax(0,1fr));gap:12px}
.tile{background:var(--s1);border-radius:16px;padding:22px;min-width:0}
.tile h3{font:700 15px/1.3 "Archivo","SpoqaNeo",sans-serif;margin:0 0 4px}.tile .sub{color:var(--faint);font-size:12px;margin:0 0 18px}
.span4{grid-column:span 4}.span5{grid-column:span 5}.span6{grid-column:span 6}.span7{grid-column:span 7}.span8{grid-column:span 8}.span12{grid-column:span 12}
.sw{display:grid;grid-template-columns:repeat(auto-fill,minmax(190px,1fr));gap:12px 16px}
.swatch{display:flex;align-items:flex-start;gap:10px;min-width:0}.swatch i{flex:none;width:34px;height:34px;border-radius:9px}.swatch>div{min-width:0;flex:1}.swatch b{display:block;font-size:12px;font-weight:500;line-height:1.35;word-break:keep-all;overflow-wrap:anywhere}.swatch small{display:block;font-size:11px;line-height:1.35;color:var(--muted,#9aa3ad);word-break:keep-all;margin-top:1px}.swatch code{display:block;margin-top:3px;font:11px/1.2 ui-monospace,monospace;color:var(--faint)}
.type{display:flex;flex-direction:column;gap:2px}.type div{display:flex;align-items:baseline;justify-content:space-between;gap:12px;padding:10px 0;border-top:1px solid var(--line)}.type div:first-child{border-top:0}.type span{color:var(--faint);font-size:11px;white-space:nowrap}
.stagebox{position:relative;border-radius:12px;padding:22px;background:#222 var(--game) center/cover;overflow:hidden;min-height:120px;display:flex;flex-wrap:wrap;gap:10px;align-items:flex-start;align-content:flex-start;font-family:"SpoqaNeo",sans-serif;color:#fff}
.stagebox:before{content:'';position:absolute;inset:0;background:rgba(0,0,0,.25)}.stagebox>*{position:relative}
.stagebox.col{flex-direction:column}
.spec-label{position:relative;font-size:11px;color:rgba(255,255,255,.6);margin:0 0 -4px;width:100%}
.unitlist{display:inline-flex;flex-direction:column;align-items:flex-start;gap:8px;background:rgba(5,8,10,.60);padding:12px 14px;width:auto;max-width:100%}
/* icons */
.icon-grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(196px,1fr));gap:8px}
.svg-reference{display:contents}
.svg-reference span{display:flex;align-items:center;gap:12px;background:var(--s1);border-radius:12px;padding:14px;font-size:12px;color:#ddd;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.svg-reference img{width:28px;height:28px;flex:none}
.removed{color:var(--faint);font-size:12px;margin:16px 0 0}
details.legacy{margin-top:28px;background:var(--s1);border-radius:16px;padding:18px 22px}
details.legacy summary{cursor:pointer;color:#ddd;font-size:14px}
.icon-reference{margin-top:16px;font-size:13px}
/* notes */
.notes{display:grid;grid-template-columns:minmax(0,1.6fr) minmax(0,1fr);gap:12px}
#sourceMeta{background:var(--s1);border:0;border-radius:16px;padding:22px;margin:0;color:#b9b9be;max-height:none;font-size:11.5px}
.credits{background:var(--s1);border-radius:16px;padding:22px;margin-bottom:12px}.credits h3{margin:0 0 12px;font-size:15px}.credits ul{list-style:none;margin:0;padding:0}.credits li{display:grid;grid-template-columns:120px minmax(0,1.1fr) minmax(0,1fr) minmax(0,1.6fr);gap:16px;padding:12px 0;border-top:1px solid var(--line);font-size:14px;align-items:baseline}.credits li:first-child{border-top:0}.credits .role{color:var(--mute);font-size:13px}.credits .who{font-weight:600}.credits .what{color:#c9c9ce;font-size:13px}.credits a{color:#ff8fa0}@media(max-width:900px){.credits li{grid-template-columns:minmax(0,1fr);gap:2px}}
.warning{margin:0;background:var(--s1);border:0;border-radius:16px;padding:22px;color:#c9c2b4;font-size:13px}
footer{color:var(--faint);font-size:12px;padding:40px 0 60px}
#sourceMeta{white-space:pre-wrap;overflow-wrap:anywhere}
@media(max-width:900px){.pair,.groups,.notes{grid-template-columns:minmax(0,1fr)}.sys>*{grid-column:span 12}.stats{grid-template-columns:repeat(2,minmax(0,1fr))}}
@media(max-width:600px){.links{display:none}.viewport{height:420px}.hero-in{padding-bottom:28px;padding-top:64px}.stats small{display:none}.stats div{padding:10px 14px}.cmp td:first-child{width:auto}}
@media (prefers-reduced-motion:reduce){*,*::before,*::after{animation:none!important;transition:none!important}html{scroll-behavior:auto}}
'''.replace('__HERO__', HERO).replace('__GAME__', GAME).replace('__FRAME__', FRAME)

GROUPS = [
 ('크기 · 레이아웃', [
  ('상황판 폭', '260–300px', '내용 폭 260–350px (글자 크기에 맞춰 최대 폭 확대)'),
  ('여백 · 간격', '14 · 7', '좌우 14 · 상하 9 · 섹션 6'),
  ('헤더', '[아이콘] 제목 [시간]', '[상태 태그] 제목(가운데) [시간] + 구분선'),
  ('배경', '#101010 60% · 테두리 2px · 모서리 16', '#05080A 60% 단색 · 테두리·모서리 없음'),
 ]),
 ('정보 표시', [
  ('경과 시간', '헤더에만', '헤더에만 (원본과 같음)'),
  ('차량 · 위치', '[라벨] [아이콘] 값 (가운데)', '[아이콘] [라벨] 값 · "이동 수단"(도보 "이동") · "확인 위치"'),
  ('무장', '인상착의 제목 오른쪽 배지', '용의자 행 오른쪽 빨간 라벨 · 인원 수 없으면 인물 1 첫 줄'),
  ('인물', '이름 / 옷차림 여러 줄 (가운데)', '한 열 · 이름 / 신원 아이콘 + 인상착의 / 옷차림 부위마다 한 줄 (왼쪽)'),
  ('긴 텍스트', '위치만 슬라이드 · 제목 말줄임', '제목·위치·차량·인물 한 줄 슬라이드 28px/s'),
 ]),
 ('지원 병력', [
  ('배치', '2칸 칩 (테두리)', '구분선 아래 문구 폭 라벨 · 한 줄 최대 2개'),
  ('표시', '기호 문자 + 문구', '채움 라벨(상황 컬러) + 흰 아이콘 16px + 흰 문구 14px'),
  ('모션', '도착 시 짧은 강조', '상태가 바뀔 때만 0.3초 페이드 · 긴 문구만 슬라이드'),
 ]),
 ('무전 · 자막 · 서체', [
  ('서체', '맑은 고딕', 'Spoqa Han Sans Neo (전체)'),
  ('화자 / 대사', '11px 배지 / 16px', '아이콘 16 + 15px / 15px · 원문 13px'),
  ('순서', '최신 위', '최신 위 · 이전 줄 50%'),
  ('NPC 자막', '외곽선', '30px · 장평 93% · 자간 +2% · 외곽선 + 그림자'),
 ]),
]
def esc(t): return t.replace('&','&amp;').replace('<','&lt;').replace('>','&gt;')
groups_html = ''.join(
  f'<div class="group"><h3>{esc(t)}</h3><table class="cmp"><thead><tr><th>항목</th><th>v1.0</th><th>v1.1</th></tr></thead><tbody>'
  + ''.join(f'<tr><td>{esc(a)}</td><td>{esc(b)}</td><td>{esc(c)}</td></tr>' for a,b,c in rows)
  + '</tbody></table></div>' for t, rows in GROUPS)

# pull controls + pre/warning out of the current body so behaviour stays identical
controls = re.search(r'<div class="controls">(.*?)</div><p class="scenario-description"', s, re.S).group(1)
controls = controls.replace('<label>상황 <select id="scene">', '<label class="grow">상황 <select id="scene">')
controls = re.sub(r'<label><input ([^>]*)/> ([^<]+)</label>', r'<label class="chk"><input \1/> \2</label>', controls)
pre = re.search(r'<pre id="sourceMeta">.*?</pre>', s, re.S).group(0)
warning = re.search(r'<p class="warning">.*?</p>', s, re.S).group(0)
removed = ''

BODY = f'''<body>
<nav class="topbar"><div class="wrap"><span class="brand">VEYRA<em>한국어 패치 · 경찰 HUD</em></span><div class="links"><a href="#compare">비교</a><a href="#langs">다국어</a><a href="#changes">변경점</a><a href="#system">컴포넌트</a><a href="#icons">아이콘</a><a href="#notes">출처</a><a href="notes.html">기록</a></div><div class="langs"><a href="index.html" class="on" aria-current="page" lang="ko">한국어</a><a href="en/" lang="en">English</a><a href="zh/" lang="zh">中文</a></div></div></nav>
<header class="hero"><div class="hero-slides"><div class="hero-bg" style="background-image:url(hero-img/hero-1.jpg);animation-delay:-1.5s" role="img" aria-label="GTA VI 아트워크"></div><div class="hero-bg" style="background-image:url(hero-img/hero-2.jpg);animation-delay:5.5s" aria-hidden="true"></div><div class="hero-bg" style="background-image:url(hero-img/hero-3.jpg);animation-delay:12.5s" aria-hidden="true"></div><div class="hero-bg" style="background-image:url(hero-img/hero-4.jpg);animation-delay:19.5s" aria-hidden="true"></div><div class="hero-bg" style="background-image:url(hero-img/hero-5.jpg);animation-delay:26.5s" aria-hidden="true"></div><div class="hero-bg" style="background-image:url(hero-img/hero-6.jpg);animation-delay:33.5s" aria-hidden="true"></div><div class="hero-bg" style="background-image:url(hero-img/hero-7.jpg);animation-delay:40.5s" aria-hidden="true"></div></div><div class="hero-shade"></div><div class="wrap hero-in">
<p class="kicker">GTA VI 한국어 패치 · HUD 리디자인</p>
<h1>Veyra HUD<br>Design System</h1>
<p class="lead"><span>Veyra의 경찰 상황판 · 무전 · 자막을 GTA VI 화면에 맞게 최적화한 시안을 정리한 웹사이트입니다.</span> <span>정보 체계와 위계를 고려하여 유저들이 빠르게 정보를 습득하기 위한 목적입니다.</span></p>
<dl class="stats"><div><dt>상황판 면적</dt><dd>−11%</dd><small>시나리오 12종 평균 · 최대 −24%</small></div><div><dt>상황판 폭</dt><dd>260<span>–300</span></dd><small>원본 계산식 그대로</small></div><div><dt>서체</dt><dd>SUIT</dd><small>맑은 고딕에서 전체 교체</small></div><div><dt>지원 상황</dt><dd>4단계</dd><small>라벨 배경색으로 위험도 구분</small></div></dl>
</div></header>
<main>
<section id="compare" class="sec"><div class="wrap">
<div class="sec-head"><div><p class="eyebrow">Live comparison</p><h2>BEFORE / AFTER</h2></div><p>같은 상황을 v1.0 원본과 v1.1 시안으로 나란히 그립니다. 상황 · 지원 단계 · 화면 위치를 바꿔 보세요.</p></div>
<div class="toolbar controls">{controls}</div>
<p class="scenario-description" id="sceneInfo"></p>
<div class="pair">
<section class="panel"><div class="panelhead"><b><span class="pill">BEFORE</span>v1.0 원본</b><small>맑은 고딕 · 제목 17 / 본문 14</small></div><div class="viewport"><div class="stage old"></div><span class="mini"></span></div><div class="note">원본 QML의 상태판 · 무전 구조와 Canvas 아이콘 코드를 그대로 사용</div></section>
<section class="panel"><div class="panelhead"><b id="afterTitle"><span class="pill new">AFTER</span>v1.1 배포 예정</b><small>Spoqa Han Sans Neo · 제목 16 · 값 14 · 무전 15</small></div><div class="viewport"><div class="stage new"></div><span class="mini"></span></div><div class="note" id="afterNote">넘치는 값은 1.2s 대기 → 28px/s → 1.8s 대기로 슬라이드</div></section>
</div></div></section>
<section id="langs" class="sec"><div class="wrap">
<div class="sec-head"><div><p class="eyebrow">Multilingual</p><h2 id="mlTitle">다국어 예시</h2></div><p id="mlLead">같은 상황을 언어별로 그렸습니다. 한국어는 SUIT, 중국어는 본고딕(Source Han Sans), 영어·스페인어는 Roboto Condensed 계열을 씁니다. 길이가 다른 언어에서도 폭 260–350 · 슬라이드 규칙이 그대로 유지되는지 보는 용도입니다.</p></div>
<div class="ml-tabs" role="tablist"><button data-lang="ko" class="on">한국어</button><button data-lang="en">English</button><button data-lang="zh">中文</button><button data-lang="es">Español</button></div>
<div class="ml-stage"><div class="ml-hud" id="mlHud"></div></div>
<p class="ml-note" id="mlNote"></p>
</div></section>
<section id="changes" class="sec"><div class="wrap">
<div class="sec-head"><div><p class="eyebrow">Changelog</p><h2>무엇이 바뀌었나</h2></div><p>원본 QML과 테스트 계약(경과 시간 · 좌우 여백 14 · 폭 260–350)을 지키는 범위에서 바꿨습니다. 지원 라벨은 문구 폭에 맞춥니다.</p></div>
<div class="groups">{groups_html}</div>
</div></section>
<section id="system" class="sec"><div class="wrap">
<div class="sec-head"><div><p class="eyebrow">Design system</p><h2>컴포넌트</h2></div><p>Figma의 After 컴포넌트를 그대로 옮긴 견본입니다. 모든 견본은 실제 게임 화면 위에서 보이는 방식으로 그렸습니다.</p></div>
<div class="sys" id="specimens"></div>
</div></section>
<section id="icons" class="sec"><div class="wrap">
<div class="sec-head"><div><p class="eyebrow">Icons</p><h2>아이콘 18종</h2></div><p>20×20 원형 · 빨강 #771818 = 용의자 단서, 회색 #3A3F46 = 위치 · 화자. 지원 단계 6종은 라벨 안에서 원형 없이 흰색으로 씁니다. 파일 이름은 GameSub/ui/icons 와 같습니다.</p></div>
<div class="icon-grid"><div class="svg-reference"></div></div>
{removed}
<details class="legacy"><summary>v1.0 원본 Canvas 아이콘 보기</summary><div class="icon-reference" style="display:flex;flex-wrap:wrap;gap:12px 18px"></div></details>
</div></section>
<section id="notes" class="sec"><div class="wrap">
<div class="sec-head"><div><p class="eyebrow">Sources</p><h2>출처와 한계</h2></div></div>
<div class="credits"><h3>만든 사람과 원본</h3><ul>
<li><span class="role">원본 프로그램</span><span class="who">Veyra · liusihang</span><span class="where"><a href="https://github.com/liusihang/Veyra-LocalizationPlus" target="_blank" rel="noopener">GitHub</a></span><span class="what">HUD 원본 QML, 경찰 무전 인식, 테스트 코드</span></li>
<li><span class="role">한국어 패치</span><span class="who">송그릴 (SongGrylls)</span><span class="where"><a href="https://github.com/sogngrylls/GTA6-Veyra-Korean-Patch" target="_blank" rel="noopener">GitHub</a> · <a href="https://www.youtube.com/@SongGrylls" target="_blank" rel="noopener">YouTube</a></span><span class="what">자막 번역, HUD 번역 표, 한국어 패치 배포</span></li>
<li><span class="role">HUD 디자인</span><span class="who">Jeonlegend97 (UI/UX Designer)</span><span class="where"><a href="https://github.com/jeonlegend97/veyra-ko-patch-ui" target="_blank" rel="noopener">GitHub</a></span><span class="what">경찰 상황판 · 무전 · 자막 UI 리디자인, 아이콘</span></li>
<li><span class="role">서체</span><span class="who">SUIT</span><span class="where">SIL Open Font License 1.1</span><span class="what">한국어 HUD와 이 페이지</span></li>
</ul></div>
<div class="notes">{pre}{warning}</div>
</div></section>
</main>
<footer><div class="wrap">원본 프로그램 Veyra(liusihang) · 한국어 패치 송그릴 · HUD 디자인 Jeonlegend97 (UI/UX Designer)<br>비공식 팬 패치 작업용 비교 페이지 · 비상업적 사용 · GTA VI 아트워크와 게임 화면의 권리는 Rockstar Games에 있습니다</div></footer>
<script>'''

s = s[:s.index('<body>')] + BODY + s[s.index('<script>') + len('<script>'):]
# chrome CSS goes last in <style>, Google Font link for Latin display
s = s.replace('</style>', CHROME_CSS + '</style>', 1)

SPEC_JS = r'''
{const roles=[['상황실','#E9E0C6','speaker-dispatcher'],['경찰관','#91B6DF','speaker-officer'],['공중 지원','#9FB2FF','speaker-air'],['경찰 무전','#BEC4CA','speaker-radio']];
 const sw=(c,n,v,extra='',note='')=>`<div class="swatch"><i style="background:${c};${extra}"></i><div><b>${esc(n)}</b>${note?`<small>${esc(note)}</small>`:''}<code>${esc(v)}</code></div></div>`;
 const badges=Object.entries(BADGE).map(([k,c])=>k.startsWith('지역 경계 · ')?sw(c,'지역 경계',c,'',k.replace('지역 경계 · ','')):sw(c,k,c)).join('');
 const roleSw=roles.map(([n,c])=>sw(c,n,c)).join('');
 const surf=sw('rgba(5,8,10,.60)','판 배경','#05080A 60% · 블러 없음','box-shadow:inset 0 0 0 1px rgba(255,255,255,.12)')+sw('rgba(255,255,255,.10)','구분선','#FFFFFF 10%')+sw('#771818','무장 라벨 · 단서','#771818')+sw('#3A3F46','일반 아이콘','#3A3F46')+sw('#F5F5F5','자막 본문','#F5F5F5');
 const tones=sw('#B5452E','위험','#B5452E','','현장 도착')+sw('#94701A','경계','#94701A','','이동 중 · 배치 중 · 대기')+sw('#4E6E62','해제','#4E6E62','','철수')+sw('#3A3F46','비활성','#3A3F46','','지원 불가 · 칩 전체 50%');
 const type=[['상황판 제목','16 · Bold',16,700],['값','14 · Medium',14,500],['라벨','13 · Regular · 66%',13,400,'.66'],['경과 시간','13 · Medium · 42%',13,500,'.42'],['무전 화자 · 대사','15 · Medium · 장평 93% · 자간 +2%',15,500],['NPC 자막','30 · Medium · 외곽선 + 그림자',20,500]];
 const typeHtml=type.map(([n,m,sz,w,o])=>`<div><span style="font-size:${sz}px;font-weight:${w};color:rgba(255,255,255,${o||1});white-space:nowrap;overflow:hidden;text-overflow:ellipsis">${esc(n)}</span><span>${esc(m)}</span></div>`).join('');
 const badgeRow=Object.entries(BADGE).map(([k,c])=>`<span class="c-badge" style="background:${c}">${esc(k.startsWith('지역 경계')?'지역 경계':k)}</span>`).join('');
 const stages=[['stage-incoming','공중 지원 이동 중'],['stage-on-scene','전술 병력 현장 도착'],['stage-deploying','도로 차단 설치 중'],['stage-pending','도로 차단 대기'],['stage-leaving','공중 지원 철수 중'],['stage-unavailable','공중 지원 지원 불가']];
 const units=stages.map(([k,t],i)=>[k,t,i===5]).reduce((r,u,i)=>(i%2?r[r.length-1].push(u):r.push([u]),r),[]).map(row=>`<div class="c-urow">${row.map(([k,t,d])=>unitChip(k,t,d)).join('')}</div>`).join('');
 const pblock=(name,id,wear)=>`<div class="c-person">${name!=='용의자'?`<div class="c-ptitle">${tick(name)}</div>`:''}${id?`<div class="c-row">${figIcon('clue-identity')}${tick(id)}</div>`:''}${wear.map(w=>`<div class="c-row"><span class="c-ico-gap"></span><span class="c-val">${esc(w)}</span></div>`).join('')}</div>`;
 const pair=(ps)=>`<div class="c-status"><div class="c-row c-sus"><span class="c-left">${figIcon('clue-pair')}<span>다수 용의자</span></span><span class="c-threat">무장 용의자</span></div><div class="c-people two">${ps.map(p=>pblock(...p)).join('')}</div></div>`;
 const person=(name,id,wear,threat)=>`<div class="c-status"><div class="c-row c-sus"><span class="c-left"><span>용의자</span></span>${threat?'<span class="c-threat">무장</span>':''}</div><div class="c-person">${name!=='용의자'?`<div class="c-ptitle">${tick(name)}</div>`:''}${id?`<div class="c-row">${figIcon('clue-identity')}${tick(id)}</div>`:''}${wear.map(w=>`<div class="c-row"><span class="c-ico-gap"></span><span class="c-val">${esc(w)}</span></div>`).join('')}</div></div>`;
 const rows=`<div class="c-status" style="width:300px"><div class="c-row">${figIcon('clue-vehicle')}<span class="c-label">이동 수단</span>${tick('빨간색 스포츠카')}</div><div class="c-row">${figIcon('clue-location')}<span class="c-label">확인 위치</span>${tick('오션 드라이브')}</div><div class="c-row c-sus"><span class="c-left">${figIcon('clue-pair')}<span>다수 용의자</span></span><span class="c-threat">무장 용의자</span></div></div>`;
 const radio=roles.map(([n,c,k],i)=>`<div class="c-plate${i>0?' old':''}">${figIcon(k)}<span class="c-speaker" style="color:${c}"><span class="sx">${esc(n)}:</span></span><div class="c-dialogue"><div class="c-line"><span class="sx">${['확인했다, 6-4-1. 상황을 보고하라.','용의자가 빨간색 스포츠카를 운전 중이다.','용의자의 위치를 확인했다.','전 단위, 현 위치에서 대기하라.'][i]}</span></div></div></div>`).join('');
 const full=compactStatus({headline:'용의자 재발견',age:'방금',visual:true,vehicle:true,location:true,armed:true,people:[['용의자','야구 모자','반팔 상의']],ids:['백인 남성 · 30대'],air:true,ground:true},airStates.incoming);
 document.getElementById('specimens').innerHTML=`
 <div class="tile span5"><h3>상태 태그</h3><p class="sub">헤더 왼쪽 · 13 Bold · 짙은 글자</p><div class="sw">${badges}</div></div>
 <div class="tile span7"><h3>상황판 · 전체</h3><p class="sub">헤더 · 차량/위치 · 용의자 행 · 인물 · 지원 — 폭은 내용 기준 260–350</p><div class="stagebox">${full}</div></div>
 <div class="tile span4"><h3>색 · 화자</h3><p class="sub">무전 화자 라벨</p><div class="sw">${roleSw}</div></div>
 <div class="tile span8"><h3>색 · 표면과 강조</h3><p class="sub">반투명 판과 강조색</p><div class="sw">${surf}</div></div>
 <div class="tile span12"><h3>색 · 지원 상황</h3><p class="sub">지원 병력 라벨 배경 · 채도를 낮춘 4단계</p><div class="sw" style="grid-template-columns:repeat(auto-fill,minmax(230px,1fr))">${tones}</div></div>
 <div class="tile span6"><h3>타이포그래피</h3><p class="sub">Spoqa Han Sans Neo</p><div class="type">${typeHtml}</div></div>
 <div class="tile span6"><h3>상태 태그 · 실제 크기</h3><p class="sub">지역 경계 2종은 태그 "지역 경계" + 제목 "인상착의 확보 / 미확인"</p><div class="stagebox">${badgeRow}</div></div>
 <div class="tile span6"><h3>사실 행 · 용의자 행</h3><p class="sub">[아이콘] [라벨] 값 · 무장 라벨은 오른쪽</p><div class="stagebox">${rows}</div></div>
 <div class="tile span6"><h3>인물</h3><p class="sub">용의자 행(무장 라벨 오른쪽) · 신원 아이콘 + 인상착의 · 옷차림은 부위마다 한 줄 · 2명 이상은 좌우 2열 + 가운데 연한 선</p><div class="stagebox col">${person('용의자','백인 남성 · 30대',['셔츠 (카키)'],true)}${pair([['용의자 A','백인 남성',['검은색 상의','회색 바지']],['용의자 B','히스패닉계 여성',['흰색 상의','파란색 바지']]])}</div></div>
 <div class="tile span6"><h3>지원 병력 칩</h3><p class="sub">채움 라벨 · 상황 컬러 4단계 · 문구 폭 · 지원 불가 50%</p><div class="stagebox"><div class="unitlist">${units}</div></div></div>
 <div class="tile span6"><h3>무전 줄</h3><p class="sub">최신이 위 · 이전 줄 50% · 화자 아이콘 4종</p><div class="stagebox col">${radio}</div></div>`;
 fitStretch(document.getElementById('specimens'));startTickers(document.getElementById('specimens'));}
'''
s = s.replace('render();</script>', 'render();' + SPEC_JS + '</script>', 1)
assert 'id="specimens"' in s and 'SPEC' not in s[:100]

# ---------------------------------------------------------------- view modes, GameSub captions, caption zoom
MODEBAR = '''<div class="modebar"><div class="seg" id="modeSeg" role="tablist"><button type="button" data-mode="compare" class="on" role="tab">버전 비교</button><button type="button" data-mode="single" role="tab">단독 보기</button></div><div class="seg" id="verSeg" hidden><button type="button" data-ver="old">v1.0</button><button type="button" data-ver="new" class="on">v1.1</button></div></div>'''
s = s.replace('<div class="toolbar controls">', MODEBAR + '<div class="toolbar controls">', 1)
s = s.replace('<option value="full">FHD 전체 배치</option>', '<option value="full">FHD 전체 배치</option><option value="sub">자막 확대</option>', 1)
s = s.replace('<label class="chk"><input id="eng"',
  '<label>자막 <select id="gsub"><option value="radio" selected>라디오</option><option value="npc">NPC</option><option value="podcast">팟캐스트</option><option value="none">표시 안 함</option></select></label><label class="chk"><input id="eng"', 1)
s = s.replace('<section class="panel"><div class="panelhead"><b><span class="pill">BEFORE</span>', '<section class="panel" data-ver="old"><div class="panelhead"><b><span class="pill">BEFORE</span>', 1)
s = s.replace('<section class="panel"><div class="panelhead"><b id="afterTitle">', '<section class="panel" data-ver="new"><div class="panelhead"><b id="afterTitle">', 1)

MODE_CSS = r'''
.modebar{display:flex;flex-wrap:wrap;gap:10px;margin-bottom:12px}
.seg{display:inline-flex;background:var(--s1);border-radius:999px;padding:4px}
.seg[hidden]{display:none}
.seg button{appearance:none;border:0;background:none;color:var(--mute);font:600 13px/1 "SpoqaNeo",sans-serif;padding:11px 18px;border-radius:999px;cursor:pointer;min-height:38px}
.seg button.on{background:#fff;color:#000}
.seg button:focus-visible{outline:2px solid var(--accent);outline-offset:2px}
.pair.single{grid-template-columns:minmax(0,1fr)}.pair.single .viewport{height:min(70vh,680px)}
.panel[hidden]{display:none}
.gs{position:absolute;left:0;width:1920px;text-align:center;font-size:30px;line-height:1.35;color:#FAFAFA;pointer-events:none;white-space:nowrap}
.gs-old{top:944px;font-family:"Malgun Gothic","Noto Sans CJK KR",sans-serif;font-weight:400;text-shadow:-1px -1px 0 #141418,1px -1px 0 #141418,-1px 1px 0 #141418,1px 1px 0 #141418,0 -1px 0 #141418,0 1px 0 #141418}
.gs-new{top:898px;font-family:"SpoqaNeo",sans-serif;font-weight:500;letter-spacing:.6px;color:#F5F5F5;-webkit-text-stroke:3px #000;paint-order:stroke fill;text-shadow:0 0 3px rgba(0,0,0,.6)}
.sxc{display:inline-block;transform:scaleX(.93);transform-origin:center}
'''
s = s.replace('</style>', MODE_CSS + '</style>', 1)

s = s.replace("document.querySelectorAll('.stage').forEach(st=>{", "visibleStages().forEach(st=>{", 1)
s = s.replace("const stages=[...document.querySelectorAll('.stage')]", "const stages=visibleStages()", 1)
s = s.replace("st.innerHTML=`<div class=\"stack ${br?'br':''}\">${status}${$('radioVisible').checked?`<div class=\"${useCapture?'c-radio':'radio'}\">${radio}</div>`:''}</div>`;",
              "st.innerHTML=`<div class=\"stack ${br?'br':''}\">${status}${$('radioVisible').checked?`<div class=\"${useCapture?'c-radio':'radio'}\">${radio}</div>`:''}</div>${gameSub(newer)}`;", 1)

MODE_JS = r'''
const GSUB={radio:['라디오','지금 바이스 시티는 맑음, 오후 늦게 소나기 소식이 있습니다.'],npc:['NPC','그래, 그럴 일 없어. 절대로.'],podcast:['팟캐스트','오늘 게스트는 레오니다에서 제일 바쁜 부동산 중개인입니다.']};
// v1.0: GameSubCaption 원본 (맑은 고딕 · 외곽선 #141418) / v1.1: 30px · 장평 93% · 자간 +2% · 외곽선 + 그림자
function gameSub(newer){const k=$('gsub').value;if(k==='none')return '';const [p,t]=GSUB[k];
 if(newer){const pc=k==='npc'?'#98F0D0':'#F38DBD';return `<div class="gs gs-new"><span class="sxc"><span style="color:${pc}">${esc(p)}:</span> ${esc(t)}</span></div>`}
 const pc=k==='npc'?'#F7E6A5':'#F38DBD';return `<div class="gs gs-old"><span style="color:${pc}">${esc(p)}: </span>${esc(t)}</div>`}
const view={mode:'compare',ver:'new'};
function visibleStages(){return [...document.querySelectorAll('.stage')].filter(st=>!st.closest('.panel').hidden)}
function applyView(){const pair=document.querySelector('.pair');const single=view.mode==='single';pair.classList.toggle('single',single);
 for(const p of document.querySelectorAll('.panel[data-ver]'))p.hidden=single&&p.dataset.ver!==view.ver;
 $('verSeg').hidden=!single;
 for(const b of document.querySelectorAll('#modeSeg button'))b.classList.toggle('on',b.dataset.mode===view.mode);
 for(const b of document.querySelectorAll('#verSeg button'))b.classList.toggle('on',b.dataset.ver===view.ver);}
'''
s = s.replace('function render(){', MODE_JS + 'function render(){', 1)
# caption zoom: frame the bottom-centre band after the normal transforms
s = s.replace(" paintIcons(document.querySelector('.icon-reference'));\n startTickers(document.querySelector('.stage.new'));\n}",
 " if($('zoom').value==='sub'){for(const st of visibleStages()){const v=st.parentNode;v.style.height='';const vw=v.clientWidth,vh=v.clientHeight,sc=Math.max(Math.min((vw-32)/1000,(vh-32)/240,1.4),vh/1080,vw/1920);const ox=Math.max(vw-1920*sc,Math.min(0,vw/2-960*sc)),oy=Math.max(vh-1080*sc,Math.min(0,vh*0.62-955*sc));st.style.transform=`translate(${ox}px,${oy}px) scale(${sc})`;}}\n paintIcons(document.querySelector('.icon-reference'));\n const ns=document.querySelector('.stage.new');if(!ns.closest('.panel').hidden)startTickers(ns);\n}", 1)
s = s.replace('render();' + SPEC_JS, 'render();' + SPEC_JS +
 "\napplyView();"
 "\nfor(const b of document.querySelectorAll('#modeSeg button'))b.addEventListener('click',()=>{view.mode=b.dataset.mode;applyView();render();});"
 "\nfor(const b of document.querySelectorAll('#verSeg button'))b.addEventListener('click',()=>{view.ver=b.dataset.ver;applyView();render();});", 1)
assert 'visibleStages().forEach' in s and 'gameSub(newer)}`' in s and "view.mode=b.dataset.mode" in s and "value==='sub'" in s
