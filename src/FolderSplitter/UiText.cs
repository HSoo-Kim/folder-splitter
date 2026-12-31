using System.Globalization;

namespace QuadExplorer;

public sealed class UiText
{
    public string Language { get; private set; }
    public UiText(string language = "ko") => Language = SessionStore.NormalizeLanguage(language);
    public void SetLanguage(string language) => Language = SessionStore.NormalizeLanguage(language);

    public string T(string key, params object?[] args)
    {
        var value = Strings[key];
        string format = Language switch { "en" => key, "zh-CN" => value.Chinese, "ja" => value.Japanese, _ => value.Korean };
        return args.Length == 0 ? format : string.Format(CultureInfo.GetCultureInfo(Language), format, args);
    }

    private static readonly Dictionary<string, (string Korean, string Chinese, string Japanese)> Strings = new()
    {
        ["Folder tree"] = ("폴더 트리", "文件夹树", "フォルダーツリー"),
        ["Add SFTP site"] = ("서버 추가 (SFTP)", "添加 SFTP 站点", "SFTP サイトを追加"),
        ["Edit SFTP site"] = ("서버 설정 (SFTP)", "编辑 SFTP 站点", "SFTP サイトを編集"),
        ["Alias"] = ("별칭", "别名", "エイリアス"),
        ["Host"] = ("서버 주소", "主机", "ホスト"),
        ["Port"] = ("포트", "端口", "ポート"),
        ["Username"] = ("사용자 이름", "用户名", "ユーザー名"),
        ["Start folder"] = ("시작 폴더", "起始文件夹", "開始フォルダー"),
        ["Private key (optional)"] = ("개인 키 (선택)", "私钥（可选）", "秘密鍵（任意）"),
        ["Choose private key"] = ("개인 키 선택", "选择私钥", "秘密鍵を選択"),
        ["All files"] = ("모든 파일", "所有文件", "すべてのファイル"),
        ["Enable file-name search"] = ("파일 이름 검색 사용", "启用文件名搜索", "ファイル名検索を有効にする"),
        ["Caches file names and paths on this PC after connecting, not file contents."] = ("연결 후 이 PC에 파일 이름과 경로만 저장합니다. 파일 내용은 저장하지 않습니다.", "连接后仅在本机缓存文件名和路径，不保存文件内容。", "接続後にファイル名とパスのみをこの PC に保存します。ファイルの内容は保存しません。"),
        ["Search folders"] = ("검색 폴더", "搜索文件夹", "検索フォルダー"),
        ["One absolute path per line. Leave blank for the start folder, or enter / for the whole server."] = ("한 줄에 절대 경로를 하나씩 입력하세요. 비워 두면 시작 폴더, /를 입력하면 서버 전체를 검색합니다.", "每行输入一个绝对路径。留空搜索起始文件夹，输入 / 搜索整个服务器。", "絶対パスを 1 行に 1 つ入力します。空欄なら開始フォルダー、/ ならサーバー全体を検索します。"),
        ["Each search folder must be on its own line, start with '/', and not contain '..'."] = ("검색 폴더는 한 줄에 하나씩 '/'로 시작하는 경로로 입력해야 하며 '..'는 사용할 수 없습니다.", "每个搜索文件夹必须单独占一行，以 '/' 开头，且不能包含 '..'。", "検索フォルダーは 1 行に 1 つずつ '/' で始まるパスで入力し、'..' を含めないでください。"),
        ["Search folder"] = ("폴더 내 검색", "文件夹内搜索", "フォルダー内検索"),
        ["To save a separate copy, transfer again and choose Keep both."] = ("사본으로 저장하려면 다시 전송할 때 ‘둘 다 유지’를 선택하세요.", "要保存副本，请重新传输并选择“两者都保留”。", "コピーを残すには、再度転送して「両方保持」を選択してください。"),
        ["Import SSH config..."] = ("SSH 설정 가져오기...", "导入 SSH 配置...", "SSH 設定をインポート..."),
        ["Choose OpenSSH config file"] = ("OpenSSH 설정 파일 선택", "选择 OpenSSH 配置文件", "OpenSSH 設定ファイルを選択"),
        ["Import SSH host"] = ("SSH 호스트 가져오기", "导入 SSH 主机", "SSH ホストをインポート"),
        ["Select a host entry to fill this form:"] = ("입력란에 채울 호스트 항목을 선택하세요:", "选择要填入表单的主机条目：", "フォームに入力するホスト項目を選択してください:"),
        ["Import"] = ("가져오기", "导入", "インポート"),
        ["No simple Host entries found in the selected SSH config."] = ("선택한 SSH 설정 파일에서 가져올 수 있는 단순 Host 항목을 찾지 못했습니다.", "在所选 SSH 配置文件中未找到可导入的简单 Host 条目。", "選択した SSH 設定ファイルにインポート可能な単純な Host 項目が見つかりませんでした。"),
        ["Could not read the SSH config file: {0}"] = ("SSH 설정 파일을 읽지 못했습니다: {0}", "无法读取 SSH 配置文件：{0}", "SSH 設定ファイルを読み込めませんでした: {0}"),
        ["Host key pin saved: {0}"] = ("저장된 호스트 키 지문: {0}", "已保存主机密钥指纹：{0}", "保存済みのホスト鍵フィンガープリント: {0}"),
        ["Changing host or port clears the saved host key pin."] = ("호스트나 포트를 바꾸면 저장된 호스트 키 지문이 초기화됩니다.", "更改主机或端口将清除已保存的主机密钥指纹。", "ホストまたはポートを変更すると、保存済みのホスト鍵フィンガープリントが消去されます。"),
        ["You can choose to remember your sign-in when connecting."] = ("연결할 때 비밀번호나 키 암호를 저장할 수 있습니다.", "连接时可选择记住密码或密钥口令。", "接続時にパスワードや鍵のパスフレーズを保存できます。"),
        ["Remember on this PC (Windows Credential Manager)"] = ("이 PC에 기억하기 (Windows 자격 증명 관리자)", "在此电脑上记住（Windows 凭据管理器）", "この PC に保存する（Windows 資格情報マネージャー）"),
        ["Sign-in saved in Windows Credential Manager."] = ("Windows 자격 증명 관리자에 로그인 정보가 저장되어 있습니다.", "登录信息已保存在 Windows 凭据管理器中。", "Windows 資格情報マネージャーにログイン情報を保存済みです。"),
        ["Forget saved sign-in"] = ("저장한 로그인 정보 삭제", "删除已保存的登录信息", "保存したログイン情報を削除する"),
        ["Saved sign-in failed. Enter your details again."] = ("저장한 정보로 로그인하지 못했습니다. 다시 입력하세요.", "已保存的登录信息无效，请重新输入。", "保存した情報でログインできませんでした。もう一度入力してください。"),
        ["Windows Credential Manager is unavailable. Enter your sign-in details for this connection."] = ("Windows 자격 증명 관리자를 사용할 수 없습니다. 이번 연결에는 직접 입력하세요.", "无法使用 Windows 凭据管理器。请手动输入登录信息。", "Windows 資格情報マネージャーを使用できません。今回は手動で入力してください。"),
        ["Could not remove the saved sign-in from Windows Credential Manager."] = ("Windows 자격 증명 관리자에서 로그인 정보를 삭제하지 못했습니다.", "无法从 Windows 凭据管理器删除登录信息。", "Windows 資格情報マネージャーからログイン情報を削除できませんでした。"),
        ["Connected, but Windows Credential Manager could not save your sign-in."] = ("연결했지만 Windows 자격 증명 관리자에 로그인 정보를 저장하지 못했습니다.", "连接成功，但 Windows 凭据管理器未能保存登录信息。", "接続しましたが、Windows 資格情報マネージャーにログイン情報を保存できませんでした。"),
        ["Alias must be 2–48 characters using letters, digits, '.', '-' or '_'."] = ("별칭은 문자와 숫자, 마침표(.), 붙임표(-), 밑줄(_)로 2~48자까지 쓸 수 있습니다.", "别名必须为 2–48 个字符，仅限字母、数字、'.'、'-' 或 '_'。", "エイリアスは 2〜48 文字で、英数字と '.'、'-'、'_' のみ使用できます。"),
        ["An SFTP site with this alias already exists."] = ("이미 사용 중인 서버 별칭입니다.", "已存在相同别名的 SFTP 站点。", "同じエイリアスの SFTP サイトが既に存在します。"),
        ["Enter a valid host name or IP address."] = ("올바른 호스트 이름이나 IP 주소를 입력하세요.", "请输入有效的主机名或 IP 地址。", "有効なホスト名または IP アドレスを入力してください。"),
        ["Port must be a number between 1 and 65535."] = ("포트는 1에서 65535 사이의 숫자여야 합니다.", "端口必须是 1 到 65535 之间的数字。", "ポートは 1〜65535 の数値で入力してください。"),
        ["Enter a username."] = ("사용자 이름을 입력하세요.", "请输入用户名。", "ユーザー名を入力してください。"),
        ["Start folder must be '.' for home or an absolute path starting with '/'."] = ("시작 폴더는 홈을 뜻하는 '.' 또는 '/'로 시작하는 절대 경로여야 합니다.", "起始文件夹必须为表示主目录的 '.' 或以 '/' 开头的绝对路径。", "開始フォルダーはホームを表す '.' または '/' で始まる絶対パスにしてください。"),
        ["Private key path must be a valid local file path."] = ("개인 키 경로는 올바른 로컬 파일 경로여야 합니다.", "私钥路径必须是有效的本地文件路径。", "秘密鍵のパスは有効なローカルファイルパスにしてください。"),
        ["Connect to {0}"] = ("{0}에 연결", "连接到 {0}", "{0} に接続"),
        ["Connect"] = ("연결", "连接", "接続"),
        ["Password"] = ("비밀번호", "密码", "パスワード"),
        ["Passphrase (leave empty if the key has none)"] = ("암호 문구 (키에 암호가 없으면 비워 두세요)", "密钥密码（如无密码请留空）", "パスフレーズ（鍵に設定がない場合は空欄）"),
        ["Verify host key"] = ("호스트 키 확인", "验证主机密钥", "ホスト鍵の確認"),
        ["This server's host key is not saved yet. Verify the SHA-256 fingerprint before trusting it."] = ("처음 연결하는 서버입니다.\n아래 지문이 관리자가 알려 준 값과 같을 때만 연결하세요.", "尚未保存此服务器的主机密钥。信任前请核对 SHA-256 指纹。", "このサーバーのホスト鍵はまだ保存されていません。信頼する前に SHA-256 フィンガープリントを確認してください。"),
        ["Endpoint"] = ("연결 대상", "连接目标", "接続先"),
        ["SHA-256 fingerprint"] = ("SHA-256 지문", "SHA-256 指纹", "SHA-256 フィンガープリント"),
        ["Trust and connect"] = ("신뢰하고 연결", "信任并连接", "信頼して接続"),
        ["Connection blocked: host key changed"] = ("연결 차단: 서버 키 변경", "连接已阻止：主机密钥已更改", "接続をブロック：ホスト鍵が変更されました"),
        ["The server key changed. Connection blocked. Verify the fingerprints with your administrator."] = ("저장한 키와 달라 연결을 차단했습니다. 서버 관리자에게 아래 두 지문을 확인하세요.", "密钥与保存的不同，已阻止连接。请与管理员核对这两个指纹。", "鍵が一致しないため接続をブロックしました。管理者に両方の指紋を確認してください。"),
        ["Saved SHA-256"] = ("저장된 지문 (SHA-256)", "已保存的 SHA-256", "保存済み SHA-256"),
        ["Received SHA-256"] = ("받은 지문 (SHA-256)", "收到的 SHA-256", "受信した SHA-256"),
        ["Only individual files can be replaced."] = ("교체는 파일마다 따로 확인합니다.", "替换需要逐个文件确认。", "置換はファイルごとに確認します。"),
        ["Server · {0}"] = ("서버 · {0}", "服务器 · {0}", "サーバー · {0}"),
        ["Disconnected"] = ("연결 안 됨", "未连接", "未接続"),
        ["Loading..."] = ("불러오는 중...", "正在加载...", "読み込み中..."),
        ["Connection expired"] = ("연결 끊김", "连接中断", "接続切断"),
        ["Error"] = ("오류", "错误", "エラー"),
        ["Download to local pane {0}"] = ("로컬 영역 {0}에 다운로드", "下载到本地窗格 {0}", "ローカルペイン {0} にダウンロード"),
        ["Copy to {0} · pane {1}"] = ("{0} · 영역 {1}에 복사", "复制到 {0} · 窗格 {1}", "{0} · ペイン {1} にコピー"),
        ["To pane {0}"] = ("영역 {0}에 복사", "复制到窗格 {0}", "ペイン {0} にコピー"),
        ["Download to pane {0}"] = ("로컬 {0}에 다운로드", "下载到本地 {0}", "ローカル {0} に保存"),
        ["The server does not support replacement. The target was not changed."] = ("서버에서 교체를 지원하지 않아 대상 파일을 그대로 두었습니다.", "服务器不支持替换。目标文件未更改。", "サーバーが置換に対応していないため、転送先は変更されていません。"),
        ["Save as {0}"] = ("사본 저장: {0}", "另存为 {0}", "{0} として保存"),
        ["Upload to {0}"] = ("{0}에 업로드", "上传到 {0}", "{0} にアップロード"),
        ["{0}/s · about {1} remaining"] = ("초당 {0} · 약 {1} 남음", "{0}/秒 · 预计剩余 {1}", "{0}/秒 · 残り約 {1}"),
        ["Keep this backup until you have checked the original. It will not be removed automatically."] = ("교체 전에 만든 백업입니다. 대상 파일을 확인한 뒤 정리하세요.", "已在替换前创建备份。请确认目标文件后再清理备份。", "置換前に作成したバックアップです。対象ファイルを確認してから整理してください。"),
        ["{0:N0} bytes"] = ("{0:N0}바이트", "{0:N0} 字节", "{0:N0} バイト"),
        ["{0} seconds"] = ("{0}초", "{0} 秒", "{0} 秒"),
        ["{0} minutes"] = ("{0}분", "{0} 分钟", "{0} 分"),
        ["1 second"] = ("1초", "1 秒", "1 秒"),
        ["1 minute"] = ("1분", "1 分钟", "1 分"),
        ["If your administrator confirms the change, open Edit server and verify the new fingerprint they provide."] = ("관리자가 키 변경을 확인해 준 경우에만\n‘서버 설정’에서 관리자가 준 새 지문을 검증하세요.", "仅当管理员确认密钥变更后，才可打开“服务器设置”并验证管理员提供的新指纹。", "管理者から変更の確認が取れた場合のみ、「サーバー設定」で管理者から受け取った新しい指紋を検証してください。"),
        ["Verify a new fingerprint from the administrator"] = ("관리자가 준 새 지문 검증", "验证管理员提供的新指纹", "管理者から受け取った新しい指紋を検証"),
        ["Verify and save"] = ("검증 후 저장", "验证并保存", "検証して保存"),
        ["Paste the new SHA256: fingerprint supplied by your administrator."] = ("관리자에게 받은 새 지문을 SHA256:부터 붙여 넣으세요.", "请粘贴管理员提供的新指纹（含 SHA256:）。", "管理者から受け取った新しい指紋を SHA256: から貼り付けてください。"),
        ["Remote links are not copied. Select regular files or folders."] = ("원격 링크는 복사하지 않습니다. 일반 파일이나 폴더를 선택하세요.", "不复制远程链接。请选择普通文件或文件夹。", "リモートリンクはコピーされません。通常のファイルまたはフォルダーを選択してください。"),
        ["Not connected to {0}"] = ("{0}에 연결되어 있지 않습니다", "未连接到 {0}", "{0} に接続していません"),
        ["Reconnect"] = ("다시 연결", "重新连接", "再接続"),
        ["Retry"] = ("다시 시도", "重试", "再試行"),
        ["Go up"] = ("상위 폴더", "上一级", "上のフォルダー"),
        ["Connection to {0} expired"] = ("{0} 서버와의 연결이 끊겼습니다", "与 {0} 的连接已中断", "{0} への接続が切れました"),
        ["Check your network and reconnect to return to this folder."] = ("네트워크를 확인하고 다시 연결하면 이 폴더로 돌아옵니다.", "检查网络并重新连接即可返回此文件夹。", "ネットワークを確認して再接続すると、このフォルダーに戻ります。"),
        ["Connect to browse this server folder."] = ("이 서버 폴더를 보려면 서버에 연결하세요.", "请连接到服务器以浏览此文件夹。", "このサーバーフォルダーを表示するには接続してください。"),
        ["Loading {0}..."] = ("{0} 불러오는 중...", "正在加载 {0}...", "{0} を読み込み中..."),
        ["This folder is empty."] = ("이 폴더는 비어 있습니다.", "此文件夹为空。", "このフォルダーは空です。"),
        ["No items match \"{0}\"."] = ("\"{0}\"과(와) 일치하는 항목이 없습니다.", "没有与“{0}”匹配的项目。", "「{0}」に一致する項目はありません。"),
        ["Could not open server folder"] = ("서버 폴더를 열 수 없습니다", "无法打开服务器文件夹", "サーバーフォルダーを開けません"),
        ["Access denied on the server."] = ("서버에서 접근이 거부되었습니다.", "服务器拒绝访问。", "サーバーでアクセスが拒否されました。"),
        ["This server folder does not exist."] = ("이 서버 폴더가 존재하지 않습니다.", "此服务器文件夹不存在。", "このサーバーフォルダーは存在しません。"),
        ["The server did not respond in time."] = ("서버가 제시간에 응답하지 않았습니다.", "服务器响应超时。", "サーバーからの応答がタイムアウトしました。"),
        ["Could not read this folder: {0}"] = ("이 폴더를 읽지 못했습니다: {0}", "无法读取此文件夹：{0}", "このフォルダーを読み取れませんでした: {0}"),
        ["Link"] = ("링크", "链接", "リンク"),
        ["Remote link (not copied)"] = ("원격 링크 (복사 안 함)", "远程链接（不复制）", "リモートリンク（コピー対象外）"),
        ["Remote files"] = ("원격 파일 목록", "远程文件列表", "リモートファイル一覧"),
        ["Server status"] = ("서버 상태", "服务器状态", "サーバーステータス"),
        ["Connection state: {0}"] = ("연결 상태: {0}", "连接状态：{0}", "接続状態: {0}"),
        ["Remote server browser: {0}"] = ("원격 서버 탐색기: {0}", "远程服务器浏览器：{0}", "リモートサーバーブラウザー: {0}"),
        ["Save and connect"] = ("저장 후 연결", "保存并连接", "保存して接続"),
        ["Copy between servers"] = ("서버 간 복사", "服务器间复制", "サーバー間でコピー"),
        ["From"] = ("원본", "来源", "コピー元"),
        ["To"] = ("대상", "目标", "コピー先"),
        ["Items"] = ("수량", "数量", "項目数"),
        ["Keep both"] = ("둘 다 유지", "两者都保留", "両方を保持"),
        ["Skip this item"] = ("건너뛰기", "跳过此项", "スキップ"),
        ["{0} already exists. Keep both to save the incoming item as {1}."] = ("같은 이름의 항목이 있습니다: {0}\n‘둘 다 유지’를 선택하면 새 이름으로 저장합니다: {1}", "目标中已有“{0}”。选择两者都保留将另存为“{1}”。", "「{0}」は既にあります。両方を保持すると「{1}」として保存します。"),
        ["Transferred {0} · Skipped {1}"] = ("전송 완료 {0}개 · 건너뜀 {1}개", "已传输 {0} 项 · 已跳过 {1} 项", "転送済み {0} 件 · スキップ {1} 件"),
        ["Newer"] = ("더 최근", "较新", "新しい方"),
        ["1 item"] = ("항목 1개", "1 个项目", "1 項目"),
        ["Originals are kept. You will be asked before any replacement."] = ("원본은 그대로 남습니다. 같은 이름의 파일은 확인 없이 교체하지 않습니다.", "保留源文件。替换同名文件前会提示确认。", "元のファイルはそのまま残ります。同名のファイルを確認なしで置き換えることはありません。"),
        ["Back up and replace"] = ("백업 후 교체", "备份并替换", "バックアップ後に置換"),
        ["Backup: {0}"] = ("백업: {0}", "备份：{0}", "バックアップ: {0}"),
        ["The source was not changed. Check the target and backup before retrying the replacement."] = ("교체를 확인하지 못했습니다. 원본은 그대로입니다. 다시 시도하기 전에 대상 파일과 백업을 확인하세요.", "无法确认替换。源文件未改动。请先检查目标文件和备份再重试。", "置換を確認できませんでした。転送元は変更されていません。再試行前に対象とバックアップを確認してください。"),
        ["Apply Keep both or Skip to remaining file conflicts"] = ("남은 중복 파일에도 ‘둘 다 유지’ 또는 ‘건너뛰기’ 적용", "将“两者都保留”或“跳过”应用于其余重名文件", "残りの同名ファイルにも「両方保持」か「スキップ」を適用"),
        ["Limit reached. Narrow search folders (Ctrl+K)."] = ("한도 도달 · 검색 폴더를 좁혀 주세요(Ctrl+K).", "已达上限，请缩小搜索范围 (Ctrl+K)。", "上限に達しました。検索フォルダーを絞ってください (Ctrl+K)。"),
        ["Check search folders in server settings (Ctrl+K)."] = ("서버 설정(Ctrl+K)에서 검색 폴더를 확인하세요.", "请在服务器设置中检查搜索文件夹 (Ctrl+K)。", "サーバー設定で検索フォルダーを確認してください (Ctrl+K)。"),
        ["Indexing · {0:N0} items"] = ("색인 중 · {0:N0}개 확인", "正在建立索引 · 已检查 {0:N0} 项", "索引作成中 · {0:N0} 件を確認済み"),
        ["{0:N0} unreadable"] = ("{0:N0}개 읽기 실패", "{0:N0} 项无法读取", "{0:N0} 件を読み取れません"),
        ["Include current folder in search"] = ("현재 폴더를 검색에 추가", "将当前文件夹加入搜索范围", "現在のフォルダーを検索に追加"),
        ["Include entire server in search"] = ("서버 전체를 검색에 추가", "将整个服务器加入搜索范围", "サーバー全体を検索に追加"),
        ["Index names and paths on this PC: {0}"] = ("이 PC에 이름과 경로를 색인합니다: {0}", "在此电脑上索引名称和路径：{0}", "この PC に名前とパスを保存します: {0}"),
        ["Cancel transfer"] = ("전송 취소", "取消传输", "転送を中止"),
        ["The file changed. Check both files again."] = ("파일이 변경되었습니다. 두 파일을 다시 확인하세요.", "文件已更改。请重新检查两个文件。", "ファイルが変更されました。両方のファイルを確認してください。"),
        ["Incoming: {0}\nExisting: {1}\n\nBack up and replace: save the old file as {2}.\nKeep both: save the new file as {3}."] = ("원본 파일   {0}\n기존 파일   {1}\n\n백업 후 교체: 기존 파일 백업 이름은 {2}입니다.\n둘 다 유지: 새 사본의 이름은 {3}입니다.", "传入：{0}\n已有：{1}\n备份并替换：将旧文件备份为 {2}。\n两者都保留：将新文件另存为 {3}。", "転送元：{0}\n既存：{1}\nバックアップ後に置換：元のファイルを {2} として保存。\n両方を保持：新しいファイルを {3} として保存。"),
        ["Download to local · {0}"] = ("로컬 · {0}에 다운로드", "下载到本地 · {0}", "ローカル · {0} にダウンロード"),
        ["Partial index · {0:N0} items"] = ("일부만 색인 · {0:N0}개", "部分索引 · {0:N0} 项", "一部のみ索引 · {0:N0} 件"),
        ["Preparing transfer..."] = ("전송 준비 중...", "正在准备传输...", "転送を準備しています..."),
        ["Checking files and folders..."] = ("파일과 폴더 확인 중...", "正在检查文件和文件夹...", "ファイルとフォルダーを確認しています..."),
        ["Transfer progress"] = ("전송 진행률", "传输进度", "転送の進行状況"),
        ["{0} / {1} ({2}%)"] = ("{0} / {1} ({2}%)", "{0} / {1} ({2}%)", "{0} / {1} ({2}%)"),
        ["{0} of {1} items"] = ("{1}개 중 {0}개 완료", "已完成 {0} / {1} 个项目", "{1} 個中 {0} 個完了"),
        ["Cancelling and cleaning up..."] = ("취소하고 정리하는 중...", "正在取消并清理...", "キャンセルして整理しています..."),
        ["Transfer cancelled."] = ("전송을 취소했습니다.", "已取消传输。", "転送をキャンセルしました。"),
        ["Transfer failed"] = ("전송 실패", "传输失败", "転送に失敗しました"),
        ["The server connection was closed."] = ("서버 연결이 끊어졌습니다.", "服务器连接已断开。", "サーバーとの接続が切断されました。"),
        ["{0} of {1} items were already copied. Original files were not changed."] = ("{1}개 중 {0}개 항목은 이미 복사되었습니다. 원본 파일은 변경되지 않았습니다.", "{1} 个项目中已有 {0} 个复制完成。原始文件未被更改。", "{1} 個中 {0} 個の項目は既にコピーされました。元のファイルは変更されていません。"),
        ["A destination folder was created before the transfer stopped. Original files were not changed."] = ("전송이 중단되기 전에 대상 폴더가 생성되었습니다. 원본 파일은 변경되지 않았습니다.", "传输停止前已在目标位置创建了文件夹。原始文件未被更改。", "転送が停止する前にコピー先のフォルダーが作成されました。元のファイルは変更されていません。"),
        ["Server"] = ("서버", "服务器", "サーバー"),
        ["Local"] = ("로컬", "本地", "ローカル"),
        ["Home folder (default)"] = ("홈 폴더 (기본값)", "主目录（默认）", "ホームフォルダー（既定）"),
        ["Enter an alias, host and username to connect."] = ("연결하려면 별칭, 서버 주소, 사용자 이름을 입력하세요.", "请输入别名、主机地址和用户名以连接。", "別名、ホスト、ユーザー名を入力して接続します。"),
        ["Example: {0}"] = ("예: {0}", "示例：{0}", "例：{0}"),
        ["Create"] = ("만들기", "创建", "作成"),
        ["Rename folder"] = ("폴더 이름 바꾸기", "重命名文件夹", "フォルダーの名前を変更"),
        ["Rename file"] = ("파일 이름 바꾸기", "重命名文件", "ファイルの名前を変更"),
        ["Folder name"] = ("폴더 이름", "文件夹名称", "フォルダー名"),
        ["Enter a folder name."] = ("폴더 이름을 입력하세요.", "请输入文件夹名称。", "フォルダー名を入力してください。"),
        ["Enter a name."] = ("이름을 입력하세요.", "请输入名称。", "名前を入力してください。"),
        ["Enter a different name."] = ("현재와 다른 이름을 입력하세요.", "请输入不同的名称。", "現在とは異なる名前を入力してください。"),
        ["Names cannot be '.' or '..', or contain '/' or control characters."] = ("이름은 '.'이나 '..'일 수 없으며 '/'나 제어 문자를 넣을 수 없습니다.", "名称不能为“.”或“..”，且不能包含“/”或控制字符。", "名前に「.」や「..」は指定できず、「/」や制御文字は使えません。"),
        ["'{0}' is reserved for Folder Splitter's server trash."] = ("'{0}'은(는) Folder Splitter 서버 휴지통용으로 예약된 이름입니다.", "“{0}”已保留用于 Folder Splitter 服务器回收站。", "「{0}」は Folder Splitter のサーバーごみ箱用に予約されています。"),
        ["Move to trash"] = ("휴지통으로 이동", "移至回收站", "ごみ箱へ移動"),
        ["Delete permanently"] = ("영구 삭제", "永久删除", "完全に削除"),
        ["Move this item to server trash?"] = ("이 항목을 서버 휴지통으로 옮길까요?", "要将此项目移至服务器回收站吗？", "この項目をサーバーのごみ箱へ移動しますか？"),
        ["Move {0} items to server trash?"] = ("항목 {0}개를 서버 휴지통으로 옮길까요?", "要将这 {0} 个项目移至服务器回收站吗？", "{0} 個の項目をサーバーのごみ箱へ移動しますか？"),
        ["Moves into a .foldersplitter-trash folder in this directory. Press Ctrl+Z from this folder to restore."] = ("이 폴더에서 Ctrl+Z를 누르면 다시 가져올 수 있습니다. 휴지통은 서버 저장 공간을 사용합니다.", "将移至此目录下的 .foldersplitter-trash 文件夹中。在此文件夹中按 Ctrl+Z 可恢复。", "このフォルダー内の .foldersplitter-trash に移動します。このフォルダーで Ctrl+Z を押すと元に戻せます。"),
        ["Delete this item permanently?"] = ("이 항목을 영구적으로 삭제할까요?", "要永久删除此项目吗？", "この項目を完全に削除しますか？"),
        ["Delete {0} items permanently?"] = ("항목 {0}개를 영구적으로 삭제할까요?", "要永久删除这 {0} 个项目吗？", "{0} 個の項目を完全に削除しますか？"),
        ["This cannot be undone. This item and all of its contents will be deleted immediately."] = ("하위 항목까지 모두 삭제됩니다. 되돌릴 수 없습니다.", "此操作无法撤销。此项目及其全部内容将被立即删除。", "この操作は元に戻せません。この項目と中のすべての内容が直ちに削除されます。"),
        ["This cannot be undone. Selected items and all of their contents will be deleted immediately."] = ("선택한 항목과 그 안의 파일이 모두 삭제됩니다. 되돌릴 수 없습니다.", "此操作无法撤销。所选项目及其全部内容将被立即删除。", "この操作は元に戻せません。選択した項目と中のすべての内容が直ちに削除されます。"),
        ["{0} items (includes folders)"] = ("항목 {0}개 (폴더 포함)", "{0} 个项目（包含文件夹）", "{0} 項目（フォルダーを含む）"),
        ["And {0} more"] = ("외 {0}개 더", "其余 {0} 个项目", "ほか {0} 件"),
        ["SFTP servers"] = ("서버 연결 및 관리", "连接和管理服务器", "サーバーに接続・管理"),
        ["+  Connect to server..."] = ("+  서버에 연결...", "+  连接服务器...", "+  サーバーに接続..."),
        ["Servers   ···"] = ("서버   ···", "服务器   ···", "サーバー   ···"),
        ["Add server..."] = ("서버 추가...", "添加服务器...", "サーバーを追加..."),
        ["Edit server..."] = ("서버 설정...", "服务器设置...", "サーバー設定..."),
        ["Remove server..."] = ("서버 목록에서 삭제...", "从列表移除服务器...", "サーバーをリストから削除..."),
        ["Remove {0}, its saved sign-in and its local search index? Server files will not change."] = ("목록에서 {0}을(를) 지우고 저장한 로그인 정보와 이 PC의 검색 색인을 삭제할까요? 서버 파일은 그대로 남습니다.", "移除 {0} 并删除已保存的登录信息和本地搜索索引？服务器文件不会更改。", "{0} と保存したログイン情報、ローカルの検索インデックスを削除しますか？サーバー上のファイルは変更されません。"),
        ["Connecting..."] = ("연결 중...", "连接中...", "接続中..."),
        ["Connected"] = ("연결됨", "已连接", "接続済み"),
        ["Not connected"] = ("연결 안 됨", "未连接", "未接続"),
        ["Connect in new tab"] = ("새 탭에서 연결", "在新标签页连接", "新しいタブで接続"),
        ["Disconnect server"] = ("서버 연결 해제", "断开服务器连接", "サーバーの接続を解除"),
        ["Connect to {0} first."] = ("먼저 {0} 서버에 연결하세요.", "请先连接 {0}。", "先に {0} に接続してください。"),
        ["Could not connect to {0}.\n{1}"] = ("{0} 서버에 연결할 수 없습니다.\n{1}", "无法连接到 {0}。\n{1}", "{0} に接続できません。\n{1}"),
        ["Upload"] = ("업로드", "上传", "アップロード"),
        ["Upload files..."] = ("파일 업로드...", "上传文件...", "ファイルをアップロード..."),
        ["Upload a folder..."] = ("폴더 업로드...", "上传文件夹...", "フォルダーをアップロード..."),
        ["Download to a local folder..."] = ("로컬 폴더에 다운로드...", "下载到本地文件夹...", "ローカルフォルダーにダウンロード..."),
        ["Download to local"] = ("로컬에 다운로드", "下载到本地", "ローカルにダウンロード"),
        ["Copy to {0}"] = ("{0}에 복사", "复制到 {0}", "{0} にコピー"),
        ["Uploaded to {0}"] = ("{0}에 업로드 완료", "已上传到 {0}", "{0} にアップロード完了"),
        ["Downloaded from {0}"] = ("{0}에서 다운로드 완료", "已从 {0} 下载", "{0} からダウンロード完了"),
        ["Copied to {0}"] = ("{0}에 복사 완료", "已复制到 {0}", "{0} にコピー完了"),
        ["Open locally with Auto Save"] = ("로컬 앱으로 열기 · 자동 저장", "在本地应用中打开并自动保存", "ローカルアプリで開いて自動保存"),
        ["Edit as text here"] = ("내장 편집기로 열기", "在内置编辑器中打开", "内蔵エディターで開く"),
        ["Server Auto Save"] = ("서버 자동 저장", "服务器自动保存", "サーバーに自動保存"),
        ["Open working folder"] = ("작업 폴더 열기", "打开工作文件夹", "作業フォルダーを開く"),
        ["Finish editing"] = ("편집 마치기", "结束编辑", "編集を終了"),
        ["Keep copy and stop"] = ("사본 유지 후 중지", "保留副本并停止", "コピーを残して停止"),
        ["Stop Auto Save and keep the local file?"] = ("로컬 파일을 남기고 자동 저장을 멈출까요?", "停止自动保存并保留本地文件？", "ローカルファイルを残して自動保存を停止しますか？"),
        ["Changes will stay on this PC. They won’t be sent to the server."] = ("수정본은 이 PC에 남고 서버로 전송되지 않습니다.", "更改将保留在本机，不再发送到服务器。", "変更はこの PC に残り、サーバーには送信されません。"),
        ["Save with Ctrl+S in the local app. Close the file there before finishing."] = ("로컬 앱에서 Ctrl+S로 저장하세요. 편집을 마칠 때는 먼저 앱에서 파일을 닫으세요.", "请在本地应用中按 Ctrl+S 保存。结束编辑前请先在应用中关闭文件。", "アプリで Ctrl+S を押して保存します。終了前にアプリでファイルを閉じてください。"),
        ["Reconnect to send your edits after checking the server original."] = ("다시 연결하면 서버 원본이 그대로인지 확인한 뒤 수정본을 보냅니다.", "重新连接后会先检查服务器原件，再发送修改。", "再接続するとサーバーの原本を確認してから変更を送信します。"),
        ["Only save an empty file if you meant to erase all content."] = ("내용을 모두 지우려는 경우에만 빈 파일로 저장하세요.", "仅在确定要清空内容时才保存空文件。", "内容をすべて削除する場合だけ空のファイルを保存してください。"),
        ["Downloading from server · {0}%"] = ("서버에서 다운로드 중 · {0}%", "正在从服务器下载 · {0}%", "サーバーからダウンロード中 · {0}%"),
        ["Verifying upload and original · {0}%"] = ("업로드한 파일과 서버 원본 확인 중 · {0}%", "正在核对上传文件与服务器原件 · {0}%", "アップロードとサーバーの原本を確認中 · {0}%"),
        ["Save cancelled. Your changes are in the working folder."] = ("저장을 취소했습니다. 수정본은 작업 폴더에 있습니다.", "已取消保存。修改保留在工作文件夹中。", "保存をキャンセルしました。変更は作業フォルダーに残っています。"),
        ["Choose Retry to resume Auto Save."] = ("자동 저장을 다시 시작하려면 다시 시도를 누르세요.", "选择重试以恢复自动保存。", "再試行を選ぶと自動保存を再開します。"),
        ["Check the connection, free disk space and write permissions, then try again."] = ("서버 연결, 디스크 여유 공간, 쓰기 권한을 확인하고 다시 시도하세요.", "请检查连接、磁盘空间和写入权限，然后重试。", "接続、ディスクの空き容量、書き込み権限を確認してから再試行してください。"),
        ["The built-in editor supports text up to 4 MB. Double-click to open this file in a local app."] = ("내장 편집기는 4MB 이하의 텍스트를 지원합니다. 이 파일은 두 번 클릭해 로컬 앱에서 여세요.", "内置编辑器仅支持最大 4 MB 的文本。双击可在本地应用中打开此文件。", "内蔵エディターは 4 MB 以下のテキストに対応しています。ダブルクリックでローカルアプリを開いてください。"),
        ["Download this file to open it locally. This format cannot be opened automatically."] = ("자동으로 열 수 없는 형식입니다. 다운로드한 뒤 로컬에서 여세요.", "此格式无法自动打开。请下载后在本地打开。", "この形式は自動で開けません。ダウンロードしてローカルで開いてください。"),
        ["Could not download the file. Check the connection, permissions and free disk space."] = ("파일을 다운로드하지 못했습니다. 서버 연결, 권한, 디스크 여유 공간을 확인하세요.", "无法下载文件。请检查连接、权限和磁盘空间。", "ダウンロードできません。接続、権限、空き容量を確認してください。"),
        ["Auto Save is on"] = ("자동 저장 켜짐", "自动保存已开启", "自動保存オン"),
        ["Checking local changes…"] = ("로컬 변경 내용 확인 중…", "正在检查本地更改…", "ローカルの変更を確認中…"),
        ["The file is busy. Auto Save will resume when it is available."] = ("파일이 잠겨 있습니다. 잠금이 풀리면 자동으로 저장합니다.", "文件正忙，解锁后将自动保存。", "ファイルが使用中です。ロックが解除されると自動保存します。"),
        ["Uploading to server · {0}%"] = ("서버에 업로드 중 · {0}%", "正在上传至服务器 · {0}%", "サーバーにアップロード中 · {0}%"),
        ["The local file is empty. Auto Save paused."] = ("로컬 파일이 비어 있어 자동 저장을 멈췄습니다.", "本地文件为空，自动保存已暂停。", "ローカルファイルが空のため自動保存を停止しました。"),
        ["Save empty file"] = ("빈 파일로 저장", "保存空文件", "空のファイルを保存"),
        ["Disconnected. Your changes are in the working folder."] = ("연결이 끊겼습니다. 수정본은 작업 폴더에 있습니다.", "连接已断开。更改已保留在工作文件夹中。", "接続が切れました。変更内容は作業フォルダーにあります。"),
        ["Upload failed. The working copy is safe."] = ("업로드하지 못했습니다. 로컬 수정본은 그대로입니다.", "上传失败，工作副本已保留。", "アップロードできません。作業用コピーは残っています。"),
        ["The server original changed. Auto Save stopped."] = ("서버 원본이 바뀌어 자동 저장을 멈췄습니다.", "服务器原件已更改，自动保存已停止。", "サーバーの原本が変わったため自動保存を停止しました。"),
        ["Compare the local copy with the server file before uploading it manually."] = ("작업 폴더의 수정본과 서버 파일을 비교한 뒤 필요하면 직접 업로드하세요.", "请先比较工作副本和服务器文件，再手动上传。", "作業用コピーとサーバーのファイルを比較してから、必要に応じて手動でアップロードしてください。"),
        ["No app opened. Edit the file in the working folder to sync changes."] = ("앱을 열지 못했습니다. 작업 폴더에서 이 파일을 열고 저장해도 서버에 반영됩니다.", "无法启动应用。可在工作文件夹中打开并保存此文件来同步。", "アプリを起動できません。作業フォルダーでこのファイルを開いて保存すると同期されます。"),
        ["Finish editing before closing Folder Splitter."] = ("Folder Splitter를 종료하려면 먼저 편집을 마치세요.", "请先结束编辑，再退出 Folder Splitter。", "Folder Splitter を閉じる前に編集を終了してください。"),
        ["Working copy: {0}"] = ("작업 사본: {0}", "工作副本：{0}", "作業用コピー：{0}"),
        ["Opening local app…"] = ("로컬 앱 여는 중…", "正在打开本地应用…", "ローカルアプリを起動中…"),
        ["Reconnecting…"] = ("다시 연결 중…", "正在重新连接…", "再接続中…"),
        ["Show hidden server items"] = ("서버 숨김 항목 표시", "显示服务器隐藏项目", "サーバーの隠し項目を表示"),
        ["Only hidden items. Press Ctrl+Shift+. to show them."] = ("숨김 항목만 있습니다. Ctrl+Shift+. 키로 표시하세요.", "只有隐藏项目。按 Ctrl+Shift+. 显示。", "隠し項目のみです。Ctrl+Shift+. で表示します。"),
        ["Save to server"] = ("서버에 저장", "保存到服务器", "サーバーに保存"),
        ["Save a local copy…"] = ("로컬에 사본 저장…", "保存本地副本…", "ローカルにコピーを保存…"),
        ["Server file"] = ("서버 파일", "服务器文件", "サーバーファイル"),
        ["Unsaved changes"] = ("저장하지 않은 변경 사항", "有未保存的更改", "未保存の変更があります"),
        ["Saving to server…"] = ("서버에 저장 중…", "正在保存到服务器…", "サーバーに保存中…"),
        ["Saved to {0} at {1}"] = ("{0}에 저장됨 · {1}", "已保存到 {0} · {1}", "{0} に保存済み · {1}"),
        ["No changes to save."] = ("저장할 변경 사항이 없습니다.", "没有需要保存的更改。", "保存する変更はありません。"),
        ["The server file changed or was removed. Your edits are here. Save a local copy before reopening."] = ("서버 원본이 바뀌었거나 삭제됐습니다. 로컬에 사본을 저장하세요.", "服务器文件已更改或删除。请先保存本地副本，再重新打开。", "サーバーのファイルが変更または削除されました。ローカルにコピーを保存してから開き直してください。"),
        ["Could not save to the server. Retry or save a local copy."] = ("서버에 저장하지 못했습니다. 다시 시도하거나 로컬에 사본을 저장하세요.", "无法保存到服务器。请重试或保存本地副本。", "サーバーに保存できません。再試行するかローカルにコピーを保存してください。"),
        ["Could not open the file. Check the server connection and read permissions."] = ("파일을 열 수 없습니다. 서버 연결과 읽기 권한을 확인하세요.", "无法打开文件。请检查服务器连接和读取权限。", "ファイルを開けません。サーバー接続と読み取り権限を確認してください。"),
        ["Disconnected. Save a local copy before closing."] = ("연결이 끊겼습니다. 닫기 전에 로컬에 사본을 저장하세요.", "连接已断开。关闭前请保存本地副本。", "接続が切れました。閉じる前にローカルにコピーを保存してください。"),
        ["Close without saving to the server?"] = ("서버에 저장하지 않고 닫을까요?", "不保存到服务器就关闭吗？", "サーバーに保存せずに閉じますか？"),
        ["Discard changes"] = ("변경 사항 버리기", "放弃更改", "変更を破棄"),
        ["Local copy saved. The server file is unchanged."] = ("로컬에만 사본을 저장했습니다. 서버 원본은 그대로입니다.", "已保存本地副本。服务器文件未更改。", "ローカルにコピーを保存しました。サーバーのファイルは変更されていません。"),
        ["This format cannot be edited here. Save a local copy to open it safely."] = ("이 형식은 여기서 편집할 수 없습니다. 로컬에 사본을 저장해서 여세요.", "此格式无法在此编辑。请保存本地副本后再打开。", "この形式はここでは編集できません。ローカルにコピーを保存して開いてください。"),
        ["Local copy could not be saved. Choose another location."] = ("로컬 사본을 저장할 수 없습니다. 다른 위치를 선택하세요.", "无法保存本地副本。请选择其他位置。", "ローカルに保存できません。別の場所を選んでください。"),
        ["Saved changes are too large for direct editing. Save a local copy."] = ("편집한 내용이 너무 큽니다. 로컬에 사본을 저장하세요.", "编辑内容过大。请保存本地副本。", "編集内容が大きすぎます。ローカルにコピーを保存してください。"),
        ["The item is hidden. Press Ctrl+Shift+. to show it."] = ("숨김 항목입니다. Ctrl+Shift+. 키로 표시하세요.", "该项目已隐藏。按 Ctrl+Shift+. 显示。", "隠し項目です。Ctrl+Shift+. で表示します。"),
        ["Server file actions"] = ("서버 파일 작업", "服务器文件操作", "サーバーのファイル操作"),
        ["Server trash"] = ("서버 휴지통", "服务器回收站", "サーバーのごみ箱"),
        ["Restore batch"] = ("묶음 복원", "整批还原", "まとめて復元"),
        ["Back to trash"] = ("휴지통으로", "返回回收站", "ごみ箱に戻る"),
        ["Copy path"] = ("경로 복사", "复制路径", "パスのコピー"),
        ["Refresh"] = ("새로 고침", "刷新", "最新の情報に更新"),
        ["Move to server trash"] = ("서버 휴지통으로 이동", "移到服务器回收站", "サーバーのごみ箱に移動"),
        ["Delete permanently..."] = ("영구 삭제...", "永久删除...", "完全に削除..."),
        ["Restore to original folder"] = ("묶음 전체를 원래 폴더로 복원", "整批还原到原文件夹", "まとめて元のフォルダーに戻す"),
        ["Undo deletion"] = ("삭제 취소", "撤销删除", "削除を元に戻す"),
        ["Open this folder's trash"] = ("이 폴더의 휴지통 열기", "打开此文件夹的回收站", "このフォルダーのごみ箱を開く"),
        ["Cannot copy into the server trash."] = ("서버 휴지통에는 붙여넣을 수 없습니다.", "不能复制到服务器回收站。", "サーバーのごみ箱にはコピーできません。"),
        ["Cut and paste only within one server. Use Copy for other destinations."] = ("같은 서버 안에서만 이동할 수 있습니다. 다른 서버나 로컬로 보낼 때는 복사를 사용하세요.", "仅可在同一服务器内移动。其他位置请使用复制。", "移動できるのは同じサーバー内だけです。別の場所にはコピーしてください。"),
        ["Server operation in progress. Press Esc to cancel."] = ("서버에서 작업 중 · Esc로 취소", "正在服务器上操作 · 按 Esc 取消", "サーバーで処理中 · Esc でキャンセル"),
        ["Choose a deletion in the trash to restore it, or use Shift+Delete to delete permanently."] = ("휴지통에서 삭제한 묶음을 선택해 복원하세요. 영구 삭제는 Shift+Delete입니다.", "在回收站中选择要还原的批次。按 Shift+Delete 永久删除。", "ごみ箱で元に戻す項目を選択してください。完全に削除するには Shift+Delete を押します。"),
        ["No deletion to undo in this folder."] = ("이 폴더에서 취소할 삭제가 없습니다. 이전 삭제 내역은 이 폴더의 휴지통에서 확인하세요.", "此文件夹没有可撤销的删除操作。请查看此文件夹的回收站。", "元に戻せる削除はありません。このフォルダーのごみ箱を確認してください。"),
        ["Select regular files or folders, not links."] = ("링크를 제외한 일반 파일이나 폴더를 선택하세요.", "请选择普通文件或文件夹，不要选择链接。", "リンクではなく通常のファイルやフォルダーを選択してください。"),
        ["Cut {0} items. Paste in another folder on this server."] = ("{0}개 잘라냄 · 같은 서버의 다른 폴더에 붙여넣으세요.", "已剪切 {0} 项。请粘贴到此服务器的其他文件夹。", "{0} 項目を切り取りました。同じサーバーの別のフォルダーに貼り付けてください。"),
        ["Copied {0} items. Paste in Folder Splitter."] = ("{0}개 복사함 · Folder Splitter에서 붙여넣으세요.", "已复制 {0} 项。请在 Folder Splitter 内粘贴。", "{0} 項目をコピーしました。Folder Splitter 内に貼り付けてください。"),
        ["Select one item to rename."] = ("이름을 바꿀 항목 하나만 선택하세요.", "请选择一个要重命名的项目。", "名前を変更する項目を一つ選んでください。"),
        ["Choose another folder on this server."] = ("같은 서버에서 다른 폴더를 선택하세요.", "请选择此服务器的其他文件夹。", "同じサーバー内の別のフォルダーを選択してください。"),
        ["The selection changed. Refresh and select again."] = ("선택한 항목이 변경되었습니다. 새로 고친 후 다시 선택하세요.", "所选项目已更改。请刷新后重新选择。", "選択した項目が変更されました。更新して選び直してください。"),
        ["Choose a destination outside the selected folder."] = ("선택한 폴더와 그 하위 폴더로는 이동할 수 없습니다.", "请选择所选文件夹以外的目标位置。", "選択したフォルダーの外に移動してください。"),
        ["The selection is too large or deeply nested."] = ("항목이 너무 많거나 하위 폴더가 너무 깊습니다.", "项目太多或文件夹层级过深。", "項目が多すぎるか、フォルダーの階層が深すぎます。"),
        ["Protected folder, link or unsupported file type."] = ("보호된 폴더, 링크 또는 지원하지 않는 파일은 변경할 수 없습니다.", "无法更改受保护的文件夹、链接或不支持的文件。", "保護されたフォルダー、リンク、非対応ファイルは変更できません。"),
        ["Server operation cancelled."] = ("서버 작업을 취소했습니다.", "已取消服务器操作。", "サーバーでの操作をキャンセルしました。"),
        ["Server operation failed. Check your connection and folder permissions."] = ("서버에서 작업을 마치지 못했습니다. 연결과 폴더 권한을 확인하세요.", "服务器操作失败。请检查连接和文件夹权限。", "サーバーでの操作に失敗しました。接続とフォルダーの権限を確認してください。"),
        ["Some changes may be complete. Check the folder and its trash before retrying."] = ("일부 항목은 이미 처리됐을 수 있습니다. 다시 시도하기 전에 원래 폴더와 휴지통을 확인하세요.", "部分操作可能已完成。重试前请检查原文件夹与回收站。", "一部の操作が完了している可能性があります。再試行の前に元のフォルダーとごみ箱を確認してください。"),
        ["Moved to server trash. Ctrl+Z to restore."] = ("서버 휴지통으로 이동함 · Ctrl+Z로 복원", "已移到服务器回收站 · Ctrl+Z 还原", "サーバーのごみ箱に移動しました · Ctrl+Z で元に戻す"),
        ["Permanently deleted on the server."] = ("서버에서 영구 삭제했습니다.", "已从服务器永久删除。", "サーバーから完全に削除しました。"),
        ["Renamed on the server."] = ("서버에서 이름을 변경했습니다.", "已在服务器上重命名。", "サーバーで名前を変更しました。"),
        ["Folder created on the server."] = ("서버에 폴더를 만들었습니다.", "已在服务器上创建文件夹。", "サーバーにフォルダーを作成しました。"),
        ["Moved on the server."] = ("서버에서 이동을 마쳤습니다.", "已在服务器上移动。", "サーバー内で移動しました。"),
        ["Restored to the original folder."] = ("원래 폴더로 복원했습니다.", "已还原到原文件夹。", "元のフォルダーに戻しました。"),
        ["Right-click the server tab to pin it."] = ("서버 탭을 마우스 오른쪽 버튼으로 클릭해 고정하세요.", "右键单击服务器标签页即可固定。", "サーバータブを右クリックして固定してください。"),
        ["Search: {0} · {1:N0} indexed"] = ("검색 {0} · {1:N0}개 색인", "搜索范围 {0} · 已索引 {1:N0} 项", "検索範囲 {0} · {1:N0} 件を索引済み"),
        ["Outside search scope: {0}"] = ("검색 범위 밖 · {0}만 검색", "超出范围 · 仅搜索 {0}", "範囲外 · {0} のみ検索"),
        ["Refresh search index"] = ("검색 색인 새로 고침", "刷新搜索索引", "検索インデックスを更新"),
        ["Search on {0}"] = ("{0}에서 검색", "搜索 {0}", "{0} で検索"),
        ["Enable file search for {0} in server settings."] = ("{0} 서버 설정에서 파일 검색을 켜세요.", "请在 {0} 的服务器设置中开启文件搜索。", "{0} のサーバー設定でファイル検索を有効にしてください。"),
        ["Type a file or folder name after the colon."] = ("콜론 뒤에 파일이나 폴더 이름을 입력하세요.", "请在冒号后输入文件或文件夹名。", "コロンの後にファイル名かフォルダー名を入力してください。"),
        ["No matches on {0}."] = ("{0}에 일치하는 항목이 없습니다.", "{0} 上没有匹配项。", "{0} に一致する項目がありません。"),
        ["Add {0} tabs to new group"] = ("탭 {0}개를 새 그룹에 추가", "将 {0} 个标签页添加到新组", "{0} 個のタブを新しいグループに追加"),
        ["Add tabs to group"] = ("선택한 탭을 그룹에 추가", "将标签页添加到组", "タブをグループに追加"),
        ["Add to group"] = ("그룹에 추가", "添加到组", "グループに追加"),
        ["Add to '{0}' group"] = ("'{0}' 그룹에 추가", "添加到“{0}”组", "「{0}」グループに追加"),
        ["Open in new tabs"] = ("새 탭으로 열기", "在新标签页中打开", "新しいタブで開く"),
        ["Could not drag all selected files and folders. Nothing was moved. Select them again."] = ("선택한 파일과 폴더를 모두 끌 수 없습니다. 항목은 이동되지 않았습니다. 다시 선택하세요.", "无法拖动全部选中的文件和文件夹。未移动任何项目。请重新选择。", "選択したファイルとフォルダーをすべてドラッグできませんでした。項目は移動されていません。選択し直してください。"),
        ["Move tabs to pane"] = ("선택한 탭을 다른 영역으로 이동", "将标签页移至窗格", "タブを別のペインに移動"),
        ["Move tabs to new window"] = ("선택한 탭을 새 창으로 이동", "将标签页移至新窗口", "タブを新しいウィンドウに移動"),
        ["Close {0} tabs"] = ("탭 {0}개 닫기", "关闭 {0} 个标签页", "{0} 個のタブを閉じる"),
        ["Reorder tabs"] = ("선택한 탭 순서 변경", "调整标签页顺序", "タブを並べ替え"),
        ["Move to window"] = ("다른 창으로 이동", "移至窗口", "ウィンドウに移動"),
        ["Tabs moved to a new window."] = ("선택한 탭을 새 창으로 이동했습니다.", "已将标签页移至新窗口。", "タブを新しいウィンドウに移動しました。"),
        ["Move {0} tabs to pane {1}"] = ("탭 {0}개를 영역 {1}(으)로 이동", "将 {0} 个标签页移至窗格 {1}", "{0} 個のタブをペイン {1} に移動"),
        ["Destination cannot hold these tabs.\nClose tabs first."] = ("대상 영역에 선택한 탭을 넣을 공간이 없습니다.\n먼저 탭을 닫으세요.", "目标窗格无法容纳这些标签页。\n请先关闭一些标签页。", "移動先のペインにこれらのタブを追加できません。\n先にタブを閉じてください。"),
        ["Maximum 4 panes.\nDrop in a pane's center to move the tabs instead."] = ("영역은 최대 4개입니다.\n영역 가운데에 놓으면 선택한 탭을 이동합니다.", "最多 4 个窗格。\n请放在窗格中央以移动标签页。", "ペインは最大 4 つです。\nペインの中央にドロップするとタブを移動します。"),
        ["Save group"] = ("그룹 저장", "保存组", "グループを保存"),
        ["Saved groups"] = ("저장한 그룹", "已保存的组", "保存したグループ"),
        ["Collapse / expand saved groups"] = ("저장한 그룹 접기 / 펼치기", "折叠 / 展开已保存的组", "保存したグループを折りたたむ / 展開"),
        ["{0} ({1} tabs)"] = ("{0} (탭 {1}개)", "{0}（{1} 个标签页）", "{0}（タブ {1} 個）"),
        ["Open"] = ("열기", "打开", "開く"),
        ["Open in new window"] = ("새 창에서 열기", "在新窗口中打开", "新しいウィンドウで開く"),
        ["Rename saved group"] = ("저장한 그룹 이름 바꾸기", "重命名已保存的组", "保存したグループの名前を変更"),
        ["Maximum 30 saved groups. Delete a saved group first."] = ("그룹은 최대 30개까지 저장할 수 있습니다. 먼저 저장한 그룹을 삭제하세요.", "最多可保存 30 个组。请先删除一个已保存的组。", "保存できるグループは最大 30 個です。先に保存したグループを削除してください。"),
        ["Open a folder in this group before saving it."] = ("저장하려면 먼저 이 그룹에서 폴더를 여세요.", "请先在此组中打开文件夹，然后保存。", "保存する前に、このグループでフォルダーを開いてください。"),
        ["Move group to new window"] = ("그룹을 새 창으로 이동", "将组移至新窗口", "グループを新しいウィンドウに移動"),
        ["Move tab to new window"] = ("탭을 새 창으로 이동", "将标签页移至新窗口", "タブを新しいウィンドウに移動"),
        ["Group moved to a new window."] = ("그룹을 새 창으로 이동했습니다.", "已将组移至新窗口。", "グループを新しいウィンドウに移動しました。"),
        ["Tab moved to a new window."] = ("탭을 새 창으로 이동했습니다.", "已将标签页移至新窗口。", "タブを新しいウィンドウに移動しました。"),
        ["Show / hide folder tree (Ctrl+Shift+E)"] = ("폴더 트리 표시 / 숨기기 (Ctrl+Shift+E)", "显示 / 隐藏文件夹树 (Ctrl+Shift+E)", "フォルダーツリーを表示 / 非表示 (Ctrl+Shift+E)"),
        ["Collapse / expand folder tree (Ctrl+Shift+E)"] = ("폴더 트리 접기 / 펼치기 (Ctrl+Shift+E)", "折叠 / 展开文件夹树 (Ctrl+Shift+E)", "フォルダーツリーを折りたたむ / 展開 (Ctrl+Shift+E)"),
        ["Drag to resize favorites and the folder tree"] = ("드래그해 즐겨찾기와 폴더 트리 높이 조절", "拖动以调整收藏夹和文件夹树的高度", "ドラッグしてお気に入りとフォルダーツリーの高さを調整"),
        ["Settings"] = ("설정", "设置", "設定"),
        ["Show command bar"] = ("명령 막대 표시", "显示命令栏", "コマンドバーを表示"),
        ["Unpin global toolbar"] = ("상단 도구 모음 고정 해제", "取消固定全局工具栏", "共通ツールバーの固定を解除"),
        ["Pin global toolbar"] = ("상단 도구 모음 고정", "固定全局工具栏", "共通ツールバーを固定"),
        ["Unpin global toolbar (Ctrl+Shift+F11)"] = ("상단 도구 모음 고정 해제 (Ctrl+Shift+F11)", "取消固定全局工具栏 (Ctrl+Shift+F11)", "共通ツールバーの固定を解除 (Ctrl+Shift+F11)"),
        ["Pin global toolbar (Ctrl+Shift+F11)"] = ("상단 도구 모음 고정 (Ctrl+Shift+F11)", "固定全局工具栏 (Ctrl+Shift+F11)", "共通ツールバーを固定 (Ctrl+Shift+F11)"),
        ["All panes"] = ("모든 영역에 공통 적용", "应用于所有窗格", "すべてのペインに適用"),
        ["Active pane color"] = ("활성 영역 색상", "活动窗格颜色", "アクティブなペインの色"),
        ["Theme default"] = ("테마 기본 색상", "主题默认颜色", "テーマの既定色"),
        ["Blue"] = ("파란색", "蓝色", "青"),
        ["Green"] = ("초록색", "绿色", "緑"),
        ["Amber"] = ("황갈색", "琥珀色", "アンバー"),
        ["This pane"] = ("이 영역에만 적용", "仅应用于此窗格", "このペインのみに適用"),
        ["Windows settings"] = ("Windows 공통 설정", "Windows 共享设置", "Windows 共通設定"),
        ["Apply"] = ("적용", "应用", "適用"),
        ["Vertical separators"] = ("세로 구분선", "垂直分隔线", "縦の区切り線"),
        ["Highlight sorted column"] = ("정렬 열 강조", "突出显示排序列", "並べ替え列を強調表示"),
        ["Row spacing"] = ("줄 간격", "行间距", "行間"),
        ["Compact"] = ("빽빽하게", "紧凑", "コンパクト"),
        ["Comfortable"] = ("보통", "标准", "標準"),
        ["Open Folder Splitter"] = ("Folder Splitter 열기", "打开 Folder Splitter", "Folder Splitter を開く"),
        ["Exit"] = ("종료", "退出", "終了"),
        ["Update available"] = ("업데이트 알림", "更新通知", "アップデートのお知らせ"),
        ["A new version {0} is available."] = ("새 버전 {0}을 사용할 수 있습니다.", "新版本 {0} 已发布。", "新しいバージョン {0} を利用できます。"),
        ["Update"] = ("업데이트", "更新", "アップデート"),
        ["Download"] = ("다운로드", "下载", "ダウンロード"),
        ["View details"] = ("자세히 보기", "查看详情", "詳細を見る"),
        ["New version {0} available · Download"] = ("새 버전 {0} 있음 · 다운로드", "有新版本 {0} · 下载", "新しいバージョン {0} · ダウンロード"),
        ["Check for new versions"] = ("새 버전 확인", "检查新版本", "新しいバージョンを確認"),
        ["New version {0} available · Update"] = ("새 버전 {0} 있음 · 업데이트", "有新版本 {0} · 更新", "新しいバージョン {0} · 更新"),
        ["Update progress"] = ("업데이트 진행 상황", "更新进度", "アップデートの進行状況"),
        ["Downloading update… {0}%"] = ("업데이트 다운로드 중… {0}%", "正在下载更新… {0}%", "アップデートをダウンロード中… {0}%"),
        ["Downloading update…"] = ("업데이트 다운로드 중…", "正在下载更新…", "アップデートをダウンロード中…"),
        ["Verifying update…"] = ("업데이트 확인 중…", "正在验证更新…", "アップデートを確認中…"),
        ["Installing update…"] = ("업데이트 설치 중…", "正在安装更新…", "アップデートをインストール中…"),
        ["Restarting…"] = ("다시 시작하는 중…", "正在重新启动…", "再起動中…"),
        ["Install automatically when Update is clicked"] = ("업데이트를 누르면 자동으로 설치", "点击“更新”时自动安装", "「更新」をクリックしたら自動でインストール"),
        ["Automatic update failed: {0}"] = ("자동 업데이트 실패: {0}", "自动更新失败：{0}", "自動更新に失敗しました: {0}"),
        ["Updated. Restart Folder Splitter to finish."] = ("업데이트했습니다. Folder Splitter를 다시 실행하면 적용됩니다.", "已更新。重新启动 Folder Splitter 即可完成。", "更新しました。Folder Splitter を再起動すると反映されます。"),
        ["Updated. Wait for the file operation to finish, then restart Folder Splitter."] = ("업데이트했습니다. 파일 작업이 끝나면 Folder Splitter를 다시 실행하세요.", "已更新。请等待文件操作完成，然后重新启动 Folder Splitter。", "更新しました。ファイル操作が完了してから Folder Splitter を再起動してください。"),
        ["Folder Splitter keeps running in the notification area. Press Win+Alt+E or click its icon to reopen it; right-click the icon and choose Exit to quit. You can turn this off in Settings."] = ("Folder Splitter가 알림 영역에서 계속 실행 중입니다. Win+Alt+E나 아이콘 클릭으로 다시 열고, 완전히 끝내려면 아이콘을 우클릭해 종료를 누르세요. 설정에서 끌 수 있습니다.", "Folder Splitter 仍在通知区域中运行。按 Win+Alt+E 或单击图标可重新打开；右键单击图标并选择“退出”可完全退出。可在设置中关闭此功能。", "Folder Splitter は通知領域で実行を続けています。Win+Alt+E またはアイコンのクリックで再び開き、完全に終了するにはアイコンを右クリックして「終了」を選んでください。設定でオフにできます。"),
        ["Keep running in the notification area when closed"] = ("닫아도 알림 영역(숨겨진 아이콘)에서 계속 실행", "关闭后在通知区域（隐藏的图标）中继续运行", "閉じても通知領域（隠れているインジケーター）で実行を続ける"),
        ["Shortcuts and Windows integration"] = ("단축키와 Windows 연동", "快捷键与 Windows 集成", "ショートカットと Windows 連携"),
        ["Win+Alt+E brings Folder Splitter to the front"] = ("Win+Alt+E로 Folder Splitter 불러오기", "按 Win+Alt+E 将 Folder Splitter 调到前台", "Win+Alt+E で Folder Splitter を前面に表示"),
        ["Open Folder Splitter with Win+E instead of File Explorer"] = ("Win+E로 파일 탐색기 대신 Folder Splitter 열기", "按 Win+E 时打开 Folder Splitter 而不是文件资源管理器", "Win+E でエクスプローラーの代わりに Folder Splitter を開く"),
        ["Start Folder Splitter with Windows"] = ("Windows 시작 시 자동 실행", "Windows 启动时自动运行", "Windows の起動時に自動で開始"),
        ["Win+Alt+E is already used by another program."] = ("Win+Alt+E를 다른 프로그램이 이미 쓰고 있습니다.", "Win+Alt+E 已被其他程序占用。", "Win+Alt+E は別のプログラムが使用しています。"),
        ["Could not change the Win+E setting: {0}"] = ("Win+E 설정을 바꾸지 못했습니다: {0}", "无法更改 Win+E 设置：{0}", "Win+E の設定を変更できませんでした: {0}"),
        ["Show \"Open in Folder Splitter\" when right-clicking a folder"] = ("폴더 우클릭 메뉴에 'Folder Splitter로 열기' 표시", "在文件夹右键菜单中显示“用 Folder Splitter 打开”", "フォルダーの右クリックメニューに「Folder Splitter で開く」を表示"),
        ["Open folders in Folder Splitter by default"] = ("폴더를 열 때 기본으로 Folder Splitter 사용", "默认用 Folder Splitter 打开文件夹", "フォルダーを既定で Folder Splitter で開く"),
        ["Open in Folder Splitter"] = ("Folder Splitter로 열기", "用 Folder Splitter 打开", "Folder Splitter で開く"),
        ["Could not change the folder opening setting: {0}"] = ("폴더 열기 설정을 바꾸지 못했습니다: {0}", "无法更改文件夹打开设置：{0}", "フォルダーを開く設定を変更できませんでした: {0}"),
        ["Could not change the startup setting: {0}"] = ("Windows 시작 시 자동 실행 설정을 바꾸지 못했습니다: {0}", "无法更改启动设置：{0}", "自動起動の設定を変更できませんでした: {0}"),
        ["Open in current pane"] = ("현재 영역에서 열기", "在当前窗格中打开", "現在のペインで開く"),
        ["Open in new pane"] = ("새 영역에서 열기", "在新窗格中打开", "新しいペインで開く"),
        ["Loading folders..."] = ("하위 폴더 읽는 중...", "正在读取子文件夹...", "サブフォルダーを読み込み中..."),
        ["Folder link (expand disabled)"] = ("폴더 링크 — 펼치기는 지원하지 않습니다", "文件夹链接（不展开）", "フォルダーリンク（展開しません）"),
        ["Access denied"] = ("접근 권한이 없습니다", "没有访问权限", "アクセスできません"),
        ["Folder no longer exists"] = ("폴더가 더 이상 존재하지 않습니다", "文件夹已不存在", "フォルダーは存在しません"),
        ["Cannot read folders: {0}"] = ("폴더를 읽을 수 없습니다: {0}", "无法读取文件夹：{0}", "フォルダーを読み込めません: {0}"),
        ["Maximum 4 panes. Close a pane first."] = ("최대 4영역입니다. 먼저 영역을 닫으세요.", "最多 4 个窗格，请先关闭一个窗格。", "最大4ペインです。先にペインを閉じてください。"),
        ["Dark mode"] = ("밤", "深色", "ダーク"),
        ["Light mode"] = ("낮", "浅色", "ライト"),
        ["Custom colors"] = ("사용자 지정 색", "自定义颜色", "カスタムカラー"),
        ["Custom colors…"] = ("사용자 지정 색…", "自定义颜色…", "カスタムカラー…"),
        ["Accent color"] = ("강조 색", "强调色", "アクセントカラー"),
        ["Background color"] = ("배경 색", "背景色", "背景色"),
        ["Recent combinations"] = ("최근 조합", "最近使用的组合", "最近の組み合わせ"),
        ["More colors…"] = ("다른 색…", "更多颜色…", "その他の色…"),
        ["Colors are adjusted so text stays easy to read."] = ("글자가 잘 보이도록 색을 자동으로 맞춥니다.", "颜色会自动调整，以确保文字清晰易读。", "文字が読みやすくなるよう色を自動で調整します。"),
        ["Selected"] = ("선택됨", "已选择", "選択済み"),
        ["New folder"] = ("새 폴더", "新建文件夹", "新しいフォルダー"),
        ["Cut"] = ("잘라내기", "剪切", "切り取り"),
        ["Copy"] = ("복사", "复制", "コピー"),
        ["Paste"] = ("붙여넣기", "粘贴", "貼り付け"),
        ["Rename"] = ("이름 바꾸기", "重命名", "名前の変更"),
        ["Delete"] = ("삭제", "删除", "削除"),
        ["Extract all"] = ("압축 풀기", "全部解压缩", "すべて展開"),
        ["Extract {0} to"] = ("{0}의 압축을 풀 위치", "将 {0} 解压到", "{0} の展開先"),
        ["Browse..."] = ("찾아보기...", "浏览...", "参照..."),
        ["Show extracted files when complete"] = ("완료되면 압축을 푼 폴더 열기", "完成后打开解压的文件夹", "完了時に展開先のフォルダーを開く"),
        ["Extract"] = ("압축 풀기", "解压缩", "展開"),
        ["Extracting {0}..."] = ("{0} 압축 푸는 중...", "正在解压 {0}...", "{0} を展開しています..."),
        ["Extracted to {0}"] = ("압축을 풀었습니다. 저장 위치는 {0}입니다.", "已解压到 {0}", "{0} に展開しました"),
        ["Extraction cancelled."] = ("압축 풀기를 취소했습니다.", "已取消解压。", "展開をキャンセルしました。"),
        ["This archive is empty or Windows cannot read it."] = ("압축 파일이 비어 있거나 Windows에서 읽을 수 없습니다.", "压缩文件为空或 Windows 无法读取。", "圧縮ファイルが空か、Windows で読み取れません。"),
        ["Could not extract: {0}"] = ("압축을 풀 수 없습니다. {0}", "无法解压：{0}", "展開できませんでした。{0}"),
        ["Sort"] = ("정렬", "排序", "並べ替え"),
        ["View"] = ("보기", "查看", "表示"),
        ["Compare with the other pane"] = ("다른 영역과 비교", "与另一个窗格比较", "他のペインと比較"),
        ["Filter"] = ("필터", "筛选", "絞り込み"),
        ["Filter this folder"] = ("폴더 내에서 찾기", "筛选此文件夹", "このフォルダーを絞り込む"),
        ["Filter this folder (Ctrl+F)"] = ("폴더 내에서 찾기 (Ctrl+F)", "筛选此文件夹 (Ctrl+F)", "このフォルダーを絞り込む (Ctrl+F)"),
        ["Filter by extension"] = ("확장자 필터", "按扩展名筛选", "拡張子で絞り込む"),
        ["Find an extension"] = ("확장자 찾기", "查找扩展名", "拡張子を検索"),
        ["Active extension filters"] = ("적용 중인 확장자 필터", "已应用的扩展名筛选条件", "適用中の拡張子フィルター"),
        ["Clear extensions"] = ("확장자 초기화", "清除扩展名", "拡張子をクリア"),
        ["Remove filter: {0}"] = ("필터 해제: {0}", "移除筛选条件：{0}", "フィルターを解除：{0}"),
        ["Show only this extension"] = ("이 확장자만 보기", "只显示此扩展名", "この拡張子だけを表示"),
        ["Exclude this extension"] = ("이 확장자 제외", "排除此扩展名", "この拡張子を除外"),
        ["Show only selected extensions"] = ("선택한 파일의 확장자만 보기", "只显示所选文件的扩展名", "選択したファイルの拡張子だけを表示"),
        ["Exclude selected extensions"] = ("선택한 파일의 확장자 제외", "排除所选文件的扩展名", "選択したファイルの拡張子を除外"),
        ["No extension"] = ("확장자 없음", "无扩展名", "拡張子なし"),
        ["Include ({0})"] = ("포함 ({0})", "包含 ({0})", "含める ({0})"),
        ["Exclude ({0})"] = ("제외 ({0})", "排除 ({0})", "除外 ({0})"),
        ["{0} files · {1} extensions"] = ("파일 {0}개 · 확장자 {1}종", "{0} 个文件 · {1} 种扩展名", "ファイル {0} 件 · 拡張子 {1} 種類"),
        ["Cannot list the extensions in this folder."] = ("이 폴더의 확장자를 불러올 수 없습니다.", "无法列出此文件夹中的扩展名。", "このフォルダーの拡張子を取得できません。"),
        ["Choose a preset"] = ("프리셋 선택", "选择预设", "プリセットを選択"),
        ["Papers and documents"] = ("논문·문서", "论文和文档", "論文・文書"),
        ["Presentations"] = ("발표자료", "演示文稿", "プレゼン資料"),
        ["Data files"] = ("데이터", "数据", "データ"),
        ["Source code"] = ("코드", "代码", "コード"),
        ["Images"] = ("이미지", "图像", "画像"),
        ["Archives"] = ("압축파일", "压缩文件", "圧縮ファイル"),
        ["Save as preset..."] = ("프리셋으로 저장...", "保存为预设...", "プリセットとして保存..."),
        ["No matching extensions."] = ("일치하는 확장자가 없습니다.", "没有匹配的扩展名。", "一致する拡張子がありません。"),
        ["Preset name"] = ("프리셋 이름", "预设名称", "プリセット名"),
        ["Preset saved."] = ("프리셋을 저장했습니다.", "预设已保存。", "プリセットを保存しました。"),
        ["Preset deleted."] = ("프리셋을 삭제했습니다.", "预设已删除。", "プリセットを削除しました。"),
        ["Replace the preset '{0}'?"] = ("‘{0}’ 프리셋을 덮어쓸까요?", "替换预设“{0}”？", "プリセット「{0}」を上書きしますか？"),
        ["Delete the preset '{0}'?"] = ("‘{0}’ 프리셋을 삭제할까요?", "删除预设“{0}”？", "プリセット「{0}」を削除しますか？"),
        ["Could not save this preset. Check the name or preset limit ({0})."] = ("프리셋 이름과 최대 개수({0}개)를 확인하세요.", "请检查预设名称和数量上限 ({0})。", "プリセット名と上限 ({0} 件) を確認してください。"),
        ["Name"] = ("이름", "名称", "名前"),
        ["Date modified"] = ("수정한 날짜", "修改日期", "更新日時"),
        ["Type"] = ("유형", "类型", "種類"),
        ["Size"] = ("크기", "大小", "サイズ"),
        ["Ascending"] = ("오름차순", "递增", "昇順"),
        ["Descending"] = ("내림차순", "递减", "降順"),
        ["No grouping"] = ("그룹 없음", "不分组", "グループなし"),
        ["Group by: {0}"] = ("그룹: {0}", "分组依据：{0}", "グループ: {0}"),
        ["Extra large icons"] = ("아주 큰 아이콘", "超大图标", "特大アイコン"),
        ["Large icons"] = ("큰 아이콘", "大图标", "大アイコン"),
        ["Medium icons"] = ("보통 아이콘", "中等图标", "中アイコン"),
        ["Small icons"] = ("작은 아이콘", "小图标", "小アイコン"),
        ["List"] = ("목록", "列表", "一覧"),
        ["Details"] = ("자세히", "详细信息", "詳細"),
        ["Tiles"] = ("타일", "平铺", "並べて表示"),
        ["Content"] = ("내용", "内容", "コンテンツ"),
        ["Show hidden items"] = ("숨긴 항목 표시", "显示隐藏的项目", "隠しファイルを表示"),
        ["Show file name extensions"] = ("파일 확장명 표시", "显示文件扩展名", "ファイル名拡張子を表示"),
        ["Details pane"] = ("세부 정보 창", "详细信息窗格", "詳細ウィンドウ"),
        ["Rename {0} items"] = ("항목 {0}개 이름 바꾸기", "重命名 {0} 个项目", "{0} 個の項目の名前を変更"),
        ["Find"] = ("찾기", "查找", "検索する文字列"),
        ["Replace with"] = ("바꿀 내용", "替换为", "置換後の文字列"),
        ["Regular expression"] = ("정규식", "正则表达式", "正規表現"),
        ["Match case"] = ("대소문자 구분", "区分大小写", "大文字と小文字を区別"),
        ["New name"] = ("새 이름", "新名称", "新しい名前"),
        ["Start at"] = ("시작 번호", "起始编号", "開始番号"),
        ["Digits"] = ("자릿수", "位数", "桁数"),
        ["{0}: the name after find and replace   {1}: a running number   The extension is kept."] = ("{0}: 찾아 바꾼 이름   {1}: 차례 번호   확장자는 그대로 둡니다.", "{0}：查找替换后的名称   {1}：序号   扩展名保持不变。", "{0}: 置換後の名前   {1}: 連番   拡張子はそのままです。"),
        ["Current name"] = ("지금 이름", "当前名称", "現在の名前"),
        ["{0} problems: {1}"] = ("문제 {0}개: {1}", "{0} 个问题：{1}", "問題 {0} 件: {1}"),
        ["{0} of {1} names change"] = ("{1}개 중 {0}개 이름이 바뀝니다", "{1} 个中将有 {0} 个名称更改", "{1} 個中 {0} 個の名前が変わります"),
        ["The regular expression is not valid."] = ("정규식이 올바르지 않습니다.", "正则表达式无效。", "正規表現が正しくありません。"),
        ["A name would be empty."] = ("빈 이름이 생깁니다.", "会出现空名称。", "空の名前になります。"),
        ["A name contains characters that are not allowed."] = ("이름에 쓸 수 없는 글자가 있습니다.", "名称包含不允许的字符。", "使用できない文字が含まれています。"),
        ["Two items would get the same name."] = ("두 항목이 같은 이름이 됩니다.", "两个项目将得到相同的名称。", "2 つの項目が同じ名前になります。"),
        ["An item with that name already exists."] = ("같은 이름의 항목이 이미 있습니다.", "已存在同名项目。", "同じ名前の項目が既にあります。"),
        ["Compare panes"] = ("영역 비교", "比较窗格", "ペインの比較"),
        ["Result"] = ("결과", "结果", "結果"),
        ["Show identical items"] = ("같은 항목도 보기", "显示相同的项目", "同じ項目も表示"),
        ["Scan limited to {0:N0} items per folder. Unverified results are omitted."] = ("폴더당 {0:N0}개까지만 비교했습니다. 확인하지 못한 항목은 표시하지 않습니다.", "每个文件夹最多扫描 {0:N0} 项，未核实的结果已省略。", "各フォルダーの先頭 {0:N0} 件までを調べました。未確認の結果は表示していません。"),
        ["Showing {0:N0} of {1:N0} results. Only displayed differences can be selected."] = ("전체 {1:N0}개 중 {0:N0}개를 표시합니다. 화면에 표시한 차이만 선택할 수 있습니다.", "显示 {1:N0} 项中的 {0:N0} 项。只能选择已显示的差异项。", "{1:N0} 件中 {0:N0} 件を表示しています。表示された差分だけを選択できます。"),
        ["A pane has changed since this comparison. Compare the panes again."] = ("비교한 뒤 영역이 바뀌었습니다. 다시 비교하세요.", "比较后窗格已更改，请重新比较。", "比較後にペインが変わりました。もう一度比較してください。"),
        ["The regular expression took too long. Simplify it and try again."] = ("정규식 처리 시간이 너무 깁니다. 식을 간단히 바꿔 다시 시도하세요.", "正则表达式处理超时。请简化表达式后重试。", "正規表現の処理がタイムアウトしました。式を簡単にして再試行してください。"),
        ["Close"] = ("닫기", "关闭", "閉じる"),
        ["Select in pane {0}"] = ("영역 {0}에서 선택", "在窗格 {0} 中选择", "ペイン {0} で選択"),
        ["Comparing..."] = ("비교하는 중...", "正在比较...", "比較しています..."),
        ["Only in pane {0}"] = ("영역 {0}에만 있음", "仅在窗格 {0} 中", "ペイン {0} のみ"),
        ["Newer in pane {0}"] = ("영역 {0}이 더 새 파일", "窗格 {0} 中较新", "ペイン {0} が新しい"),
        ["Different size"] = ("크기가 다름", "大小不同", "サイズが異なる"),
        ["Folder on one side, file on the other"] = ("한쪽은 폴더, 한쪽은 파일", "一侧是文件夹，另一侧是文件", "一方がフォルダー、もう一方がファイル"),
        ["Same"] = ("같음", "相同", "同じ"),
        ["{0} of {1} items differ"] = ("{1}개 중 {0}개가 다릅니다", "{1} 个中有 {0} 个不同", "{1} 個中 {0} 個が異なります"),
        ["Folder"] = ("폴더", "文件夹", "フォルダー"),
        ["Open another pane to compare."] = ("비교하려면 다른 영역에서 폴더를 여세요.", "请在另一个窗格中打开文件夹以进行比较。", "比較するには別のペインでフォルダーを開いてください。"),
        ["Renamed {0} items."] = ("항목 {0}개의 이름을 바꿨습니다.", "已重命名 {0} 个项目。", "{0} 個の項目の名前を変更しました。"),
        ["Beige"] = ("베이지", "米色", "ベージュ"),
        ["Font and text size"] = ("글꼴과 글자 크기", "字体与文字大小", "フォントと文字サイズ"),
        ["Standard ({0})"] = ("기본 ({0})", "默认 ({0})", "標準 ({0})"),
        ["Small text"] = ("글자 작게", "小号文字", "文字を小さく"),
        ["Normal text"] = ("글자 보통", "常规文字", "文字を標準に"),
        ["Large text"] = ("글자 크게", "大号文字", "文字を大きく"),
        ["File total: {0}"] = ("파일 총 용량 {0}", "文件总大小 {0}", "ファイル合計 {0}"),
        ["Soft green"] = ("연녹색", "浅绿色", "ライトグリーン"),
        ["Sky blue"] = ("하늘색", "天蓝色", "スカイブルー"),
        ["Pastel blue"] = ("파스텔 블루", "粉蓝色", "パステルブルー"),
        ["Soft dark"] = ("은은한 밤", "柔和深色", "ソフトダーク"),
        ["Choose a color theme"] = ("색 테마 고르기", "选择颜色主题", "カラーテーマを選択"),
        ["{0} items"] = ("항목 {0}개", "{0} 个项目", "{0} 項目"),
        ["Counting items..."] = ("항목 수 확인 중...", "正在统计项目...", "項目数を確認中..."),
        ["Building search index..."] = ("검색 색인 만드는 중...", "正在建立搜索索引...", "検索インデックスを作成中..."),
        ["Enter a folder path, or type part of a file/folder name to search; Ctrl+L to select address"] =
            ("폴더 경로로 이동하거나 파일·폴더 이름 일부로 검색 — 주소 선택 Ctrl+L",
             "输入文件夹路径，或输入部分文件/文件夹名进行搜索；Ctrl+L 选中地址",
             "フォルダーのパス、またはファイル・フォルダー名の一部で検索（Ctrl+L でアドレスを選択）"),
        ["Search failed: {0}"] = ("검색 실패: {0}", "搜索失败：{0}", "検索に失敗しました: {0}"),
        ["Context menu command failed: {0}"] = ("컨텍스트 메뉴 명령을 실행하지 못했습니다: {0}", "快捷菜单命令执行失败：{0}", "コンテキストメニューのコマンドを実行できませんでした: {0}"),
        ["No longer available: {0}"] = ("더 이상 찾을 수 없습니다: {0}", "已不可用：{0}", "見つからなくなりました: {0}"),
        ["Sidebar"] = ("사이드바", "侧边栏", "サイドバー"),
        ["Show / hide quick access sidebar"] = ("빠른 접근 사이드바 표시 / 숨기기", "显示 / 隐藏快速访问侧边栏", "クイック アクセス サイドバーの表示 / 非表示"),
        ["Quick access"] = ("빠른 접근", "快速访问", "クイックアクセス"),
        ["Home"] = ("홈", "主文件夹", "ホーム"),
        ["Desktop"] = ("바탕 화면", "桌面", "デスクトップ"),
        ["Downloads"] = ("다운로드", "下载", "ダウンロード"),
        ["Documents"] = ("문서", "文档", "ドキュメント"),
        ["This PC"] = ("내 PC", "此电脑", "PC"),
        ["Recycle Bin"] = ("휴지통", "回收站", "ごみ箱"),
        ["Recent items"] = ("최근 항목", "最近使用的项目", "最近使った項目"),
        ["Preview"] = ("미리보기", "预览", "プレビュー"),
        ["Dock preview"] = ("다시 붙이기", "重新停靠", "元に戻す"),
        ["Detach preview"] = ("분리", "独立窗口", "別ウィンドウ"),
        ["Previous page"] = ("이전 쪽", "上一页", "前のページ"),
        ["Next page"] = ("다음 쪽", "下一页", "次のページ"),
        ["Loading preview..."] = ("미리보기를 불러오는 중...", "正在加载预览...", "プレビューを読み込み中..."),
        ["Show / hide preview pane (Alt+P)"] = ("미리보기 칸 표시/숨기기 (Alt+P)", "显示/隐藏预览窗格 (Alt+P)", "プレビュー ウィンドウの表示/非表示 (Alt+P)"),
        ["Select a file to preview it."] = ("파일을 선택하면 미리보기가 표시됩니다.", "选择文件即可预览。", "ファイルを選択するとプレビューが表示されます。"),
        ["{0} items selected"] = ("{0}개 항목 선택됨", "已选择 {0} 个项目", "{0} 個の項目を選択"),
        ["Folders are not previewed."] = ("폴더는 미리보기를 표시하지 않습니다.", "文件夹不显示预览。", "フォルダーはプレビューされません。"),
        ["No preview is available for this file type."] = ("이 형식은 미리 볼 수 없습니다.", "此文件类型没有可用的预览。", "この種類のファイルはプレビューできません。"),
        ["Could not show a preview of this file."] = ("이 파일의 미리보기를 표시하지 못했습니다.", "无法显示此文件的预览。", "このファイルのプレビューを表示できませんでした。"),
        ["Favorites"] = ("즐겨찾기", "收藏夹", "お気に入り"),
        ["Collapse / expand favorites"] = ("즐겨찾기 목록 접기 / 펼치기", "折叠 / 展开收藏夹", "お気に入りの折りたたみ / 展開"),
        ["Drag to resize quick access; double-click to hide"] = ("좌우로 끌어 빠른 접근 폭 조절 — 두 번 클릭하면 숨기기", "拖动调整快速访问宽度；双击隐藏", "ドラッグでクイック アクセスの幅を調整、ダブルクリックで非表示"),
        ["Manage..."] = ("관리...", "管理...", "管理..."),
        ["Manage favorites: import, export, remove all, restore"] = ("즐겨찾기 관리 — 탐색기에서 가져오기·탐색기로 내보내기, 전체 제거, 복원", "管理收藏夹：导入、导出、全部移除、恢复", "お気に入りの管理：インポート、エクスポート、すべて削除、復元"),
        ["+  Pin folder"] = ("+  폴더 고정", "+  固定文件夹", "+  フォルダー固定"),
        ["Pin current folder to favorites (Ctrl+D)"] = ("현재 영역의 폴더를 즐겨찾기에 추가 (Ctrl+D)", "将当前窗格的文件夹添加到收藏夹 (Ctrl+D)", "現在のペインのフォルダーをお気に入りにピン留め (Ctrl+D)"),
        ["Open in new tab"] = ("새 탭에서 열기", "在新标签页中打开", "新しいタブで開く"),
        ["Remove favorite"] = ("즐겨찾기 제거", "移除收藏", "お気に入りから削除"),
        ["Import from File Explorer"] = ("파일 탐색기에서 가져오기", "从文件资源管理器导入", "エクスプローラーからインポート"),
        ["Export to File Explorer"] = ("파일 탐색기로 내보내기", "导出到文件资源管理器", "エクスプローラーへエクスポート"),
        ["Pinned {0} favorites in File Explorer."] = ("파일 탐색기 즐겨찾기에 {0}개를 고정했습니다.", "已在文件资源管理器中固定 {0} 个收藏。", "エクスプローラーにお気に入りを {0} 件ピン留めしました。"),
        ["{0} were already pinned."] = ("{0}개는 이미 고정되어 있었습니다.", "{0} 个已固定。", "{0} 件は既にピン留めされていました。"),
        ["{0} could not be pinned."] = ("{0}개는 고정하지 못했습니다.", "{0} 个无法固定。", "{0} 件はピン留めできませんでした。"),
        ["All favorites are already pinned in File Explorer."] = ("모든 즐겨찾기가 이미 파일 탐색기에 고정되어 있습니다.", "所有收藏已在文件资源管理器中固定。", "すべてのお気に入りは既にエクスプローラーにピン留めされています。"),
        ["File Explorer favorites could not be read. Nothing was exported."] = ("파일 탐색기 즐겨찾기를 읽지 못해 아무것도 내보내지 않았습니다.", "无法读取文件资源管理器收藏，未导出任何内容。", "エクスプローラーのお気に入りを読み取れなかったため、何もエクスポートしませんでした。"),
        ["Add to Folder Splitter favorites"] = ("Folder Splitter 즐겨찾기에 추가", "添加到 Folder Splitter 收藏夹", "Folder Splitter のお気に入りに追加"),
        ["Add to favorites"] = ("즐겨찾기에 추가", "添加到收藏夹", "お気に入りに追加"),
        ["Added {0} folders to favorites."] = ("즐겨찾기에 폴더 {0}개를 추가했습니다.", "已将 {0} 个文件夹添加到收藏夹。", "{0} 個のフォルダーをお気に入りに追加しました。"),
        ["Remove all favorites"] = ("모든 즐겨찾기 제거", "移除所有收藏", "すべてのお気に入りを削除"),
        ["Restore favorites..."] = ("즐겨찾기 복원...", "恢复收藏...", "お気に入りを復元..."),
        ["Restore favorites"] = ("즐겨찾기 복원", "恢复收藏", "お気に入りを復元"),
        ["Restore selected"] = ("선택 항목 복원", "恢复所选项", "選択項目を復元"),
        ["Removed favorites and standard locations (including Recycle Bin). Select items to restore."] = ("제거한 즐겨찾기 및 기본 위치(휴지통 포함)입니다. 복원할 항목을 선택하세요.", "已移除的收藏和标准位置（包括回收站）。请选择要恢复的项目。", "削除したお気に入りと標準の場所 (ごみ箱を含む) です。復元する項目を選択してください。"),
        ["Imported {0} favorites from File Explorer."] = ("파일 탐색기에서 즐겨찾기 {0}개를 가져왔습니다.", "已从文件资源管理器导入 {0} 个收藏。", "エクスプローラーからお気に入りを {0} 件インポートしました。"),
        ["Already in favorites."] = ("이미 즐겨찾기에 있습니다.", "已在收藏夹中。", "すでにお気に入りにあります。"),
        ["Maximum 100 favorites."] = ("즐겨찾기는 최대 100개입니다.", "最多可添加 100 个收藏。", "お気に入りは最大 100 件です。"),
        ["Added to favorites."] = ("즐겨찾기에 추가했습니다.", "已添加到收藏夹。", "お気に入りに追加しました。"),
        ["1 pane"] = ("1 분할", "1 个窗格", "1 ペイン"),
        ["{0} panes"] = ("{0} 분할", "{0} 个窗格", "{0} ペイン"),
        ["Split into {0} panes (Ctrl+{0})"] = ("{0} 분할로 전환 (Ctrl+{0})", "分为 {0} 个窗格 (Ctrl+{0})", "{0} ペインに分割 (Ctrl+{0})"),
        ["Choose three-pane arrangement: left/right or top/bottom 2:1"] = ("3 분할 배치 선택 — 좌우 / 상하 2:1", "选择三窗格布局：左右 / 上下 2:1", "3 ペインの配置を選択：左右 / 上下 2:1"),
        ["Two left, one right"] = ("왼쪽 둘, 오른쪽 하나", "左侧两个，右侧一个", "左に 2 つ、右に 1 つ"),
        ["One left, two right"] = ("왼쪽 하나, 오른쪽 둘", "左侧一个，右侧两个", "左に 1 つ、右に 2 つ"),
        ["Two above, one below"] = ("위쪽 둘, 아래쪽 하나", "上方两个，下方一个", "上に 2 つ、下に 1 つ"),
        ["One above, two below"] = ("위쪽 하나, 아래쪽 둘", "上方一个，下方两个", "上に 1 つ、下に 2 つ"),
        ["Equal size"] = ("균등 분할", "等分大小", "均等サイズ"),
        ["Equalize pane sizes"] = ("분할 영역 크기를 균등하게 맞추기", "均等调整窗格大小", "ペインのサイズを均等にする"),
        ["Shortcuts"] = ("단축키", "快捷键", "ショートカット"),
        ["Show shortcuts and help (F1)"] = ("단축키와 사용법 보기 (F1)", "查看快捷键和帮助 (F1)", "ショートカットとヘルプを表示 (F1)"),
        ["Close tab"] = ("탭 닫기", "关闭标签页", "タブを閉じる"),
        ["Close pane (Ctrl+W when empty)"] = ("영역 닫기 (빈 영역: Ctrl+W)", "关闭窗格（空窗格：Ctrl+W）", "ペインを閉じる（空のペイン: Ctrl+W）"),
        ["Select this tab, then close with Ctrl+W"] = ("이 탭을 선택한 뒤 Ctrl+W로 닫기", "选中此标签页后按 Ctrl+W 关闭", "このタブを選択して Ctrl+W で閉じる"),
        ["Folder tab: {0}, group: {1}"] = ("폴더 탭: {0}, 그룹: {1}", "文件夹标签页：{0}，组：{1}", "フォルダータブ: {0}、グループ: {1}"),
        ["Undo tab or pane close in any pane (Ctrl+Shift+T)"] = ("전체 탭·영역 닫기 되돌리기 (Ctrl+Shift+T)", "撤销所有窗格中的标签页或窗格关闭 (Ctrl+Shift+T)", "全ペインのタブ・ペインを閉じる操作を元に戻す (Ctrl+Shift+T)"),
        ["Redo tab or pane close in any pane"] = ("전체 탭·영역 닫기 다시 실행", "重做所有窗格中的标签页或窗格关闭", "全ペインのタブ・ペインを閉じる操作をやり直す"),
        ["Undo tab close in this pane"] = ("이 영역의 탭 닫기 되돌리기", "撤销此窗格中的标签页关闭", "このペインのタブを閉じる操作を元に戻す"),
        ["Redo tab close in this pane"] = ("이 영역의 탭 닫기 다시 실행", "重做此窗格中的标签页关闭", "このペインのタブを閉じる操作をやり直す"),
        ["Close current tab (Ctrl+W)"] = ("현재 탭 닫기 (Ctrl+W)", "关闭当前标签页 (Ctrl+W)", "現在のタブを閉じる (Ctrl+W)"),
        ["Language"] = ("언어", "语言", "言語"),
        ["Choose UI language"] = ("화면 언어 선택", "选择界面语言", "表示言語を選択"),
        ["Enter a folder path above or choose a folder from Pane options."] = ("위에 폴더 경로를 입력하거나 영역 옵션에서 폴더를 선택하세요.", "在上方输入文件夹路径，或从窗格选项中选择文件夹。", "上にフォルダーのパスを入力するか、ペイン オプションからフォルダーを選択してください。"),
        ["Enter a folder path; Enter to navigate, Ctrl+L to select address"] = ("폴더 경로 입력 — Enter로 이동, Ctrl+L로 주소창 선택", "输入文件夹路径；按 Enter 前往，按 Ctrl+L 选中地址栏", "フォルダーのパスを入力：Enter で移動、Ctrl+L でアドレス バーを選択"),
        ["Go to typed address (Enter)"] = ("입력한 주소로 이동 (Enter)", "前往输入的地址 (Enter)", "入力したアドレスに移動 (Enter)"),
        ["Back (Alt+Left)"] = ("뒤로 이동 (Alt+←)", "后退 (Alt+←)", "戻る (Alt+←)"),
        ["Forward (Alt+Right)"] = ("앞으로 이동 (Alt+→)", "前进 (Alt+→)", "進む (Alt+→)"),
        ["Up (Alt+Up)"] = ("상위 폴더로 이동 (Alt+↑)", "转到上级文件夹 (Alt+↑)", "上のフォルダーへ移動 (Alt+↑)"),
        ["Refresh (F5)"] = ("새로고침 (F5)", "刷新 (F5)", "最新の情報に更新 (F5)"),
        ["Choose folder"] = ("폴더 선택", "选择文件夹", "フォルダーを選択"),
        ["Browse for a folder: open folder picker"] = ("폴더 찾아보기 — 폴더 선택 창 열기", "浏览文件夹：打开文件夹选择窗口", "フォルダーの参照：フォルダー選択ダイアログを開く"),
        ["Pane options"] = ("영역 옵션", "窗格选项", "ペイン オプション"),
        ["Pane options: view mode, refresh, favorites"] = ("영역 옵션 — 보기 방식, 새로고침, 즐겨찾기 등", "窗格选项：视图模式、刷新、收藏夹等", "ペイン オプション：表示モード、最新の情報に更新、お気に入りなど"),
        ["No recent locations"] = ("최근 위치가 없습니다", "没有最近的位置", "最近の場所はありません"),
        ["Back (Alt+Left); right-click for recent locations"] = ("뒤로 (Alt+Left) · 우클릭하면 최근 위치", "后退 (Alt+Left) · 右键单击显示最近的位置", "戻る (Alt+Left) · 右クリックで最近の場所"),
        ["Forward (Alt+Right); right-click for recent locations"] = ("앞으로 (Alt+Right) · 우클릭하면 최근 위치", "前进 (Alt+Right) · 右键单击显示最近的位置", "進む (Alt+Right) · 右クリックで最近の場所"),
        ["{0} selected"] = ("{0}개 선택", "已选择 {0} 个", "{0} 個選択"),
        ["{0} selected · {1}"] = ("{0}개 선택 · {1}", "已选择 {0} 个 · {1}", "{0} 個選択 · {1}"),
        ["Copy path    Ctrl+Shift+C"] = ("경로 복사    Ctrl+Shift+C", "复制路径    Ctrl+Shift+C", "パスのコピー    Ctrl+Shift+C"),
        ["Path copied: {0}"] = ("경로를 복사했습니다: {0}", "已复制路径: {0}", "パスをコピーしました: {0}"),
        ["Open terminal here"] = ("여기서 터미널 열기", "在此处打开终端", "ここでターミナルを開く"),
        ["Could not open a terminal: {0}"] = ("터미널을 열지 못했습니다: {0}", "无法打开终端: {0}", "ターミナルを開けませんでした: {0}"),
        ["Copy selection to other pane    Ctrl+Alt+C"] = ("선택 항목을 다른 영역으로 복사    Ctrl+Alt+C", "将所选项目复制到另一个区域    Ctrl+Alt+C", "選択した項目を別のペインへコピー    Ctrl+Alt+C"),
        ["Move selection to other pane    Ctrl+Alt+X"] = ("선택 항목을 다른 영역으로 이동    Ctrl+Alt+X", "将所选项目移动到另一个区域    Ctrl+Alt+X", "選択した項目を別のペインへ移動    Ctrl+Alt+X"),
        ["(No subfolders)"] = ("(하위 폴더 없음)", "(没有子文件夹)", "(サブフォルダーなし)"),
        ["(Cannot open this folder)"] = ("(이 폴더를 열 수 없음)", "(无法打开此文件夹)", "(このフォルダーを開けません)"),
        ["Open a folder in another pane first."] = ("먼저 다른 영역에 폴더를 열어 주세요.", "请先在另一个区域中打开文件夹。", "先に別のペインでフォルダーを開いてください。"),
        ["Select files or folders first."] = ("먼저 파일이나 폴더를 선택해 주세요.", "请先选择文件或文件夹。", "先にファイルまたはフォルダーを選択してください。"),
        ["Items without a file path cannot be copied or moved."] = ("파일 경로가 없는 항목은 복사하거나 이동할 수 없습니다.", "没有文件路径的项目无法复制或移动。", "ファイル パスのない項目はコピーまたは移動できません。"),
        ["The other pane shows the same folder."] = ("다른 영역도 같은 폴더를 보고 있습니다.", "另一个区域显示的是同一个文件夹。", "別のペインも同じフォルダーを表示しています。"),
        ["Open this folder in the other pane    Ctrl+Alt+O"] = ("이 폴더를 다른 영역에서 열기    Ctrl+Alt+O", "在另一个区域中打开此文件夹    Ctrl+Alt+O", "このフォルダーを別のペインで開く    Ctrl+Alt+O"),
        ["Open a folder first."] = ("먼저 폴더를 열어 주세요.", "请先打开文件夹。", "先にフォルダーを開いてください。"),
        ["There is no other pane. Choose 2, 3 or 4 panes first."] = ("다른 영역이 없습니다. 먼저 영역을 2~4개로 나눠 주세요.", "没有另一个区域。请先将窗格数量设为 2、3 或 4。", "別のペインがありません。先にペイン数を 2、3、4 のいずれかにしてください。"),
        ["Opened this folder in pane {0}."] = ("이 폴더를 영역 {0}에서 열었습니다.", "已在窗格 {0} 中打开此文件夹。", "このフォルダーをペイン {0} で開きました。"),
        ["Pane {0} already shows this folder."] = ("영역 {0}에서 이미 이 폴더를 보고 있습니다.", "窗格 {0} 已显示此文件夹。", "ペイン {0} は既にこのフォルダーを表示しています。"),
        ["Pane {0} already has 32 tabs. Close a tab first."] = ("영역 {0}에 탭이 32개 있습니다. 먼저 탭을 닫아 주세요.", "窗格 {0} 已有 32 个标签页。请先关闭一个标签页。", "ペイン {0} にはタブが 32 個あります。先にタブを閉じてください。"),
        ["Pane {0} is not open."] = ("영역 {0}은(는) 열려 있지 않습니다.", "窗格 {0} 未打开。", "ペイン {0} は開いていません。"),
        ["Show more results"] = ("결과 더 보기", "显示更多结果", "さらに表示"),
        ["Showing the first {0} matches. Type more of the name to narrow the search."] = ("처음 {0}개만 표시했습니다. 이름을 더 입력해 좁혀 보세요.", "仅显示前 {0} 个匹配项。请输入更多名称以缩小范围。", "先頭の {0} 件のみ表示しています。名前をさらに入力して絞り込んでください。"),
        ["Forget frequently opened folders"] = ("자주 연 폴더 기록 지우기", "清除常用文件夹记录", "よく開くフォルダーの履歴を消去"),
        ["Frequently opened folders were cleared."] = ("자주 연 폴더 기록을 지웠습니다.", "已清除常用文件夹记录。", "よく開くフォルダーの履歴を消去しました。"),
        ["Could not copy or move: {0}"] = ("복사하거나 이동하지 못했습니다: {0}", "无法复制或移动: {0}", "コピーまたは移動できませんでした: {0}"),
        ["Copy or move was cancelled."] = ("복사·이동을 취소했습니다.", "已取消复制或移动。", "コピーまたは移動を取り消しました。"),
        ["A file operation is still in progress. Wait for it to finish or cancel it before exiting."] = ("파일 작업이 진행 중입니다. 작업이 끝나거나 취소한 후 종료하세요.", "文件操作仍在进行。请等待操作完成或将其取消后再退出。", "ファイル操作を実行中です。完了するかキャンセルしてから終了してください。"),
        ["Wait for the file operation to finish or cancel it before restarting or updating."] = ("파일 작업이 끝나거나 취소한 후 다시 시작하거나 업데이트하세요.", "请等待文件操作完成或将其取消后再重新启动或更新。", "ファイル操作が完了するかキャンセルしてから再起動または更新してください。"),
        ["Moved {0} items to pane {1}."] = ("{0}개 항목을 영역 {1}(으)로 이동했습니다.", "已将 {0} 个项目移动到区域 {1}。", "{0} 個の項目をペイン {1} へ移動しました。"),
        ["Copied {0} items to pane {1}."] = ("{0}개 항목을 영역 {1}(으)로 복사했습니다.", "已将 {0} 个项目复制到区域 {1}。", "{0} 個の項目をペイン {1} へコピーしました。"),
        ["Up to 20 workspaces can be saved."] = ("작업 구성은 20개까지 저장할 수 있습니다.", "最多可保存 20 个工作区。", "作業セットは 20 個まで保存できます。"),
        ["Workspace saved: {0}"] = ("작업 구성을 저장했습니다: {0}", "已保存工作区: {0}", "作業セットを保存しました: {0}"),
        ["Workspace opened: {0}"] = ("작업 구성을 열었습니다: {0}", "已打开工作区: {0}", "作業セットを開きました: {0}"),
        ["Save current workspace..."] = ("현재 구성 저장...", "保存当前工作区...", "現在の作業セットを保存..."),
        ["Delete workspace"] = ("작업 구성 삭제", "删除工作区", "作業セットを削除"),
        ["Workspace name"] = ("작업 구성 이름", "工作区名称", "作業セットの名前"),
        ["Workspace {0}"] = ("작업 구성 {0}", "工作区 {0}", "作業セット {0}"),
        ["Save"] = ("저장", "保存", "保存"),
        ["Cancel"] = ("취소", "取消", "キャンセル"),
        ["Workspaces"] = ("작업 구성", "工作区", "作業セット"),
        ["Save or open a named set of panes and tabs"] = ("분할과 탭 배치를 이름 붙여 저장하거나 불러오기", "以名称保存或打开分屏与标签页布局", "分割とタブの配置に名前を付けて保存・呼び出し"),
        ["Pin"] = ("고정", "固定", "固定"),
        ["Unpin"] = ("고정 해제", "取消固定", "固定を解除"),
        ["New window"] = ("새 창", "新窗口", "新しいウィンドウ"),
        ["Up to 8 preview windows can be open."] = ("미리보기 창은 8개까지 열 수 있습니다.", "最多可打开 8 个预览窗口。", "プレビュー ウィンドウは 8 個まで開けます。"),
        ["Memory cleanup"] = ("메모리 정리", "内存清理", "メモリの整理"),
        ["Clean up memory now (restart)"] = ("지금 메모리 정리 (다시 시작)", "立即清理内存（重新启动）", "今すぐメモリを整理 (再起動)"),
        ["Restart automatically when hidden or minimized"] = ("숨기거나 최소화했을 때 자동 다시 시작", "隐藏或最小化时自动重新启动", "非表示または最小化中に自動で再起動"),
        ["After {0} MB more memory"] = ("메모리가 {0}MB 늘면", "内存增加 {0} MB 后", "メモリが {0} MB 増えたら"),
        ["Off"] = ("끄기", "关闭", "オフ"),
        ["Could not restart Folder Splitter."] = ("Folder Splitter를 다시 시작하지 못했습니다.", "无法重新启动 Folder Splitter。", "Folder Splitter を再起動できませんでした。"),
        ["All tabs"] = ("모든 탭", "所有标签页", "すべてのタブ"),
        ["New tab (Ctrl+T)"] = ("새 탭 열기 (Ctrl+T)", "新建标签页 (Ctrl+T)", "新しいタブ (Ctrl+T)"),
        ["Maximum 32 tabs per pane. Close a tab first."] = ("영역당 탭은 최대 32개입니다. 먼저 탭을 닫으세요.", "每个窗格最多 32 个标签页。请先关闭一个标签页。", "タブは 1 ペインにつき最大 32 個です。先にタブを閉じてください。"),
        ["Pane {0}  |  1 tab"] = ("영역 {0}  |  탭 1개", "窗格 {0}  |  1 个标签页", "ペイン {0}  |  タブ 1 個"),
        ["Pane {0}  |  {1} tabs"] = ("영역 {0}  |  탭 {1}개", "窗格 {0}  |  {1} 个标签页", "ペイン {0}  |  タブ {1} 個"),
        ["New tab"] = ("새 탭", "新建标签页", "新しいタブ"),
        ["Add tab to new group"] = ("새 그룹에 탭 추가", "将标签页添加到新组", "タブを新しいグループに追加"),
        ["Add tab to group"] = ("그룹에 탭 추가", "将标签页添加到组", "タブをグループに追加"),
        ["Remove from group"] = ("그룹에서 제외", "从组中移除", "グループから削除"),
        ["A group holds up to 12 tabs."] = ("그룹에는 탭을 최대 12개까지 넣을 수 있습니다.", "每个组最多可包含 12 个标签页。", "1 つのグループには最大 12 個のタブを追加できます。"),
        ["Tab group name"] = ("탭 그룹 이름", "标签页组名称", "タブグループ名"),
        ["Name this group"] = ("그룹 이름 지정", "为组命名", "グループに名前を付ける"),
        ["Delete group"] = ("그룹 삭제", "删除组", "グループを削除"),
        ["Pin tab"] = ("탭 고정", "固定标签页", "タブを固定"),
        ["Unpin tab"] = ("고정 해제", "取消固定", "固定を解除"),
        ["Pinned tab: {0}"] = ("고정된 탭: {0}", "固定的标签页：{0}", "固定されたタブ: {0}"),
        ["The active tab is not in a group."] = ("현재 탭은 그룹에 속하지 않습니다.", "当前标签页不属于任何组。", "現在のタブはグループに属していません。"),
        ["New tab in group"] = ("그룹에 새 탭 추가", "在组中新建标签页", "グループ内で新しいタブを開く"),
        ["Collapse group"] = ("그룹 접기", "折叠组", "グループを折りたたむ"),
        ["Expand group"] = ("그룹 펼치기", "展开组", "グループを展開"),
        ["Ungroup"] = ("그룹 해제", "取消分组", "グループを解除"),
        ["Close group"] = ("그룹 닫기", "关闭组", "グループを閉じる"),
        ["Close {1} tabs in the '{0}' group?"] = ("'{0}' 그룹의 탭 {1}개를 닫을까요?", "关闭“{0}”组中的 {1} 个标签页？", "「{0}」グループの {1} 個のタブを閉じますか？"),
        ["Close {0} tabs in this group?"] = ("이 그룹의 탭 {0}개를 닫을까요?", "关闭此组中的 {0} 个标签页？", "このグループの {0} 個のタブを閉じますか？"),
        ["You can reopen them with Ctrl+Shift+T after closing."] = ("닫은 뒤에도 Ctrl+Shift+T로 다시 열 수 있습니다.", "关闭后可按 Ctrl+Shift+T 重新打开。", "閉じた後も Ctrl+Shift+T で開き直せます。"),
        ["Don't ask again"] = ("다시 묻지 않기", "不再询问", "今後は確認しない"),
        ["Confirm before closing a group"] = ("그룹 닫기 전에 확인", "关闭组前确认", "グループを閉じる前に確認"),
        ["Delete the saved group '{0}'? Its {1} open tabs will also close."] = ("'{0}' 저장한 그룹을 삭제할까요? 열린 탭 {1}개도 닫힙니다.", "删除已保存的组“{0}”？其 {1} 个已打开的标签页也将关闭。", "保存済みグループ「{0}」を削除しますか？開いている {1} 個のタブも閉じられます。"),
        ["Move group to pane"] = ("그룹을 영역으로 이동", "将组移至窗格", "グループを別のペインに移動"),
        ["Move group to pane {0}"] = ("영역 {0}(으)로 그룹 이동", "将组移至窗格 {0}", "グループをペイン {0} に移動"),
        ["This group is no longer available."] = ("더 이상 사용할 수 없는 그룹입니다.", "此组已不可用。", "このグループは使用できなくなりました。"),
        ["Destination cannot hold this group.\nClose tabs first."] = ("대상 영역에 이 그룹을 넣을 공간이 없습니다.\n먼저 탭을 닫으세요.", "目标窗格无法容纳此组。\n请先关闭一些标签页。", "移動先のペインにこのグループを追加できません。\n先にタブを閉じてください。"),
        ["Maximum 4 panes.\nDrop in a pane's center to move the group instead."] = ("영역은 최대 4개입니다.\n영역 가운데에 놓으면 그룹을 이동합니다.", "最多 4 个窗格。\n请放在窗格中央以移动组。", "ペインは最大 4 つです。\nペインの中央にドロップするとグループを移動します。"),
        ["Reorder tab"] = ("탭 순서 변경", "调整标签页顺序", "タブを並べ替え"),
        ["Reorder group"] = ("그룹 순서 변경", "调整组顺序", "グループを並べ替え"),
        ["Drop near a file-list edge to split, in the center to move, or on the tab strip to reorder.\nEsc cancels."] = ("파일 목록 가장자리에 놓으면 분할, 가운데에 놓으면 이동, 탭 표시줄에 놓으면 순서 변경.\nEsc로 취소합니다.", "拖放到文件列表边缘可拆分，放在中央可移动，放在标签栏可调整顺序。\n按 Esc 取消。", "ファイル一覧の端にドロップすると分割、中央では移動、タブバーでは並べ替えます。\nEsc でキャンセルします。"),
        ["Tab group: {0}, {1} tabs, {2}"] = ("탭 그룹: {0}, 탭 {1}개, {2}", "标签页组：{0}，{1} 个标签页，{2}", "タブグループ: {0}、タブ {1} 個、{2}"),
        ["collapsed"] = ("접힘", "已折叠", "折りたたみ"),
        ["expanded"] = ("펼쳐짐", "已展开", "展開"),
        ["Grey"] = ("회색", "灰色", "グレー"),
        ["Red"] = ("빨간색", "红色", "赤"),
        ["Yellow"] = ("노란색", "黄色", "黄"),
        ["Pink"] = ("분홍색", "粉色", "ピンク"),
        ["Purple"] = ("보라색", "紫色", "紫"),
        ["Cyan"] = ("청록색", "青色", "シアン"),
        ["Orange"] = ("주황색", "橙色", "オレンジ"),
        ["Duplicate tab"] = ("탭 복제", "复制标签页", "タブを複製"),
        ["Reopen closed tab"] = ("닫은 탭 다시 열기", "重新打开已关闭的标签页", "閉じたタブを再度開く"),
        ["Move tab to pane"] = ("다른 영역으로 탭 이동", "将标签页移至窗格", "タブを別のペインに移動"),
        ["Pane {0}"] = ("영역 {0}", "窗格 {0}", "ペイン {0}"),
        ["Split tab"] = ("탭 분할", "拆分标签页", "タブを分割"),
        ["Left"] = ("왼쪽", "左侧", "左"),
        ["Right"] = ("오른쪽", "右侧", "右"),
        ["Top"] = ("위쪽", "上方", "上"),
        ["Bottom"] = ("아래쪽", "下方", "下"),
        ["Close tab    Ctrl+W"] = ("탭 닫기    Ctrl+W", "关闭标签页    Ctrl+W", "タブを閉じる    Ctrl+W"),
        ["Close other tabs"] = ("다른 탭 닫기", "关闭其他标签页", "他のタブを閉じる"),
        ["Refresh    F5"] = ("새로고침    F5", "刷新    F5", "最新の情報に更新    F5"),
        ["Add to favorites    Ctrl+D"] = ("즐겨찾기에 추가    Ctrl+D", "添加到收藏夹    Ctrl+D", "お気に入りに追加    Ctrl+D"),
        ["Copy folder path"] = ("폴더 경로 복사", "复制文件夹路径", "フォルダーのパスをコピー"),
        ["Open in File Explorer"] = ("파일 탐색기에서 열기", "在文件资源管理器中打开", "エクスプローラーで開く"),
        ["Choose folder..."] = ("폴더 선택...", "选择文件夹...", "フォルダーを選択..."),
        ["Details view"] = ("자세히 보기", "详细信息视图", "詳細表示"),
        ["List view"] = ("목록 보기", "列表视图", "一覧表示"),
        ["Icons view"] = ("아이콘 보기", "图标视图", "アイコン表示"),
        ["Folder path copied."] = ("폴더 경로를 복사했습니다.", "已复制文件夹路径。", "フォルダーのパスをコピーしました。"),
        ["Drop near a file-list edge to split, or in the center to move a tab.\nEsc cancels."] = ("파일 목록 가장자리에 놓으면 분할, 가운데에 놓으면 탭 이동.\nEsc로 취소합니다.", "拖放到文件列表边缘可拆分，放在中央可移动标签页。\n按 Esc 取消。", "ファイル一覧の端にドロップすると分割、中央にドロップするとタブを移動します。\nEsc でキャンセルします。"),
        ["Split left"] = ("왼쪽으로 분할", "向左拆分", "左に分割"),
        ["Split right"] = ("오른쪽으로 분할", "向右拆分", "右に分割"),
        ["Split top"] = ("위쪽으로 분할", "向上拆分", "上に分割"),
        ["Split bottom"] = ("아래쪽으로 분할", "向下拆分", "下に分割"),
        ["Move tab to pane {0}"] = ("영역 {0}(으)로 탭 이동", "将标签页移至窗格 {0}", "タブをペイン {0} に移動"),
        ["This tab is no longer available."] = ("더 이상 사용할 수 없는 탭입니다.", "此标签页已不可用。", "このタブは使用できなくなりました。"),
        ["Drop near a file-list edge to split.\nEsc cancels."] = ("파일 목록 가장자리에 놓으면 분할합니다.\nEsc로 취소합니다.", "拖放到文件列表边缘可拆分。\n按 Esc 取消。", "ファイル一覧の端にドロップすると分割します。\nEsc でキャンセルします。"),
        ["Maximum 4 panes.\nDrop in a pane's center to move the tab instead."] = ("영역은 최대 4개입니다.\n영역 가운데에 놓으면 탭을 이동합니다.", "最多 4 个窗格。\n请放在窗格中央以移动标签页。", "ペインは最大 4 つです。\nペインの中央にドロップするとタブを移動します。"),
        ["Destination has 32 tabs.\nClose a tab first."] = ("대상 영역에 탭이 32개 있습니다.\n먼저 탭을 닫으세요.", "目标窗格已有 32 个标签页。\n请先关闭一个标签页。", "移動先のペインにはタブが 32 個あります。\n先にタブを閉じてください。"),
        ["Session could not be saved: {0}"] = ("세션을 저장하지 못했습니다: {0}", "无法保存会话：{0}", "セッションを保存できませんでした：{0}"),
        ["Session could not be read. Saving is disabled to protect the original. Check {0} and restart."] = ("세션을 읽지 못했습니다. 원본 보호를 위해 저장을 중단했습니다. {0} 파일을 확인하고 다시 시작하세요.", "无法读取会话，已停止保存以保护原文件。请检查 {0} 并重新启动。", "セッションを読み込めません。元のファイルを保護するため保存を停止しました。{0} を確認して再起動してください。"),
        ["Your session could not be saved:\n\n{0}\n\nClose anyway?"] = ("세션을 저장하지 못했습니다:\n\n{0}\n\n그래도 닫으시겠습니까?", "无法保存会话：\n\n{0}\n\n仍要关闭吗？", "セッションを保存できませんでした：\n\n{0}\n\nこのまま閉じますか？"),
        ["Enter a folder path, not a file."] = ("파일이 아닌 폴더 경로를 입력하세요.", "请输入文件夹路径，而不是文件。", "ファイルではなくフォルダーのパスを入力してください。"),
        ["Could not open:\n{0}\n\n{1}"] = ("열지 못했습니다:\n{0}\n\n{1}", "无法打开：\n{0}\n\n{1}", "開けませんでした：\n{0}\n\n{1}"),
        ["Use the address bar to choose another folder, or retry with Go."] = ("주소창에서 다른 폴더를 선택하거나 이동 버튼으로 다시 시도하세요.", "请使用地址栏选择其他文件夹，或点击前往按钮重试。", "アドレス バーで別のフォルダーを選択するか、移動ボタンで再試行してください。"),
        ["Folder unavailable: {0}"] = ("폴더를 사용할 수 없습니다: {0}", "文件夹不可用：{0}", "フォルダーを使用できません：{0}"),
        ["Not a folder or recognized argument:\n{0}"] = ("폴더 또는 지원하는 인수가 아닙니다:\n{0}", "不是文件夹或有效参数：\n{0}", "フォルダーまたは認識できる引数ではありません：\n{0}"),
        ["Folder Splitter shortcuts"] = ("Folder Splitter 단축키", "Folder Splitter 快捷键", "Folder Splitter のショートカット"),
        ["Windows Explorer favorites could not be read."] = ("파일 탐색기의 즐겨찾기를 읽지 못했습니다.", "无法读取文件资源管理器收藏夹。", "エクスプローラーのお気に入りを読み取れませんでした。"),
        ["Legacy Explorer Links were unavailable."] = ("이전 탐색기 Links를 사용할 수 없습니다.", "旧版资源管理器 Links 不可用。", "旧エクスプローラーの Links を使用できませんでした。"),
        ["Explorer Quick Access was unavailable."] = ("탐색기 빠른 접근을 사용할 수 없습니다.", "资源管理器快速访问不可用。", "エクスプローラーのクイック アクセスを使用できませんでした。"),
        ["Some Explorer folders had no readable pin state and were skipped."] = ("일부 탐색기 폴더의 고정 상태를 읽을 수 없어 건너뛰었습니다.", "部分资源管理器文件夹的固定状态不可读，已跳过。", "一部のエクスプローラー フォルダーはピン留め状態を読み取れなかったため、スキップしました。"),
        ["Some legacy Explorer Links could not be read and were skipped."] = ("일부 이전 탐색기 Links를 읽지 못해 건너뛰었습니다.", "无法读取部分旧版资源管理器 Links，已跳过。", "一部の旧エクスプローラーの Links を読み取れなかったため、スキップしました。"),
        ["Some Explorer folders could not be read and were skipped."] = ("일부 탐색기 폴더를 읽지 못해 건너뛰었습니다.", "无法读取部分资源管理器文件夹，已跳过。", "一部のエクスプローラー フォルダーを読み取れなかったため、スキップしました。"),
        ["Legacy Explorer Links could not be read."] = ("이전 탐색기 Links를 읽지 못했습니다.", "无法读取旧版资源管理器 Links。", "旧エクスプローラーの Links を読み取れませんでした。"),
        ["Explorer Quick Access could not be read."] = ("탐색기 빠른 접근을 읽지 못했습니다.", "无法读取资源管理器快速访问。", "エクスプローラーのクイック アクセスを読み取れませんでした。"),
        ["Help"] = (
            """
            배치
            Ctrl+1 / Ctrl+2 / Ctrl+3 / Ctrl+4   영역 수
            Ctrl+Shift+3   왼쪽 하나, 오른쪽 둘
            F6   다음 영역
            Shift+F6   이전 영역
            Alt+1 / Alt+2 / Alt+3 / Alt+4   해당 번호의 영역으로 이동
            Ctrl+Shift+F11   상단 도구 모음 숨기기 / 표시·고정
            3 분할 옆 화살표에서 좌우 / 상하 2:1 배치를 선택합니다.
            구분선을 끌어 크기 조절; 균등 분할로 초기화합니다.

            탭
            탭을 파일 목록 가장자리로 끌면 분할, 가운데로 끌면 이동합니다.
            파란 미리보기로 대상을 확인하며 Esc로 취소합니다.
            키보드로는 탭 우클릭 > 탭 분할을 사용하세요.
            사용하지 않는 영역은 폴더를 열 때까지 비어 있습니다.
            Ctrl+T   빈 새 탭
            폴더 가운데 클릭 / Ctrl+더블 클릭 / Ctrl+Enter   백그라운드 탭에서 열기 (Ctrl+Shift는 앞에서 열기)
            사이드바·폴더 트리·경로·검색 결과는 가운데 클릭 또는 Ctrl+클릭으로 새 탭에서 엽니다.
            파일이나 폴더를 탭 가운데에 놓으면 그 탭의 폴더로 들어갑니다(같은 드라이브는 이동, 다른 드라이브는 복사, Ctrl 복사, Shift 이동).
            탭 사이나 탭 가장자리에 놓으면 새 탭에서 열고, 파일은 해당 폴더에서 선택합니다. 탭 위에 잠시 머무르면 전환합니다.
            폴더 우클릭 > 새 탭에서 열기   선택한 폴더를 백그라운드 탭에서 열기
            Ctrl+W / 가운데 클릭   탭 닫기
            빈 영역에서 Ctrl+W를 다시 누르면 해당 분할을 닫습니다.
            Ctrl+Shift+T   마지막으로 닫은 탭 또는 빈 분할 복원
            Ctrl+Tab / Ctrl+Shift+Tab   탭 전환
            Ctrl+Shift+PgUp / PgDn   탭을 왼쪽 / 오른쪽으로 이동 (그룹 경계에서 그룹에 추가 / 제외)
            Ctrl+Shift+F6   탭 막대로 키보드 포커스 이동
            Alt+Shift+C   현재 그룹에 새 탭 추가
            Alt+Shift+W   현재 그룹 닫기
            Apps / Shift+F10   포커스된 탭 또는 그룹의 메뉴 열기
            Enter / Space   포커스된 그룹 접기 / 펼치기

            탐색
            Ctrl+L / Alt+D   주소창
            PgUp / PgDn   주소창 검색 결과를 한 화면씩 이동
            Ctrl+F   폴더 내에서 찾기
            Ctrl+Shift+F   확장자 필터
            Alt+Left / Right / Up   뒤로, 앞으로, 상위 폴더
            마우스 뒤로 / 앞으로 버튼   포인터가 있는 영역에서 뒤로, 앞으로
            Win+Alt+E   어디서나 Folder Splitter 불러오기 (다시 누르면 알림 영역으로 숨기기)
            F5   새로고침
            Ctrl+D   현재 폴더 고정
            폴더를 즐겨찾기 목록에 끌어 놓거나 폴더 우클릭 > Folder Splitter 즐겨찾기에 추가로도 추가할 수 있습니다.
            주소창 옆 새로고침 버튼으로 폴더를 다시 읽습니다(F5). 폴더 선택 버튼은 폴더 선택 창을 엽니다.

            파일
            Windows 메뉴 및 영역 간 파일 끌어 놓기를 사용하세요.
            각 영역이나 창의 파일 목록에서 Ctrl+클릭으로 고른 파일·폴더를 함께 끌 수 있습니다.
            Ctrl+C / Ctrl+X / Ctrl+V   복사, 잘라내기, 붙여넣기
            F2   이름 바꾸기    |    Delete   휴지통으로
            Ctrl+Shift+N   새 폴더 만들기
            Ctrl+K   서버 연결 및 관리
            Enter   로컬 앱으로 열기 · Ctrl+S로 서버에 자동 저장 · F4로 내장 편집
            Ctrl+Shift+.   서버 숨김 항목 표시 또는 숨기기
            Ctrl+Z   현재 서버 폴더에서 방금 삭제한 항목 복원
            Shift+Delete   서버에서 영구 삭제 (복원 불가)
            Alt+P   미리보기 칸 표시/숨기기
            Ctrl+Shift+C   선택 항목 경로 복사
            Ctrl+Alt+C / Ctrl+Alt+X   선택 항목을 다른 영역으로 복사 / 이동
            Ctrl+Alt+O   현재 폴더를 다른 영역에서 열기

            탭, 즐겨찾기, 배치 및 언어는 로컬에 저장됩니다.
            영역 옵션에서 보기 방식 및 파일 탐색기에서 열기를 사용할 수 있습니다.
            """,
            """
            布局
            Ctrl+1 / Ctrl+2 / Ctrl+3 / Ctrl+4   窗格数量
            Ctrl+Shift+3   左侧一个，右侧两个
            F6   下一个窗格
            Shift+F6   上一个窗格
            Alt+1 / Alt+2 / Alt+3 / Alt+4   切换到对应编号的窗格
            Ctrl+Shift+F11   隐藏 / 显示并固定全局工具栏
            三窗格按钮旁的箭头提供左右 / 上下 2:1 布局。
            拖动分隔线调整大小；等分大小可重置。

            标签页
            将标签页拖到文件列表边缘以拆分，拖到中央以移动。
            蓝色预览显示目标，按 Esc 取消。
            也可通过标签页右键菜单 > 拆分标签页操作。
            未使用的窗格保持空白，直到打开文件夹。
            Ctrl+T   新建空白标签页
            文件夹中键点击 / Ctrl+双击 / Ctrl+Enter   在后台标签页打开（Ctrl+Shift 切换到前台）
            侧栏、文件夹树、路径和搜索结果支持中键点击或 Ctrl+点击打开新标签页。
            将文件或文件夹拖到标签页中部可放入该标签页的文件夹（同一驱动器移动，其他驱动器复制；Ctrl 复制，Shift 移动）。
            拖到标签页之间或标签页边缘可打开新标签页；文件会在所属文件夹中选中。悬停在标签页上可切换。
            右键点击文件夹 > 在新标签页中打开   在后台标签页打开选中的文件夹
            Ctrl+W / 中键点击   关闭标签页
            在空窗格中再次按 Ctrl+W 可关闭该窗格。
            Ctrl+Shift+T   恢复最后关闭的标签页或空窗格
            Ctrl+Tab / Ctrl+Shift+Tab   切换标签页
            Ctrl+Shift+PgUp / PgDn   向左 / 向右移动标签页（在组边界加入 / 移出组）
            Ctrl+Shift+F6   将键盘焦点移到标签栏
            Alt+Shift+C   在当前组中新建标签页
            Alt+Shift+W   关闭当前组
            Apps / Shift+F10   打开已聚焦标签页或组的菜单
            Enter / Space   折叠 / 展开已聚焦的组

            导航
            Ctrl+L / Alt+D   地址栏
            PgUp / PgDn   在地址栏搜索结果中向上或向下翻页
            Ctrl+F   筛选此文件夹
            Ctrl+Shift+F   按扩展名筛选
            Alt+Left / Right / Up   后退、前进、上级文件夹
            鼠标后退 / 前进键   在指针所在区域后退、前进
            Win+Alt+E   随时调出 Folder Splitter（再按一次隐藏到通知区域）
            F5   刷新
            Ctrl+D   固定当前文件夹
            也可将文件夹拖到收藏夹，或右键单击文件夹 > 添加到 Folder Splitter 收藏夹。
            地址栏旁的刷新按钮可重新读取文件夹 (F5)。选择文件夹按钮可打开文件夹选择器。

            文件
            使用 Windows 右键菜单，在窗格之间拖放文件。
            在各个窗格或窗口的文件列表中按 Ctrl 单击，可将选中的文件和文件夹一起拖动。
            Ctrl+C / Ctrl+X / Ctrl+V   复制、剪切、粘贴
            F2   重命名    |    Delete   移至回收站
            Ctrl+Shift+N   新建文件夹
            Ctrl+K   连接和管理服务器
            Enter   在本地应用中打开 · Ctrl+S 自动保存到服务器 · F4 使用内置编辑器
            Ctrl+Shift+.   显示或隐藏服务器隐藏项目
            Ctrl+Z   还原此服务器文件夹中刚删除的项目
            Shift+Delete   从服务器永久删除（不可还原）
            Alt+P   显示/隐藏预览窗格
            Ctrl+Shift+C   复制所选项目的路径
            Ctrl+Alt+C / Ctrl+Alt+X   将所选项目复制 / 移动到另一个区域
            Ctrl+Alt+O   在另一个区域中打开当前文件夹

            标签页、收藏、布局和语言保存在本地。
            窗格选项包含视图模式和在文件资源管理器中打开。
            """,
            """
            レイアウト
            Ctrl+1 / Ctrl+2 / Ctrl+3 / Ctrl+4   ペイン数
            Ctrl+Shift+3   左に 1 つ、右に 2 つ
            F6   次のペイン
            Shift+F6   前のペイン
            Alt+1 / Alt+2 / Alt+3 / Alt+4   その番号のペインへ移動
            Ctrl+Shift+F11   共通ツールバーを隠す / 表示して固定
            3 ペインの横の矢印から左右 / 上下 2:1 の配置を選べます。
            区切り線をドラッグしてサイズを調整し、均等サイズで元に戻します。

            タブ
            タブをファイル一覧の端にドラッグすると分割、中央にドラッグすると移動します。
            青いプレビューで移動先を確認でき、Esc でキャンセルします。
            キーボードではタブを右クリック > タブを分割 を使います。
            未使用のペインはフォルダーを開くまで空のままです。
            Ctrl+T   空の新しいタブ
            フォルダーを中クリック / Ctrl+ダブルクリック / Ctrl+Enter   背景タブで開く（Ctrl+Shift で前面に表示）
            サイドバー・ツリー・パンくず・検索結果は中クリックまたは Ctrl+クリックで新しいタブを開きます。
            ファイルやフォルダーをタブの中央にドロップすると、そのタブのフォルダーに入ります（同じドライブは移動、別のドライブはコピー、Ctrl でコピー、Shift で移動）。
            タブの間やタブの端にドロップすると新しいタブで開き、ファイルは親フォルダーで選択します。タブ上で待つと切り替わります。
            フォルダーを右クリック > 新しいタブで開く   選択したフォルダーを背景タブで開く
            Ctrl+W / 中クリック   タブを閉じる
            空のペインで Ctrl+W をもう一度押すと、そのペインを閉じます。
            Ctrl+Shift+T   最後に閉じたタブまたは空のペインを復元
            Ctrl+Tab / Ctrl+Shift+Tab   タブの切り替え
            Ctrl+Shift+PgUp / PgDn   タブを左 / 右へ移動（グループの境界で参加 / 解除）
            Ctrl+Shift+F6   タブバーにキーボードフォーカスを移動
            Alt+Shift+C   現在のグループに新しいタブを追加
            Alt+Shift+W   現在のグループを閉じる
            Apps / Shift+F10   フォーカス中のタブまたはグループのメニューを開く
            Enter / Space   フォーカス中のグループを折りたたむ / 展開

            ナビゲーション
            Ctrl+L / Alt+D   アドレス バー
            PgUp / PgDn   アドレス バーの検索結果を 1 ページずつ移動
            Ctrl+F   このフォルダーを絞り込む
            Ctrl+Shift+F   拡張子で絞り込む
            Alt+Left / Right / Up   戻る、進む、上のフォルダー
            マウスの戻る / 進むボタン   ポインターがあるペインで戻る、進む
            Win+Alt+E   どこからでも Folder Splitter を前面に（もう一度で通知領域に隠す）
            F5   最新の情報に更新
            Ctrl+D   現在のフォルダーをピン留め
            フォルダーをお気に入りにドロップするか、フォルダーを右クリック > Folder Splitter のお気に入りに追加でも追加できます。
            アドレス バー横の更新ボタンでフォルダーを再読み込みします (F5)。フォルダーを選択 ボタンでフォルダー選択ダイアログを開きます。

            ファイル
            Windows のコンテキスト メニューを使い、ペイン間でファイルをドラッグできます。
            各ペイン・ウィンドウの一覧で Ctrl+クリックしたファイルやフォルダーをまとめてドラッグできます。
            Ctrl+C / Ctrl+X / Ctrl+V   コピー、切り取り、貼り付け
            F2   名前の変更    |    Delete   ごみ箱へ移動
            Ctrl+Shift+N   新しいフォルダー
            Ctrl+K   サーバーに接続・管理
            Enter   ローカルアプリで開く · Ctrl+S で自動保存 · F4 で内蔵エディター
            Ctrl+Shift+.   サーバーの隠し項目の表示を切り替える
            Ctrl+Z   現在のサーバーフォルダーで削除を元に戻す
            Shift+Delete   サーバーから完全に削除（元に戻せません）
            Alt+P   プレビュー ウィンドウの表示/非表示
            Ctrl+Shift+C   選択した項目のパスをコピー
            Ctrl+Alt+C / Ctrl+Alt+X   選択した項目を別のペインへコピー / 移動
            Ctrl+Alt+O   現在のフォルダーを別のペインで開く

            タブ、お気に入り、レイアウト、言語はローカルに保存されます。
            ペイン オプションには表示モードと エクスプローラーで開く があります。
            """)
    };

    public string Help => Language == "en" ? """
        LAYOUT
        Ctrl+1 / Ctrl+2 / Ctrl+3 / Ctrl+4   Pane count
        Ctrl+Shift+3   One left, two right
        F6   Next pane
        Shift+F6   Previous pane
        Alt+1 / Alt+2 / Alt+3 / Alt+4   Go to that pane
        Ctrl+Shift+F11   Hide / show and pin the global toolbar
        The arrow beside 3 panes offers left/right and top/bottom 2:1 arrangements.
        Drag dividers to resize; Equal size resets them.

        TABS
        Drag a tab to a file-list edge to split; center to move.
        A blue preview shows the destination. Esc cancels.
        Right-click tab > Split tab is the keyboard alternative.
        Unused panes remain empty until you open a folder.
        Ctrl+T   New blank tab
        Folder middle-click / Ctrl+double-click / Ctrl+Enter   Open background tabs (Ctrl+Shift brings them forward)
        Sidebar, tree, breadcrumb and search results also accept middle-click or Ctrl+click.
        Drop files or folders on the middle of a tab to put them in its folder (same drive moves, another drive copies; Ctrl copies, Shift moves).
        Drop between tabs or on a tab's edge to open tabs; files open their folder with the file selected. Hover over a tab to switch.
        Folder right-click > Open in new tab   Open selected folders in background tabs
        Ctrl+W / middle-click   Close tab
        Press Ctrl+W again in an empty pane to close that split.
        Ctrl+Shift+T   Restore the last closed tab or empty pane
        Ctrl+Tab / Ctrl+Shift+Tab   Switch tabs
        Ctrl+Shift+PgUp / PgDn   Move tab left / right (join / leave a group at its boundary)
        Ctrl+Shift+F6   Focus the tab strip
        Alt+Shift+C   Add a new tab to the active group
        Alt+Shift+W   Close the active group
        Apps / Shift+F10   Open the focused tab or group menu
        Enter / Space   Collapse / expand the focused group

        NAVIGATION
        Ctrl+L / Alt+D   Address bar
        PgUp / PgDn   Move a page at a time in address bar results
        Ctrl+F   Filter this folder
        Ctrl+Shift+F   Filter by extension
        Alt+Left / Right / Up   Back, forward, parent
        Mouse back / forward buttons   Back, forward in the pane under the pointer
        Win+Alt+E   Bring Folder Splitter to the front from anywhere (again: hide to the notification area)
        F5   Refresh
        Ctrl+D   Pin current folder
        You can also drop folders on Favorites, or right-click a folder > Add to Folder Splitter favorites.
        The refresh button next to the address bar reloads the folder (F5). Choose folder opens the folder picker.

        FILES
        Use Windows context menus and drag files between panes.
        Ctrl-click files and folders in each pane or window to drag them together.
        Ctrl+C / Ctrl+X / Ctrl+V   Copy, cut, paste
        F2   Rename    |    Delete   Recycle
        Ctrl+Shift+N   New folder
        Ctrl+K   Connect to a server or manage servers
        Enter   Open locally · Ctrl+S to sync · F4 for the built-in editor
        Ctrl+Shift+.   Toggle hidden server items
        Ctrl+Z   Restore the last deletion in this server folder
        Shift+Delete   Delete permanently from the server (cannot be undone)
        Alt+P   Show / hide the preview pane
        Ctrl+Shift+C   Copy the selected items' paths
        Ctrl+Alt+C / Ctrl+Alt+X   Copy / move the selection to the other pane
        Ctrl+Alt+O   Open the current folder in the other pane

        Tabs, favorites, layout and language are saved locally.
        Pane options include view modes and Open in File Explorer.
        """ : T("Help");
}
