---
title: 2칸 중 한쪽만 이름이 있으면 높이가 어긋남
type: 버그
status: 완료
area: 상황판
date: 2026-12-11
summary: 이름 없는 칸의 제목이 숨겨져 신원 줄이 한 줄 위로 붙음. 이름 없는 칸에도 "용의자" 표시
related: suspect-ab-attribution
commits: aea4ab8, 13d25e42
---

## 증상

"용의자 2명"인데 왼쪽은 "용의자 B", 오른쪽은 이름 없이 "라틴계 여성 · 20대"만 있어 두 칸 높이가 어긋남.

## 수정

한 칸이라도 이름이 있으면 이름 없는 칸에도 "용의자" 제목을 표시해 신원 줄 높이를 맞춤.

- 한국어 QML: aea4ab8 · 업스트림 PR: 13d25e42 (嫌犯)

"용의자 A"가 없는 건 엔진이 B와 이름 없는 사람으로 보낸 것으로, [A/B 배정 문제](suspect-ab-attribution.html)와 같은 계열.
