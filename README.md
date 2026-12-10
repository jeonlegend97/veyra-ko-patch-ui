# Veyra 한글패치 · UI 파일

송그릴(SongGrylls) 제작 Veyra 2.2.5 한국어 패치 중 **UI 관련 수정 대상 파일만** 모은 저장소입니다.
경로는 배포 zip과 같으며, `GameSub/ui` 폴더를 그대로 덮어써서 적용합니다. 자막 DB 등 나머지 파일은 배포 zip을 사용하세요.

```
GameSub/ui/
├─ PoliceChannelOverlay.qml   경찰 상황판 · 무전 자막
├─ GameSubCaption.qml         NPC · 라디오 · 팟캐스트 자막
├─ fonts/                     Spoqa Han Sans Neo Regular · Medium · Bold + OFL
└─ icons/                     단서 · 지원 단계 · 화자 아이콘 SVG
```

## 현재 상태

- `main`: v1.1 배포본 그대로 (2026.12.09)
- 다음 작업: Figma Compact v2(2026-12-10) 사양 반영

## 비교 페이지

- `docs/index.html` — BEFORE v1.0 ↔ AFTER Compact v2(Figma 12/10) HUD 비교 (단일 HTML, 서체·아이콘 내장)

## 디자인

- Figma: https://www.figma.com/design/EPdtbhmlxZZVtduYJVATX9
  - **Veyra HUD**: AFTER 컴포넌트, BEFORE ↔ AFTER 비교, 추격 시뮬레이션, Compact HUD 비교
  - **Handoff · QML 패치**: 사양. 13장 "Compact HUD (v2)"가 1~12장보다 우선합니다.

## 라이선스

- Veyra: GPL-3.0-only
- Spoqa Han Sans Neo: SIL Open Font License 1.1 (`GameSub/ui/fonts/OFL-SpoqaHanSansNeo.txt`)
