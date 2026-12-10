# Veyra 한글패치 (GTA6 Veyra 2.2.5 Korean)

송그릴(SongGrylls) 제작 Veyra 2.2.5 비공식 한국어 패치의 작업 저장소입니다.
폴더 구조는 배포 zip(`GTA6_Veyra_2.2.5_Korean_v1.x`)과 같습니다. 설치·변경 내용은 `읽어주세요.txt`를 보세요.

## 구조

```
읽어주세요.txt
GameSub/
├─ ui/
│  ├─ PoliceChannelOverlay.qml   경찰 상황판 · 무전 자막
│  ├─ GameSubCaption.qml         NPC · 라디오 · 팟캐스트 자막
│  ├─ fonts/                     Spoqa Han Sans Neo Regular · Medium · Bold + OFL (v1.1~)
│  └─ icons/                     단서 · 지원 단계 · 화자 아이콘 SVG (v1.1~)
├─ police/unified.subtitles.zh-Hans.sqlite   ※ 저장소 제외
├─ npc/subtitles.zh-Hans.sqlite              ※ 저장소 제외
└─ radio/subtitles.zh-Hans.sqlite            ※ 저장소 제외
```

## 자막 DB

`*.sqlite`는 커밋하지 않습니다(`.gitignore`). police DB가 약 400MB로 GitHub 파일 한도(100MB)를 넘고, v1.0과 v1.1의 DB는 같습니다.
배포 zip의 DB 파일을 같은 위치에 두면 그대로 동작합니다.

## 버전

| 커밋 | 내용 |
|---|---|
| `a14e6a5` v1.0 | 첫 배포 — QML 한글화 |
| `8e4ade3` v1.1 | UI 전면 개편(상황판 · 무전 · NPC 자막), 아이콘 · 폰트 추가 |

v1.0 → v1.1 변경점은 `git diff a14e6a5 8e4ade3 -- GameSub/ui`로 볼 수 있습니다.

## 디자인

- Figma: https://www.figma.com/design/EPdtbhmlxZZVtduYJVATX9
  - **Veyra HUD**: AFTER 컴포넌트, BEFORE ↔ AFTER 비교, 추격 시뮬레이션, Compact HUD 비교
  - **Handoff · QML 패치**: 사양. 13장 "Compact HUD (v2)"가 다음 개선 기준입니다(v1.1 이후 인게임 테스트 반영).

## 라이선스

- Veyra: GPL-3.0-only
- Spoqa Han Sans Neo: SIL Open Font License 1.1 (`GameSub/ui/fonts/OFL-SpoqaHanSansNeo.txt`)
