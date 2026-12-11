"""Build the English and Chinese pages from the Korean page.

Usage: python3 site-src/i18n.py   (after build.py)
Input:  docs/index.html (Korean)
Output: docs/en/index.html, docs/zh/index.html

The HUD demo itself stays Korean: it is the Korean patch design. Only the page
around it (menus, headings, notes, tables, controls) is translated. Every
string below must be found in the page, so a changed source string fails the
build instead of silently staying Korean.
"""
import os, re

HERE = os.path.dirname(os.path.abspath(__file__))
DOCS = os.path.join(HERE, '..', 'docs')

# Korean text node / attribute value -> (English, Chinese)
TEXT = {
 '#05080A 60% 단색 · 테두리·모서리 없음': ('#05080A 60% solid · no border or corner radius', '#05080A 60% 纯色 · 无描边、无圆角'),
 '#101010 60% · 테두리 2px · 모서리 16': ('#101010 60% · 2px border · radius 16', '#101010 60% · 2px 描边 · 圆角 16'),
 '11px 배지 / 16px': ('11px badge / 16px', '11px 标签 / 16px'),
 '20×20 원형 · 빨강 #771818 = 용의자 단서, 회색 #3A3F46 = 위치 · 화자. 지원 단계 6종은 라벨 안에서 원형 없이 흰색으로 씁니다. 파일 이름은 GameSub/ui/icons 와 같습니다.':
   ('20×20 circle · red #771818 = suspect clue, grey #3A3F46 = location · speaker. The six support-stage glyphs are drawn white inside labels, without the circle. File names match GameSub/ui/icons.',
    '20×20 圆形 · 红色 #771818 = 嫌犯线索，灰色 #3A3F46 = 位置 · 说话人。6 种支援阶段图标在标签内以白色绘制，不带圆形。文件名与 GameSub/ui/icons 一致。'),
 '2칸 칩 (테두리)': ('Two-column chips (outlined)', '两列标签（描边）'),
 '30px · 장평 93% · 자간 +2% · 외곽선 + 그림자': ('30px · width 93% · tracking +2% · outline + shadow', '30px · 字宽 93% · 字距 +2% · 描边 + 阴影'),
 '4단계': ('4 tones', '4 级'),
 'FHD 전체 배치': ('Full HD layout', 'FHD 全屏布局'),
 'Figma의 After 컴포넌트를 그대로 옮긴 견본입니다. 모든 견본은 실제 게임 화면 위에서 보이는 방식으로 그렸습니다.':
   ('Specimens of the After components. Each is drawn the way it appears over the game.', 'After 组件样本。所有样本均按在游戏画面上的实际效果绘制。'),
 'GTA VI 아트워크': ('GTA VI artwork', 'GTA VI 美术图'),
 'GTA VI 한국어 패치 · HUD 리디자인': ('GTA VI Korean patch · HUD redesign', 'GTA VI 韩语补丁 · HUD 重新设计'),
 'HUD 디자인': ('HUD design', 'HUD 设计'),
 'HUD 원본 QML, 경찰 무전 인식, 테스트 코드': ('Original HUD QML, police radio recognition, tests', '原版 HUD QML、警方无线电识别、测试代码'),
 'HUD 확대': ('HUD close-up', 'HUD 放大'),
 'NPC 자막': ('NPC subtitles', 'NPC 字幕'),
 'SUIT (전체)': ('SUIT (everywhere)', 'SUIT（全部）'),
 'SUIT · 제목 16 · 값 14 · 무전 15': ('SUIT · title 16 · value 14 · radio 15', 'SUIT · 标题 16 · 数值 14 · 无线电 15'),
 'Veyra의 경찰 상황판 · 무전 · 자막을 GTA VI 화면에 맞게 최적화한 시안을 정리한 웹사이트입니다.':
   ("A redesign of Veyra's police status board, radio lines and subtitles, tuned for the GTA VI screen.", 'Veyra 警方状态卡、无线电字幕与字幕的重新设计，针对 GTA VI 画面优化。'),
 '[라벨] [아이콘] 값 (가운데)': ('[label] [icon] value (centred)', '[标签] [图标] 数值（居中）'),
 '[상태 태그] 제목(가운데) [시간] + 구분선': ('[state badge] title (centred) [time] + rule', '[状态标签] 标题（居中）[时间] + 分隔线'),
 '[아이콘] [라벨] 값 · "이동 수단"(도보 "이동") · "확인 위치"': ('[icon] [label] value · "Vehicle" ("Moving" on foot) · "Location"', '[图标] [标签] 数值 · “载具”（步行为“移动”）· “已知位置”'),
 '[아이콘] 제목 [시간]': ('[icon] title [time]', '[图标] 标题 [时间]'),
 'v1.0 원본': ('v1.0 original', 'v1.0 原版'),
 'v1.0 원본 Canvas 아이콘 보기': ('Show the v1.0 Canvas icons', '查看 v1.0 原版 Canvas 图标'),
 '같은 상황을 v1.0 원본과 v1.1 v2 시안으로 나란히 그립니다. 상황 · 지원 단계 · 화면 위치를 바꿔 보세요.':
   ('The same scene drawn with the v1.0 original and the v1.1 v2 design side by side. Change the scene, support stage and screen position.', '同一情景下 v1.0 原版与 v1.1 v2 设计并排显示。可切换情景、支援阶段与画面位置。'),
 '같은 상황을 언어별로 그렸습니다. 한국어는 SUIT, 중국어는 본고딕(Source Han Sans), 영어·스페인어는 Roboto Condensed 계열을 씁니다. 길이가 다른 언어에서도 폭 260–350 · 슬라이드 규칙이 그대로 유지되는지 보는 용도입니다.':
   ('The same scene in each language. Korean uses SUIT, Chinese Source Han Sans, English and Spanish Roboto Condensed. Checks that the 260–350 width and sliding rules hold for every text length.',
    '同一情景的各语言版本。韩语使用 SUIT，中文使用思源黑体，英语和西班牙语使用 Roboto Condensed，用于检查 260–350 宽度与滚动规则在不同文字长度下是否成立。'),
 '경과 시간': ('Elapsed time', '经过时间'),
 '경찰 상황판 · 무전 · 자막 UI 리디자인, 아이콘': ('Status board, radio and subtitle UI redesign, icons', '警方状态卡、无线电与字幕 UI 重新设计，图标'),
 '공중 지원': ('Air support', '空中支援'),
 '공중 지원 이동 중': ('Air support en route', '空中支援在途'),
 '구분선 아래 문구 폭 라벨 · 한 줄 최대 2개': ('Below the rule, labels as wide as their text · up to 2 per row', '分隔线下方，标签随文字宽度 · 每行最多 2 个'),
 '기록': ('Log', '记录'),
 '기호 문자 + 문구': ('Symbol + text', '符号 + 文字'),
 '긴 텍스트': ('Long text', '长文本'),
 '긴 텍스트 · 슬라이드 확인': ('Long text · sliding check', '长文本 · 滚动检查'),
 '내용 폭 260–350px (글자 크기에 맞춰 최대 폭 확대)': ('Content width 260–350px (maximum widened for the larger type)', '内容宽度 260–350px（随字号放大最大宽度）'),
 '넘치는 값은 1.2s 대기 → 28px/s → 1.8s 대기로 슬라이드': ('Overflowing values slide: 1.2s hold → 28px/s → 1.8s hold', '超出的数值滚动：停 1.2s → 28px/s → 停 1.8s'),
 '다국어': ('Languages', '多语言'),
 '다국어 예시': ('Multilingual preview', '多语言预览'),
 '다수 용의자 + 복수 지원': ('Several suspects + several support units', '多名嫌犯 + 多项支援'),
 '단독 보기': ('Single view', '单独查看'),
 '대기': ('Pending', '待命'),
 '도착 시 짧은 강조': ('Brief highlight on arrival', '到达时短暂强调'),
 '라디오': ('Radio', '电台'),
 '라벨 배경색으로 위험도 구분': ('Risk shown by label colour', '以标签底色区分风险'),
 '만든 사람과 원본': ('Credits and sources', '制作者与原始来源'),
 '맑은 고딕': ('Malgun Gothic', 'Malgun Gothic'),
 '맑은 고딕 · 제목 17 / 본문 14': ('Malgun Gothic · title 17 / body 14', 'Malgun Gothic · 标题 17 / 正文 14'),
 '맑은 고딕에서 전체 교체': ('Replaces Malgun Gothic everywhere', '全面替换 Malgun Gothic'),
 '모션': ('Motion', '动效'),
 '무엇이 바뀌었나': ('What changed', '改了什么'),
 '무장': ('Armed', '持械'),
 '무장 용의자 + 인상착의': ('Armed suspect + appearance', '持械嫌犯 + 外观'),
 '무전 3줄': ('3 radio lines', '无线电 3 行'),
 '무전 · 자막 · 서체': ('Radio · subtitles · type', '无线电 · 字幕 · 字体'),
 '무전 표시': ('Show radio', '显示无线电'),
 '배경': ('Background', '背景'),
 '배치': ('Layout', '布局'),
 '버전 비교': ('Version comparison', '版本对比'),
 '변경점': ('Changes', '变更'),
 '보기': ('View', '视图'),
 '복합 상황 · 무장 용의자 + 차량 + 공중 지원': ('Combined · armed suspect + vehicle + air support', '综合 · 持械嫌犯 + 载具 + 空中支援'),
 '비공식 팬 패치 작업용 비교 페이지 · 비상업적 사용 · GTA VI 아트워크와 게임 화면의 권리는 Rockstar Games에 있습니다':
   ('Unofficial fan-patch comparison page · non-commercial · GTA VI artwork and game footage belong to Rockstar Games', '非官方粉丝补丁对比页面 · 非商业用途 · GTA VI 美术图与游戏画面版权归 Rockstar Games 所有'),
 '비교': ('Compare', '对比'),
 '비활성 · 마지막 보고': ('Inactive · last report', '未激活 · 最后报告'),
 '상태가 바뀔 때만 0.3초 페이드 · 긴 문구만 슬라이드': ('0.3s fade only when the state changes · only long text slides', '仅在状态变化时淡入 0.3 秒 · 仅长文本滚动'),
 '상황': ('Scene', '情景'),
 '상황판 면적': ('Status board area', '状态卡面积'),
 '상황판 폭': ('Status board width', '状态卡宽度'),
 '서체': ('Typeface', '字体'),
 '송그릴 (SongGrylls)': ('SongGrylls', 'SongGrylls'),
 '순서': ('Order', '顺序'),
 '시나리오 12종 평균 · 최대 −24%': ('Average of 12 scenes · up to −24%', '12 个情景平均 · 最多 −24%'),
 '시야 상실 · 수색 계속': ('Visual lost · search continues', '失去目视 · 继续搜索'),
 '신고 접수 + 지원 병력': ('Report received + support units', '接到报案 + 支援警力'),
 '실제 QML 실행 캡처가 아닌 HTML 근사입니다. AFTER는 이 페이지가 디자인 기준이며, 같은 값을 QML에 반영합니다. 배경 블러는 브라우저 backdrop-filter로 표현했고, 게임 위에서는 지원되지 않을 수 있어 QML에서는 60% 단색으로 대체합니다. 장평 93%는 무전 줄에만 적용합니다. 상태 등장·퇴장 효과는 재현하지 않습니다. 시나리오는 비교용 가상 데이터입니다.':
   ('An HTML approximation, not a capture of the running QML. For AFTER this page is the design source, and the same values go into the QML. Background blur uses the browser backdrop-filter; it may not work over the game, so the QML uses a 60% solid fill. The 93% width applies to radio lines only. Enter and exit motion is not reproduced. Scenes use made-up comparison data.',
    '这是 HTML 近似效果，并非 QML 实际运行截图。AFTER 以本页面为设计基准，相同数值同步到 QML。背景模糊使用浏览器 backdrop-filter，游戏中可能不支持，因此 QML 使用 60% 纯色。93% 字宽仅用于无线电行。未还原状态出现与退出动效。情景为对比用的虚构数据。'),
 '아이콘': ('Icons', '图标'),
 '아이콘 16 + 15px / 15px · 원문 13px': ('Icon 16 + 15px / 15px · original line 13px', '图标 16 + 15px / 15px · 原文 13px'),
 '아이콘 18종': ('18 icons', '18 个图标'),
 '여백 · 간격': ('Padding · spacing', '边距 · 间距'),
 '영어 원문 병기': ('Show English original', '附英文原文'),
 '외곽선': ('Outline', '描边'),
 '용의자 발견 + 차량 정보': ('Suspect sighted + vehicle', '发现嫌犯 + 载具信息'),
 '용의자 행 오른쪽 빨간 라벨 · 인원 수 없으면 인물 1 첫 줄': ('Red label on the right of the suspect row · on person 1\'s first line when there is no count', '嫌犯行右侧红色标签 · 无人数时放在第 1 人首行'),
 '우측 하단': ('Bottom right', '右下'),
 '원본 QML과 테스트 계약(경과 시간 · 좌우 여백 14 · 폭 260–350)을 지키는 범위에서 바꿨습니다. 지원 라벨은 문구 폭에 맞춥니다.':
   ('Changed within the original QML and its test contract (elapsed time · side padding 14 · width 260–350). Support labels fit their text.', '在原版 QML 及其测试约定（经过时间 · 左右边距 14 · 宽度 260–350）范围内修改。支援标签随文字宽度。'),
 '원본 QML의 상태판 · 무전 구조와 Canvas 아이콘 코드를 그대로 사용': ('Uses the original QML status board, radio structure and Canvas icon code as is', '直接使用原版 QML 的状态卡、无线电结构与 Canvas 图标代码'),
 '원본 계산식 그대로': ('Original formula', '沿用原版公式'),
 '원본 프로그램': ('Original program', '原版程序'),
 '원본 프로그램 Veyra(liusihang) · 한국어 패치 송그릴 · HUD 디자인 Jeonlegend97 (UI/UX Designer)':
   ('Original program Veyra (liusihang) · Korean patch SongGrylls · HUD design Jeonlegend97 (UI/UX Designer)', '原版程序 Veyra（liusihang）· 韩语补丁 SongGrylls · HUD 设计 Jeonlegend97（UI/UX Designer）'),
 '위치': ('Position', '位置'),
 '위치만 슬라이드 · 제목 말줄임': ('Only the location slides · title truncates', '仅位置滚动 · 标题省略'),
 '이동 중': ('En route', '在途'),
 '이름 / 옷차림 여러 줄 (가운데)': ('Name / clothing on several lines (centred)', '名称 / 衣着多行（居中）'),
 '인물': ('People', '人物'),
 '인상착의 제목 오른쪽 배지': ('Badge right of the appearance title', '外观标题右侧标签'),
 '자막': ('Subtitles', '字幕'),
 '자막 번역, HUD 번역 표, 한국어 패치 배포': ('Subtitle translation, HUD translation table, Korean patch releases', '字幕翻译、HUD 翻译表、韩语补丁发布'),
 '자막 확대': ('Subtitle close-up', '字幕放大'),
 '정보 체계와 위계를 고려하여 유저들이 빠르게 정보를 습득하기 위한 목적입니다.': ('Built around an information hierarchy so players take in what matters quickly.', '围绕信息层级设计，让玩家快速获取关键信息。'),
 '정보 표시': ('Information', '信息显示'),
 '제목·위치·차량·인물 한 줄 슬라이드 28px/s': ('Title, location, vehicle and people slide on one line at 28px/s', '标题、位置、载具、人物单行滚动 28px/s'),
 '좌우 14 · 상하 9 · 섹션 6': ('Sides 14 · top/bottom 9 · sections 6', '左右 14 · 上下 9 · 区块 6'),
 '좌측 상단': ('Top left', '左上'),
 '지역 경계 · 인상착의 미확인': ('Area alert · no description', '区域警戒 · 外观未知'),
 '지역 경계 · 인상착의 확보': ('Area alert · description known', '区域警戒 · 已掌握外观'),
 '지원 병력': ('Support units', '支援警力'),
 '지원 불가': ('Unavailable', '不可用'),
 '지원 상황': ('Support stage', '支援阶段'),
 '차량 · 위치': ('Vehicle · location', '载具 · 位置'),
 '채움 라벨(상황 컬러) + 흰 아이콘 16px + 흰 문구 14px': ('Filled label (stage colour) + white 16px icon + white 14px text', '填充标签（阶段颜色）+ 白色 16px 图标 + 白色 14px 文字'),
 '철수 중': ('Leaving', '撤离中'),
 '최신 위': ('Newest on top', '最新在上'),
 '최신 위 · 이전 줄 50%': ('Newest on top · older lines 50%', '最新在上 · 旧行 50%'),
 '출처': ('Sources', '来源'),
 '출처와 한계': ('Sources and limits', '来源与局限'),
 '컴포넌트': ('Components', '组件'),
 '크기 · 레이아웃': ('Size · layout', '尺寸 · 布局'),
 '팟캐스트': ('Podcast', '播客'),
 '표시': ('Display', '显示'),
 '표시 안 함': ('Hidden', '不显示'),
 '한 열 · 이름 / 신원 아이콘 + 인상착의 / 옷차림 부위마다 한 줄 (왼쪽)': ('One column · name / identity icon + appearance / one line per garment (left)', '单列 · 名称 / 身份图标 + 外观 / 每件衣着一行（左对齐）'),
 '한국어': ('Korean', '韩语'),
 '한국어 HUD와 이 페이지': ('Korean HUD and this page', '韩语 HUD 与本页面'),
 '한국어 패치': ('Korean patch', '韩语补丁'),
 '한국어 패치 · 경찰 HUD': ('Korean patch · police HUD', '韩语补丁 · 警方 HUD'),
 '항목': ('Item', '项目'),
 '헤더': ('Header', '标题栏'),
 '헤더에만': ('Header only', '仅标题栏'),
 '헤더에만 (원본과 같음)': ('Header only (as in the original)', '仅标题栏（与原版相同）'),
 '현장 도착': ('On scene', '已到场'),
 '현재 캡처 · 용의자 재발견 + 공중 지원': ('Current capture · suspect reacquired + air support', '当前截图 · 重新目视 + 空中支援'),
 '화자 / 대사': ('Speaker / line', '说话人 / 台词'),
}

PRE_KO = '''AFTER   이 페이지 (12/11부터 디자인 기준) · QML: GitHub jeonlegend97/veyra-ko-patch-ui
        Figma EPdtbhmlxZZVtduYJVATX9 (2026-12-10, 보관본)
        Veyra HUD › After v4 / Situation · After v3 / Person · After v5 / Support Unit · After v3 / Radio Line · After v4 / Clue Icon
        Handoff · QML 패치 › 13장 v1.1 v2

대조   Veyra v2.2.5 원본 QML 및 tests/qml (경과 시간 · 지원 칩 같은 폭 · 좌우 여백 14 · 폭 260–350)

아이콘  '''
PRE = {
 'en': '''AFTER   This page (design source since 12/11) · QML: GitHub jeonlegend97/veyra-ko-patch-ui
        Figma EPdtbhmlxZZVtduYJVATX9 (2026-12-10, archived)
        Veyra HUD › After v4 / Situation · After v3 / Person · After v5 / Support Unit · After v3 / Radio Line · After v4 / Clue Icon
        Handoff · QML patch › 13 frames v1.1 v2

Checked  Veyra v2.2.5 original QML and tests/qml (elapsed time · equal support chips · side padding 14 · width 260–350)

Icons   ''',
 'zh': '''AFTER   本页面（12/11 起为设计基准）· QML：GitHub jeonlegend97/veyra-ko-patch-ui
        Figma EPdtbhmlxZZVtduYJVATX9（2026-12-10，存档）
        Veyra HUD › After v4 / Situation · After v3 / Person · After v5 / Support Unit · After v3 / Radio Line · After v4 / Clue Icon
        Handoff · QML 补丁 › 13 帧 v1.1 v2

对照   Veyra v2.2.5 原版 QML 及 tests/qml（经过时间 · 支援标签等宽 · 左右边距 14 · 宽度 260–350）

图标    ''',
}

# Exact snippets inside the page script that are page text, not HUD text.
JS = [
 ("' · 예시 데이터 (실제 플레이 로그 아님)'", ("' · sample data (not a real play log)'", "' · 示例数据（非真实游戏记录）'")),
 ("'1920 × 1080 · 축소 표시'", ("'1920 × 1080 · scaled down'", "'1920 × 1080 · 缩小显示'")),
 ("desc:'공중 지원 단계에 따른 기존 지원 칩의 기호와 색상 변화'", ("desc:'How the support chip symbol and colour follow the air-support stage'", "desc:'支援标签符号与颜色随空中支援阶段变化'")),
 ("desc:'두 명의 인상착의와 경찰 병력·공중 지원·도로 차단 정보 동시 표시'", ("desc:'Two descriptions plus police, air support and roadblock at once'", "desc:'同时显示两人外观及警力、空中支援、路障信息'")),
 ("desc:'무장 확인 · 빨간색 스포츠카 · 확인 위치 · 인상착의 · 공중 지원 및 경찰 병력'", ("desc:'Armed · red sports car · location · appearance · air support and police'", "desc:'确认持械 · 红色跑车 · 已知位置 · 外观 · 空中支援与警力'")),
 ("desc:'신고 접수 상태와 경찰 병력 현장 도착 칩'", ("desc:'Report received, with a police-on-scene chip'", "desc:'接到报案状态与警力到场标签'")),
 ("desc:'인상착의 제목 우측의 무장 용의자 배지와 복장 정보'", ("desc:'Armed badge beside the appearance title, with clothing'", "desc:'外观标题右侧的持械标签与衣着信息'")),
 ("desc:'차량 및 확인 위치 정보 행'", ("desc:'Vehicle and location rows'", "desc:'载具与已知位置信息行'")),
 # component specimens: headings and notes
 ('<h3>상태 태그</h3><p class="sub">헤더 왼쪽 · 13 Bold · 짙은 글자</p>', ('<h3>State badge</h3><p class="sub">Left of the header · 13 Bold · dark text</p>', '<h3>状态标签</h3><p class="sub">标题栏左侧 · 13 Bold · 深色文字</p>')),
 ('<h3>상황판 · 전체</h3><p class="sub">헤더 · 차량/위치 · 용의자 행 · 인물 · 지원 — 폭은 내용 기준 260–350</p>', ('<h3>Status board · full</h3><p class="sub">Header · vehicle/location · suspect row · people · support — width follows content, 260–350</p>', '<h3>状态卡 · 完整</h3><p class="sub">标题栏 · 载具/位置 · 嫌犯行 · 人物 · 支援 — 宽度随内容 260–350</p>')),
 ('<h3>색 · 화자</h3><p class="sub">무전 화자 라벨</p>', ('<h3>Colour · speakers</h3><p class="sub">Radio speaker labels</p>', '<h3>颜色 · 说话人</h3><p class="sub">无线电说话人标签</p>')),
 ('<h3>색 · 표면과 강조</h3><p class="sub">반투명 판과 강조색</p>', ('<h3>Colour · surfaces and accents</h3><p class="sub">Translucent plate and accent colours</p>', '<h3>颜色 · 底板与强调</h3><p class="sub">半透明底板与强调色</p>')),
 ('<h3>색 · 지원 상황</h3><p class="sub">지원 병력 라벨 배경 · 채도를 낮춘 4단계</p>', ('<h3>Colour · support stages</h3><p class="sub">Support label fills · 4 muted tones</p>', '<h3>颜色 · 支援阶段</h3><p class="sub">支援标签底色 · 4 级低饱和</p>')),
 ('<h3>타이포그래피</h3>', ('<h3>Typography</h3>', '<h3>字体排印</h3>')),
 ('<h3>상태 태그 · 실제 크기</h3><p class="sub">지역 경계 2종은 태그 "지역 경계" + 제목 "인상착의 확보 / 미확인"</p>', ('<h3>State badges · actual size</h3><p class="sub">The two area alerts use the badge "Area alert" + title "description known / unknown"</p>', '<h3>状态标签 · 实际尺寸</h3><p class="sub">两种区域警戒为标签“区域警戒”+ 标题“已掌握 / 未知外观”</p>')),
 ('<h3>사실 행 · 용의자 행</h3><p class="sub">[아이콘] [라벨] 값 · 무장 라벨은 오른쪽</p>', ('<h3>Fact rows · suspect row</h3><p class="sub">[icon] [label] value · armed label on the right</p>', '<h3>信息行 · 嫌犯行</h3><p class="sub">[图标] [标签] 数值 · 持械标签在右</p>')),
 ('<h3>인물</h3><p class="sub">용의자 행(무장 라벨 오른쪽) · 신원 아이콘 + 인상착의 · 옷차림은 부위마다 한 줄 · 2명 이상은 좌우 2열 + 가운데 연한 선</p>', ('<h3>People</h3><p class="sub">Suspect row (armed label right) · identity icon + appearance · one line per garment · two or more side by side with a faint centre line</p>', '<h3>人物</h3><p class="sub">嫌犯行（持械标签在右）· 身份图标 + 外观 · 每件衣着一行 · 两人以上左右两列，中间淡线</p>')),
 ('<h3>지원 병력 칩</h3><p class="sub">채움 라벨 · 상황 컬러 4단계 · 문구 폭 · 지원 불가 50%</p>', ('<h3>Support chips</h3><p class="sub">Filled labels · 4 stage colours · fit their text · unavailable 50%</p>', '<h3>支援标签</h3><p class="sub">填充标签 · 4 种阶段色 · 随文字宽度 · 不可用 50%</p>')),
 ('<h3>무전 줄</h3><p class="sub">최신이 위 · 이전 줄 50% · 화자 아이콘 4종</p>', ('<h3>Radio lines</h3><p class="sub">Newest on top · older lines 50% · 4 speaker icons</p>', '<h3>无线电行</h3><p class="sub">最新在上 · 旧行 50% · 4 种说话人图标</p>')),
 # swatches
 ("'판 배경','#05080A 60% · 블러 없음'", ("'Plate','#05080A 60% · no blur'", "'底板','#05080A 60% · 无模糊'")),
 ("'구분선','#FFFFFF 10%'", ("'Rule','#FFFFFF 10%'", "'分隔线','#FFFFFF 10%'")),
 ("'무장 라벨 · 단서','#771818'", ("'Armed label · clues','#771818'", "'持械标签 · 线索','#771818'")),
 ("'일반 아이콘','#3A3F46'", ("'Regular icons','#3A3F46'", "'普通图标','#3A3F46'")),
 ("'자막 본문','#F5F5F5'", ("'Subtitle text','#F5F5F5'", "'字幕正文','#F5F5F5'")),
 ("'위험','#B5452E','','현장 도착'", ("'Risk','#B5452E','','On scene'", "'风险','#B5452E','','已到场'")),
 ("'경계','#94701A','','이동 중 · 배치 중 · 대기'", ("'Caution','#94701A','','En route · deploying · pending'", "'警戒','#94701A','','在途 · 部署中 · 待命'")),
 ("'해제','#4E6E62','','철수'", ("'Clear','#4E6E62','','Leaving'", "'解除','#4E6E62','','撤离'")),
 ("'비활성','#3A3F46','','지원 불가 · 칩 전체 50%'", ("'Inactive','#3A3F46','','Unavailable · whole chip 50%'", "'未激活','#3A3F46','','不可用 · 整个标签 50%'")),
 # typography list
 ("['상황판 제목','16 · Bold'", ("['Board title','16 · Bold'", "['状态卡标题','16 · Bold'")),
 ("['값','14 · Medium'", ("['Value','14 · Medium'", "['数值','14 · Medium'")),
 ("['라벨','13 · Regular · 66%'", ("['Label','13 · Regular · 66%'", "['标签','13 · Regular · 66%'")),
 ("['경과 시간','13 · Medium · 42%'", ("['Elapsed time','13 · Medium · 42%'", "['经过时间','13 · Medium · 42%'")),
 ("['무전 화자 · 대사','15 · Medium · 장평 93% · 자간 +2%'", ("['Radio speaker · line','15 · Medium · width 93% · tracking +2%'", "['无线电说话人 · 台词','15 · Medium · 字宽 93% · 字距 +2%'")),
 ("['NPC 자막','30 · Medium · 외곽선 + 그림자'", ("['NPC subtitle','30 · Medium · outline + shadow'", "['NPC 字幕','30 · Medium · 描边 + 阴影'")),
 # v1.0 icon legend
 ("['reported','신고 접수',18],['visual','발견',18],['regained','재발견',18],['lost','놓침',18],['searching','수색',18],['suspected','추정',18],['standdown','기타',18],['car','차량',14],['foot','도보',14],['boat','보트',14],['location','위치',14],['shirt','인상착의',18],['dispatcher','상황실',12],['officer','경찰관',12],['air_dispatch','공중 지원',12],['other','경찰 무전',12]]",
  ("['reported','Reported',18],['visual','Sighted',18],['regained','Reacquired',18],['lost','Lost',18],['searching','Searching',18],['suspected','Possible',18],['standdown','Other',18],['car','Vehicle',14],['foot','On foot',14],['boat','Boat',14],['location','Location',14],['shirt','Appearance',18],['dispatcher','Dispatch',12],['officer','Officer',12],['air_dispatch','Air support',12],['other','Police radio',12]]",
   "['reported','接到报案',18],['visual','发现',18],['regained','重新目视',18],['lost','失去目视',18],['searching','搜索',18],['suspected','疑似',18],['standdown','其他',18],['car','载具',14],['foot','步行',14],['boat','船',14],['location','位置',14],['shirt','外观',18],['dispatcher','调度中心',12],['officer','警员',12],['air_dispatch','空中支援',12],['other','警方无线电',12]]")),
 ("'<span>→ 이동 중　▲ 도착　◷ 대기　» 배치 중　↶ 철수　⊘ 지원 불가</span>'",
  ("'<span>→ en route　▲ arrived　◷ pending　» deploying　↶ leaving　⊘ unavailable</span>'", "'<span>→ 在途　▲ 到场　◷ 待命　» 部署中　↶ 撤离　⊘ 不可用</span>'")),
 # multilingual section opens on the page language
 ("show('ko');", ("show('en');", "show('zh');")),
]

HEAD = {
 'en': ('Veyra 2.2.5 · v1.0 / v1.1 v2 police HUD comparison', 'en'),
 'zh': ('Veyra 2.2.5 · v1.0 / v1.1 v2 警方 HUD 对比', 'zh-Hans'),
}

def langbar(cur, prefix):
    names = [('ko', '한국어', prefix + 'index.html'), ('en', 'English', prefix + 'en/'), ('zh', '中文', prefix + 'zh/')]
    out = []
    for k, label, href in names:
        on = ' class="on" aria-current="page"' if k == cur else ''
        out.append(f'<a href="{href}"{on} lang="{k}">{label}</a>')
    return '<div class="langs">' + ''.join(out) + '</div>'

def build(lang):
    i = {'en': 0, 'zh': 1}[lang]
    s = open(os.path.join(DOCS, 'index.html'), encoding='utf-8').read()
    bar = langbar('ko', '')
    if bar not in s: raise SystemExit('language bar not found')
    s = s.replace(bar, '@@LANGBAR@@')
    # page text outside <script>
    parts = re.split(r'(<script[^>]*>.*?</script>)', s, flags=re.S)
    missing = []
    def tr_html(p):
        for ko, pair in sorted(TEXT.items(), key=lambda kv: -len(kv[0])):
            esc = re.escape(ko)
            p, n1 = re.subn(r'(>\s*)' + esc + r'(\s*<)', lambda m: m.group(1) + pair[i] + m.group(2), p)
            p, n2 = re.subn(r'="' + esc + '"', '="' + pair[i].replace('"', '&quot;') + '"', p)
            if n1 + n2: found.add(ko)
        return p
    found = set()
    parts = [p if p.startswith('<script') else tr_html(p) for p in parts]
    s = ''.join(parts)
    missing += [k for k in TEXT if k not in found]
    if PRE_KO in s: s = s.replace(PRE_KO, PRE[lang])
    else: missing.append('PRE')
    for ko, pair in JS:
        if ko in s: s = s.replace(ko, pair[i])
        else: missing.append(ko[:60])
    if missing: raise SystemExit(f'{lang}: not found in page: {missing}')
    # head, language bar, links from a sub-folder
    title, code = HEAD[lang]
    s = s.replace('<html lang="ko">', f'<html lang="{code}">', 1)
    s = re.sub(r'<title>.*?</title>', f'<title>{title}</title>', s, count=1)
    s = s.replace('@@LANGBAR@@', langbar(lang, '../'))
    s = s.replace('url(hero-img/', 'url(../hero-img/').replace('href="notes.html"', 'href="../notes.html"')
    os.makedirs(os.path.join(DOCS, lang), exist_ok=True)
    open(os.path.join(DOCS, lang, 'index.html'), 'w', encoding='utf-8').write(s)
    left = sorted(set(re.findall(r'>([^<>]*[가-힣][^<>]*)<', re.sub(r'<script.*?</script>', '', s, flags=re.S))))
    print(lang, 'written ·', len(left), 'Korean text nodes left (HUD demo):', left[:8])

if __name__ == '__main__':
    for lang in ('en', 'zh'): build(lang)
