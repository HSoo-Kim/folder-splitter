# Folder Splitter 0.9.0

## 주소창과 파일 검색

- 한글 파일명과 경로를 검색할 때 일치할 수 없는 폴더를 먼저 걸러 냅니다. 기존 검색 순위 규칙을 유지합니다.
- 검색 결과에서 Page Up과 Page Down으로 한 화면씩 이동할 수 있습니다. ‘더 보기’를 여러 번 눌러도 결과 묶음을 건너뛰지 않습니다.
- 앱을 시작할 때 저장된 색인과 실제 폴더를 비교해 바뀌지 않은 목록은 재사용합니다. 내용이 같은 색인 파일을 다시 쓰는 횟수도 줄였습니다.

## 화면과 미리보기

- 분할 창의 크기를 바꿀 때 파일 목록이 중간 위치를 거쳐 여러 번 그려지는 일을 줄였습니다.
- 포인터가 같은 영역에 머무는 동안 스크롤바를 반복해서 그리지 않습니다. 검색 결과 아이콘도 화면에 보이는 부분만 갱신합니다.
- Windows 썸네일을 이용한 미리보기는 백그라운드에서 불러옵니다. 사진을 빠르게 바꾸면 마지막에 선택한 사진을 보여 줍니다.
- 큰 사진의 투명도를 처리할 때 한 줄 분량의 버퍼를 사용합니다.

## 안정성

- 창을 닫을 때 실행 중인 파일 필터 타이머를 정리하고, 미리보기와 검색 결과에 쓰던 이미지 자원을 해제합니다.
- Windows 폴더 보기의 초기 설정이나 이벤트 연결 해제가 실패해도 나머지 종료 처리를 계속합니다.
- 시험판에는 버전 접미사를 표시합니다. 업데이트 확인을 켠 시험판은 같은 번호의 정식판이 나오면 업데이트로 인식합니다.

## Windows에서 실행하기

Windows x64용 `folder-splitter-win-x64.zip`을 풀고 `FolderSplitter.exe`를 실행합니다. .NET 런타임이 포함되어 있습니다. 기본 세션을 사용하는 기존 창이 열려 있다면 먼저 저장한 작업을 확인하고 앱을 완전히 종료한 뒤 새 버전을 실행하세요.

<!-- foldersplitter-update-summary
{
  "ko": [
    "파일명과 경로 검색을 빠르게 하고, 검색 결과에서 Page Up과 Page Down을 지원합니다.",
    "분할 창과 스크롤바를 덜 자주 다시 그리며, 사진 미리보기를 백그라운드에서 불러옵니다.",
    "창을 닫을 때 타이머와 Windows 폴더 보기 자원을 더 안정적으로 정리합니다."
  ],
  "en": [
    "Search names and paths faster. Use Page Up and Page Down to navigate results.",
    "Resize split panes with fewer redraws and load photo thumbnails in the background.",
    "Closing a pane now cleans up filter timers and handles interrupted Windows folder views more reliably."
  ],
  "ja": [
    "ファイル名とパスの検索を高速化し、検索結果を Page Up と Page Down で移動できるようにしました。",
    "分割画面やスクロールバーの再描画を減らし、写真のサムネイルをバックグラウンドで読み込みます。",
    "ペインを閉じるときのタイマーと Windows フォルダー表示の終了処理を改善しました。"
  ],
  "zh-CN": [
    "加快文件名和路径搜索，支持使用 Page Up 和 Page Down 浏览搜索结果。",
    "减少分栏和滚动条的重复绘制，在后台加载照片缩略图。",
    "关闭分栏时，更可靠地清理筛选计时器和 Windows 文件夹视图资源。"
  ]
}
-->
