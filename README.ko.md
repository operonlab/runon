<p align="center"><img src="assets/icon/icon-512.png" width="128" alt="Runon 아이콘: 금조"></p>

<h1 align="center">Runon</h1>

<p align="center"><b>계속 켜 두는 받아쓰기. 글은 커서 위치에 바로 입력됩니다.</b></p>

<p align="center"><a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue"></a> <img alt="macOS 27" src="https://img.shields.io/badge/macOS-27%2B-black"> <img alt="Apple silicon" src="https://img.shields.io/badge/Apple%20silicon-arm64-555"> <a href="https://github.com/operonlab/runon/releases"><img alt="Release" src="https://img.shields.io/github/v/release/operonlab/runon"></a></p>

<p align="center"><a href="README.md">English</a> · <a href="README.zh-Hant.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · 한국어</p>

Runon은 Mac 메뉴 막대에서 동작하는 작은 앱입니다. ⌥Z를 누르고 말하면 사용 중인 앱의 커서 위치에 글이 나타납니다.
중간에 말을 멈춰도 끝나지 않습니다. 인식은 Apple 기술로 Mac에서 처리합니다.

> **현재 상태: 초기 버전(0.1).** 막 공개했으며 지금까지 Mac 한 대에서만 사용했습니다. 거친 부분이 있을 수 있습니다.

<p align="center"><img src="docs/lamp.png" width="740" alt="듣는 동안 화면 위에 표시되는 빨간 표시등(4개 언어)"></p>

## 특징

- **계속 켜 둘 수 있습니다.** 30초 동안 조용하면 대기하고 다시 말하면 이어서 듣습니다. 30분 동안 조용하면 멈춥니다.
- **커서 위치에 입력합니다.** 윈도우를 열거나 포커스를 빼앗지 않으며 Return 키를 누르지 않습니다.
- **듣고 있는지 보입니다.** 모든 화면의 메뉴 막대 가운데에 빨간 표시등이 나타납니다.
- **두 언어를 키 하나로.** 두 번째 언어를 설정하면 말하는 도중에도 ⌥X로 바꿀 수 있습니다.
- **나만의 사전.** 이름과 용어가 어떻게 들리는지, 어떻게 쓸지 등록할 수 있습니다. 다음 문장부터 적용됩니다.
- **글을 잃지 않도록 합니다.** 입력하지 못한 글은 윈도우에 남습니다. 비정상 종료되면 다음에 열 때 마지막 녹음을 글로 바꿉니다.

## 화면

| 보내지 못한 글과 사전 | 권한 단계 |
|---|---|
| <img src="docs/screenshots/ko-window.png" alt="입력하지 못한 문장과 그 아래의 사전"> | <img src="docs/screenshots/ko-guide.png" alt="손쉬운 사용 목록으로 드래그하는 Runon 아이콘"> |

## 왜 금조인가

금조는 숲에서 들은 소리를 그대로 노래합니다.

## 설치

| | macOS 27 이상, Apple Silicon |
|---|---|
| 받기 | Homebrew, 또는 [Releases](https://github.com/operonlab/runon/releases)에서 `Runon-<버전>.dmg`를 받아 Runon을 응용 프로그램으로 드래그 |
| 첫 실행 | Homebrew로 설치하면 바로 열립니다. DMG는 Apple 공증을 받지 않았습니다. ‘시스템 설정’ › ‘개인정보 보호 및 보안’에서 ‘그래도 열기’ 선택 |
| 권한 | ‘마이크’, 그리고 다른 앱에 입력하기 위한 ‘손쉬운 사용’ |
| 업데이트 | `brew upgrade --cask runon`, 또는 Runon을 종료하고 응용 프로그램의 Runon을 새 버전으로 교체 |

```bash
brew install --cask operonlab/tap/runon
```

처음 ⌥Z를 누르면 Runon이 두 권한을 안내합니다. 마이크를 허용한 다음 표시된 아이콘을 ‘손쉬운 사용’ 목록으로 드래그하세요. 모든 버전을 같은 인증서로 서명하므로 업데이트 후에도 권한이 유지됩니다.

## 단축키

| 키 | 동작 |
|---|---|
| ⌥Z | 시작 또는 중지 |
| ⌥X | 두 언어 사이 전환(두 번째 언어를 설정한 경우에만) |

두 단축키는 ‘설정 › 받아쓰기 › 단축키’에서 바로 바꿀 수 있습니다(항상 ⌥와 함께, 같은 키는 선택 불가).

## 언어

화면은 한국어, 영어, 중국어 번체, 일본어로 제공되며 Mac의 언어를 따릅니다.

Apple 받아쓰기가 지원하는 모든 언어(지역 포함 50개 이상)를 사용할 수 있습니다. 처음에는 Mac의 언어로 시작하며 ‘설정 › 받아쓰기 › 받아쓰기 언어’에서 바꿀 수 있습니다. Mac에 없는 언어는 처음 사용할 때 Apple에서 다운로드합니다.

| 합성 음성으로 테스트함 | 테스트하지 않음 |
|---|---|
| 중국어(대만), 영어(미국), 일본어, 한국어 | 그 외 모두 |

한 번에 한 언어만 듣습니다. 다른 언어로 문장 전체를 말하려면 먼저 ⌥X를 누르세요.

일본어와 한국어 화면은 원어민이 확인하지 않았습니다. 수정 제안을 환영합니다.

## 개인정보 보호와 네트워크

| | |
|---|---|
| 소리 | Mac에서 인식하며 글이 되면 삭제합니다 |
| 글 | 말한 내용의 기록은 직접 삭제할 때까지 `~/Library/Application Support/Runon`에 남습니다 |
| 로그 | `~/Library/Logs/Runon/events.log`에 시작과 중지 시각, 듣는 동안 앞으로 나온 앱을 기록합니다. 내용은 기록하지 않습니다 |
| 네트워크 | 처음 언어를 받을 때 Apple에 연결하며, ‘자동으로 업데이트 확인’을 켰거나 ‘업데이트 확인’을 눌렀을 때만 GitHub에 새 버전을 묻습니다(내용은 전송하지 않음). 계정도 정보 수집도 없습니다 |
| 클립보드 | 붙여넣기로 입력한 뒤 원래 복사한 내용을 되돌려 놓습니다 |

## 발음으로 오타 교정(선택 사항)

사전의 문자 그대로의 치환 뒤에, 등록하지 않은 오타를 `phonofix`로 사전의 올바른 단어와 발음으로 비교해 보정할 수 있습니다. Mac 안에서만 동작하며 기본값은 꺼짐입니다.

`phonofix`(0.2.1 이상)를 설치한 뒤 ‘설정 › 받아쓰기’에서 ‘등록하지 않은 오타도 발음으로 교정’을 켭니다.

```bash
brew install operonlab/tap/phonofix
```

최근 바뀐 단어는 ‘설정 › 개요’와 임시글 윈도우에 표시되며 ‘다시 바꾸지 않기’ 버튼으로 제외할 수 있습니다.

## 알려진 제한

- 말하는 동안 입력하고 나중에 고치지 않습니다. 입력한 뒤에 인식 결과가 바뀔 수 있습니다.
- 암호 입력란에는 입력할 수 없습니다.

## 문제 해결

| 증상 | 확인할 것 |
|---|---|
| ⌥Z를 눌러도 반응이 없음 | 다른 앱이 사용 중일 수 있습니다. 메뉴의 ⚠ 줄을 확인하고 [단축키](#단축키)의 방법으로 다른 글자로 바꾸세요 |
| 듣고 있지만 입력되지 않음 | ‘손쉬운 사용’에서 Runon이 켜져 있는지, 커서가 입력할 수 있는 곳에 있는지 확인하세요. 입력하지 못한 글은 윈도우에 있습니다 |
| 어떤 언어가 시작되지 않음 | 처음에는 다운로드를 위해 네트워크 연결이 필요합니다 |
| 특정 단어를 자주 틀림 | 사전에 추가하세요 |
| 로그 | `~/Library/Logs/Runon/events.log` |

## 소스에서 빌드

Xcode 27과 Python 3이 필요합니다.

```bash
scripts/test.sh
RUNON_SIGN_IDENTITY=- scripts/make-app.sh    # dist/Runon.app
```

## 지원

가능한 범위에서 유지 관리합니다. 이슈와 풀 리퀘스트를 환영하지만 응답 시기는 약속할 수 없습니다. 변경 사항은 [CHANGELOG.md](CHANGELOG.md)(영어)에 있습니다.

## 라이선스

[MIT](LICENSE)
