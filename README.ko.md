# <img src="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/app-64.png" width="32" height="32" align="absmiddle" alt=""> Folder Splitter

[English](README.md) · **한국어** · [日本語](README.ja.md) · [简体中文](README.zh-CN.md) · [Windows 사용 가이드](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ko.md)

한 창에 **폴더를 최대 네 개까지** 나란히 열 수 있습니다. 영역마다 탭을 따로 쓰고, 주소창에서 파일 이름이나 경로의 일부로 검색할 수 있습니다.

> **경로 검색 3.00ms** · [Windows 비교 시험](#search-speed)에서 응답 시간 중앙값은 Everything IPC(30.76ms)의 약 **10분의 1**이었습니다.

| 다운로드 | 지원 환경 | 실행 방법 |
| --- | --- | --- |
| **[Windows 0.10.1 (ZIP)](https://github.com/HSoo-Kim/folder-splitter/releases/download/v0.10.1/folder-splitter-win-x64.zip)** | Windows 11 또는 Windows 10 버전 2004 이상 · x64 | 압축을 풀고 `FolderSplitter.exe`를 실행하세요. .NET 런타임이 포함되어 있습니다. |
| **[macOS (ZIP)](https://github.com/HSoo-Kim/folder-splitter/releases/download/mac-v0.1.5/folder-splitter-mac.zip)** | macOS 15 이상 · Apple Silicon 또는 Intel | 압축을 풀고 앱을 응용 프로그램 폴더로 옮기세요. [Mac 사용법](https://github.com/HSoo-Kim/folder-splitter/blob/main/mac/README.ko.md) |

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/folder-splitter-ko-v0.9.0-dark.png">
  <img src="https://raw.githubusercontent.com/HSoo-Kim/folder-splitter/main/docs/images/folder-splitter-ko-v0.9.0-light.png" alt="Folder Splitter 0.9.0에서 업무와 여행 탭 그룹, 문서와 보관함을 나란히 연 4분할 화면">
</picture>

## Windows에서 시작하기

오른쪽 위 지구본 옆에서 언어를 바꿀 수 있습니다. 단축키는 `F1`로 확인하세요.

1. **폴더 두 개 열기** — `Ctrl+2`를 누른 뒤 각 영역을 클릭하고 사이드바에서 폴더를 고르세요. `Ctrl+1`로 돌아가도 숨겨진 영역의 탭은 그대로 남습니다.
2. **파일 복사하기** — 먼저 파일을 받을 영역을 클릭하세요. 다른 영역에서 파일을 선택하고 `Ctrl+Alt+C`를 누르면 직전에 사용한 영역으로 복사됩니다.
3. **작업 구성 저장하기** — `작업 구성 → 현재 구성 저장...`을 선택하고 이름을 붙이세요. 다음에 폴더 배치와 탭을 한 번에 불러올 수 있습니다.

기본 설정에서는 Windows에 로그인할 때 앱이 자동으로 시작되고 마지막 창을 닫아도 알림 영역에 남습니다. 앱을 완전히 닫으려면 `설정 → 종료`를 선택하세요.

## 파일 찾기

`Ctrl+L`을 누르고 주소창에 검색어를 입력하면 로컬 드라이브의 파일과 폴더를 찾습니다. 지금 연 폴더에서만 찾으려면 `Ctrl+F`를 누르세요.

| 주소창에 입력 | 찾는 항목 |
| --- | --- |
| `2026 예산` | `예산 2026.csv`처럼 두 단어가 순서에 관계없이 모두 들어간 이름 |
| `"회의 기록"` | `회의 기록.txt`처럼 띄어쓰기까지 일치하는 이름 |
| `청구서/5월` | `청구서` 폴더 안에서 이름이 `5월`로 시작하는 항목 |

`↑`와 `↓`로 한 줄씩, `Page Up`과 `Page Down`으로 한 화면씩 이동하세요. 파일에 커서를 두고 `Enter`를 누르면 그 파일이 있는 폴더가 열리고 해당 파일이 선택됩니다. `Alt+P`로 사진이나 PDF를 미리 볼 수 있습니다.

<a name="search-speed"></a>

## Windows 검색 속도 비교

Windows x64 PC 한 대에서 파일과 폴더 2,418,216개를 대상으로 같은 검색어 30개를 각각 30회씩 시험했습니다. 각 프로그램이 최대 51개 결과를 반환하는 데 걸린 시간의 중앙값입니다.

| 검색어 유형 | Folder Splitter 0.9.0 | Everything 1.4.1.1032 (IPC) |
| --- | ---: | ---: |
| 경로 포함 9개 | **3.00ms** | 30.76ms |
| 이름만 21개 | 4.35ms | **4.23ms** |
| 전체 30개 | **4.23ms** | 4.62ms |

Folder Splitter는 앱 안에서 결과를 관련도순으로 정렬했습니다. Everything은 EFU 파일 목록을 검색했고, 이름순 결과를 외부 프로그램으로 전달하는 시간(IPC)도 포함했습니다. 색인 생성과 화면 표시 시간은 제외했습니다. [측정 방법과 추가 결과](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ko.md#performance)

## Windows 0.10.1의 변경 사항

SFTP 서버에서 시작 폴더를 바꾸지 않고 `/data` 등 여러 폴더를 함께 검색할 수 있습니다. 서버 폴더의 빈 곳을 우클릭하고 **현재 폴더를 검색에 추가**를 선택하세요. 다른 프로그램에서 파일을 만들거나 이름을 바꾸고, 옮기거나 삭제해도 검색 색인이 자동으로 갱신됩니다. 연결이 끊긴 동안의 변경은 다시 연결할 때 반영됩니다.

[단축키](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ko.md#shortcuts) · [설정과 백업](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ko.md#settings) · [소스 빌드](https://github.com/HSoo-Kim/folder-splitter/blob/main/docs/GUIDE.ko.md#build) · [릴리스 노트](https://github.com/HSoo-Kim/folder-splitter/releases/tag/v0.10.1) · [MIT 라이선스](LICENSE)
