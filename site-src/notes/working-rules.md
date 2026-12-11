---
title: 작업 기준 · 방식
type: 문서
status: 진행 중
area: 전체
date: 2026-12-11
summary: 지금 기준(디자인·번역·크기), 역할 분담, 사이트 빌드 방법, 번역 표를 건드리지 않는 원칙
---

## 지금 기준

| 항목 | 내용 |
| --- | --- |
| 디자인 기준 | 이 사이트(HTML 비교 페이지) → QML. Figma는 12/11부터 보관용 |
| UI 파일 | GitHub `GameSub/ui/PoliceChannelOverlay.qml` (main) |
| 번역 기준 | 송그릴 님 한국어 패치 v1.2 (자막 DB + QML 안의 HUD 번역 표) |
| 글자 크기 | 제목 16 · 무전 15 · 본문 14 · 라벨/경과 시간/무전 원문 13 |
| 상황판 폭 | 내용 기준 260–350 |
| 사이트 언어 | 한국어(기본) · English · 中文 |
| 업스트림 | liusihang/Veyra-LocalizationPlus PR #4 (리뷰 대기) |

## 역할 분담

- **Jeonlegend97 (UI/UX Designer):** QML · 아이콘 · 서체. 업스트림에는 UI만 PR로 올립니다.
- **송그릴 (SongGrylls):** 자막 번역 파일과 HUD 번역 표. 번역 저장소(GTAVI-LocalizationPlus-Translations)에 직접 올립니다.
- 번역 표("载具", "树林" 등)는 UI 작업에서 건드리지 않습니다. Jeonlegend97 쪽 번역이 최신본이 아니기 때문입니다.

## 번역과 UI 파일이 섞여 있는 문제

`PoliceChannelOverlay.qml` 하나에 디자인(UI)과 HUD 번역 표가 같이 들어 있습니다. 그래서 송그릴 님이 번역 표를 바꾸면 UI 파일과 합쳐야 합니다.

- 송그릴 님이 GitHub 최신 파일 위에서 번역 표를 고치면 합칠 일이 줄어듭니다.
- 근본 해결: PR #4가 합쳐지고 HUD 라벨을 언어별 번역 파일로 분리하는 제안이 받아들여지면, 두 사람이 원 제작자 저장소를 기준으로 서로 다른 파일만 고치게 됩니다. → [HUD 라벨 언어별 분리](localisable-labels.html)

## 작업 순서

1. 디자인 수정은 이 사이트에서 먼저 합니다.
2. 확인되면 같은 값을 QML에 반영하고 테스트합니다.
3. GitHub에 올리고 이 기록에 남깁니다.

## 사이트 빌드

- 원본: 저장소의 `site-src/`
- `python3 site-src/build.py` → 비교 페이지 `docs/index.html`
- `python3 site-src/i18n.py` → 영어·중국어 페이지 `docs/en/`, `docs/zh/` (번역이 빠지면 빌드가 멈춤)
- `python3 site-src/build_notes.py` → 이 기록 (`docs/notes.html`, `docs/notes/*.html`)
- 기록 원본: `site-src/notes/*.md` — 글 하나가 파일 하나이고, 맨 위에 유형·상태·영역·날짜를 적습니다.
