---
title: 지원 알림 진행 바가 거의 안 보임
type: 버그
status: 확인 대기
area: 지원
date: 2026-12-11
summary: 한국어 v1.1은 지원 알림을 꺼 두었고 진행 바도 회색 2px. PR 쪽은 단계 색. 한국어도 PR 디자인으로 통일
related: support-notice-restyle
commits: 31334e1
---

## 증상

PR 이미지에는 노란 진행 바가 보이는데 한국어 버전에는 없음.

## 원인

- 한국어 v1.1에서 지원 알림 기능 자체를 꺼 둠 (12/10 핸드오프: 알림 대신 지원 행 갱신)
- 진행 바가 회색 2px라 보이지 않음
- 업스트림 PR 작업 때 알림을 다시 다듬었지만 한국어로 가져오지 않음

## 수정

[지원 알림 통일](support-notice-restyle.html)에서 처리 (31334e1).
