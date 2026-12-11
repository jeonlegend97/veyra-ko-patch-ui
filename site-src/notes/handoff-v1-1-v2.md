---
title: 한글패치 UI 교체 사양 (핸드오프 v1.1 v2)
type: 문서
status: 일부 대체됨
area: 상황판 · 무전 · 자막
date: 2026-12-10
updated: 2026-12-11
summary: Figma "Handoff · QML 패치" 페이지를 옮긴 원본 사양. 12/11 이후 바뀐 항목은 맨 위 표에 정리
related: font-size-up, support-notice-restyle, site-design-source
---

> Figma 페이지 "Handoff · QML 패치"(2026-12-10)를 그대로 옮긴 문서입니다. Figma는 12/11부터 보관용이고, 이 사이트가 기준입니다. 아래 "12/11 이후 바뀐 것"이 본문보다 우선합니다.

## 12/11 이후 바뀐 것

| 항목 | 이 문서(12/10) | 지금 | 기록 |
| --- | --- | --- | --- |
| 글자 크기 | 제목 13 · 값 12 · 라벨/경과 11 · 무전 13 · 원문 11 | 제목 16 · 값 14 · 라벨/경과 13 · 무전 15 · 원문 13 | [글자 크기·폭](font-size-up.html) |
| 상황판 폭 | 260–300 (미니맵 폭) | 260–350 | [글자 크기·폭](font-size-up.html) |
| 지원 알림 | 2초 진행 바 제거, 알림 없이 지원 행 갱신 | 알림 다시 켬: 단색 판 + 단계 색 라벨 + 단계 색 진행 바 (PR #4와 같은 모양) | [지원 알림 통일](support-notice-restyle.html) |
| 주인 없는 복장 | (규정 없음) | 직전 15초 안에 인상착의가 나온 용의자 아래에 붙임 | [2인 복장 누락](two-suspect-clothing.html) |
| 디자인 기준 | Figma AFTER 컴포넌트 | 이 사이트(HTML) → QML | [사이트를 디자인 기준으로](site-design-source.html) |

## 개요

Veyra 2.2.5 경찰 무전 · NPC 자막 — 한글패치(송그릴) UI 교체 사양.

기존 한글패치 위에 "보이는 모양"만 바꾸는 패치입니다. 문구·DB·데이터 흐름·objectName은 그대로 두고, 아래 표의 QML 지점만 수정합니다. 기준 화면은 Figma "Veyra HUD" 페이지의 AFTER 컴포넌트(After v4 Situation · Radio Line · Person · Support Unit · Clue Icon · GameSub After)와 "v1.1 v2 HUD 비교" 섹션입니다.

## 13. v1.1 v2 — 인게임 테스트 반영 (상황판 압축)

한글패치 제작자와 인게임 테스트 결과: 상황판 점유 면적 증가 · 세로 확장 · 지원 애니메이션 시선 분산. 시각 스타일·색·아이콘·폰트·데이터는 유지하고 배치만 압축. 이 장이 1~12장의 같은 항목보다 우선한다.

- 정보 순서는 원본(tests/qml)대로: 상태 헤더 → 이동 수단·확인 위치 → 용의자·인상착의 → 지원.
- 용의자 행은 항상 표시(인원 수가 없으면 "용의자", 무장 라벨은 이 행 오른쪽).
- 인물: 이름 행(용의자 A·실명, 일반 "용의자"는 용의자 행과 겹치므로 생략) → 신원 아이콘 + 인상착의 한 줄(파악된 경우, 길면 슬라이드) → 옷차림 부위마다 한 줄(원본 슬롯 유지, 아이콘 자리 비움). 아이콘은 인상착의 줄에만.
- 시야와 수색이 따로 보고되면 헤더 아래에 수색 문구 한 줄(11, 가운데).
- 인물이 2명 이상이면 원본처럼 좌우 2열(열 간격 24, 가운데 연한 세로선 #FFFFFF 10% 1px · 인물 높이의 65% · 세로 가운데). 열 폭 = (상황판 내용 폭 − 24) / 2. 1명이면 한 줄 전체.
- 번역 필요(미반영): 신원 확보 시 이름이 게임 원문 그대로 영어로 나옴(예: Lucia, Jason). 한국어 표기(루시아, 제이슨)로 바꿔야 함 — 번역 로직 범위라 UI 수정에는 포함하지 않음. → [미번역 단어](untranslated-terms.html)

| 영역 | 변경 | QML 지점 |
| --- | --- | --- |
| 크기 | 폭은 Veyra 계산식 그대로: 내용 폭 + 좌우 14, 최소 260 ~ 최대 300(미니맵 폭). 지원 라벨은 각자 문구 폭 + 31(Hug), 한 줄에 최대 2개 · 간격 8. 높이 Hug. 여백 좌우 14 · 상하 9, 섹션 간격 6, 아이콘 16, 값 12, 경과 11, 헤더 제목 13 Bold. 무전 줄은 최소 폭 300. | 337 statusMinWidth · 326–329 · 10647–11380 |
| 헤더 | 한 줄: [경계 뱃지] [제목 — 남는 폭 모두 사용, 짧으면 가운데, 넘치면 DispatchTicker 슬라이드] [경과]. 아래 hairline(#FFF 10%) 구분선. | policeWantedBadge · policeVisualHeadline · policeVisualAge를 RowLayout으로 |
| 긴 뱃지 예외 | "지역 경계 · 인상착의 확보 / 미확인"은 " · "에서 나눠 뱃지 "지역 경계" + 제목 "인상착의 확보 / 미확인" | wantedBadgeText() 신규 |
| 사실 | 차량 행 · 위치 행 — [아이콘] [라벨 11px · 66%] [값]. 차량 라벨 "이동 수단"(도보면 "이동"). 값은 한 줄 고정 폭, 넘치면 슬라이드. 경과 시간은 표시하지 않음. | policeMobilityValue → DispatchTicker로 교체 |
| 용의자 행 + 무장 라벨 | [2인조 아이콘 + 인원 수] … [무장 라벨]. 라벨 = 빨강 #771818 + 흰 11 Bold. 인원 수가 없으면 인물 1 첫 줄 오른쪽. | policeSuspectsChip · policeThreatChip |
| 인물 | 이름 + 태그 / 신원 아이콘 + 인상착의 / 옷차림. 넘치면 슬라이드. 블록 간격 8 | policeAppearanceDescription (DispatchTicker 28px/s) |
| 지원 · 도로 차단 | 구분선 아래, 칸마다 채움 라벨 1개(12/10 C안): 흰 단계 아이콘 16 + 흰 문구 12 Medium, 높이 22, 모서리 3, 배경 = 상황 컬러. 위험 #B5452E(현장 도착) / 경계 #94701A(이동 중·배치 중·대기) / 해제 #4E6E62(철수) / 비활성 #3A3F46(지원 불가, 50%). 폭은 문구에 맞춤, 왼쪽부터 간격 8, 한 줄에 최대 2개. | policeSupportSection |
| 애니메이션 | 삭제: 이동 트랙 스트릭, 화살표 반복. 유지: 상태 바뀔 때 0.3s 페이드. 최신 무전 등장 이동 12px → 6px | 11473–11539 · 11624 |
| 긴 텍스트 슬라이드 | 1.2s 대기 → 28px/s → 1.8s 대기 → 처음으로. reducedMotion이면 페이지 넘김. | DispatchTicker (pixelsPerSecond 28 · startPause 1200 · endPause 1800) |
| 무전 줄 크기 | 화자·자막 18 → 13 Medium, 원문 14 → 11, 화자 아이콘 20 → 16, 여백 10·5 → 8·4, 줄 높이 19. | pxCaption · policeCaptionSpeakerIcon |
| 유지 | 색·폰트(SUIT)·반투명 배경·아이콘·무전 피드·NPC/라디오/팟캐스트 자막·사용자 자막 크기 설정·objectName·데이터 구조 | — |

### 크기 변화 (Figma 측정, 1080p 기준)

| 상태 | BEFORE | v1.1 v2 |
| --- | --- | --- |
| 정보 최대 | 260 × 200 (샘플 카드) | 300 × 260 (모든 섹션 · 인물 2 · 지원 2) |
| 신고 접수 | — | 260 × 117 |
| 출동 중 | — | 260 × 154 |
| 추격 · 차량 | — | 260 × 154 |
| 지원 도착 | — | 300 × 154 |
| 시야 상실 | — | 300 × 178 |
| 비활성(인물 있음) | 300 × 119 (인게임 캡처) | 260 × 110 |

### 예외 · 확인 필요

- 사용자 글자 크기 125%: 상황판 전체를 배율로 키우면 260 → 325 폭. Veyra 설정이 상황판에도 적용되는지 실제 동작 확인 필요. → [글자 배율 확인](task-font-scale.html)
- 경과 시간: Veyra는 헤더에만 시간을 보여주고 차량·위치·인물·지원 시간은 모두 숨긴다(테스트로 고정).
- 헤더 제목이 긴 경우("마지막: 용의자 놓침 · 수색 계속")도 줄바꿈 없이 한 줄 슬라이드.
- 인원 수 없이 무장만 있고 인물도 없는 보고: 용의자 행에 무장 라벨만 단독 표시(왼쪽).

## 1. 범위와 원칙

| 구분 | 내용 |
| --- | --- |
| 수정 파일 | qml/Veyra/overlay/PoliceChannelOverlay.qml (한글패치본) · qml/Veyra/overlay/GameSubCaption.qml. 두 파일 외 변경 없음. |
| 변경 없음 | sqlite DB 3종(police / npc / radio) · Hud.qml hudState API · VideoOverlayLayer.qml · koFactLabel / hudLabel 번역 맵 |
| 문구 | 모든 표시 문구는 한글패치 문자열을 그대로 사용. 신규 문구는 경계 뱃지 "추격", "시야 상실" 2개뿐 |
| 식별자 | tests/qml/*.py가 참조하는 objectName 약 69종은 이름·존재 모두 유지(숨김은 visible/opacity로 처리, 삭제 금지) |
| 폰트 | 모든 텍스트를 SUIT(GTA VI UI 서체)로 통일. 굵기는 Regular / Medium / Bold |

## 2. 레이어 ↔ QML objectName ↔ 데이터

| 레이어 | objectName | 데이터 / 함수 |
| --- | --- | --- |
| Situation 루트 | policeStatusCard · policeStatusPanel | hudState.policeStatus 전체 |
| 경계 뱃지 | policeWantedBadge (신규) | wantedDisplayState() + headline 단계 |
| 상태 (헤드라인) | policeVisualHeadline | stageLabel() · headerLabel — 용의자 발견/재발견/놓침/신고 접수… |
| 경과 | policeVisualAge · policeLocationAge | formatAge() — 방금 / N초 전 / N분 전 |
| 위협 | policeThreatChip · policeThreatLabel | 무장 / 무장 의심 / 무장 여부 미확인 / 무장 용의자 |
| 차량 | policeMobilityGlyph · policeMobilityValue | mobility (차량 / 도보) |
| 위치 | policeLocationLabel · policeLocationGlyph · policeLocationValue | locationObj · locationLabel(확인 위치 / 배치 지점). 출처는 아이콘: cctv → CCTV, tracker → 추적기 |
| 추적기 (행 없음) | 생성 금지 — 위치 아이콘으로 흡수 | location.source === "tracker"면 위치 아이콘만 추적기로 |
| 용의자 수 | policeSuspectsChip | 다수 용의자 · 용의자 분산 이동 |
| 인물 1·2 | policeAppearanceSubject · policeAppearanceDescription · policeClothingDescription | appearanceSubjectLabel() — 용의자 / 용의자 A / B |
| 신원 | policeIdentityBadge · policeIdentityLabel | 신원 확인 (제이슨 · 루시아는 이름만) |
| 지원 섹션 | policeSupportSection | deploymentItems |
| 지원 1·2 | policeDeploymentChip · policeDeploymentLabel · policeDeploymentTime | supportPhase(), stageGlyph() |
| 지원 알림 | policeSupportNoticeFrame · policeMajorEvent | 12/10: 별도 알림 대신 지원 행 갱신 → 12/11: 알림 다시 켬 |
| 무전 스택 | policeCaptionHost · PoliceCaptionStack | captionInputs / visibleCaptionInputs |
| 무전 줄 | policeCaptionPlate · policeCaptionSurface | caption channels[] |
| 화자 라벨 | policeCaptionBadge · policeCaptionBadgeLabel | 상황실 / 경찰관 / 공중 지원 / 경찰 무전 + 화자 아이콘 |
| 자막 / 원문 | policeCaptionPrimaryTicker · policeCaptionSourceTicker | showSourceText (기본 false) |
| GameSub | gameSubCaption · gameSubBand · gameSubTextBlock · gameSubOriginalLine | prefix 라디오: / 팟캐스트: / NPC: |

## 3. 상태 매트릭스

경계 뱃지는 상황판 최상단 한 줄. "색 배경 + 텍스트"만. 우선순위는 위에서 아래(먼저 맞는 조건 하나만).

| 뱃지 색 | 문구 | 조건 | 비고 |
| --- | --- | --- | --- |
| #E46C9C | 추격 | headline = 용의자 발견 / 재발견 / 용의자 추정 발견, 경과 ≤ factExpireSec | 신규 문구 |
| #9C6A82 | 시야 상실 | headline = 놓침 (마지막: 접두 포함) | 신규 문구 |
| #8C74E0 | 신고 접수 | wantedDisplayState = 신고 접수 | 패치 문자열 |
| #5FD6BE | 출동 중 | wantedDisplayState = 출동 중 | 패치 문자열 |
| #FF3B4A | 지역 경계 · 인상착의 확보 | wantedDisplayState = 지역 경계 · 인상착의 확보 | 패치 문자열 |
| #FF8A4C | 지역 경계 · 인상착의 미확인 | wantedDisplayState = 지역 경계 · 인상착의 미확인 | 패치 문자열 |
| #5A5F66 | 미활성 | wantedDisplayState = 미활성 또는 statusIdleTimeoutSec 경과 | 패치 문자열 |

| supportPhase() | 단계 | 표시 문구 | 아이콘 |
| --- | --- | --- | --- |
| incoming · outbound_order | 이동 중 | {unit} 이동 중 | 화살표 (반복 없음) |
| on_scene | 현장 도착 | {unit} 현장 도착 · 도로 차단 완료 | ▲ |
| deploying (도로 차단) | 배치 중 | {unit} 배치 중 · 도로 차단 설치 중 | » |
| pending | 대기 | {unit} 대기 · 도로 차단 대기 | 시계 |
| leaving | 철수 | {unit} 철수 중 / 철수 완료 / 복귀 중 | 되돌림 화살표 |
| unavailable | 지원 불가 | {unit} 급유 중 / 지원 불가 | 금지 원, 투명도 0.5 |

## 4. 표시 규칙

| 규칙 | 내용 |
| --- | --- |
| 배치 | 무전 스택은 위치가 top-left면 상황판 아래, bottom-right면 상황판 위. 무전이 없어도 상황판 위치는 변하지 않음. |
| 무전 순서 | 최신 줄이 맨 위, 이전 줄은 opacity 0.5. 인식 중(후보) 줄은 최신 줄 자리에 표시. |
| 무전 ↔ 상황판 중복 제거 | deployment.assetId == caption.audioId 인 무전 줄은 제외 — 상황판 지원 행이 같은 내용을 보여줌. |
| 섹션 숨김 | 빈 섹션은 높이·간격까지 제거. |
| 아이콘 정보 | 차량·도보·보트·위치·추적기·CCTV·2인조·신원은 Clue Icon + 값. |
| 인물 | 주인공은 "제이슨", "루시아" 이름만, 라벨은 "신원". 일반 용의자는 패치 문구(용의자 / 용의자 A / B). |
| 경과 시간 | formatAge() 그대로. 경과 텍스트 opacity 0.42. |
| 지원 알림 | (12/10) 2초 진행 바 제거, 지원 행 단계 변경으로 대신 → 12/11 변경: 알림 다시 켬 |
| NPC 자막 | "라디오: / 팟캐스트: / NPC:" 접두와 대사 같은 크기(30, Medium). 외곽선 검정 1.5px + 그림자(검정 60%, blur 3). |
| 추적기 | 추적기 상태만 있는 보고는 상황판을 띄우지 않음. |
| 위치 | 장소명만, 한 줄 — 넘치면 슬라이드. 출처 텍스트는 아이콘이 대신함. |
| 인물 병합 | 한 용의자의 신원·복장은 한 블록. 다른 사람(A/B)일 때만 블록이 둘. |
| 놓침 + 수색 | 같은 시각이면 헤드라인 한 줄 "용의자 놓침 · 수색 계속", 다르면 policeSearchDetail 별도 표시. |

## 5. QML 수정 지점

| 대상 | 현재 | 변경 |
| --- | --- | --- |
| pxHeadline · pxCaption | 헤드라인/자막 크기 분리 | 헤드라인 13 Bold · 무전 화자와 자막 13 Medium · 원문 11 · 화자 아이콘 16 (→ 12/11 16/15/13) |
| radiusPanel · statusCornerRadius · statusOutlineWidth | 라운드 + 외곽선 | 모두 0 |
| statusMinWidth | 가변 | 내용 폭 260~300(원본 계산식), 여백 14 / 9, 섹션 간격 6 (→ 12/11 최대 350) |
| wantedBadgeText() / wantedBadgeColor() | — | 3장 매트릭스. 기존 함수는 감싸서 사용 |
| cPlateBg · cCaptionBg · cCaptionStroke | #101010@0.60 · #0E0E0E@0.60 · #FFF@0.22 | 배경 #05080A @0.60 단색, 블러 없음, stroke 없음 |
| stageGlyph() | 텍스트 기호 | 반환값 유지, 렌더링만 SVG 아이콘 6종으로 |
| policeStatusCard 레이아웃 | 헤드라인 + 텍스트 행 나열 | 헤더 1줄 → 이동 수단 · 확인 위치 → 용의자 행 → 인물 → 지원 라벨 |
| policeStatusDivider | 구분선 | hairline #FFF@0.10, 섹션 사이만 |
| policeStatusOutline | 외곽 테두리 | border.width 0 (객체 유지) |
| policeSupportNoticeFrame | 2초 drain bar 알림 | (12/10) bar 제거 → 12/11 단계 색 진행 바로 다시 사용 |
| policeCaptionHost · PoliceCaptionStack | 최신 위 | 이전 줄 opacity 0.5, 상황판 기준 위/아래 |
| visibleCaptionInputs | 전체 무전 | assetId/audioId 중복 필터 |
| channelInk | 역할별 색 4종 | 상황실 #E9E0C6 · 경찰관 #91B6DF · 공중 지원 #9FB2FF · 경찰 무전 #BEC4CA |
| policeCaptionBadge | 세로 레일 + 배지 | 레일 제거 → [화자 아이콘] + 화자 텍스트 |
| GameSub style | 외곽선 자막 | SUIT Medium, Text.Outline #000000, 그림자(검정 60%, blur 3), 장평 93%, 자간 +2% |
| uiFont | Malgun Gothic · Microsoft YaHei UI | FontLoader 3개(SUIT Regular/Medium/Bold), 로드 실패 시 기존 값 |

## 6. 변경 금지 목록

| 구분 | 항목 |
| --- | --- |
| objectName (테스트 참조) | 유지: policeOverlay · policeStatus · policeStatusCard · policeStatusPanel · policeStatusContent · policeStatusOutline · policeStatusDivider · policeVisualHeadline · policeVisualAge · policeMajorEvent · policeSearchDetail · policeThreatChip · policeMobilityValue · policeLocationValue · policeIdentityBadge · policeAppearanceRow · policeAppearanceSubject · policeAppearanceDescription · policeClothingRow · policeClothingDescription · policeSupportSection · policeSupportNoticeFrame · policeDeploymentChip · policeDeploymentLabel · policeCaption · policeCaptionPlate · policeCaptionBadge · policeCaptionPrimaryTicker · gameSubCaption · gameSubBand 등 약 69종. 만들면 안 됨: policeTrackerStrip · policeClothingColorDot |
| hudState 키 | policeStatus · caption{channels} · policePosition · displayMode — 읽기만 |
| 함수 반환값 | wantedDisplayState · headerLabel · trackerLabel · locationLabel · stageLabel · supportPhase · stageGlyph · formatAge · appearanceSubjectLabel · sourceLabel — 반환값 유지, 표시용 함수는 새로 추가 |
| 번역 자원 | koFactLabel · hudLabel 맵, DB subtitle_cue(src, zh, speaker) |

## 7. 디자인 토큰

| 토큰 | 값 | 용도 |
| --- | --- | --- |
| after/scrim | #05080A @ 0.60 단색 (블러 없음) | 무전 줄 · 상황판 배경 |
| after/text-1 | #FFFFFF | 본문 |
| after/text-2 | #FFFFFF @ 0.66 | 보조 텍스트 |
| after/text-3 | #FFFFFF @ 0.42 | 경과 시간 |
| after/hairline | #FFFFFF @ 0.10 | 섹션 구분선 |
| after/role-air | #9FB2FF | 화자: 공중 지원 |
| after/role-other | #BEC4CA | 화자: 경찰 무전 (상황실 #E9E0C6 · 경찰관 #91B6DF) |
| after/protagonist-lucia | #70E8E8 | 루시아 |
| after/protagonist-jason | #F2C26B | 제이슨 (임시값) |
| clue/red | #771818 · 링 #1A0E0E | 위험 정보 아이콘 (CCTV·2인조·신원·차량·도보·보트) |
| clue/grey | #3A3F46 · 링 #1A0E0E | 일반 아이콘 (위치·추적기·지원 단계·화자) |
| after/subtitle-shadow | #000000 @ 0.60, blur 3 + 외곽선 1.5px | NPC 자막 그림자 |

## 8. 구현 시 주의

- 배경 blur: 게임 영상이 오버레이 아래 네이티브 D3D12 컷아웃으로 그려져 QML이 샘플링할 수 없음. blur 없이 #05080A @ 0.60 단색으로 확정.
- 신규 문구 "추격", "시야 상실"은 DB가 아닌 QML 문자열로 추가. 기존 wantedDisplayState 반환값은 바꾸지 않음.
- 무전 중복 제거는 assetId ↔ audioId가 같을 때만. ID가 없는 무전은 항상 표시.
- 아이콘: CCTV·2인조·신원은 인게임 레퍼런스 트레이스. 차량·도보·보트·위치·추적기와 지원 단계 6종은 같은 규격으로 새로 그린 것 — 실제 인게임 아이콘 확보 시 교체 권장.
- 애니메이션: 반복 애니메이션 없음. 상태가 바뀔 때만 0.2~0.3s 페이드/짧은 이동(6px).
