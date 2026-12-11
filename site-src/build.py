import re, base64, json, glob, os, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__))
TMP = tempfile.mkdtemp()

SRC = os.path.join(HERE, 'src_v11_final.html')
OUT = os.path.join(HERE, '..', 'docs', 'index.html')
ICONS = os.path.join(HERE, 'assets', 'icons')
SUIT_DIR = os.path.join(HERE, 'assets', 'suit')

s = open(SRC, encoding='utf-8').read()

def cut(text, start, end, repl, inclusive_end=False):
    a = text.index(start)
    b = text.index(end, a)
    if inclusive_end: b += len(end)
    return text[:a] + repl + text[b:]

# ---------------------------------------------------------------- CSS
NEW_CSS = r'''
/* ---------- AFTER · v1.1 v3 (12/10: 제목 16 · 무전 15 · 본문 14 · 라벨 13 · 폭 350) ---------- */
.stage.new{font-family:"SpoqaNeo",sans-serif}
.c-status{position:relative;box-sizing:border-box;width:max-content;min-width:260px;max-width:350px;display:flex;flex-direction:column;gap:6px;padding:9px 14px;background:rgba(5,8,10,.60);color:#fff}
.stage .c-status{gap:6px;border-radius:0}
.c-head{display:flex;align-items:center;gap:8px;padding-bottom:8px;border-bottom:1px solid rgba(255,255,255,.10)}
.c-badge{flex:none;height:21px;display:inline-flex;align-items:center;padding:0 6px;font-size:13px;font-weight:700;color:#0D0F14;white-space:nowrap}
.c-title{flex:1;min-width:0;text-align:center;font-size:16px;font-weight:700;line-height:22px}
.c-age{flex:none;font-size:13px;font-weight:500;color:rgba(255,255,255,.42);white-space:nowrap}
.c-row{display:flex;align-items:center;gap:5px;min-height:20px;font-size:14px;font-weight:500;min-width:0}
.c-row img{width:16px;height:16px;flex:none}
.c-label{flex:none;font-size:13px;color:rgba(255,255,255,.66)}
.c-sus{justify-content:space-between;gap:8px}
.c-sus .c-left{display:flex;align-items:center;gap:5px;min-width:0}
.c-threat{flex:none;background:#771818;color:#fff;font-size:13px;font-weight:700;padding:1px 6px;white-space:nowrap;line-height:18px}
.c-people{display:flex;flex-direction:column;gap:8px}.c-people.two{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:8px 24px}.c-people.two .c-person{position:relative;min-width:0}.c-people.two .c-person:nth-child(2n)::before{content:'';position:absolute;left:-12px;top:17.5%;height:65%;width:1px;background:rgba(255,255,255,.10)}
.c-person{display:flex;flex-direction:column;gap:4px}
.c-ptitle{display:flex;align-items:center;justify-content:space-between;gap:8px;min-height:20px}
.c-ptitle .tick{font-size:14px;font-weight:500}
.c-name{font-size:14px;font-weight:700;white-space:nowrap}
.c-units{padding-top:8px}
.c-ico-gap{display:inline-block;width:16px;height:16px;flex:none}
.c-val{white-space:nowrap;overflow:hidden;text-overflow:ellipsis;min-width:0}
.c-unitgrid{display:flex;flex-direction:column;align-items:flex-start;gap:8px;max-width:100%}.c-urow{display:flex;flex-wrap:wrap;gap:8px;max-width:100%}
.c-units.rule{border-top:1px solid rgba(255,255,255,.10);margin-top:4px}
.c-unit{display:flex;align-items:center;min-width:0;font-size:14px;font-weight:500}
.c-chip{display:flex;justify-content:flex-start;width:max-content;align-items:center;gap:4px;max-width:100%;min-width:0;height:24px;box-sizing:border-box;padding:1px 5px;border:1px solid;border-radius:3px;line-height:20px}
.c-unit img{width:16px;height:16px;flex:none}
.c-chip span{white-space:nowrap;overflow:hidden;text-overflow:clip;min-width:0}
.tick{flex:1 1 auto;min-width:0;overflow:hidden;white-space:nowrap}
.tick>span{display:inline-block;will-change:transform}
.tick.center{text-align:center}
.c-radio{display:flex;flex-direction:column;gap:6px;align-items:flex-start}
.br .c-radio{align-items:flex-end;order:-1}
.c-col{display:flex;flex-direction:column;gap:8px;width:max-content}
.c-col>.c-status{width:auto}
/* Support notice (QML policeSupportNoticeFrame): flat plate, the filled label the support row will hold, a draining bar in the stage tone. */
.c-notice{position:relative;display:flex;align-items:center;gap:8px;box-sizing:border-box;min-width:260px;max-width:350px;padding:6px 14px;background:rgba(5,8,10,.60);color:#fff;overflow:hidden}
.c-notice .c-chip{font-size:14px;font-weight:500;color:#fff}
.c-notice .c-chip img{width:16px;height:16px}
.c-notice .c-nside{margin-left:auto;font-size:12px;color:rgba(255,255,255,.62)}
.c-notice .c-nbar{position:absolute;left:0;bottom:0;height:2px;width:62%;opacity:.85}
.c-plate{display:flex;align-items:flex-start;gap:5px;padding:4px 8px;box-sizing:border-box;min-width:350px;max-width:500px;background:rgba(5,8,10,.60)}
.c-plate.old{opacity:.5}
.c-plate img{width:16px;height:16px;flex:none;margin-top:2px}
.c-speaker{flex:none;font-size:15px;font-weight:500;line-height:21px;letter-spacing:.3px;white-space:nowrap}
.c-dialogue{min-width:0;display:flex;flex-direction:column;gap:2px;overflow:hidden}
.c-line{font-size:15px;font-weight:500;line-height:21px;letter-spacing:.3px;color:#F5F5F5;white-space:nowrap}
.c-source{font-size:13px;font-weight:400;line-height:18px;color:#fff;opacity:.55;white-space:nowrap}
.sx{display:inline-block;transform:scaleX(.93);transform-origin:left center}
.svg-reference span{font-size:12px}.svg-reference img{width:20px;height:20px}
.removed{color:#8a96a6;font-size:12px;margin:2px 0 10px}
'''
s = cut(s, '.stage .capture-status', '</style>', NEW_CSS)

# ---------------------------------------------------------------- header / panel copy
s = s.replace('<title>Veyra 2.2.5 · v1.0 / 최신 v1.1 경찰 HUD 비교</title>',
              '<title>Veyra 2.2.5 · v1.0 / v1.1 경찰 HUD 비교</title>')
s = s.replace('<h1>경찰 HUD · v1.0 / 최신 v1.1</h1>', '<h1>경찰 HUD · v1.0 / v1.1</h1>')
s = re.sub(r'(<h1>경찰 HUD · v1.0 / v1.1</h1><p>).*?(</p>)',
           r'\1BEFORE는 v1.0 배포 QML(원본 Canvas 코드) 그대로, AFTER는 배포 예정 v1.1 — 인게임 테스트를 반영한 Figma(2026-12-10) 사양으로 재현합니다. 글자는 Spoqa Han Sans Neo(동봉 서체를 필요한 글자만 추려 내장)로 렌더링합니다.\2', s, flags=re.S)
s = s.replace('<b id="afterTitle">AFTER · v1.1 최신 배포본</b><small>Spoqa Han Sans Neo · 제목 13px Bold / 본문 13px Medium</small>',
              '<b id="afterTitle">AFTER · v1.1 (배포 예정 · Figma 12/10)</b><small>Spoqa Han Sans Neo · 제목 16px Bold / 값 14px Medium / 무전 15px Medium</small>')
s = s.replace('<div class="note" id="afterNote">재업로드 ZIP 실제 SVG 20종 · 예시 문구는 내장 서체로 렌더링</div>',
              '<div class="note" id="afterNote">Figma Clue Icon 18종 · 폭은 내용 기준 260–350 · 경과 시간은 헤더에만 · 넘치는 값은 슬라이드(1.2s → 28px/s → 1.8s)</div>')
# scene options
s = s.replace('<option value="heat">지역 경계 · 인상착의 확보</option>',
              '<option value="heat">지역 경계 · 인상착의 확보</option><option value="heatUnknown">지역 경계 · 인상착의 미확인</option><option value="long">긴 텍스트 · 슬라이드 확인</option><option value="inactive">비활성 · 마지막 보고</option>')

# changes table
TABLE = '''<h2>변경점</h2><div class="tablewrap"><table><thead><tr><th>항목</th><th>v1.0</th><th>v1.1</th></tr></thead><tbody>
<tr><td>기본 서체</td><td>맑은 고딕</td><td>Spoqa Han Sans Neo (전체 통일)</td></tr>
<tr><td>상황판 너비</td><td>260–300px</td><td class="changed">내용 폭 260–350px (글자 크기에 맞춰 최대 폭 확대)</td></tr>
<tr><td>여백 · 간격</td><td>14 · 7</td><td class="changed">좌우 14 · 상하 9(테스트 계약) · 섹션 6</td></tr>
<tr><td>헤더</td><td>[아이콘] 제목 [시간] 한 줄</td><td class="changed">[상태 태그] 제목(가운데) [시간] 한 줄 + 구분선</td></tr>
<tr><td>경과 시간</td><td>헤더에만</td><td class="changed">헤더에만 (원본과 같음)</td></tr>
<tr><td>차량 · 위치 행</td><td>[라벨] [아이콘] 값 (가운데)</td><td class="changed">[아이콘] [라벨] 값 — "이동 수단"(도보 "이동") · "확인 위치"</td></tr>
<tr><td>값 글자 · 아이콘</td><td>14px · Canvas 14px</td><td class="changed">14px · SVG 16px (제목 16 · 라벨 13)</td></tr>
<tr><td>무장</td><td>인상착의 제목 오른쪽 배지</td><td class="changed">용의자 행 오른쪽 빨간 라벨 · 인원 수 없으면 인물 1 첫 줄 오른쪽</td></tr>
<tr><td>인물</td><td>이름 / 옷차림 여러 줄</td><td class="changed">한 열: 이름(용의자 A 등) / 신원 아이콘 + 인상착의 / 옷차림 부위마다 한 줄(아이콘 자리 비움)</td></tr>
<tr><td>긴 값</td><td>위치만 슬라이드 · 제목은 말줄임</td><td class="changed">제목·위치·차량·인물 2행 한 줄 슬라이드 28px/s (짧은 제목은 가운데)</td></tr>
<tr><td>지원 병력</td><td>2칸 칩 (테두리)</td><td class="changed">구분선 아래 문구 폭 라벨 · 한 줄 최대 2개 · 채움 라벨(상황 컬러) + 아이콘 + 문구</td></tr>
<tr><td>무전 화자명 / 대사</td><td>11px / 16px</td><td class="changed">15px / 15px · 원문 13px · 화자 아이콘 16px</td></tr>
<tr><td>무전 순서</td><td>최신 위</td><td>최신 위 · 이전 50%</td></tr>
<tr><td>배경</td><td>#101010 / 60% + 테두리</td><td>#05080A / 60% 단색 (게임 위 블러 불가)</td></tr>
</tbody></table></div>'''
s = cut(s, '<h2>실제 QML 변경점</h2>', '<h2>v1.0 원본 Canvas 아이콘</h2>', TABLE)
s = s.replace('<h2>v1.1 배포 ZIP SVG 원본 (20종)</h2><div class="svg-reference"></div>',
              '<h2>v1.1 아이콘 (Figma Clue Icon 18종)</h2><div class="svg-reference"></div>')
s = re.sub(r'<pre id="sourceMeta">.*?</pre>', '''<pre id="sourceMeta">BEFORE  v1.0: GTA6_Veyra_2.2.5_Korean_v1.0.zip › GameSub/ui/PoliceChannelOverlay.qml
        SHA-256 febb34476111cec92751996863eca2ac5ee699842ca8d73947fef0671a2f1876

AFTER   이 페이지 (12/11부터 디자인 기준) · QML: GitHub jeonlegend97/veyra-ko-patch-ui
        Figma EPdtbhmlxZZVtduYJVATX9 (2026-12-10, 보관본)
        Veyra HUD › After v4 / Situation · After v3 / Person · After v5 / Support Unit · After v3 / Radio Line · After v4 / Clue Icon
        Handoff · QML 패치 › 13장 v1.1

대조   Veyra v2.2.5 원본 QML 및 tests/qml (경과 시간 · 지원 칩 같은 폭 · 좌우 여백 14 · 폭 260–350)

아이콘  clue-boat · clue-cctv · clue-foot · clue-identity · clue-location · clue-pair · clue-tracker · clue-vehicle ·
        speaker-air · speaker-dispatcher · speaker-officer · speaker-radio ·
        stage-deploying · stage-incoming · stage-leaving · stage-on-scene · stage-pending · stage-unavailable</pre>''', s, flags=re.S)
s = re.sub(r'<p class="warning">.*?</p>', '<p class="warning">실제 QML 실행 캡처가 아닌 HTML 근사입니다. AFTER는 Figma v1.1 사양의 재현이며 아직 QML로 구현되지 않았습니다. 배경 블러는 브라우저 backdrop-filter로 표현했고, 게임 위에서는 지원되지 않을 수 있어 QML에서는 55% 단색으로 대체될 수 있습니다. 장평 93%는 무전 줄에만 적용합니다. 상태 등장·퇴장 효과는 재현하지 않습니다. 시나리오는 비교용 가상 데이터입니다.</p>', s, flags=re.S)

# ---------------------------------------------------------------- scenes: extra data used by both stages
s = s.replace(" heat:{headline:\"지역 경계 · 인상착의 확보\",age:\"1분 전\",badge:\"지역 경계 · 인상착의 확보\",people:[[\"용의자\",\"검은색 상의\",\"회색 바지\"]],desc:\"지역 경계 · 인상착의 확보\"},",
 ' heat:{headline:"지역 경계 · 인상착의 확보",age:"1분 전",badge:"지역 경계 · 인상착의 확보",people:[["용의자","검은색 상의","회색 바지"]],ids:["백인 남성 · 30대"],desc:"지역 경계 · 인상착의 확보"},\n'
 ' heatUnknown:{headline:"지역 경계 · 인상착의 미확인",age:"3분 전",badge:"지역 경계 · 인상착의 미확인",location:true,locationText:"바이스 비치",desc:"지역 경계 · 인상착의 미확인 (인물 정보 없음)"},\n'
 ' long:{headline:"용의자 놓침 · 수색 계속",age:"8초 전",badge:"시야 상실",vehicle:true,vehicleText:"짙은 녹색 픽업트럭 · 번호판 일부 확인",location:true,locationText:"리틀 하바나 북쪽 고가도로 아래",armed:true,people:[["용의자","검은색 후드","카고 바지","흰색 운동화"]],ids:["백인 남성 · 30대"],air:true,ground:true,desc:"긴 위치·차량·인물 정보 — AFTER는 고정 폭 안에서 슬라이드"},\n'
 ' inactive:{headline:"마지막: 용의자 놓침 · 수색 계속",age:"4분 전",badge:"미활성",people:[["용의자","셔츠"]],ids:["백인 남성 · 30대"],desc:"비활성 · 마지막 보고 (긴 제목은 한 줄 슬라이드)"},')
s = s.replace("combined:{headline:'용의자 발견',age:'방금',visual:true,vehicle:true,location:true,armed:true,people:[['용의자','검은색 상의','회색 바지']],",
              "combined:{headline:'용의자 발견',age:'방금',visual:true,vehicle:true,location:true,armed:true,people:[['용의자','검은색 상의','회색 바지']],ids:['백인 남성 · 30대'],")
s = s.replace("armed:{headline:'용의자 발견',age:'방금',visual:true,armed:true,people:[['용의자','검은색 상의','회색 바지']],",
              "armed:{headline:'용의자 발견',age:'방금',visual:true,armed:true,people:[['용의자','검은색 상의','회색 바지']],ids:['백인 남성 · 30대'],")
s = s.replace("people:[['용의자 A','검은색 상의','회색 바지'],['용의자 B','흰색 상의','파란색 바지']],",
              "people:[['용의자 A','검은색 상의','회색 바지'],['용의자 B','흰색 상의','파란색 바지']],ids:['백인 남성','히스패닉계 여성'],")
s = s.replace('reference:{headline:"용의자 재발견",age:"방금",visual:true,vehicle:true,people:[["용의자","야구 모자 · 반팔 상의 · 바지"]],',
              'reference:{headline:"용의자 재발견",age:"방금",visual:true,vehicle:true,people:[["용의자","야구 모자 · 반팔 상의 · 바지"]],ids:["백인 남성 · 30대"],')
s = s.replace('lost:{headline:"용의자 놓침 · 수색 계속",age:"방금",badge:"시야 상실",people:[["용의자","검은색 상의"]],',
              'lost:{headline:"용의자 놓침 · 수색 계속",age:"방금",badge:"시야 상실",people:[["용의자","검은색 상의"]],ids:["백인 남성 · 30대"],')
# BEFORE stage: use per-scene vehicle/location text
s = s.replace("measure('빨간색 스포츠카',body)", "measure(scene.vehicleText||'빨간색 스포츠카',body)")
s = s.replace("measure('오션 드라이브',body)", "measure(scene.locationText||'오션 드라이브',body)")
s = s.replace("fact('이동 수단','car','빨간색 스포츠카','#F28B86')", "fact('이동 수단','car',scene.vehicleText||'빨간색 스포츠카','#F28B86')")
s = s.replace("fact('확인 위치','location','오션 드라이브')", "fact('확인 위치','location',scene.locationText||'오션 드라이브')")

# ---------------------------------------------------------------- icons + AFTER renderer
icons = {}
for f in sorted(glob.glob(ICONS + '/*.svg')):
    icons[os.path.basename(f)[:-4]] = 'data:image/svg+xml;base64,' + base64.b64encode(open(f, 'rb').read()).decode()
    if os.path.basename(f).startswith('stage-'):  # C안: glyph only (no circle), white
        g = re.sub(r'<circle[^>]*/>', '', open(f).read()).replace('#5FD6BE', 'white')
        icons['g:' + os.path.basename(f)[:-4]] = 'data:image/svg+xml;base64,' + base64.b64encode(g.encode()).decode()

AFTER_JS = 'const FIG=' + json.dumps(icons, ensure_ascii=False) + ';\n' + r'''
const figIcon=k=>`<img src="${FIG[k]}" alt="">`;
const TONE={'stage-on-scene':'#B5452E','stage-incoming':'#94701A','stage-deploying':'#94701A','stage-pending':'#94701A','stage-leaving':'#4E6E62','stage-unavailable':'#3A3F46'};
const unitChip=(k,t,dim)=>`<div class="c-unit" style="opacity:${dim?.5:1}"><span class="c-chip" style="border-color:${TONE[k]};background:${TONE[k]}"><img src="${FIG['g:'+k]}" alt=""><span>${esc(t)}</span></span></div>`;
const tick=t=>`<span class="tick"><span>${esc(t)}</span></span>`;
const BADGE={'추격':'#E46C9C','시야 상실':'#9C6A82','신고 접수':'#8C74E0','출동 중':'#5FD6BE','지역 경계 · 인상착의 확보':'#FF3B4A','지역 경계 · 인상착의 미확인':'#FF8A4C','미활성':'#5A5F66'};
const STAGE={incoming:'stage-incoming',on_scene:'stage-on-scene',pending:'stage-pending',leaving:'stage-leaving',unavailable:'stage-unavailable'};
function compactStatus(scene,air){
 const label=scene.badge||(scene.visual?'추격':scene.headline==='신고 접수'?'신고 접수':'출동 중');
 // Long area-alert states keep the header on one line: badge shows only the part before " · ".
 const badgeText=label.startsWith('지역 경계')?'지역 경계':label;
 // Area alert: the header label is split at " · " — badge "지역 경계", title "인상착의 확보/미확인".
 const title=label.startsWith('지역 경계')&&scene.headline.startsWith('지역 경계 · ')?scene.headline.slice('지역 경계 · '.length):scene.headline;
 const head=`<div class="c-head"><span class="c-badge" style="background:${BADGE[label]}">${esc(badgeText)}</span><strong class="c-title tick center"><span>${esc(title)}</span></strong><span class="c-age">${esc(scene.age)}</span></div>`;
 const rows=[];
 // Original order (tests/qml): mobility and location, then suspects.
 if(scene.vehicle) rows.push(`<div class="c-row">${figIcon(scene.foot?'clue-foot':'clue-vehicle')}<span class="c-label">${scene.foot?'이동':'이동 수단'}</span>${tick(scene.vehicleText||'빨간색 스포츠카')}</div>`);
 if(scene.location) rows.push(`<div class="c-row">${figIcon('clue-location')}<span class="c-label">확인 위치</span>${tick(scene.locationText||'오션 드라이브')}</div>`);
 const people=scene.people||[], threat=scene.armed?`<span class="c-threat">무장 용의자</span>`:'';
 const count=scene.multi;
 // Threat stays one fact: on the suspect row when a count exists, otherwise on person 1's first line.
 // Suspect row (QML policeAppearanceHeader): count or "용의자", threat on the right.
 if(count||threat||people.length) rows.push(`<div class="c-row c-sus"><span class="c-left">${count?figIcon('clue-pair')+'<span>다수 용의자</span>':'<span>용의자</span>'}</span>${threat}</div>`);
 // Person: name (unless generic) / identity icon + appearance / garments (icon column left empty).
 if(people.length) rows.push(`<div class="c-people${people.length>1?' two':''}">${people.map(([name,...wear],i)=>{const id=(scene.ids||[])[i];
   const head=name!=='용의자'?`<div class="c-ptitle">${tick(name)}</div>`:'';
   const idLine=id?`<div class="c-row">${figIcon('clue-identity')}${tick(id)}</div>`:'';
   const body=wear.map(w=>`<div class="c-row"><span class="c-ico-gap"></span><span class="c-val">${esc(w)}</span></div>`).join('');
   return head||idLine||body?`<div class="c-person">${head}${idLine}${body}</div>`:''}).join('')}</div>`);
 const units=[];const phase=$('airPhase').value;
 // The air event is the newest one: it is still in the notice below the card (compactNotice),
 // so, as in QML, it is not in the support row yet. It moves there when the notice bar drains.
 if(scene.ground) units.push(['stage-on-scene',$('scene').value==='reference'||$('scene').value==='long'?'전술 병력 현장 도착':'경찰 병력 현장 도착',false]);
 if(scene.roadblock) units.push(['stage-on-scene','도로 차단 완료',false]);
 const cols=Math.min(2,units.length);
 const unitHtml=units.length?`<div class="c-units${rows.length?' rule':''}"><div class="c-unitgrid" style="--cols:${cols}">${units.reduce((r,u,i)=>(i%2?r[r.length-1].push(u):r.push([u]),r),[]).map(row=>`<div class="c-urow">${row.map(([k,t,dim])=>unitChip(k,t,dim)).join('')}</div>`).join('')}</div></div>`:'';
 // Width follows the Veyra formula: content + 14 each side, 260–350 (CSS max-content).
 return `<div class="c-status status">${head}${rows.join('')}${unitHtml}</div>`;
}
function compactNotice(scene,air){
 // Newest support event, shown above the radio until it moves into the support row.
 if(!(scene.air&&air)) return '';
 const k=STAGE[$('airPhase').value];
 return `<div class="c-notice"><span class="c-chip" style="border-color:${TONE[k]};background:${TONE[k]}"><img src="${FIG['g:'+k]}" alt=""><span>${esc(air[1])}</span></span><span class="c-nside">지원</span><i class="c-nbar" style="background:${TONE[k]}"></i></div>`;
}
function compactRadio(sceneLines,multi,english){
 const icon={dispatcher:'speaker-dispatcher',officer:'speaker-officer',air_dispatch:'speaker-air',other:'speaker-radio'};
 const tone={dispatcher:'#E9E0C6',officer:'#91B6DF',air_dispatch:'#9FB2FF',other:'#BEC4CA'};
 const list=(multi?sceneLines:sceneLines.slice(0,1)); // QML order: newest first (top), older lines 50%
 return list.map(([key,name,ink,ko,en],i)=>`<div class="c-plate${i>0?' old':''}">${figIcon(icon[key])}<span class="c-speaker" style="color:${tone[key]}"><span class="sx">${esc(name)}:</span></span><div class="c-dialogue"><div class="c-line"><span class="sx">${esc(ko)}</span></div>${english?`<div class="c-source">${esc(en)}</div>`:''}</div></div>`).join('');
}
// Stretch 93%: shrink layout width to match the visual width.
function fitStretch(scope){for(const e of scope.querySelectorAll('.sx')){e.style.marginRight='0px';e.style.marginRight=(-e.offsetWidth*0.07)+'px';}}
// DispatchTicker: 1.2 s hold, 28 px/s travel, 1.8 s hold, jump back.
function startTickers(scope){for(const t of scope.querySelectorAll('.tick')){const inner=t.firstElementChild;inner.getAnimations().forEach(a=>a.cancel());t.style.textAlign='';
 const ov=Math.ceil(inner.scrollWidth-t.clientWidth);if(ov<=0)continue;t.style.textAlign='left';const move=ov/28,total=1.2+move+1.8;
 inner.animate([{transform:'translateX(0)',offset:0},{transform:'translateX(0)',offset:1.2/total},{transform:`translateX(${-ov}px)`,offset:(1.2+move)/total},{transform:`translateX(${-ov}px)`,offset:1}],{duration:total*1000,iterations:Infinity,easing:'linear'});}}
'''
s = cut(s, 'const captureIcons=', 'function render(){', AFTER_JS)
s = s.replace('if(useCapture){status=captureStatus(scene,air);radio=captureRadio(sceneLines,multi,english);}',
              'if(useCapture){status=`<div class="c-col">${compactStatus(scene,air)}${compactNotice(scene,air)}</div>`;radio=compactRadio(sceneLines,multi,english);}')
s = s.replace("<div class=\"radio ${useCapture?'capture-radio':''}\">${radio}</div>",
              "<div class=\"${useCapture?'c-radio':'radio'}\">${radio}</div>")
s = s.replace("paintIcons(st);const box=st.querySelector('.status')",
              "paintIcons(st);if(newer){fitStretch(st);}const box=st.querySelector('.status')")
s = s.replace(" paintIcons(document.querySelector('.icon-reference'));\n}",
              " paintIcons(document.querySelector('.icon-reference'));\n startTickers(document.querySelector('.stage.new'));\n}")
s = s.replace("document.querySelector('.svg-reference').innerHTML=Object.entries(captureIcons)",
              "document.querySelector('.svg-reference').innerHTML=Object.entries(FIG).filter(([k])=>!k.startsWith('g:'))")
# radio sample lines for air: drop the trailing '이다.' tail on status words is kept as in v1.1 sample text
assert 'captureIcons' not in s and 'fontRasters' not in s, 'old raster code left'

exec(open(os.path.join(HERE, 'chrome.py'), encoding='utf-8').read())
# Multilingual example section (KO/EN/ZH/ES) runs inside the main script scope.
s = s.replace('</style>', open(os.path.join(HERE, 'ml.css'), encoding='utf-8').read() + '</style>', 1)
assert '\napplyView();' in s
s = s.replace('\napplyView();', '\n' + open(os.path.join(HERE, 'ml.js'), encoding='utf-8').read() + '\napplyView();', 1)
# SUIT everywhere (GTA VI UI font); v1.0 stage keeps Malgun Gothic
s = re.sub(r'<link rel="preconnect" href="https://fonts.googleapis.com">.*?family=Archivo[^>]*>', '', s)
s = s.replace('"Archivo","SpoqaNeo"', '"SUIT"').replace('"Archivo",', '').replace('SpoqaNeo', 'SUIT').replace('Spoqa Han Sans Neo', 'SUIT').replace('Spoqa 서체', 'SUIT 서체')
# ---------------------------------------------------------------- font subset (Spoqa, only the glyphs used)
plain = re.sub(r'data:[a-z/+]+;base64,[A-Za-z0-9+/=]+', '', s)
chars = set(plain) | set(map(chr, range(0x20, 0x7f))) | set('·…→▲◷»↶⊘')
open(os.path.join(TMP, 'glyphs.txt'), 'w').write(''.join(sorted(c for c in chars if c >= ' ')))
faces = []
for weight, name in [(400, 'Regular'), (500, 'Medium'), (600, 'SemiBold'), (700, 'Bold'), (800, 'ExtraBold')]:
    out = os.path.join(TMP, f'suit-{name}.woff2')
    subprocess.run([sys.executable, '-m', 'fontTools.subset', f'{SUIT_DIR}/SUIT-{name}.ttf',
                    '--text-file=' + os.path.join(TMP, 'glyphs.txt'), '--flavor=woff2', f'--output-file={out}',
                    '--layout-features=*', '--no-hinting'], check=True)
    b = base64.b64encode(open(out, 'rb').read()).decode()
    faces.append(f'@font-face{{font-family:"SUIT";font-weight:{weight};src:url(data:font/woff2;base64,{b}) format("woff2")}}')
s = s.replace('<style>', '<style>' + ''.join(faces) + '\n', 1)
s = s.replace('</title>','</title><meta name="claude:search" content="GTA6 Veyra 경찰 HUD 비교 페이지. 상황과 지원 단계, 화면 위치를 골라 기존 v1.0 상황판·무전 자막과 v1.2.1 리디자인을 나란히 비교한다. 어두운 게임 화면 위 반투명 HUD 시안과 변경점 표, 아이콘 목록으로 구성된 디자인 비교 문서."/>',1)

# v1.2.1: this release is the UI-only revision of the deployed v1.1.
for a, b in [('v1.0 / v1.1 경찰 HUD 비교', 'v1.0 / v1.2.1 경찰 HUD 비교'), ('v1.1 시안으로', 'v1.2.1 시안으로'),
             ('v1.1 배포 예정', 'v1.2.1'), ('<th>v1.1</th>', '<th>v1.2.1</th>'), ('13장 v1.1', '13장 v1.2.1'),
             ('Figma v1.1 사양의 재현이며 아직 QML로 구현되지 않았습니다.', '이 페이지가 디자인 기준이며, 같은 값을 QML에 반영합니다.'),
             ('QML에서는 55% 단색으로 대체될 수 있습니다.', 'QML에서는 60% 단색으로 대체합니다.'),
             ('data-ver="new" class="on">v1.1</button>', 'data-ver="new" class="on">v1.2.1</button>')]:
    s = s.replace(a, b)
open(OUT, 'w', encoding='utf-8').write(s)
print('written', OUT, len(s)//1024, 'KB', 'glyphs', len(chars))
