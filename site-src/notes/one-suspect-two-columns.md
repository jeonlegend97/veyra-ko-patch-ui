---
title: 용의자 1명인데 2칸으로 보임
type: 버그
status: 완료
area: 상황판
date: 2026-12-10
summary: 같은 사람이 suspect_single / unattributed 등 다른 라벨로 오면 2칸으로 나뉨. 1칸으로 합침
related: two-column-title
commits: ff3c531, 63918da
---

## 증상

용의자 1명인데 인상착의와 복장이 좌우 2칸으로 나뉘어 보임. 복장이 신원 아래에 붙어야 함.

## 원인

엔진이 같은 사람을 `suspect_single`, `unattributed`, 다른 보고 id 등으로 나눠 보냄. 원래 HUD는 라벨마다 사람 칸을 만듦.

## 수정

- 이름 있는 용의자가 1명 이하이고 인상착의가 1개 이하면 1칸으로 합치고, 부위별 최신 복장을 신원 아래에 붙임 (ff3c531)
- 서로 다른 인상착의가 둘 있으면 합치지 않음 (63918da, 테스트 회귀 수정)
