# Veyra 한글패치 · UI 파일

송그릴(SongGrylls) 제작 Veyra 2.2.5 한국어 패치 중 **UI 관련 수정 대상 파일만** 모은 저장소입니다.
경로는 배포 zip과 같으며, `GameSub/ui` 폴더를 그대로 덮어써서 적용합니다. 자막 DB 등 나머지 파일은 배포 zip을 사용하세요.

```
GameSub/ui/
├─ PoliceChannelOverlay.qml   경찰 상황판 · 무전 자막
├─ GameSubCaption.qml         NPC · 라디오 · 팟캐스트 자막
├─ fonts/                     SUIT Regular · Medium · Bold + OFL
└─ icons/                     단서 · 지원 단계 · 화자 아이콘 SVG 18종
                              + 지원 단계 라벨용 흰색 아이콘 6종(stage-*-glyph.svg)
```

## 버전

- **v1.1** (배포 완료): `GTA6_Veyra_2.2.5_Korean_v1.1 UI수정버전.zip`의 UI 파일. 커밋 `v1.1 배포본 UI 파일 반영`.
- **v1.1 v2** (현재 `main`): v1.1에서 **UI만** 바꾼 버전. 번역 규칙·자막 DB·데이터 흐름은 v1.1과 같습니다.

### v1.1 v2 변경점 (Figma 2026-12-10 기준)

- 상황판: 폭 260(내용이 넓으면 최대 300), 헤더 한 줄 = 상태 태그 | 제목(가운데, 넘치면 슬라이드) | 경과 시간
- 차량·위치 행: [아이콘 16] [라벨 11] 값 12, 긴 값은 한 줄 슬라이드(1.2초 대기 → 28px/s → 1.8초 대기)
- 용의자 행: 인원 수(없으면 "용의자") + 오른쪽 무장 라벨(#771818)
- 인물: 이름(용의자 A·실명, 일반 "용의자"는 생략) / 신원 아이콘 + 인상착의(길면 슬라이드) / 옷차림 부위마다 한 줄(아이콘 자리 비움).
  2명 이상이면 원본처럼 좌우 2열(열 간격 24, 가운데 연한 세로선 #FFFFFF 10% · 인물 높이의 65%)
- 지원 병력: 채움 라벨(C안, 라벨 배경 = 상황 컬러 + 흰 아이콘·문구) — 위험 #B5452E · 경계 #94701A · 해제 #4E6E62 · 비활성 #3A3F46(50%).
  라벨 폭은 각자 문구에 맞춤(문구 + 31, 좌우 여백 동일). 왼쪽부터 간격 8, 한 줄에 최대 2개, 넘치면 다음 줄(줄 간격도 8)
- 무전 줄: 화자 아이콘 16 + "화자:"(색) + 대사 13, 장평 93% · 자간 +2%, 이전 줄 50%
- NPC·라디오·팟캐스트 자막: SUIT Medium, 외곽선 + 그림자
- 서체: 전체 SUIT (BEFORE의 맑은 고딕 / Spoqa Han Sans Neo 대체)

### 원본 테스트(tests/qml)와 맞춘 부분

- 정보 순서는 원본대로 헤더 → 차량·위치 → 용의자 → 지원
- 옷차림은 부위마다 한 줄(원본 슬롯 배치 유지), 용의자 행은 항상 표시(카드 측정 계약)
- 무전은 최신 줄이 위, 판 배경은 #05080A 60% 단색(게임 위에서는 배경 블러를 쓸 수 없음)

### 테스트 결과 (offscreen, PySide6 6.12)

- 통과: police_concurrent · display_modes · idle · motion · position · unexposed_layout · npc_modes
- v1.0에서도 실패하던 것: demo_contract · relations · support_flow · ticker(중국어 문구 기대) · dialogue_captions · gamesub_settings · video_overlay
- v1.1 배포본과 같은 이유로 실패: police_side_motion (v1.1에서 2초 지원 알림 배너를 없앰)
- ticker 안의 "지원 칩 양끝 정렬 · 같은 폭" 검사는 v1.1 v2의 좌측 정렬 · 문구 폭 라벨과 다릅니다(디자인 결정).

## 인게임 버그 수정 (12/10)

- 신원 줄 정리: 엔진이 속성을 " · "로 계속 이어 붙여 "라틴계 여성 · 건장한 체형 · 여성 · 30대"처럼 나오던 것을
  중복·포함 단어를 빼고 인종·성별 → 나이 → 나머지 순으로 정리해 표시 (`tidyIdentity`).
- 주인 불명 복장: 용의자가 2명일 때 누구 것인지 밝히지 않은 복장은 표시하지 않음(무전에 없는 문구를 만들지 않음).
- 용의자 1명인데 2칸으로 갈라지던 문제: 엔진이 같은 사람의 인상착의와 복장을 다른 이름표(특정 용의자 / 미지정 /
  다른 보고 번호)로 보내면 칸이 둘로 나뉘던 것을, 2명이라는 근거(다수·분산 상태, A·B·실명)가 없으면 한 칸으로 합쳐
  인상착의 줄 아래에 복장이 붙도록 수정.

## 추후 확인 필요 (다음 업데이트 때)

- 용의자 A·B 배정 오류: 피해자 설명("피해자: 라틴계 여성")이 용의자 A로 들어가고, "첫 번째 용의자" 정보(20대)가
  B에 붙는 현상. QML은 받은 대로 그리므로 원인은 인식 엔진(`police_ui_metadata.py`)·음성별 메타데이터 DB 쪽.
  Veyra-LocalizationPlus 업데이트 시 원 개발자와 함께 확인.
- 번역 누락("载具", "树林")은 번역 최신본 기준으로 송그릴 님이 반영 예정이라 UI 작업에서 건드리지 않음.

## 번역 필요 (미반영)

- 신원이 확보된 인물 이름이 게임 원문 그대로 영어로 나옵니다(예: Lucia, Jason). 한국어 표기(루시아, 제이슨)로 바꿔야 합니다.
  번역 로직(`koFactLabel` 이름 처리) 범위라 UI만 바꾼 v1.1 v2에는 넣지 않았습니다. v1.1 배포본도 같은 동작입니다.

## 비교 페이지

- https://jeonlegend97.github.io/veyra-ko-patch-ui/ — BEFORE v1.0 ↔ AFTER v1.1 v2 HUD 비교
  (원본: `docs/index.html`, 단일 HTML, 서체·아이콘 내장. GitHub Pages: main /docs)

## 디자인

- Figma: https://www.figma.com/design/EPdtbhmlxZZVtduYJVATX9
  - **Veyra HUD**: AFTER 컴포넌트, BEFORE ↔ AFTER 화면 비교, v1.1 v2 HUD 비교, 지원 병력 칩 시안
  - **Handoff · QML 패치**: 사양. 13장 "v1.1 v2"가 1~12장보다 우선합니다.

## 라이선스

- Veyra: GPL-3.0-only
- SUIT: SIL Open Font License 1.1 (`GameSub/ui/fonts/OFL-SUIT.txt`)
