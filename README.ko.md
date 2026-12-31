<div align="center">
  <a href="#download">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/readme/folder-splitter-ko-dark.webp">
      <img width="100%" src="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/readme/folder-splitter-ko-light.webp" alt="Folder Splitter — 내 PC와 서버를 한 창에. Windows와 macOS를 위한 최대 4분할 화면과 SFTP 서버 연결 기능">
    </picture>
  </a>
  <p><strong>Windows와 macOS에서 로컬 폴더와 SFTP 서버 폴더를 나란히 열 수 있습니다.</strong><br>두 폴더 사이에서 파일을 주고받고, 서버 파일을 검색해 바로 편집하세요.<br>Folder Splitter는 최대 네 개의 폴더를 한 창에 여는 오픈 소스 파일 관리자입니다.</p>
  <p>
    <a href="#download"><strong>다운로드</strong></a> ·
    <a href="#sftp"><strong>서버 연결</strong></a> ·
    <a href="https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ko.md">Windows 사용법</a> ·
    <a href="https://github.com/HSoo-Kim/folder-splitter/blob/main/mac/README.ko.md">Mac 사용법</a> ·
    <a href="https://github.com/HSoo-Kim/folder-splitter/issues">문제 신고</a><br>
    <a href="README.md">English</a> · <strong>한국어</strong> · <a href="README.ja.md">日本語</a> · <a href="README.zh-CN.md">简体中文</a>
  </p>
  <p>
    <a href="https://github.com/HSoo-Kim/folder-splitter/releases/latest"><img alt="최신 Windows 버전" src="https://img.shields.io/github/v/release/HSoo-Kim/folder-splitter?style=flat-square&amp;logo=github&amp;color=0969da"></a>
    <a href="https://github.com/HSoo-Kim/folder-splitter/releases/tag/mac-v0.2.0"><img alt="최신 macOS 버전" src="https://img.shields.io/badge/macOS-v0.2.0-0969da?style=flat-square&amp;logo=apple"></a>
    <a href="https://github.com/HSoo-Kim/folder-splitter/releases"><img alt="누적 다운로드" src="https://img.shields.io/github/downloads/HSoo-Kim/folder-splitter/total?style=flat-square&amp;color=07837e"></a>
    <a href="https://github.com/HSoo-Kim/folder-splitter/stargazers"><img alt="GitHub 스타" src="https://img.shields.io/github/stars/HSoo-Kim/folder-splitter?style=flat-square&amp;color=b8790c"></a>
    <a href="LICENSE"><img alt="MIT 라이선스" src="https://img.shields.io/badge/license-MIT-388641?style=flat-square"></a>
  </p>
</div>

## 주요 기능

- **[서버 파일 관리](#sftp)** — 서버에서도 `F2`로 이름을 바꾸고 `Ctrl+Shift+N` / `⇧⌘N`으로 폴더를 만드세요. `Ctrl+Shift+.` / `⌃⇧.`으로 서버 숨김 파일도 볼 수 있습니다.
- **폴더 나란히 열기** — 폴더를 최대 네 개까지 열고 구분선을 끌어 크기를 조절하세요. 9가지 색상의 탭 그룹으로 탭을 정리할 수 있으며, 한 영역만 보도록 바꿔도 다른 영역의 탭은 그대로 남습니다.
- **작업 구성 저장** — 프로젝트마다 자주 쓰는 폴더, 탭, 그룹 배치를 저장해 두고 한 번에 다시 여세요. 기본 테마 15종과 사용자 지정 테마도 지원합니다.
- **이름과 경로로 검색** — 주소창에 `청구서/5월`을 입력해 찾거나 지금 연 폴더에서만 목록을 걸러 보세요. [Windows 검색 속도 비교](#search-speed)
- **사진과 PDF 미리 보기** — 폴더를 벗어나지 않고 파일 내용을 확인할 수 있습니다.

**[Windows 0.10.4의 새 기능](https://github.com/HSoo-Kim/folder-splitter/releases/tag/v0.10.4)** · `Ctrl+Shift+F`로 확장자별 파일 수를 확인하고 표시하거나 숨길 형식을 고르세요. 자주 쓰는 조합은 프리셋으로 저장할 수 있습니다. `Ctrl+F`에서 `교통량 ext:pdf,pptx`처럼 검색해도 됩니다. 로컬과 SFTP 모두 탭마다 다른 필터를 적용할 수 있습니다.

**[Mac 0.2.0의 새 기능](https://github.com/HSoo-Kim/folder-splitter/releases/tag/mac-v0.2.0)** · SFTP 서버 탐색, 영역 간 파일 전송, 서버 자동 저장, 실시간 서버 검색을 지원합니다. 9가지 색상의 탭 그룹과 저장된 그룹, 기본 테마 15종과 OKLCH 사용자 지정 테마, 4개 언어, 압축 파일 내부 탐색 및 최근 항목 보기를 추가했습니다.

<a id="download"></a>

## 다운로드 및 설치

| 다운로드 | 지원 환경 | 실행 방법 |
| --- | --- | --- |
| **[Windows 0.10.4 (ZIP)](https://github.com/HSoo-Kim/folder-splitter/releases/download/v0.10.4/folder-splitter-win-x64.zip)** | Windows 11 또는 Windows 10 버전 2004 이상 · x64 | 압축을 풀고 `FolderSplitter.exe`를 실행하세요. .NET 런타임이 포함되어 있습니다. |
| **[macOS 0.2.0 (ZIP)](https://github.com/HSoo-Kim/folder-splitter/releases/download/mac-v0.2.0/folder-splitter-mac.zip)** | macOS 15 이상 · Apple Silicon 또는 Intel | 압축을 풀고 앱을 응용 프로그램 폴더로 옮기세요. [Mac 사용법](https://github.com/HSoo-Kim/folder-splitter/blob/main/mac/README.ko.md) · [릴리스 노트](https://github.com/HSoo-Kim/folder-splitter/releases/tag/mac-v0.2.0) |

## 시작하기

오른쪽 위 지구본 옆에서 언어를 바꿀 수 있습니다. 단축키는 `F1` / `⌘?`로 확인하세요.

1. **폴더 두 개 열기** — `Ctrl+2` / `⌥⌘2`를 누른 뒤 각 영역을 클릭하고 사이드바에서 폴더를 고르세요. `Ctrl+1` / `⌥⌘1`로 돌아가도 숨겨진 영역의 탭은 그대로 남습니다.
2. **파일 복사하기** — 먼저 파일을 받을 영역을 클릭하세요. 다른 영역에서 파일을 선택하고 `Ctrl+Alt+C` / `⌃⌥C`를 누르면 직전에 사용한 영역으로 복사됩니다.
3. **작업 구성 저장하기** — `작업 구성 → 현재 구성 저장...`을 선택하고 이름을 붙이세요. 다음에 폴더 배치와 탭을 한 번에 불러올 수 있습니다.

Windows에서는 기본 설정으로 로그인할 때 앱이 자동 시작되고 마지막 창을 닫아도 알림 영역에 남습니다(완전히 닫으려면 `설정 → 종료`). macOS에서는 **설정**에서 메뉴 막대에 계속 실행해 두는 옵션을 선택할 수 있습니다.

<a id="sftp"></a>

## 내 PC와 서버를 나란히 열기 (Windows & macOS · SFTP)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/readme/sftp-ko-dark.png">
  <img width="100%" src="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/readme/sftp-ko-light.png" alt="사이드바에 Lab 연결됨이 표시되고, 오른쪽 서버에서 train.py를 선택하자 왼쪽 로컬 폴더 Work로 다운로드할 수 있는 모습">
</picture>

왼쪽은 **내 PC의 `Work` 폴더**, 오른쪽은 **SFTP 테스트 서버 `Lab`의 `/data/Research` 폴더**입니다. 이 상태에서 **로컬 · Work에 다운로드**를 누르면 서버에서 선택한 `train.py`가 왼쪽 폴더로 복사됩니다.

1. **연결** — `Ctrl+2` / `⌥⌘2`로 화면을 나누고 오른쪽 영역에서 `Ctrl+K` / `⌘K`를 누르세요. 서버에 연결하면 탭에 서버 아이콘과 별칭이 표시됩니다.
2. **업로드와 다운로드** — 파일이나 폴더를 반대쪽 영역으로 끌어다 놓으세요. 전송 전에 출발지와 도착지를 확인할 수 있습니다.
3. **서버에 저장** — 서버의 문서나 코드를 두 번 클릭해 로컬 앱으로 편집하세요(`F4`로 내장 편집기도 열 수 있습니다). **서버 자동 저장** 창을 열어 둔 채 같은 파일에 `Ctrl+S` / `⌘S`로 저장하면 서버 원본에 반영됩니다. 다른 이름으로 저장한 파일은 전송되지 않습니다.

## 파일 찾기

`Ctrl+L` / `⌘L`을 누르고 주소창에 검색어를 입력하면 내 컴퓨터와 검색을 켠 서버에서 파일과 폴더를 찾습니다. 지금 연 폴더에서만 찾으려면 `Ctrl+F` / `⌘F`를 누르세요.

| 주소창에 입력 | 찾는 항목 |
| --- | --- |
| `2026 예산` | `예산 2026.csv`처럼 두 단어가 순서에 관계없이 모두 들어간 이름 |
| `"회의 기록"` | `회의 기록.txt`처럼 띄어쓰기까지 일치하는 이름 |
| `청구서/5월` | `청구서` 폴더 안에서 이름이 `5월`로 시작하는 항목 |
| `Lab:train.py` | 별칭이 `Lab`인 서버에서만 `train.py` 검색 |

`↑`와 `↓`로 한 줄씩, `Page Up`과 `Page Down`으로 한 화면씩 이동하세요. 파일에 커서를 두고 `Enter`를 누르면 그 파일이 있는 폴더가 열리고 해당 파일이 선택됩니다. `Alt+P` / `⇧⌘P`로 사진이나 PDF를 미리 볼 수 있습니다.

<details>
<summary><strong>시작 폴더 밖의 서버 파일도 찾으려면?</strong></summary>

`Ctrl+K` / `⌘K`로 서버에 연결한 뒤, 검색할 폴더의 빈 곳을 우클릭해 **현재 폴더를 검색에 추가**를 선택하세요. 여러 폴더를 한꺼번에 지정하려면 서버 설정의 **검색 폴더**에 `/data`처럼 절대 경로를 한 줄에 하나씩 입력하세요. 비워 두면 시작 폴더를 검색합니다. 실시간 감시가 안 되는 폴더는 순서대로 확인하므로 반영이 늦을 수 있습니다.

</details>

<a id="search-speed"></a>

## Windows 검색 속도 비교

경로를 포함한 검색의 응답 시간 중앙값은 Folder Splitter가 **3.00ms**, Everything IPC가 **30.76ms**였습니다. 이름만 검색할 때는 Everything이 조금 더 빨랐습니다.

<details>
<summary><strong>검색어 유형별 결과와 측정 방법</strong></summary>

Windows x64 PC 한 대에서 파일과 폴더 2,418,216개를 대상으로 같은 검색어 30개를 각각 30회씩 시험했습니다. 각 프로그램이 최대 51개 결과를 반환하는 데 걸린 시간의 중앙값입니다.

| 검색어 유형 | Folder Splitter 0.9.0 | Everything 1.4.1.1032 (IPC) |
| --- | ---: | ---: |
| 경로 포함 9개 | **3.00ms** | 30.76ms |
| 이름만 21개 | 4.35ms | **4.23ms** |
| 전체 30개 | **4.23ms** | 4.62ms |

Folder Splitter는 앱 안에서 결과를 관련도순으로 정렬했습니다. Everything은 EFU 파일 목록을 검색했고, 이름순 결과를 외부 프로그램으로 전달하는 시간(IPC)도 포함했습니다. 색인 생성과 화면 표시 시간은 제외했습니다. [측정 방법과 추가 결과](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ko.md#performance)

</details>

## 개발 및 지원

[Windows 빌드](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ko.md#build) · [macOS 빌드](https://github.com/HSoo-Kim/folder-splitter/blob/main/mac/README.ko.md) · [단축키](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ko.md#shortcuts) · [설정과 백업](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ko.md#settings)

[문제를 신고할 때](https://github.com/HSoo-Kim/folder-splitter/issues)는 운영체제와 앱 버전, 문제가 발생한 순서를 알려 주세요. Folder Splitter는 [MIT 라이선스](LICENSE)로 배포합니다.
