# Folder Splitter 0.10.4

Windows에서 같은 폴더를 두 영역에 열고 한쪽에는 PDF만, 다른 쪽에는 발표 자료만 표시할 수 있습니다. 로컬 폴더와 SFTP 폴더 모두 탭마다 필터를 따로 적용합니다.

## 확장자로 파일 찾기

- **목록에서 선택**: 검색칸 옆 깔때기를 누르거나 `Ctrl+Shift+F`를 누르세요. 확장자별 파일 수를 확인하고 표시하거나 제외할 형식을 여러 개 선택할 수 있습니다. 선택한 확장자 옆의 ×를 누르면 하나씩 해제됩니다.
- **파일에서 바로 선택**: 파일을 하나 이상 선택하고 우클릭하면 그 파일들과 확장자가 같은 파일만 보거나 제외할 수 있습니다.
- **자주 쓰는 조합 저장**: 문서, 발표 자료, 데이터, 코드, 이미지, 압축 파일용 기본 프리셋 6개를 사용하거나 직접 선택한 조합에 이름을 붙여 저장하세요.

`Ctrl+F`로 파일 이름과 확장자를 함께 검색할 수도 있습니다.

| 입력 예시 | 표시할 항목 |
| --- | --- |
| `ext:pdf,ppt,pptx` | PDF, PPT, PPTX 파일 |
| `교통량 ext:pdf,pptx` | 이름에 ‘교통량’이 들어간 PDF와 PPTX 파일 |
| `-ext:csv` | CSV를 제외한 항목 |
| `ext:.` | 확장자가 없는 파일 |

**확장자 초기화**를 누르면 파일 이름 조건은 남습니다. 다른 폴더로 이동하면 필터가 해제됩니다. SFTP에서는 이미 불러온 목록을 사용하므로 필터를 바꿔도 서버에 목록을 다시 요청하지 않습니다.

[Windows 사용 가이드](https://github.com/HSoo-Kim/folder-splitter/blob/v0.10.4/docs/GUIDE.ko.md) · Windows x64용 `folder-splitter-win-x64.zip`을 풀고 `FolderSplitter.exe`를 실행하세요. .NET 런타임이 포함되어 있습니다.

<!-- foldersplitter-update-summary
{
  "ko": ["Ctrl+Shift+F로 확장자별 파일 수를 확인하고 표시하거나 제외할 형식을 고르세요.", "자주 쓰는 조합은 프리셋으로 저장하고, Ctrl+F에서 이름과 확장자를 함께 검색할 수 있습니다.", "로컬과 SFTP 모두 탭마다 다른 필터를 사용할 수 있습니다."],
  "en": ["Press Ctrl+Shift+F to see file counts by extension and choose which types to show or hide.", "Save combinations as presets, or use Ctrl+F to filter by name and extension together.", "Each local or SFTP tab keeps its own filter."],
  "ja": ["Ctrl+Shift+F で拡張子ごとのファイル数を確認し、表示する形式や除外する形式を選べます。", "よく使う組み合わせをプリセットに保存できます。Ctrl+F で名前と拡張子を組み合わせて検索できます。", "ローカルでも SFTP でも、タブごとに別のフィルターを使えます。"],
  "zh-CN": ["按 Ctrl+Shift+F 查看每种扩展名的文件数量，选择要显示或排除的类型。", "可将常用组合保存为预设，也可按 Ctrl+F 同时按文件名和扩展名筛选。", "本地和 SFTP 文件夹均可在不同标签页使用不同的筛选条件。"]
}
-->
