import AppKit
import UniformTypeIdentifiers
import WebKit

// MARK: - Custom UTType for Markdown

extension UTType {
    static let nomdMarkdown = UTType(importedAs: "net.daringfireball.markdown")
}

// MARK: - Weak WKScriptMessageHandler Proxy (avoids retain cycles)

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(target: WKScriptMessageHandler) {
        self.target = target
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - WKWebView subclass supporting Finder drag-and-drop of .md files

private final class NomdWebView: WKWebView {
    private static let supportedExtensions: Set<String> = [
        "md", "markdown", "mdown", "mkd", "mkdn", "mdtxt", "mdtext", "txt"
    ]

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
    }

    private func droppedMarkdownURLs(from sender: NSDraggingInfo) -> [URL] {
        guard let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] else {
            return []
        }
        return urls.filter { url in
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
                return false
            }
            return Self.supportedExtensions.contains(url.pathExtension.lowercased())
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if !droppedMarkdownURLs(from: sender).isEmpty {
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if !droppedMarkdownURLs(from: sender).isEmpty {
            return true
        }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedMarkdownURLs(from: sender)
        guard !urls.isEmpty else {
            return super.performDragOperation(sender)
        }
        for url in urls {
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
        }
        return true
    }
}

// MARK: - Document Model (NSDocument)

@objc(MarkdownDocument)
final class MarkdownDocument: NSDocument {
    var markdownContent: String = ""
    private var savedContent: String = ""
    var suggestedUntitledFilename: String = ""
    private weak var mainWindowController: DocumentWindowController?

    override class var autosavesInPlace: Bool { false }

    override init() {
        super.init()
        suggestedUntitledFilename = Self.defaultDateFilename()
    }

    private static func defaultDateFilename() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return "\(formatter.string(from: Date())).md"
    }

    var isEmptyUntouchedUntitled: Bool {
        fileURL == nil && !isDocumentEdited && markdownContent.isEmpty
    }

    override var fileURL: URL? {
        didSet {
            mainWindowController?.syncMetadataToWeb(status: nil)
        }
    }

    override func makeWindowControllers() {
        let controller = DocumentWindowController(document: self)
        mainWindowController = controller
        addWindowController(controller)
    }

    override func data(ofType typeName: String) throws -> Data {
        Data(markdownContent.utf8)
    }

    override func read(from data: Data, ofType typeName: String) throws {
        let text: String
        if let utf8 = String(data: data, encoding: .utf8) {
            text = utf8
        } else if let utf16 = String(data: data, encoding: .utf16) {
            text = utf16
        } else if let latin1 = String(data: data, encoding: .isoLatin1) {
            text = latin1
        } else {
            throw NSError(
                domain: NSCocoaErrorDomain,
                code: NSFileReadInapplicableStringEncodingError,
                userInfo: [NSLocalizedDescriptionKey: "Could not decode text file."]
            )
        }
        markdownContent = text
        savedContent = text
        mainWindowController?.reloadDocumentInWeb(status: "Opened")
    }

    override func save(
        to url: URL,
        ofType typeName: String,
        for saveOperation: NSDocument.SaveOperationType,
        completionHandler: @escaping (Error?) -> Void
    ) {
        super.save(to: url, ofType: typeName, for: saveOperation) { [weak self] error in
            if error == nil, let self = self {
                DispatchQueue.main.async {
                    self.savedContent = self.markdownContent
                    self.updateChangeCount(.changeCleared)
                    self.mainWindowController?.syncMetadataToWeb(status: "Saved")
                }
            }
            completionHandler(error)
        }
    }

    override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        savePanel.allowedContentTypes = [.nomdMarkdown, .plainText]
        savePanel.allowsOtherFileTypes = true
        savePanel.isExtensionHidden = false

        if fileURL == nil {
            var name = suggestedUntitledFilename.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty {
                name = Self.defaultDateFilename()
            }
            let lower = name.lowercased()
            if !lower.hasSuffix(".md") && !lower.hasSuffix(".markdown") && !lower.hasSuffix(".txt") {
                name += ".md"
            }
            savePanel.nameFieldStringValue = name
        }
        return true
    }

    func contentDidChangeFromWeb(_ newContent: String) {
        markdownContent = newContent
        if newContent == savedContent {
            if isDocumentEdited {
                updateChangeCount(.changeCleared)
            }
            mainWindowController?.setStatus(fileURL != nil ? "Saved" : "")
        } else {
            if !isDocumentEdited {
                updateChangeCount(.changeDone)
            }
            mainWindowController?.setStatus("Edited")
        }
    }

    @objc func revealInFinder(_ sender: Any?) {
        guard let url = fileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(revealInFinder(_:)) {
            return fileURL != nil
        }
        return super.validateUserInterfaceItem(item)
    }
}

// MARK: - Window Controller hosting WKWebView

final class DocumentWindowController: NSWindowController, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, NSMenuItemValidation {
    private let webView: NomdWebView
    private var isWebReady = false
    private var currentViewMode: String = "both"

    private var markdownDocument: MarkdownDocument? {
        document as? MarkdownDocument
    }

    init(document: MarkdownDocument) {
        let config = WKWebViewConfiguration()
        let controller = WKUserContentController()

        // Isolate per-window localStorage in memory so multiple open documents
        // never clobber each other or pull stale web drafts.
        let earlyScriptSource = """
        (function() {
          window.__nomdDesktop = true;
          const mem = new Map();
          const shim = {
            getItem(k) { return mem.has(String(k)) ? mem.get(String(k)) : null; },
            setItem(k, v) { mem.set(String(k), String(v)); },
            removeItem(k) { mem.delete(String(k)); },
            clear() { mem.clear(); },
            key(i) { return Array.from(mem.keys())[i] ?? null; },
            get length() { return mem.size; }
          };
          try {
            Object.defineProperty(window, 'localStorage', { value: shim, configurable: true });
          } catch (_) {}
        })();
        """
        controller.addUserScript(WKUserScript(source: earlyScriptSource, injectionTime: .atDocumentStart, forMainFrameOnly: true))

        if let bridgeURL = Bundle.main.url(forResource: "desktop-bridge", withExtension: "js"),
           let bridgeSource = try? String(contentsOf: bridgeURL, encoding: .utf8) {
            controller.addUserScript(WKUserScript(source: bridgeSource, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }

        config.userContentController = controller
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs

        let webView = NomdWebView(frame: NSRect(x: 0, y: 0, width: 1120, height: 740), configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        self.webView = webView

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 440, height: 360)
        window.backgroundColor = NSColor(srgbRed: 0.980, green: 0.976, blue: 0.961, alpha: 1.0)
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        self.shouldCascadeWindows = true
        window.delegate = self

        let proxy = WeakScriptMessageHandler(target: self)
        controller.add(proxy, name: "nomd")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.autoresizingMask = [.width, .height]
        window.contentView = webView

        if let indexURL = Bundle.main.url(forResource: "index", withExtension: "html") {
            webView.loadFileURL(indexURL, allowingReadAccessTo: URL(fileURLWithPath: "/"))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "nomd")
    }

    func windowWillClose(_ notification: Notification) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "nomd")
    }

    // MARK: - View mode & zoom actions

    @objc func setEditView(_ sender: Any?) {
        setViewMode("edit")
    }

    @objc func setReadView(_ sender: Any?) {
        setViewMode("read")
    }

    @objc func setBothView(_ sender: Any?) {
        setViewMode("both")
    }

    private func setViewMode(_ mode: String) {
        guard isWebReady else { return }
        currentViewMode = mode
        webView.evaluateJavaScript("window.__nomdBridge && window.__nomdBridge.setViewMode('\(mode)');")
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(setEditView(_:)):
            menuItem.state = (currentViewMode == "edit") ? .on : .off
            return isWebReady
        case #selector(setReadView(_:)):
            menuItem.state = (currentViewMode == "read") ? .on : .off
            return isWebReady
        case #selector(setBothView(_:)):
            menuItem.state = (currentViewMode == "both") ? .on : .off
            return isWebReady
        default:
            return true
        }
    }

    @objc func zoomIn(_ sender: Any?) {
        webView.pageZoom = min(webView.pageZoom + 0.1, 2.5)
    }

    @objc func zoomOut(_ sender: Any?) {
        webView.pageZoom = max(webView.pageZoom - 0.1, 0.6)
    }

    @objc func resetZoom(_ sender: Any?) {
        webView.pageZoom = 1.0
    }

    // MARK: - Swift -> JS Bridge

    func reloadDocumentInWeb(status: String?) {
        guard isWebReady, let doc = markdownDocument else { return }
        let payload = buildMetadataPayload(doc: doc, status: status, includeContent: true)
        callJS(function: "loadDocument", payload: payload)
    }

    func syncMetadataToWeb(status: String?) {
        guard isWebReady, let doc = markdownDocument else { return }
        let payload = buildMetadataPayload(doc: doc, status: status, includeContent: false)
        callJS(function: "setMetadata", payload: payload)
    }

    func setStatus(_ text: String) {
        guard isWebReady else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: [text]),
              let arrJSON = String(data: data, encoding: .utf8),
              arrJSON.count >= 2 else { return }
        let literal = String(arrJSON.dropFirst().dropLast())
        webView.evaluateJavaScript("window.__nomdBridge && window.__nomdBridge.setStatus(\(literal));")
    }

    private func buildMetadataPayload(doc: MarkdownDocument, status: String?, includeContent: Bool) -> [String: Any] {
        var payload: [String: Any] = [
            "isSaved": doc.fileURL != nil,
            "filename": doc.fileURL?.lastPathComponent ?? doc.suggestedUntitledFilename,
            "displayPath": doc.fileURL.map { abbreviateHomePath($0.path) } ?? "",
            "baseURL": doc.fileURL?.deletingLastPathComponent().absoluteString ?? ""
        ]
        if let status = status {
            payload["status"] = status
        }
        if includeContent {
            payload["content"] = doc.markdownContent
        }
        return payload
    }

    private func abbreviateHomePath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private func callJS(function: String, payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.__nomdBridge && window.__nomdBridge.\(function)(\(json));")
    }

    // MARK: - WKScriptMessageHandler (JS -> Swift)

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "nomd",
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }

        switch type {
        case "ready":
            isWebReady = true
            if let mode = body["viewMode"] as? String {
                currentViewMode = mode
            }
            let initialStatus = markdownDocument?.fileURL != nil ? "Saved" : ""
            reloadDocumentInWeb(status: initialStatus)
            webView.evaluateJavaScript("window.__nomdBridge && window.__nomdBridge.focusEditor();")

        case "viewModeChanged":
            if let mode = body["mode"] as? String {
                currentViewMode = mode
            }

        case "contentChanged":
            if let content = body["content"] as? String {
                markdownDocument?.contentDidChangeFromWeb(content)
            }

        case "suggestedFilenameChanged":
            if let name = body["filename"] as? String {
                markdownDocument?.suggestedUntitledFilename = name
            }

        case "saveFile":
            markdownDocument?.save(nil)

        case "saveFileAs":
            markdownDocument?.saveAs(nil)

        case "openFile":
            NSDocumentController.shared.openDocument(nil)

        default:
            break
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        // Allow loading the bundled index.html itself.
        if let indexURL = Bundle.main.url(forResource: "index", withExtension: "html"),
           url.isFileURL && url.standardizedFileURL == indexURL.standardizedFileURL {
            decisionHandler(.allow)
            return
        }

        if navigationAction.navigationType == .linkActivated {
            if url.isFileURL {
                let ext = url.pathExtension.lowercased()
                if ["md", "markdown", "mdown", "mkd", "txt"].contains(ext),
                   FileManager.default.fileExists(atPath: url.path) {
                    NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
                } else {
                    NSWorkspace.shared.open(url)
                }
            } else {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
            return
        }

        decisionHandler(.allow)
    }

    // MARK: - WKUIDelegate (target="_blank" links & JS confirm/alert dialogs)

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            if url.isFileURL {
                let ext = url.pathExtension.lowercased()
                if ["md", "markdown", "mdown", "mkd", "txt"].contains(ext),
                   FileManager.default.fileExists(atPath: url.path) {
                    NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
                } else {
                    NSWorkspace.shared.open(url)
                }
            } else {
                NSWorkspace.shared.open(url)
            }
        }
        return nil
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        if let win = window {
            alert.beginSheetModal(for: win) { response in
                completionHandler(response == .alertFirstButtonReturn)
            }
        } else {
            completionHandler(alert.runModal() == .alertFirstButtonReturn)
        }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        if let win = window {
            alert.beginSheetModal(for: win) { _ in completionHandler() }
        } else {
            alert.runModal()
            completionHandler()
        }
    }
}

// MARK: - Custom Document Controller (auto-closes untouched empty untitled window on open)

final class NomdDocumentController: NSDocumentController {
    override func openDocument(
        withContentsOf url: URL,
        display displayDocument: Bool,
        completionHandler: @escaping (NSDocument?, Bool, Error?) -> Void
    ) {
        let emptyUntitled = documents.compactMap { $0 as? MarkdownDocument }
            .first { $0.isEmptyUntouchedUntitled }

        super.openDocument(withContentsOf: url, display: displayDocument) { document, alreadyOpen, error in
            if document != nil, let empty = emptyUntitled, empty !== document {
                empty.close()
            }
            completionHandler(document, alreadyOpen, error)
        }
    }
}

// MARK: - Application Delegate & Native Menu Bar

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let documentController = NomdDocumentController()

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Ensure our custom NSDocumentController is registered as .shared before
        // launch finishes so Finder open events route cleanly to MarkdownDocument.
        _ = documentController
        NSWindow.allowsAutomaticWindowTabbing = true
        buildMainMenu()
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    @objc private func openWebsite(_ sender: Any?) {
        if let url = URL(string: "https://nomd.dev") {
            NSWorkspace.shared.open(url)
        }
    }

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        // 1. App Menu (nomd)
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "nomd")
        appMenu.addItem(withTitle: "About nomd", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: "Services")
        servicesItem.submenu = servicesMenu
        appMenu.addItem(servicesItem)
        NSApp.servicesMenu = servicesMenu
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide nomd", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit nomd", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // 2. File Menu
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "New", action: #selector(NSDocumentController.newDocument(_:)), keyEquivalent: "n")
        fileMenu.addItem(withTitle: "Open…", action: #selector(NSDocumentController.openDocument(_:)), keyEquivalent: "o")
        let openRecentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        let openRecentMenu = NSMenu(title: "Open Recent")
        let setMenuNameSel = NSSelectorFromString("_setMenuName:")
        if openRecentMenu.responds(to: setMenuNameSel) {
            openRecentMenu.perform(setMenuNameSel, with: "NSRecentDocumentsMenu")
        }
        openRecentMenu.addItem(withTitle: "Clear Menu", action: #selector(NSDocumentController.clearRecentDocuments(_:)), keyEquivalent: "")
        openRecentItem.submenu = openRecentMenu
        fileMenu.addItem(openRecentItem)
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenu.addItem(withTitle: "Save", action: #selector(NSDocument.save(_:)), keyEquivalent: "s")
        let saveAs = fileMenu.addItem(withTitle: "Save As…", action: #selector(NSDocument.saveAs(_:)), keyEquivalent: "s")
        saveAs.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(withTitle: "Revert to Saved", action: #selector(NSDocument.revertToSaved(_:)), keyEquivalent: "")
        fileMenu.addItem(.separator())
        let revealItem = fileMenu.addItem(withTitle: "Reveal in Finder", action: #selector(MarkdownDocument.revealInFinder(_:)), keyEquivalent: "r")
        revealItem.keyEquivalentModifierMask = [.command, .shift]
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)

        // 3. Edit Menu
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let pasteMatch = editMenu.addItem(withTitle: "Paste and Match Style", action: #selector(NSTextView.pasteAsPlainText(_:)), keyEquivalent: "v")
        pasteMatch.keyEquivalentModifierMask = [.command, .option, .shift]
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        // 4. View Menu
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(withTitle: "Edit", action: #selector(DocumentWindowController.setEditView(_:)), keyEquivalent: "1")
        viewMenu.addItem(withTitle: "Read", action: #selector(DocumentWindowController.setReadView(_:)), keyEquivalent: "2")
        viewMenu.addItem(withTitle: "Edit+Read", action: #selector(DocumentWindowController.setBothView(_:)), keyEquivalent: "3")
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "Actual Size", action: #selector(DocumentWindowController.resetZoom(_:)), keyEquivalent: "0")
        viewMenu.addItem(withTitle: "Zoom In", action: #selector(DocumentWindowController.zoomIn(_:)), keyEquivalent: "=")
        viewMenu.addItem(withTitle: "Zoom Out", action: #selector(DocumentWindowController.zoomOut(_:)), keyEquivalent: "-")
        viewMenu.addItem(.separator())
        let fullScreen = viewMenu.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.command, .control]
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        // 5. Window Menu
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        // 6. Help Menu
        let helpItem = NSMenuItem()
        let helpMenu = NSMenu(title: "Help")
        let webItem = helpMenu.addItem(withTitle: "nomd Website (nomd.dev)", action: #selector(openWebsite(_:)), keyEquivalent: "")
        webItem.target = self
        helpItem.submenu = helpMenu
        mainMenu.addItem(helpItem)
        NSApp.helpMenu = helpMenu

        NSApp.mainMenu = mainMenu
    }
}

// MARK: - Entry Point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
