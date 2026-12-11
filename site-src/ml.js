(()=>{
const ML={
 ko:{badge:['추격','#E46C9C'],title:'용의자 재발견',age:'방금',mob:['이동 수단','빨간색 스포츠카'],loc:['확인 위치','오션 드라이브'],sus:'용의자 2명',threat:'무장 용의자',
  people:[['용의자 A','백인 남성 · 30대',['야구 모자','반팔 상의']],['용의자 B','라틴계 여성 · 20대',['탱크톱','청바지']]],
  units:[['stage-incoming','공중 지원 이동 중'],['stage-on-scene','경찰 병력 현장 도착']],
  radio:[['air_dispatch','공중 지원','공중 지원 이동 중이다.'],['officer','경찰관','무장 용의자가 빨간색 스포츠카를 운전 중이다.'],['dispatcher','상황실','확인했다, 6-4-1. 상황을 보고하라.']],
  ui:['다국어 예시','같은 상황을 언어별로 그렸습니다. 한국어는 SUIT, 중국어는 본고딕(Source Han Sans), 영어·스페인어는 Roboto Condensed 계열을 씁니다. 길이가 다른 언어에서도 폭 260–350 · 슬라이드 규칙이 그대로 유지되는지 보는 용도입니다.','한국어 · SUIT — 실제 HUD는 한글이 표시될 때만 SUIT로 바뀝니다.']},
 en:{badge:['Pursuit','#E46C9C'],title:'Suspect reacquired',age:'now',mob:['Vehicle','Red sports car'],loc:['Location','Ocean Drive'],sus:'2 suspects',threat:'Armed',
  people:[['Suspect A','White male · 30s',['Baseball cap','T-shirt']],['Suspect B','Hispanic female · 20s',['Tank top','Jeans']]],
  units:[['stage-incoming','Air support en route'],['stage-on-scene','Police on scene']],
  radio:[['air_dispatch','Air support','Air support en route.'],['officer','Officer','Armed suspect driving a red sports car.'],['dispatcher','Dispatch','Copy, 6-4-1. Report your status.']],
  ui:['Multilingual preview','The same scene in each language. Korean uses SUIT, Chinese Source Han Sans, English and Spanish Roboto Condensed. Checks that the 260–350 width and sliding rules hold for every text length.','English · Roboto Condensed']},
 zh:{badge:['追捕','#E46C9C'],title:'重新目视',age:'刚刚',mob:['载具','红色跑车'],loc:['已知位置','海洋大道'],sus:'2名嫌犯',threat:'确认持械',
  people:[['嫌犯 A','白人男性 · 30多岁',['棒球帽','短袖上衣']],['嫌犯 B','拉丁裔女性 · 20多岁',['背心','牛仔裤']]],
  units:[['stage-incoming','空中支援正在赶来'],['stage-on-scene','警力已到场']],
  radio:[['air_dispatch','空中支援','空中支援正在赶来。'],['officer','警员','持械嫌犯正驾驶红色跑车。'],['dispatcher','调度中心','收到，6-4-1。报告情况。']],
  ui:['多语言预览','同一情景的各语言版本。韩语使用 SUIT，中文使用思源黑体，英语和西班牙语使用 Roboto Condensed，用于检查 260–350 宽度与滚动规则在不同文字长度下是否成立。','中文 · 思源黑体（Source Han Sans）']},
 es:{badge:['Persecución','#E46C9C'],title:'Sospechoso localizado de nuevo',age:'ahora',mob:['Vehículo','Deportivo rojo'],loc:['Ubicación','Ocean Drive'],sus:'2 sospechosos',threat:'Armado',
  people:[['Sospechoso A','Hombre blanco · 30 y tantos',['Gorra de béisbol','Camiseta']],['Sospechosa B','Mujer hispana · 20 y tantos',['Camiseta de tirantes','Vaqueros']]],
  units:[['stage-incoming','Apoyo aéreo en camino'],['stage-on-scene','Policía en el lugar']],
  radio:[['air_dispatch','Apoyo aéreo','Apoyo aéreo en camino.'],['officer','Agente','Sospechoso armado conduciendo un deportivo rojo.'],['dispatcher','Central','Recibido, 6-4-1. Informe de su situación.']],
  ui:['Vista multilingüe','La misma escena en cada idioma. El coreano usa SUIT, el chino Source Han Sans, el inglés y el español Roboto Condensed. Sirve para comprobar que el ancho 260–350 y el desplazamiento funcionan con cualquier longitud.','Español · Roboto Condensed — el texto más largo se desplaza dentro de la misma columna']},
};
const icon={dispatcher:'speaker-dispatcher',officer:'speaker-officer',air_dispatch:'speaker-air'};
const tone={dispatcher:'#E9E0C6',officer:'#91B6DF',air_dispatch:'#9FB2FF'};
function board(d){
 const head=`<div class="c-head"><span class="c-badge" style="background:${d.badge[1]}">${esc(d.badge[0])}</span><strong class="c-title tick center"><span>${esc(d.title)}</span></strong><span class="c-age">${esc(d.age)}</span></div>`;
 const rows=[`<div class="c-row">${figIcon('clue-vehicle')}<span class="c-label">${esc(d.mob[0])}</span>${tick(d.mob[1])}</div>`,
  `<div class="c-row">${figIcon('clue-location')}<span class="c-label">${esc(d.loc[0])}</span>${tick(d.loc[1])}</div>`,
  `<div class="c-row c-sus"><span class="c-left">${figIcon('clue-pair')}<span>${esc(d.sus)}</span></span><span class="c-threat">${esc(d.threat)}</span></div>`,
  `<div class="c-people two">${d.people.map(([n,id,wear])=>`<div class="c-person"><div class="c-ptitle">${tick(n)}</div><div class="c-row">${figIcon('clue-identity')}${tick(id)}</div>${wear.map(w=>`<div class="c-row"><span class="c-ico-gap"></span><span class="c-val">${esc(w)}</span></div>`).join('')}</div>`).join('')}</div>`];
 const units=`<div class="c-units rule"><div class="c-unitgrid">${d.units.reduce((r,u,i)=>(i%2?r[r.length-1].push(u):r.push([u]),r),[]).map(row=>`<div class="c-urow">${row.map(([k,t])=>unitChip(k,t,false)).join('')}</div>`).join('')}</div></div>`;
 const radio=`<div class="c-radio">${d.radio.map(([k,name,line],i)=>`<div class="c-plate${i>0?' old':''}">${figIcon(icon[k])}<span class="c-speaker" style="color:${tone[k]}"><span class="sx">${esc(name)}:</span></span><div class="c-dialogue"><div class="c-line"><span class="sx">${esc(line)}</span></div></div></div>`).join('')}</div>`;
 return `<div class="c-status status">${head}${rows.join('')}${units}</div>${radio}`;
}
function show(lang){
 const d=ML[lang], hud=document.getElementById('mlHud');
 hud.dataset.lang=lang; hud.innerHTML=board(d);
 document.getElementById('mlTitle').textContent=d.ui[0];
 document.getElementById('mlLead').textContent=d.ui[1];
 document.getElementById('mlNote').textContent=d.ui[2];
 document.querySelectorAll('.ml-tabs button').forEach(b=>{b.classList.toggle('on',b.dataset.lang===lang);b.setAttribute('aria-selected',b.dataset.lang===lang)});
 if(typeof fitStretch==='function'&&lang==='ko')fitStretch(hud);
 if(typeof startTickers==='function')requestAnimationFrame(()=>startTickers(hud));
}
document.querySelectorAll('.ml-tabs button').forEach(b=>b.addEventListener('click',()=>show(b.dataset.lang)));
show('ko');
})();
