# Veyra 한글패치 UI 개선

Veyra 2.2.5 한글패치(송그릴 제작 v1.0)의 경찰 무전 · 상황판 · NPC 자막 **화면 모양만** 바꾸는 작업 저장소입니다.
문구, DB, 데이터 흐름, objectName은 그대로 둡니다.

## 디자인 기준

- Figma: https://www.figma.com/design/EPdtbhmlxZZVtduYJVATX9
  - **Veyra HUD** 페이지: AFTER 컴포넌트, BEFORE ↔ AFTER 비교, 24.5초 추격 시뮬레이션, Compact HUD 비교
  - **Handoff · QML 패치** 페이지: 전체 사양. 13장 "Compact HUD (v2)"가 1~12장보다 우선합니다.

## 폴더

| 경로 | 내용 |
|---|---|
| `base/qml/Veyra/overlay/` | 작업 기준 파일: 한글패치 v1.0의 `PoliceChannelOverlay.qml`, `GameSubCaption.qml` (수정 전) |
| `assets/icons/` | 아이콘 SVG 19종 (20×20, 원 배경 포함): `clue-*` 9 · `stage-*` 6 · `speaker-*` 4 |
| `assets/fonts/` | Spoqa Han Sans Neo Regular · Medium · Bold (한글 11,172자 전체판, OFL) |
| `docs/font-match.png` | GTA6 영상 자막과 후보 폰트 비교 |

## 원칙

1. 수정은 `PoliceChannelOverlay.qml`, `GameSubCaption.qml` 두 파일과 에셋 추가로만 합니다.
2. 화면 문구는 한글패치 문자열을 그대로 씁니다. 새 문구는 경계 뱃지 "추격", "시야 상실" 두 개뿐입니다.
3. `tests/qml`이 찾는 objectName은 이름과 존재를 모두 유지합니다.
4. 경과 시간은 헤더(`policeVisualAge`)에만 보입니다. 행과 지원 칩의 시간은 숨김을 유지합니다.

## 출처 · 라이선스

- Veyra: GPL-3.0-only (원본 저장소의 라이선스를 따릅니다)
- 한글패치 v1.0: 송그릴 제작 — 기준 파일은 작업 대조용으로만 포함합니다
- Spoqa Han Sans Neo: SIL Open Font License 1.1 (`assets/fonts/LICENSE_OFL.txt`), https://github.com/spoqa/spoqa-han-sans
