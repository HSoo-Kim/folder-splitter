# Folder Splitter 0.10.1

Windows에서 **SFTP 서버의 여러 폴더를 한 번에 검색**할 수 있습니다. 서버에 연결할 때 열리는 폴더는 그대로 두고, `/data`처럼 다른 위치도 검색에 추가하세요.

- **검색 폴더 지정**: 서버 폴더의 빈 곳을 우클릭해 **현재 폴더를 검색에 추가**를 선택하세요. 서버 설정에서는 절대 경로를 한 줄에 하나씩 입력할 수 있습니다. 비워 두면 시작 폴더를, `/`를 입력하면 계정이 읽을 수 있는 서버 전체를 검색합니다.
- **자동 갱신**: 다른 프로그램이나 터미널에서 파일을 만들거나 이름을 바꾸고, 옮기거나 삭제하면 검색 색인이 자동으로 갱신됩니다. 실시간 감시가 어려운 폴더는 순서대로 확인하므로 반영이 늦을 수 있습니다. 연결이 끊긴 동안의 변경은 다시 연결할 때 반영됩니다.
- **대규모 폴더 검색**: 기존 5만 항목 제한을 늘렸습니다. 상태 표시줄에서 색인 진행 상황과 읽지 못한 항목 수를 확인할 수 있습니다. 큰 폴더를 색인하는 동안에도 다른 서버 탭을 열 수 있습니다.

[Windows 사용 가이드](https://github.com/HSoo-Kim/folder-splitter/blob/v0.10.1/docs/GUIDE.ko.md) · Windows x64용 `folder-splitter-win-x64.zip`을 풀고 `FolderSplitter.exe`를 실행하세요. .NET 런타임이 포함되어 있습니다.

<!-- foldersplitter-update-summary
{
  "ko": ["시작 폴더를 바꾸지 않고 여러 SFTP 폴더를 함께 검색할 수 있습니다.", "다른 프로그램에서 만든 파일과 이름 변경, 이동, 삭제가 검색에 자동으로 반영됩니다.", "서버 검색의 5만 항목 제한을 늘리고 색인 진행 상황과 누락 항목 수를 표시합니다."],
  "en": ["Search multiple SFTP folders without changing where the server opens.", "The index updates when other apps create, rename, move or delete files.", "Search beyond 50,000 entries and see indexing progress and skipped items."],
  "ja": ["開始フォルダーを変えずに複数の SFTP フォルダーをまとめて検索できます。", "他のアプリでのファイルの追加、改名、移動、削除を検索に自動で反映します。", "5 万件を超える検索に対応し、索引作成の進捗と読み取れなかった件数を表示します。"],
  "zh-CN": ["无需更改起始文件夹，即可同时搜索多个 SFTP 文件夹。", "其他程序创建、重命名、移动或删除文件后，搜索索引会自动更新。", "支持搜索超过 5 万个条目，并显示索引进度和无法读取的条目数。"]
}
-->
