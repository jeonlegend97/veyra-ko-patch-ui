---
title: 용의자 A/B 배정이 섞임 (엔진)
type: 버그
status: 보류
area: 엔진
date: 2026-12-10
summary: 피해자 인상착의가 용의자 A로 들어가고 첫 번째 용의자 정보가 B에 붙음. 엔진·메타데이터 쪽 문제라 Veyra 업데이트 때 다시 확인
related: info-exposure-proposal, task-collect-logs
---

## 증상

인게임 영상에서 피해자 설명이 용의자 A로 들어가고, 첫 번째 용의자 정보가 B에 붙음. 12/11에는 A 없이 B와 이름 없는 사람으로 온 사례도 있음.

## 판단

UI가 아니라 엔진(무전 인식·메타데이터)이 배정하는 문제. UI에서 고치지 않음.

## 다음

- Veyra-LocalizationPlus 업데이트 때 다시 확인
- 로컬 `police-metadata.sqlite`로 원인 조사 가능
- 로그 기록 기능으로 사례를 모아 업스트림 이슈의 근거로 사용 → [정보 노출 체계 제안](info-exposure-proposal.html)의 "엔진에 요청할 것" 3번
