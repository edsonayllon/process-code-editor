import AppKit
import SwiftTerm
import SwiftUI

@main
@MainActor
enum Main {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

/// The space under the full-screen toolbar strip, which keeps its own height: AppKit stretches an
/// accessory to its 36 points while the menu bar is down, and the strip then grew a blank band
/// over the content each time the menu bar came down.
private final class StripSpace: NSView {
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(NSSize(width: size.width, height: Theme.barHeight - 40))
    }
}

/// One window on one folder.
final class WorkspaceWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    /// The top bar while it's in the title bar strip, in full screen.
    private var titleBar: NSView?
    /// Space under the full-screen toolbar strip that makes it as tall as the window's top bar.
    private var stripPadding: NSTitlebarAccessoryViewController?

    let workspace: Workspace
    var onClose: ((WorkspaceWindowController) -> Void)?

    init(workspace: Workspace) {
        self.workspace = workspace
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 800),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = workspace.name
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // An empty toolbar makes the title bar about as tall as the app's own bars; the window's
        // buttons are then moved onto the bars' middle (followSystemButtons).
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.backgroundColor = Theme.backgroundNS
        window.minSize = Workspace.minWindowSize
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.representedURL = workspace.root
        let hosting = NSHostingView(rootView: WorkspaceView(workspace: workspace))
        // The title bar is taller than the top bar since macOS 26, and SwiftUI leaves out what it
        // would draw in the title bar's safe area, the whole top bar. The content runs under the
        // title bar anyway, so it has no safe area there, nor in full screen, where WorkspaceView
        // places it below the strip itself.
        hosting.safeAreaRegions = []
        window.contentView = hosting
        window.center()
        if Workspace.remembersState { window.setFrameAutosaveName("workspace." + workspace.root.path) }
        super.init(window: window)
        window.delegate = self
        workspace.window = window
        followSystemButtons()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: The window's buttons

    /// Watches the window's close, minimise and zoom buttons for AppKit laying them out again.
    private var buttonObservers: [NSObjectProtocol] = []
    /// Set while the window goes into or out of full screen. AppKit moves the buttons into the
    /// toolbar's strip, a window of its own, and back, and they're left to it until it's done.
    private var changingMode = false

    /// Whether a settling pass is already queued for after AppKit's layout.
    private var settleQueued = false

    /// macOS centres the window's buttons 26 points from the top, the middle of its own 52 point
    /// title bar, whatever the toolbar holds: no item or toolbar style makes it place them lower.
    /// The app's top bar is taller than that, so the buttons are put on its middle line instead,
    /// and back there each time AppKit lays them out again. WindowButtonTests fails on a macOS
    /// that stops honouring it.
    private func followSystemButtons() {
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window?.standardWindowButton(kind) else { continue }
            button.postsFrameChangedNotifications = true
            buttonObservers.append(NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification, object: button, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.followLayout() }
                })
        }
        followLayout()
    }

    /// Moves the buttons at once, so they don't flicker through a live resize, and once more after
    /// AppKit's layout pass is over. When the toolbar is laid out again AppKit places them several
    /// times in one pass and can have the last word on one of them; the second move settles it.
    private func followLayout() {
        centreSystemButtons()
        guard !settleQueued else { return }
        settleQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            settleQueued = false
            centreSystemButtons()
            // Where the buttons end, for the room the top bar leaves them when the sidebar is
            // hidden. Told here rather than during AppKit's layout, and only when it moves.
            if let end = systemButtonsEnd, end != workspace.windowButtonsEnd { workspace.windowButtonsEnd = end }
        }
    }

    /// Puts each button's middle on the top bar's. A position, not a nudge, so running it again
    /// changes nothing. In full screen the bar draws buttons of its own (`WindowButtons`).
    private func centreSystemButtons() {
        guard let window, !workspace.isFullScreen, !changingMode else { return }
        let middle = window.frame.height - Theme.barHeight / 2
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(kind), let superview = button.superview else { continue }
            let y = superview.convert(NSPoint(x: 0, y: middle), from: nil).y - button.frame.height / 2
            if abs(button.frame.origin.y - y) > 0.25 { button.setFrameOrigin(NSPoint(x: button.frame.origin.x, y: y)) }
        }
    }

    /// How far in from the window's left edge the buttons end, while they're in the window.
    private var systemButtonsEnd: CGFloat? {
        guard let window, !workspace.isFullScreen, !changingMode else { return nil }
        let ends = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { kind -> CGFloat? in
            guard let button = window.standardWindowButton(kind), let superview = button.superview else { return nil }
            return superview.convert(button.frame, to: nil).maxX
        }
        return ends.max()
    }

    func windowDidResize(_ notification: Notification) { followLayout() }

    /// Asks about running terminals before the window goes. Unsaved files are kept as drafts and
    /// reopened with the folder, so one is asked about only if its draft couldn't be kept.
    func confirmClose() -> Bool {
        for document in workspace.documents where document.isDirty && !document.keepDraft(now: true) {
            workspace.activate(document)
            if !workspace.close(document) { return false }
        }
        let running = workspace.running
        if !running.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Close “\(workspace.name)”?"
            alert.informativeText = Workspace.runningWarning(running, closing: "the window")
            alert.addButton(withTitle: "Close")
            alert.addButton(withTitle: "Cancel")
            if alert.answer() != .alertFirstButtonReturn { return false }
        }
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { confirmClose() }

    // Undo outside an editor is for files: putting back what went to the Trash. Each editor
    // answers ⌘Z itself, from its own history, or from this one when a file went to the Trash
    // after its last edit (CodeTextView.undo).
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { workspace.fileUndo }

    @objc func undo(_ sender: Any?) { workspace.fileUndo.undo() }
    @objc func redo(_ sender: Any?) { workspace.fileUndo.redo() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            item.title = workspace.fileUndo.undoMenuItemTitle
            return workspace.fileUndo.canUndo
        case #selector(redo(_:)):
            item.title = workspace.fileUndo.redoMenuItemTitle
            return workspace.fileUndo.canRedo
        default:
            return true
        }
    }

    // In full screen the toolbar is a strip of its own across the top of the screen, a window in
    // front of this one. The app's top bar moves into that strip while the window is full screen,
    // with the window's buttons at its left, so the strip is the top bar and no row is spent on
    // the buttons alone. Hiding the toolbar there instead made the terminal's redraws reach the
    // screen several keystrokes at a time, so it stays.
    func windowWillEnterFullScreen(_ notification: Notification) {
        workspace.isFullScreen = true
        changingMode = true
        // The strip is 66 points tall with the unified toolbar, a wide band above and below the
        // bar's controls, and 40 with the compact one; an accessory under the compact one makes
        // it the bar's own height, so the bar looks the same in full screen as in a window.
        window?.toolbarStyle = .unifiedCompact
        // A full screen window comes through here again when another window is dragged onto its
        // Space in Mission Control to share it, and a second accessory then left a blank band
        // under the bar, which stayed after the other window left.
        guard stripPadding == nil else { return }
        let padding = NSTitlebarAccessoryViewController()
        let space = StripSpace(frame: NSRect(x: 0, y: 0, width: 1, height: Theme.barHeight - 40))
        padding.view = space
        padding.layoutAttribute = .bottom
        // Its own height, not the system's default for an accessory (see StripSpace).
        padding.automaticallyAdjustsSize = false
        padding.fullScreenMinHeight = Theme.barHeight - 40
        window?.addTitlebarAccessoryViewController(padding)
        stripPadding = padding
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        changingMode = false
        guard titleBar == nil, let window,
              let strip = window.childWindows?.first(where: { $0.className.contains("ToolbarFullScreen") }),
              let container = strip.contentView?.subviews.last(where: { !$0.isHidden && $0.frame.height > 0 }),
              let parent = container.superview else { return }
        // Over the system's title bar rather than as a toolbar item: the toolbar moves its items
        // aside when the menu bar comes down, and nothing in this bar should move.
        let bar = NSHostingView(rootView: TopBar(workspace: workspace, inTitleBar: true))
        // Pinned to the system's bar, so it follows the strip when the window shares its Space
        // with another; a frame set once stayed full width in a half-screen strip, and the bar's
        // right end was cut off.
        bar.sizingOptions = []
        bar.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(bar, positioned: .above, relativeTo: container)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bar.topAnchor.constraint(equalTo: container.topAnchor),
            bar.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        titleBar = bar
        setSystemButtons(hidden: true)
        // The content starts below the strip by its height, measured now it's in place.
        if strip.frame.height > 0 { workspace.stripHeight = strip.frame.height }
    }

    /// The top bar has the window's buttons of its own in full screen, always visible, so the
    /// system's, which come down with the menu bar, would be a second set under them.
    private func setSystemButtons(hidden: Bool) {
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window?.standardWindowButton(kind)?.isHidden = hidden
        }
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        changingMode = true
        leaveFullScreen()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        changingMode = false
        followLayout()
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        leaveFullScreen()
        changingMode = false
        followLayout()
    }

    /// The window stays full screen, but leaving had already taken the bar out of the strip and
    /// shown the system's buttons: it's set up for full screen again, as when it went in.
    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        guard window.styleMask.contains(.fullScreen) else {
            // Out after all: as when it leaves.
            return windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: window))
        }
        windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification, object: window))
        windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: window))
    }

    private func leaveFullScreen() {
        workspace.isFullScreen = false
        if let stripPadding, let index = window?.titlebarAccessoryViewControllers.firstIndex(of: stripPadding) {
            window?.removeTitlebarAccessoryViewController(at: index)
        }
        stripPadding = nil
        window?.toolbarStyle = .unified
        titleBar?.removeFromSuperview()
        titleBar = nil
        setSystemButtons(hidden: false)
    }

    func windowWillClose(_ notification: Notification) {
        buttonObservers.forEach(NotificationCenter.default.removeObserver)
        buttonObservers = []
        workspace.close()
        onClose?(self)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var controllers: [WorkspaceWindowController] = []
    private var welcomeWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private let defaults = UserDefaults.standard
    private var launchOptions = LaunchOptions()
    private var terminating = false

    private var workspace: Workspace? {
        let window = NSApp.keyWindow ?? NSApp.mainWindow
        // Only the window in front: with Settings or the welcome window in front, ⌘S does nothing and ⌘W closes that window.
        return (window?.windowController as? WorkspaceWindowController)?.workspace
    }

    // MARK: Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        launchOptions = LaunchOptions(arguments: Array(CommandLine.arguments.dropFirst()))
        // A window set up for a picture or a check leaves no trace in what the app remembers.
        Workspace.remembersState = launchOptions.snapshot == nil && !launchOptions.pressSidebarKey
        Workspace.openWorkspaces = { [weak self] in self?.controllers.map(\.workspace) ?? [] }
        Settings.shared.applyAppearance()
        if let appearance = launchOptions.appearance {
            NSApp.appearance = appearance == .system ? nil : NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        }
        let menu = buildMenu()
        NSApp.mainMenu = menu.main
        NSApp.windowsMenu = menu.windows
        LeanTerminalView.installShiftReturn()

        for folder in launchOptions.folders { open(folder) }
        if controllers.isEmpty {
            for path in defaults.stringArray(forKey: "openFolders") ?? [] where FileManager.default.fileExists(atPath: path) {
                open(URL(fileURLWithPath: path))
            }
        }
        if controllers.isEmpty { showWelcome() }
        NSApp.activate(ignoringOtherApps: true)
        // Not for a picture: a window offering an update would be in it.
        if launchOptions.snapshot == nil { AppUpdater.shared.start() }
        launchOptions.run(with: controllers.first)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { open(url) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showWelcome() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for controller in controllers where !controller.confirmClose() { return .terminateCancel }
        terminating = true
        if Workspace.remembersState { defaults.set(controllers.map(\.workspace.root.path), forKey: "openFolders") }
        controllers.forEach { $0.workspace.close() }
        Drafts.flush()
        return .terminateNow
    }

    // MARK: Windows

    /// Opens a folder in its own window, or a file in its folder's window.
    func open(_ url: URL) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return }
        let folder = (isDirectory.boolValue ? url : url.deletingLastPathComponent()).standardizedFileURL
        let controller: WorkspaceWindowController
        if let existing = controllers.first(where: { $0.workspace.root == folder })
            ?? (isDirectory.boolValue ? nil : controllers.first { url.standardizedFileURL.path.hasPrefix($0.workspace.root.path + "/") }) {
            controller = existing
        } else {
            controller = WorkspaceWindowController(workspace: Workspace(root: folder, launchAgent: Settings.shared.startAgentOnOpen && !launchOptions.plainShell))
            controller.onClose = { [weak self] closed in
                guard let self, !self.terminating else { return }
                self.controllers.removeAll { $0 === closed }
                if self.controllers.isEmpty { self.showWelcome() }
            }
            controllers.append(controller)
        }
        noteRecent(folder)
        welcomeWindow?.close()
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        if !isDirectory.boolValue { controller.workspace.open(url) }
    }

    private var recents: [URL] {
        (defaults.stringArray(forKey: "recentFolders") ?? [])
            .filter { FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    private func noteRecent(_ folder: URL) {
        guard Workspace.remembersState else { return }
        var paths = defaults.stringArray(forKey: "recentFolders") ?? []
        paths.removeAll { $0 == folder.path }
        paths.insert(folder.path, at: 0)
        defaults.set(Array(paths.prefix(12)), forKey: "recentFolders")
        ProjectStore.shared.noteOpened(folder)
    }

    /// The window a new window is: the projects on this Mac, to pick one from.
    private func showWelcome() {
        if welcomeWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 560),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "Projects"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.backgroundColor = Theme.backgroundNS
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 560, height: 360)
            ProjectStore.shared.openFolders = { [weak self] in self?.controllers.map(\.workspace.root.path) ?? [] }
            // The same windows a file's Trash asks about and closes tabs in.
            ProjectStore.shared.unsavedInWindows = { Workspace.unsavedCount(under: $0, in: Workspace.openWorkspaces()) }
            ProjectStore.shared.closeInWindows = { folder in Workspace.openWorkspaces().forEach { $0.closeTrashed(folder) } }
            window.contentView = NSHostingView(rootView: ProjectsView(
                isOpen: { [weak self] path in self?.controllers.contains { $0.workspace.root.path == path } ?? false },
                open: { [weak self] in self?.open($0) },
                chooseFolder: { [weak self] in self?.openFolder(nil) }))
            window.setContentSize(NSSize(width: 680, height: 560))
            window.center()
            if Workspace.remembersState { window.setFrameAutosaveName("projects") }
            welcomeWindow = window
        }
        ProjectStore.shared.search = ""
        ProjectStore.shared.refresh()
        welcomeWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func newWindow(_ sender: Any?) { showWelcome() }

    // MARK: Menu

    /// Whether a menu command is the app's own, which its item sends straight here rather than
    /// looking for a handler from the focused view up. On the way, a view or the window with a
    /// method of the same name (NSWindow has toggleSidebar(_:)) would answer instead, or turn the
    /// item off.
    nonisolated static func handlesItself(_ action: Selector) -> Bool {
        instancesRespond(to: action) && !NSObject.instancesRespond(to: action)
    }

    /// The menu bar, and its Window menu for `NSApp.windowsMenu`. Nothing is installed here.
    func buildMenu() -> (main: NSMenu, windows: NSMenu) {
        let main = NSMenu()
        var windows = NSMenu()
        func menu(_ title: String, _ build: (NSMenu) -> Void) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            build(menu)
            item.submenu = menu
            main.addItem(item)
        }
        @discardableResult
        func add(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            if let action, AppDelegate.handlesItself(action) { item.target = self }
            item.keyEquivalentModifierMask = modifiers
            item.tag = tag
            return item
        }

        menu("Process Code") { m in
            add(m, "About Process Code", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
            add(m, "Check for Updates…", #selector(checkForUpdates(_:)))
            m.addItem(.separator())
            add(m, "Settings…", #selector(showSettings(_:)), ",")
            m.addItem(.separator())
            add(m, "Hide Process Code", #selector(NSApplication.hide(_:)), "h")
            add(m, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
            add(m, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
            m.addItem(.separator())
            add(m, "Quit Process Code", #selector(NSApplication.terminate(_:)), "q")
        }
        menu("File") { m in
            add(m, "New Window", #selector(newWindow(_:)), "n", [.command, .shift])
            add(m, "New File…", #selector(newFile(_:)), "n")
            add(m, "Open Folder…", #selector(openFolder(_:)), "o")
            let recent = add(m, "Open Recent", nil)
            recent.submenu = NSMenu(title: "Open Recent")
            recent.submenu?.delegate = recentMenuDelegate
            m.addItem(.separator())
            add(m, "Go to File…", #selector(goToFile(_:)), "p")
            m.addItem(.separator())
            add(m, "Save", #selector(save(_:)), "s")
            add(m, "Close Tab", #selector(closeTab(_:)), "w")
            add(m, "Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift])
        }
        menu("Edit") { m in
            add(m, "Undo", Selector(("undo:")), "z")
            add(m, "Redo", Selector(("redo:")), "z", [.command, .shift])
            m.addItem(.separator())
            add(m, "Cut", #selector(NSText.cut(_:)), "x")
            add(m, "Copy", #selector(NSText.copy(_:)), "c")
            add(m, "Paste", #selector(NSText.paste(_:)), "v")
            add(m, "Select All", #selector(NSText.selectAll(_:)), "a")
            m.addItem(.separator())
            add(m, "Find…", #selector(NSTextView.performFindPanelAction(_:)), "f", tag: 1)
            add(m, "Find Next", #selector(NSTextView.performFindPanelAction(_:)), "g", tag: 2)
            add(m, "Find Previous", #selector(NSTextView.performFindPanelAction(_:)), "g", [.command, .shift], tag: 3)
            m.addItem(.separator())
            add(m, "Toggle Comment", #selector(CodeTextView.toggleComment(_:)), "/")
        }
        menu("View") { m in
            add(m, "Fill Window with Terminal", #selector(toggleTerminalMaximized(_:)), "j")
            add(m, "Show Terminal", #selector(toggleTerminal(_:)), "j", [.command, .shift])
            add(m, "Show Sidebar", #selector(showOrHideSidebar(_:)), "b")
            add(m, "Show Changes", #selector(toggleChanges(_:)), "g", [.command, .control])
            add(m, "Hide Margins", #selector(toggleMargins(_:)), "m", [.command, .shift])
            m.addItem(.separator())
            add(m, "Cycle Source and Preview", #selector(cyclePreview(_:)), "v", [.command, .shift])
            add(m, "Move Tab to the Side", #selector(toggleSide(_:)), "\\")
            m.addItem(.separator())
            add(m, "Next Tab", #selector(nextTab(_:)), "]", [.command, .shift])
            add(m, "Previous Tab", #selector(previousTab(_:)), "[", [.command, .shift])
            m.addItem(.separator())
            add(m, "Bigger Text", #selector(biggerText(_:)), "+")
            add(m, "Smaller Text", #selector(smallerText(_:)), "-")
            add(m, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        }
        menu("Terminal") { m in
            add(m, "Start Agent", #selector(startAgent(_:)), "a", [.command, .shift])
            add(m, "New Terminal Tab", #selector(newTerminal(_:)), "t")
            add(m, "Close Terminal Tab", #selector(closeTerminal(_:)))
            m.addItem(.separator())
            add(m, "Clear", #selector(clearTerminal(_:)), "k")
        }
        menu("Window") { m in
            add(m, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
            add(m, "Zoom", #selector(NSWindow.performZoom(_:)))
            windows = m
        }
        return (main, windows)
    }

    private lazy var recentMenuDelegate = RecentMenuDelegate { [weak self] in self?.recents ?? [] } open: { [weak self] in self?.open($0) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let workspace = self.workspace
        switch item.action {
        case #selector(toggleTerminalMaximized(_:)):
            item.title = workspace?.terminalMaximized == true && workspace?.terminalVisible == true ? "Bring Back the Editor" : "Fill Window with Terminal"
            return workspace.map { !$0.documents.isEmpty } ?? false
        case #selector(toggleTerminal(_:)):
            item.title = workspace?.terminalVisible == true ? "Hide Terminal" : "Show Terminal"
            return workspace.map { !$0.documents.isEmpty } ?? false
        case #selector(showOrHideSidebar(_:)):
            item.title = workspace?.sidebarVisible == true ? "Hide Sidebar" : "Show Sidebar"
            return workspace != nil
        case #selector(toggleMargins(_:)):
            item.title = Settings.shared.margins ? "Hide Margins" : "Show Margins"
            return workspace != nil
        case #selector(toggleChanges(_:)):
            item.title = workspace?.sidebarMode == .changes ? "Show Files" : "Show Changes"
            return workspace != nil
        case #selector(startAgent(_:)):
            item.title = "Start \(Settings.shared.agent?.name ?? "Agent")"
            return workspace != nil
        case #selector(checkForUpdates(_:)):
            return AppUpdater.shared.canCheck
        case #selector(save(_:)):
            return workspace?.focusedDocument?.kind == .text
        case #selector(closeTab(_:)):
            // With no file open, or another window in front, ⌘W closes the window, as elsewhere on the Mac.
            let tab = workspace?.focusedDocument != nil
            item.title = tab ? "Close Tab" : "Close Window"
            return tab || NSApp.keyWindow?.styleMask.contains(.closable) == true
        case #selector(cyclePreview(_:)):
            return workspace?.focusedDocument?.hasPreview == true
        case #selector(toggleSide(_:)):
            // The file at the side goes back to being a tab; any other goes to the side.
            let atSide = workspace?.sideDocument != nil && workspace?.focusedDocument === workspace?.sideDocument
            item.title = atSide ? "Close Side Pane" : "Move Tab to the Side"
            return workspace.map { $0.editorShown && (atSide || $0.documents.count > 1) } ?? false
        case #selector(closeTerminal(_:)), #selector(clearTerminal(_:)):
            return workspace?.activeTerminal != nil
        case #selector(newFile(_:)), #selector(goToFile(_:)), #selector(newTerminal(_:)), #selector(nextTab(_:)), #selector(previousTab(_:)):
            return workspace != nil
        default:
            return true
        }
    }

    // MARK: Actions

    @objc func showSettings(_ sender: Any?) {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Settings"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView())
            window.setContentSize(window.contentView?.fittingSize ?? NSSize(width: 460, height: 420))
            window.center()
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func checkForUpdates(_ sender: Any?) { AppUpdater.shared.check() }

    @objc func openFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        let projects = URL(fileURLWithPath: ProjectStore.shared.rootPath)
        if recents.isEmpty, FileManager.default.fileExists(atPath: projects.path) { panel.directoryURL = projects }
        if panel.choose() == .OK, let url = panel.url { open(url) }
    }

    @objc func newFile(_ sender: Any?) { workspace?.newItem(directory: false) }

    @objc func goToFile(_ sender: Any?) {
        guard let workspace else { return }
        workspace.sidebarVisible = true
        DispatchQueue.main.async { workspace.filterFocusToken += 1 }
    }

    @objc func save(_ sender: Any?) { workspace?.saveActive() }

    @objc func closeTab(_ sender: Any?) {
        if let workspace, let document = workspace.focusedDocument { workspace.close(document) } else { NSApp.keyWindow?.performClose(sender) }
    }

    @objc func toggleTerminalMaximized(_ sender: Any?) { workspace?.toggleTerminalMaximized() }
    @objc func toggleTerminal(_ sender: Any?) { workspace?.toggleTerminal() }
    // Not toggleSidebar(_:), NSWindow's own name for split-view sidebars, though the menu item now
    // points here directly (buildMenu).
    @objc func showOrHideSidebar(_ sender: Any?) { workspace?.sidebarVisible.toggle() }
    @objc func toggleMargins(_ sender: Any?) { Settings.shared.margins.toggle() }

    @objc func toggleChanges(_ sender: Any?) {
        guard let workspace else { return }
        workspace.sidebarVisible = true
        workspace.sidebarMode = workspace.sidebarMode == .changes ? .files : .changes
    }

    @objc func cyclePreview(_ sender: Any?) {
        guard let document = workspace?.focusedDocument, document.hasPreview else { return }
        let modes = Document.Mode.allCases
        document.mode = modes[(modes.firstIndex(of: document.mode)! + 1) % modes.count]
    }

    /// ⌘\ puts the tab beside the next one, or with the keyboard in the side pane, closes that pane.
    @objc func toggleSide(_ sender: Any?) {
        guard let workspace, let document = workspace.focusedDocument else { return }
        if document === workspace.sideDocument { workspace.closeSide() } else { workspace.open(document.url, toSide: true) }
    }

    private var terminalHasFocus: Bool { NSApp.keyWindow?.firstResponder is LeanTerminalView }

    /// ⇧⌘] and ⇧⌘[ move through the tabs of whichever pane has the keyboard.
    @objc func nextTab(_ sender: Any?) { cycleTab(1) }
    @objc func previousTab(_ sender: Any?) { cycleTab(-1) }

    private func cycleTab(_ offset: Int) {
        guard let workspace else { return }
        if terminalHasFocus || !workspace.editorShown { workspace.selectAdjacentTerminal(offset) } else { workspace.selectAdjacentDocument(offset) }
    }

    @objc func biggerText(_ sender: Any?) { Settings.shared.changeFontSize(by: 1) }
    @objc func smallerText(_ sender: Any?) { Settings.shared.changeFontSize(by: -1) }

    @objc func startAgent(_ sender: Any?) { workspace?.startAgent() }
    @objc func newTerminal(_ sender: Any?) { workspace?.newTerminal() }

    @objc func closeTerminal(_ sender: Any?) {
        if let workspace, let session = workspace.activeTerminal { workspace.close(session) }
    }

    /// Clears the screen and its history, then has the program redraw (Control-L).
    @objc func clearTerminal(_ sender: Any?) {
        guard let session = workspace?.activeTerminal else { return }
        session.view.feed(text: "\u{1b}[2J\u{1b}[3J\u{1b}[H")
        session.view.send(data: [0x0c][...])
    }
}

/// Fills File › Open Recent each time it opens.
final class RecentMenuDelegate: NSObject, NSMenuDelegate {
    private let recents: () -> [URL]
    private let open: (URL) -> Void

    init(recents: @escaping () -> [URL], open: @escaping (URL) -> Void) {
        self.recents = recents
        self.open = open
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for url in recents() {
            let item = menu.addItem(withTitle: url.lastPathComponent, action: #selector(pick(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.toolTip = url.path
        }
    }

    @objc private func pick(_ item: NSMenuItem) {
        if let url = item.representedObject as? URL { open(url) }
    }
}
