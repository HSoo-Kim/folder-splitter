import AppKit

/// Windows and sheets owned by one slice but opened from another. `AppDelegate` installs every
/// hook at launch, so callers never reference another slice's classes directly.
@MainActor
enum UIHooks {
    /// Get Info window for the items (Preview slice).
    static var showInfo: (([URL]) -> Void)?
    /// Batch rename sheet for the items, attached to the window (Models slice).
    static var presentBulkRename: (([URL], NSWindow) -> Void)?
    /// Opens items in a detached preview window (Preview slice).
    static var openPreviewWindow: ((URL) -> Void)?
    /// Opens SFTP Add/Edit server sheet (`profile == nil` adds a new server).
    static var presentSftpProfileEditor: ((SftpProfile?, NSWindow, ((SftpProfile) -> Void)?) -> Void)?
    /// Opens the SFTP Transfer confirmation/progress sheet.
    static var presentSftpTransfer: ((SftpTransferRequest, NSWindow, ((SftpTransferSummary) -> Void)?) -> Void)?
    /// Opens the built-in 4 MB SFTP text editor window (`alias`, `posixPath`).
    static var openSftpTextEditor: ((String, String) -> Void)?
    /// Opens a server file locally with Auto Save (`alias`, `posixPath`).
    static var openSftpLocalAutoSave: ((String, String) -> Void)?
    /// Opens the Extract Archive destination sheet.
    static var presentExtractDialog: ((URL, NSWindow, ((URL, Bool) -> Void)?) -> Void)?
    /// Opens the Custom Colors OKLCH palette sheet.
    static var presentCustomColors: ((NSWindow) -> Void)?
    /// Opens the Restore Favorites sheet.
    static var presentRestoreFavorites: ((NSWindow) -> Void)?
}
