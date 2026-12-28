# Folder Splitter 0.10.3

Windows에서 SFTP 서버에 다시 연결할 때 비밀번호나 SSH 키 암호를 매번 입력하지 않아도 됩니다.

- **저장하기**: 연결 창에서 **이 PC에 기억하기**를 선택하세요. 기본값은 꺼짐입니다. 연결에 성공하면 Windows 자격 증명 관리자에 저장하며, 서버 설정 파일에는 암호를 기록하지 않습니다.
- **삭제하기**: 서버 설정에서 **저장한 로그인 정보 삭제**를 선택하고 **저장**을 누르세요.
- **저장한 정보 보호**: 서버의 호스트 키가 달라지면 저장한 암호로 로그인하지 않습니다. 다만 같은 Windows 계정으로 실행되는 다른 앱도 저장된 정보를 읽을 수 있으므로, 계정을 공유한다면 저장하지 마세요.

## 그 밖의 변경 사항

- 서버가 파일을 저장한 직후 연결이 끊겨도 재접속 시 실제 파일 내용을 대조해, 자신이 저장한 변경과 다른 사람의 편집을 구분합니다.
- 서버 폴더의 읽기 권한이 바뀌면 검색 결과에 반영합니다. 서버가 실시간 검색을 지원하지 않으면 같은 연결에서 검색 범위를 바꿀 때마다 지원 여부를 다시 묻지 않습니다.
- 세션 파일을 읽지 못했을 때 기본 설정으로 원본을 덮어쓰지 않습니다.
- 큰 폴더를 비교하거나 정규식으로 여러 파일의 이름을 바꿀 때 처리 한도를 넘기면 불완전한 결과를 그대로 적용하지 않습니다.
- 업데이트 다운로드가 멈추면 다시 시도할 수 있습니다.

[Windows 사용 가이드](https://github.com/HSoo-Kim/folder-splitter/blob/v0.10.3/docs/GUIDE.ko.md) · Windows x64용 `folder-splitter-win-x64.zip`을 풀고 `FolderSplitter.exe`를 실행하세요. .NET 런타임이 포함되어 있습니다.

<!-- foldersplitter-update-summary
{
  "ko": ["SFTP 비밀번호나 SSH 키 암호를 이 PC의 Windows 자격 증명 관리자에 저장할 수 있습니다. 기본값은 꺼짐입니다.", "서버 저장 직후 연결이 끊기면 재접속 시 파일 내용을 대조합니다.", "세션 파일을 읽지 못해도 기본 설정으로 덮어쓰지 않습니다."],
  "en": ["You can save SFTP passwords or SSH key passphrases in Windows Credential Manager. This is off by default.", "If the connection drops during a save, Folder Splitter checks the server file on reconnect.", "Unreadable session files are no longer overwritten with default settings."],
  "ja": ["SFTP パスワードや SSH 鍵のパスフレーズを Windows 資格情報マネージャーに保存できます。初期設定はオフです。", "保存直後に接続が切れた場合、再接続時にサーバー上のファイルと内容を照合します。", "読み込めないセッションファイルを初期設定で上書きしないようにしました。"],
  "zh-CN": ["可将 SFTP 密码或 SSH 密钥口令保存到 Windows 凭据管理器。此选项默认关闭。", "如果保存后连接中断，重新连接时会核对服务器上的文件内容。", "无法读取会话文件时，不再用默认设置覆盖原文件。"]
}
-->
