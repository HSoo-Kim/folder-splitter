# Folder Splitter 0.10.0

Windows에서 **SFTP 서버 폴더와 내 PC의 폴더**를 나란히 열 수 있습니다. `Ctrl+K`로 서버를 추가하고, 처음 연결할 때는 관리자가 알려 준 호스트 키 지문과 일치하는지 확인하세요.

- **전송과 검색**: 영역 사이로 파일이나 폴더를 끌어다 놓으세요. 서버 설정에서 파일 이름 검색을 켜면 `Ctrl+L`로 로컬과 서버를 함께 검색할 수 있습니다. `Ctrl+F`는 현재 폴더만 검색합니다.
- **문서와 코드 편집**: 지원하는 서버 파일을 두 번 클릭하면 PC의 앱에서 열립니다. 서버 자동 저장 창을 열어 둔 채 같은 파일에 저장하세요. 원본이 바뀌면 덮어쓰지 않고 로컬 수정본을 보관합니다. 다른 이름으로 저장한 파일은 자동 전송되지 않습니다.
- **대용량 파일**: 로컬 앱 편집에는 고정된 용량 제한이 없습니다. 서버에서 SSH 명령과 `sha256sum`을 허용하면 검증을 위해 파일 전체를 다시 다운로드하지 않습니다. 지원하지 않는 서버에서는 SFTP로 다시 읽어 검증합니다.
- **파일 관리**: `Ctrl+Shift+.`으로 점으로 시작하는 숨김 항목을 표시하거나 숨길 수 있습니다. `Delete`로 삭제한 항목은 해당 폴더의 서버 휴지통에서 복원할 수 있습니다. `Shift+Delete`는 영구 삭제입니다.
- **화면 배율**: 좁은 창에서도 폴더 필터와 탭 그룹을 찾기 쉽게 하고, 서버 자동 저장 창에서 안내 문구가 잘리지 않도록 조정했습니다.

[Windows 사용 가이드](https://github.com/HSoo-Kim/folder-splitter/blob/v0.10.0/docs/GUIDE.ko.md) · Windows x64용 `folder-splitter-win-x64.zip`을 풀고 `FolderSplitter.exe`를 실행하세요. .NET 런타임이 포함되어 있습니다.

<!-- foldersplitter-update-summary
{
  "ko": ["SFTP 서버와 로컬 폴더를 나란히 열어 파일을 전송하고 이름으로 검색하세요.", "서버 문서와 코드를 로컬 앱에서 편집하고 저장할 수 있습니다. 서버 원본이 바뀌면 자동 저장을 멈춥니다.", "좁은 창에서 폴더 필터와 탭 그룹을 보기 쉽게 개선했습니다."],
  "en": ["Browse SFTP and local folders side by side, transfer files and search by name.", "Edit remote files in local apps. Auto Save pauses if the server original changes.", "Folder filters and tab groups stay accessible in narrow panes."],
  "ja": ["SFTP サーバーとローカルのフォルダーを並べて、ファイルの転送や名前検索ができます。", "サーバー上の文書やコードをローカルのアプリで編集できます。原本が変更された場合は自動保存を中断します。", "狭いペインでもフィルターとタブグループを使いやすくしました。"],
  "zh-CN": ["并排浏览 SFTP 和本地文件夹，传输文件并按名称搜索。", "用本地应用编辑服务器上的文档和代码。如果服务器原文件已更改，自动保存会暂停。", "在较窄的窗格中也能方便地使用文件夹筛选和标签页组。"]
}
-->
