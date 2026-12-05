import AppKit
import Combine
import SwiftUI

/// One visible line of the file tree.
struct TreeRow: Identifiable, Equatable {
    let url: URL
    let relativePath: String
    let isDirectory: Bool
    let depth: Int
    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

/// Which file each pane shows: the main pane, and the one beside it when two files are being
/// compared. A file is in one pane at most, since a text file has a single editor.
struct Panes: Equatable {
    var active: String?
    var side: String?

    /// Shows a file, in the main pane or at the side. `ids` are the open files, in tab order.
    mutating func show(_ id: String, toSide: Bool, among ids: [String]) {
        guard toSide, let active else {
            // A file already at the side stays there: it's on screen.
            if side != id { active = id }
            return
        }
        if active == id {
            // It moves across, and the main pane takes what was at the side, or the tab next to
            // it. With no other file open there's nothing to put beside it.
            guard let other = side ?? Panes.neighbour(of: id, in: ids) else { return }
            self.active = other
        }
        side = id
    }

    /// Takes a file that's being closed out of its pane. `ids` still has it.
    mutating func remove(_ id: String, from ids: [String]) {
        if side == id { side = nil }
        guard active == id else { return }
        // The tab next to it, or with no other, the file at the side, which is then alone.
        active = Panes.neighbour(of: id, in: ids.filter { $0 != side }) ?? side
        if active == side { side = nil }
    }

    /// The tab that takes a closing tab's place: the one after it, or the last.
    private static func neighbour(of id: String, in ids: [String]) -> String? {
        guard let index = ids.firstIndex(of: id) else { return ids.last }
        let rest = ids.filter { $0 != id }
        return rest.isEmpty ? nil : rest[min(index, rest.count - 1)]
    }
}

enum SidebarMode: String {
    case files, changes
}

/// Everything about one open folder: its file tree and git status, the open files, the terminal
/// tabs and how the window is divided.
@MainActor
final class Workspace: ObservableObject {
    let root: URL
    var name: String { root.lastPathComponent }

    // Sidebar
    @Published var rows: [TreeRow] = []
    @Published var git = GitStatus()
    @Published var sidebarMode = SidebarMode.files
    @Published var sidebarVisible = true {
        didSet {
            // Shown again in a window narrowed while it was hidden, it gives way to the content.
            if sidebarVisible { fitSidebar() }
            keepRoomForContent()
            // Set again to what it already was (Go to File showing a sidebar that's shown).
            guard sidebarShown != sidebarVisible else { return }
            // With no window on screen (a test), or under Reduce Motion, it switches at once.
            guard window?.isVisible == true, let slide = Theme.sidebarSlide() else {
                withAnimation(nil) { sidebarShown = sidebarVisible }
                return
            }
            slides += 1
            let id = slides
            sidebarSliding = true
            withAnimation(slide) { sidebarShown = sidebarVisible }
            // It ends a little after the animation, which starts with the next frame. Not in the
            // animation's completion: a slide that turns another back halfway reports its completion
            // at once. A toggle halfway starts the wait over, and the old one's end is ignored.
            DispatchQueue.main.asyncAfter(deadline: .now() + Theme.sidebarSlideDuration + 0.1) { [weak self] in
                self?.endSlide(id)
            }
        }
    }
    // Three views of the sidebar, each for its own readers:
    // - `sidebarVisible`: what was asked for. The menus, buttons and help read it, and the window's
    //   least width follows it.
    // - `sidebarShown`: where the layout has the sidebar. It follows `sidebarVisible` in an animated
    //   step of its own, so whatever shows or hides it (⌘B, its buttons, the menus), the sidebar
    //   slides and everything placed by it moves with it. It's here rather than in the view because
    //   the top bar in full screen is in a hosting view of its own.
    // - `sidebarSliding`: what can't move with it frame by frame waits until it has arrived.
    @Published private(set) var sidebarShown = true
    /// The sidebar is on its way in or out. Meanwhile the terminal keeps its width, so what runs in it
    /// is resized once rather than sent a new size on every frame, and the sidebar's resize handle
    /// and focus mode wait for it to arrive.
    @Published private(set) var sidebarSliding = false
    private var slides = 0
    private func endSlide(_ id: Int) {
        if slides == id { sidebarSliding = false }
    }
    /// The sidebar has slid all the way in, where its resize handle goes.
    var sidebarArrived: Bool { sidebarShown && !sidebarSliding }
    @Published var sidebarWidth: CGFloat = 256 { didSet { keepRoomForContent() } }
    /// In full screen the window's buttons and the top bar are in a strip above the content.
    @Published var isFullScreen = false
    /// How tall the title bar strip is in full screen, which the content starts below: the bar's
    /// height, as the window sets it up (`WorkspaceWindowController`), until the strip can be measured.
    @Published var stripHeight = Theme.barHeight
    /// How far in from the window's left edge its close, minimise and zoom buttons end, as AppKit
    /// places them (WorkspaceWindowController.centreSystemButtons). 79 on macOS 27: 19 in, 23 apart.
    @Published var windowButtonsEnd: CGFloat = 79
    @Published var selectedPath: String?
    @Published var filter = "" { didSet { updateFilter() } }
    @Published var filterResults: [String] = []
    @Published var filterFocusToken = 0
    private var expanded: Set<String> = []
    private var allFiles: [String]?

    // Files
    @Published var documents: [Document] = []
    @Published var activeDocumentID: String?
    /// The file shown beside the active one, to compare the two.
    @Published var sideDocumentID: String?

    // Terminal
    @Published var terminals: [TerminalSession] = []
    @Published var activeTerminalID: UUID?
    @Published var terminalVisible = true
    /// The terminal fills the window and the editor is put away.
    @Published var terminalMaximized = false
    /// The terminal's share of the height when it's shown with the editor.
    @Published var terminalFraction: CGFloat = 0.4
    @Published var terminalFocusToken = 0

    private var watcher: FileWatcher?
    private var gitRefreshing = false
    private var gitRefreshPending = false
    /// What's waiting for git before its Trash question, so a second click doesn't ask twice.
    private(set) var trashing: Set<String> = []
    private var documentObservers: [String: AnyCancellable] = [:]
    private let defaults = UserDefaults.standard
    /// The window this folder is open in.
    weak var window: NSWindow? {
        didSet {
            // A sidebar width kept from a wider window gives way to the content in this one.
            fitSidebar()
            keepRoomForContent()
        }
    }

    /// The narrowest the window may be: the sidebar and the content's least width
    /// (`Theme.minContentWidth`), so the window can't be made too narrow for the top bar.
    static let minWindowSize = NSSize(width: 720, height: 420)
    /// Narrows the sidebar to leave the content its least width in the window as it is: raising
    /// the window's `minSize` doesn't widen a window that's already narrower.
    private func fitSidebar() {
        if let window, sidebarWidth > window.frame.width - Theme.minContentWidth {
            sidebarWidth = max(200, window.frame.width - Theme.minContentWidth)
        }
    }
    private func keepRoomForContent() {
        let width = (sidebarVisible ? sidebarWidth : 0) + Theme.minContentWidth
        window?.minSize = NSSize(width: max(Workspace.minWindowSize.width, width), height: Workspace.minWindowSize.height)
    }
    /// Undo for what's done to files in the sidebar (moving them to the Trash). Each editor keeps
    /// its own history for its text.
    let fileUndo = ClockedUndoManager()

    var activeDocument: Document? { documents.first { $0.id == activeDocumentID } }
    var sideDocument: Document? { documents.first { $0.id == sideDocumentID } }
    /// The file the keyboard is in: the one at the side while its editor is being typed in,
    /// otherwise the active one. Save and Close Tab act on it.
    var focusedDocument: Document? {
        if let side = sideDocument, let view = side.editor?.textView, view.window?.firstResponder === view { return side }
        return activeDocument
    }
    private var panes: Panes {
        get { Panes(active: activeDocumentID, side: sideDocumentID) }
        set {
            if newValue.active != activeDocumentID { activeDocumentID = newValue.active }
            if newValue.side != sideDocumentID { sideDocumentID = newValue.side }
        }
    }
    var activeTerminal: TerminalSession? { terminals.first { $0.id == activeTerminalID } }
    /// The editor is on screen: there's a file open and the terminal isn't covering it.
    var editorShown: Bool { !documents.isEmpty && !(terminalVisible && terminalMaximized) }

    // Focus mode

    /// Focus mode: with the sidebar hidden and the terminal filling the window or the screen,
    /// the bars fade away and the terminal is all there is, until the pointer goes to them. The
    /// spotlight setting turns it off.
    nonisolated static func focusMode(sidebarVisible: Bool, editorShown: Bool, spotlight: Bool = true) -> Bool {
        spotlight && !sidebarVisible && !editorShown
    }

    /// The terminal is alone, where the spotlight button does something.
    /// It starts once the sidebar has slid out, and ends as soon as it's asked back.
    var focusModePossible: Bool { Workspace.focusMode(sidebarVisible: sidebarVisible || sidebarSliding, editorShown: editorShown) }
    var inFocusMode: Bool { focusModePossible && Settings.shared.spotlight }
    /// The pointer is on one of the bars (or was a moment ago), which shows them in focus mode.
    @Published var barsRevealed = false
    /// The bars are faded out. They keep their places, so the terminal never changes size.
    var barsHidden: Bool { inFocusMode && !barsRevealed }
    /// Keeps the bars shown whatever the pointer does, to compare focus mode with them shown.
    var keepBarsShown = false
    private let barAreas = NSHashTable<BarHoverView>.weakObjects()
    private var barCheck: Timer?

    init(root: URL, launchAgent: Bool = Settings.shared.startAgentOnOpen) {
        self.root = root.standardizedFileURL
        let saved = Workspace.remembersState ? defaults.dictionary(forKey: stateKey) ?? [:] : [:]
        expanded = Set(saved["expanded"] as? [String] ?? [])
        if let width = defaults.object(forKey: "sidebarWidth") as? Double { sidebarWidth = width }
        if let fraction = defaults.object(forKey: "terminalFraction") as? Double { terminalFraction = fraction }

        reloadTree()
        refreshGit()
        watcher = FileWatcher(root: self.root) { [weak self] paths in self?.filesChanged(paths) }

        for path in saved["documents"] as? [String] ?? [] {
            let url = self.root.appendingPathComponent(path)
            if FileManager.default.fileExists(atPath: url.path) { add(Document(url: url)) }
        }
        restoreDrafts()
        activeDocumentID = (saved["active"] as? String).flatMap { path in documents.first { relativePath(of: $0.url) == path }?.id } ?? documents.first?.id
        if let side = (saved["side"] as? String).flatMap({ path in documents.first { relativePath(of: $0.url) == path }?.id }), side != activeDocumentID {
            sideDocumentID = side
        }
        terminalMaximized = documents.isEmpty || (saved["terminalMaximized"] as? Bool ?? false)
        // The agent that starts with the folder carries on where its last conversation here left
        // off. One started later, in a new tab, starts fresh.
        let agent = launchAgent ? Settings.shared.agent : nil
        newTerminal(agent: agent, resume: Workspace.remembersState && Settings.shared.continueConversation
                    && agent?.hasConversation(in: self.root) == true, startedWithFolder: true)
    }

    func close() {
        barCheck?.invalidate()
        // Unsaved text stays as drafts, and the tabs that hold it are reopened with the folder.
        documents.forEach { $0.keepDraft() }
        saveState()
        watcher?.stop()
        terminals.forEach { $0.terminate() }
        terminals = []
    }

    // MARK: Showing the bars in focus mode

    func registerBarArea(_ area: BarHoverView) {
        barAreas.add(area)
        if area.containsPointer { pointerEnteredBar() }
    }

    /// Shows the bars, and from then on looks every moment for the pointer to have left them.
    /// The look, not the bars' own exit events, is what hides them: an exit can go missing, as
    /// when the strip goes with the pointer in it. Leaving one bar for the other in between two
    /// looks doesn't flicker, and the look runs only in the run loop's default mode, so it waits
    /// while a menu from a bar is open.
    func pointerEnteredBar() {
        if !barsRevealed { barsRevealed = true }
        guard barCheck == nil else { return }
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkBars() }
        }
        RunLoop.main.add(timer, forMode: .default)
        barCheck = timer
    }

    private func checkBars() {
        if keepBarsShown || barAreas.allObjects.contains(where: \.containsPointer) { return }
        barCheck?.invalidate()
        barCheck = nil
        barsRevealed = false
    }

    // MARK: State kept between launches

    /// Reopens the files that had unsaved changes when the window closed or the app quit, with
    /// those changes, still unsaved. A file that's gone from disk comes back with its text, and
    /// saving it puts it back.
    private func restoreDrafts() {
        guard Workspace.remembersState else { return }
        for draft in Drafts.all(root: root) {
            let document: Document
            if let open = documents.first(where: { $0.url.standardizedFileURL.path == draft.path }) {
                document = open
            } else {
                document = Document(url: URL(fileURLWithPath: draft.path), draft: draft.text)
                add(document)
            }
            document.restore(draft)
        }
    }

    private var stateKey: String { "workspace." + root.path }

    /// False while the app is only being photographed.
    static var remembersState = true

    func saveState() {
        guard Workspace.remembersState else { return }
        defaults.set([
            "expanded": Array(expanded),
            "documents": documents.map { relativePath(of: $0.url) },
            "active": activeDocument.map { relativePath(of: $0.url) } ?? "",
            "side": sideDocument.map { relativePath(of: $0.url) } ?? "",
            "terminalMaximized": terminalMaximized,
        ] as [String: Any], forKey: stateKey)
        defaults.set(Double(sidebarWidth), forKey: "sidebarWidth")
        defaults.set(Double(terminalFraction), forKey: "terminalFraction")
    }

    func relativePath(of url: URL) -> String {
        let path = url.standardizedFileURL.path
        return path.hasPrefix(root.path + "/") ? String(path.dropFirst(root.path.count + 1)) : path
    }

    // MARK: File tree

    nonisolated static let hiddenNames: Set<String> = [".git", ".DS_Store"]

    func isExpanded(_ row: TreeRow) -> Bool { expanded.contains(row.relativePath) }

    func toggle(_ row: TreeRow) {
        if !expanded.insert(row.relativePath).inserted { expanded.remove(row.relativePath) }
        reloadTree()
    }

    /// Rebuilds the visible rows: the root's contents, and those of every expanded folder.
    func reloadTree() {
        var rows: [TreeRow] = []
        func list(_ directory: URL, depth: Int) {
            let contents = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            let entries = contents
                .filter { !Workspace.hiddenNames.contains($0.lastPathComponent) }
                .map { (url: $0, isDirectory: (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false) }
                .sorted {
                    if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                    return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
                }
            for entry in entries {
                let row = TreeRow(url: entry.url, relativePath: relativePath(of: entry.url), isDirectory: entry.isDirectory, depth: depth)
                rows.append(row)
                if entry.isDirectory, expanded.contains(row.relativePath) { list(entry.url, depth: depth + 1) }
            }
        }
        list(root, depth: 0)
        if rows != self.rows { self.rows = rows }
    }

    /// Expands the folders above a file so its row is visible.
    func reveal(_ url: URL) {
        var path = (relativePath(of: url) as NSString).deletingLastPathComponent
        var changed = false
        while !path.isEmpty {
            if expanded.insert(path).inserted { changed = true }
            path = (path as NSString).deletingLastPathComponent
        }
        if changed { reloadTree() }
        selectedPath = url.path
    }

    private func filesChanged(_ paths: Set<String>) {
        // In the form the open files' paths have ("/tmp", not "/private/tmp").
        let paths = Set(paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        allFiles = nil
        reloadTree()
        refreshGit()
        documents.forEach { $0.filesChanged(paths) }
    }

    /// Reads git status in the background; at most one at a time, and once more if asked meanwhile.
    func refreshGit() {
        guard !gitRefreshing else { gitRefreshPending = true; return }
        gitRefreshing = true
        let root = self.root
        DispatchQueue.global(qos: .utility).async {
            let status = Git.status(root: root)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self else { return }
                if status != self.git { self.git = status }
                self.gitRefreshing = false
                if self.gitRefreshPending {
                    self.gitRefreshPending = false
                    self.refreshGit()
                }
            }
        }
    }

    // MARK: Go to file

    private func updateFilter() {
        let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { filterResults = []; return }
        if let allFiles {
            filterResults = Workspace.match(query, in: allFiles)
            return
        }
        let root = self.root
        DispatchQueue.global(qos: .userInitiated).async {
            let files = Git.files(root: root) ?? Workspace.enumerate(root)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.allFiles = files
                let query = self.filter.trimmingCharacters(in: .whitespaces).lowercased()
                self.filterResults = query.isEmpty ? [] : Workspace.match(query, in: files)
            }
        }
    }

    /// Every file under a folder that isn't a git repository (bounded, skipping the usual bulk).
    nonisolated static func enumerate(_ root: URL) -> [String] {
        let skipped: Set<String> = ["node_modules", ".build", "build", "dist", "DerivedData", "Pods", "__pycache__", ".venv", "venv"]
        var files: [String] = []
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        while let url = enumerator?.nextObject() as? URL, files.count < 30_000 {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDirectory {
                if skipped.contains(url.lastPathComponent) { enumerator?.skipDescendants() }
            } else {
                files.append(String(url.path.dropFirst(root.path.count + 1)))
            }
        }
        return files
    }

    /// The best matches for a query: its letters in order in the path, a hit in the file's name
    /// first, shorter paths before longer.
    nonisolated static func match(_ query: String, in files: [String], limit: Int = 60) -> [String] {
        let needle = Array(query.lowercased().filter { $0 != " " })
        guard !needle.isEmpty else { return [] }
        var scored: [(path: String, score: Int)] = []
        for path in files {
            let lower = path.lowercased()
            let name = (lower as NSString).lastPathComponent
            var score: Int
            if name.hasPrefix(query) { score = 0 }
            else if name.contains(query) { score = 1000 }
            else if lower.contains(query) { score = 2000 }
            else {
                var index = 0
                for character in lower where character == needle[index] {
                    index += 1
                    if index == needle.count { break }
                }
                guard index == needle.count else { continue }
                score = 3000
            }
            score += path.count
            scored.append((path, score))
        }
        return scored.sorted { $0.score < $1.score }.prefix(limit).map(\.path)
    }

    // MARK: Documents

    private func add(_ document: Document) {
        adopt(document)
        documents.append(document)
    }

    /// Ties a document to this window: its drafts, ⌘Z for the files, and the tab bar.
    private func adopt(_ document: Document) {
        if Workspace.remembersState { document.draftRoot = root }
        document.editor?.textView.fileUndo = { [weak self] in self?.fileUndo }
        // A change inside a document (its dirty mark) redraws the tab bar.
        documentObservers[document.id] = document.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    /// Puts `new` in the tab `old` had, in its pane.
    private func replace(_ old: Document, with new: Document) {
        guard let index = documents.firstIndex(where: { $0 === old }) else { return }
        adopt(new)
        documents[index] = new
        documentObservers[old.id] = nil
        if activeDocumentID == old.id { activeDocumentID = new.id }
        if sideDocumentID == old.id { sideDocumentID = new.id }
    }

    /// Opens a file in the main pane, or `toSide`, beside the file that's there.
    func open(_ url: URL, line: Int? = nil, toSide: Bool = false) {
        let url = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return }
        let document: Document
        if let existing = documents.first(where: { $0.url == url }) {
            document = existing
        } else {
            document = Document(url: url)
            add(document)
        }
        panes.show(document.id, toSide: toSide, among: documents.map(\.id))
        selectedPath = url.path
        if terminalMaximized { terminalMaximized = false }
        DispatchQueue.main.async {
            if let line { document.editor?.reveal(line: line) }
            document.editor?.focus()
        }
        saveState()
    }

    func activate(_ document: Document) {
        panes.show(document.id, toSide: false, among: documents.map(\.id))
        selectedPath = document.url.path
        if terminalMaximized { terminalMaximized = false }
        DispatchQueue.main.async { document.editor?.focus() }
    }

    /// What to do with a tab's unsaved changes before it closes.
    enum UnsavedAnswer {
        case save, discard, cancel
    }

    /// Asks what to do with a tab's unsaved changes. Nil if it has none.
    private func askAboutChanges(_ document: Document) -> UnsavedAnswer? {
        guard document.isDirty else { return nil }
        let alert = NSAlert()
        alert.messageText = "Save the changes to “\(document.name)”?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don't Save")
        switch alert.answer() {
        case .alertFirstButtonReturn: return .save
        case .alertSecondButtonReturn: return .cancel
        default: return .discard
        }
    }

    /// Closes a tab, asking first if it has unsaved changes. Returns false if the user cancelled.
    @discardableResult
    func close(_ document: Document) -> Bool {
        switch askAboutChanges(document) {
        case .save: if !save(document) { return false }
        case .cancel: return false
        case .discard: document.discardDraft()
        case nil: break
        }
        remove(document)
        return true
    }

    /// Closes a tab without asking.
    private func remove(_ document: Document) {
        guard let index = documents.firstIndex(where: { $0.id == document.id }) else { return }
        var panes = self.panes
        panes.remove(document.id, from: documents.map(\.id))
        documents.remove(at: index)
        documentObservers[document.id] = nil
        self.panes = panes
        if documents.isEmpty {
            terminalVisible = true
            focusTerminal()
        } else {
            DispatchQueue.main.async { self.activeDocument?.editor?.focus() }
        }
        saveState()
    }

    /// Closes every tab but `kept`, or every tab with nil, asking about each one with unsaved
    /// changes in turn. A Cancel stops there and leaves the rest open. Returns false if cancelled.
    @discardableResult
    func closeTabs(keeping kept: Document? = nil) -> Bool {
        for document in documents where document.id != kept?.id {
            guard close(document) else { return false }
        }
        if let kept { activate(kept) }
        return true
    }

    /// Saves a file, and builds a LaTeX file's PDF unless `build` is false (a rename builds it once
    /// it's at its new name).
    @discardableResult
    func save(_ document: Document, build: Bool = true) -> Bool {
        do {
            try document.save()
        } catch {
            Workspace.report(error, title: "Couldn't save “\(document.name)”")
            return false
        }
        if build, document.isTeX { self.build(document) }
        return true
    }

    func saveActive() {
        if let document = focusedDocument, document.kind == .text { save(document) }
    }

    /// Puts the side pane away. Its file stays open, as a tab.
    func closeSide() {
        sideDocumentID = nil
        DispatchQueue.main.async { self.activeDocument?.editor?.focus() }
        saveState()
    }

    /// Builds a LaTeX file to PDF, off the main thread.
    func build(_ document: Document) {
        guard document.isTeX, document.build != .running else { return }
        document.build = .running
        let root = self.root, url = document.url
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Latex.build(tex: url, root: root)
            DispatchQueue.main.async {
                // Renamed while it built: the result is the old name's, so build again at the new one.
                guard document.url == url else {
                    document.build = .idle
                    if let self, self.documents.contains(where: { $0 === document }) { self.build(document) }
                    return
                }
                if let pdf = result.pdf { document.pdfURL = pdf }
                document.build = result.succeeded ? .succeeded : .failed(result.log)
                document.revision += 1
            }
        }
    }

    /// Any tab with unsaved changes.
    var hasUnsavedChanges: Bool { documents.contains { $0.isDirty } }

    func selectAdjacentDocument(_ offset: Int) {
        // The file at the side keeps its place; the main pane steps through the rest.
        let others = documents.filter { $0.id != sideDocumentID }
        guard let index = others.firstIndex(where: { $0.id == activeDocumentID }), others.count > 1 else { return }
        activate(others[(index + offset + others.count) % others.count])
    }

    // MARK: Terminal

    @discardableResult
    func newTerminal(agent: Agent? = nil, resume: Bool = false, startedWithFolder: Bool = false) -> TerminalSession {
        let session = TerminalSession(directory: root, agent: agent, resume: resume, startedWithFolder: startedWithFolder)
        if let agent, !startedWithFolder {
            for earlier in terminals where earlier.agent?.id == agent.id { earlier.laterAgentOpened = true }
        }
        session.otherTabRunsClaudeCode = { [weak self, weak session] in
            self?.terminals.contains { $0 !== session && $0.runsClaudeCode } ?? false
        }
        session.onExit = { [weak self, weak session] in
            if let session { self?.remove(session) }
        }
        terminals.append(session)
        activeTerminalID = session.id
        terminalVisible = true
        focusTerminal()
        return session
    }

    /// Starts the chosen agent in a new tab, or points at Settings if none is set.
    func startAgent() {
        guard let agent = Settings.shared.agent else {
            NSApp.sendAction(#selector(AppDelegate.showSettings(_:)), to: nil, from: nil)
            return
        }
        newTerminal(agent: agent)
    }

    /// Closes a terminal tab, asking first if something is still running in it.
    func close(_ session: TerminalSession) {
        if let running = session.running {
            let alert = NSAlert()
            alert.messageText = "Close “\(session.title)”?"
            alert.informativeText = Workspace.runningWarning([running], closing: "this terminal")
            alert.addButton(withTitle: "Close")
            alert.addButton(withTitle: "Cancel")
            guard alert.answer() == .alertFirstButtonReturn else { return }
        }
        session.terminate()
        remove(session)
    }

    private func remove(_ session: TerminalSession) {
        guard let index = terminals.firstIndex(where: { $0.id == session.id }) else { return }
        terminals.remove(at: index)
        if activeTerminalID == session.id {
            activeTerminalID = terminals.isEmpty ? nil : terminals[min(index, terminals.count - 1)].id
        }
        if terminals.isEmpty {
            // With nothing to show, the panel steps aside for the editor.
            if !documents.isEmpty { terminalVisible = false; terminalMaximized = false }
        } else {
            focusTerminal()
        }
    }

    func select(_ session: TerminalSession) {
        activeTerminalID = session.id
        focusTerminal()
    }

    func selectAdjacentTerminal(_ offset: Int) {
        guard let index = terminals.firstIndex(where: { $0.id == activeTerminalID }), terminals.count > 1 else { return }
        select(terminals[(index + offset + terminals.count) % terminals.count])
    }

    func focusTerminal() {
        terminalFocusToken += 1
    }

    /// Shows or hides the terminal panel.
    func toggleTerminal() {
        if terminalVisible, !documents.isEmpty {
            terminalVisible = false
            terminalMaximized = false
            DispatchQueue.main.async { self.activeDocument?.editor?.focus() }
        } else {
            terminalVisible = true
            if terminals.isEmpty { newTerminal() }
            focusTerminal()
        }
    }

    /// Gives the terminal the whole window, or brings the editor back.
    func toggleTerminalMaximized() {
        if !terminalVisible {
            terminalVisible = true
            terminalMaximized = true
        } else {
            terminalMaximized.toggle()
        }
        if terminals.isEmpty { newTerminal() }
        if terminalMaximized || documents.isEmpty {
            focusTerminal()
        } else {
            DispatchQueue.main.async { self.activeDocument?.editor?.focus() }
        }
        saveState()
    }

    /// What's running in each terminal that isn't at its prompt.
    var running: [String] { terminals.compactMap(\.running) }

    /// The warning before closing ends what's running.
    nonisolated static func runningWarning(_ running: [String], closing: String) -> String {
        let list = running.map { "• " + $0 }.joined(separator: "\n")
        return running.count == 1
            ? "This is still running, and closing \(closing) will end it:\n\n" + list
            : "These are still running, and closing \(closing) will end them:\n\n" + list
    }

    // MARK: File operations

    /// The folder a new item goes into: the selected folder, or the selected file's folder.
    private var targetDirectory: URL {
        guard let selectedPath else { return root }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: selectedPath, isDirectory: &isDirectory) else { return root }
        return isDirectory.boolValue ? URL(fileURLWithPath: selectedPath) : URL(fileURLWithPath: selectedPath).deletingLastPathComponent()
    }

    func newItem(directory: Bool, in folder: URL? = nil) {
        let parent = folder ?? targetDirectory
        guard let name = Workspace.ask(directory ? "New Folder" : "New File", detail: "In \(parent.lastPathComponent)", value: "", action: "Create") else { return }
        let url = parent.appendingPathComponent(name)
        do {
            if directory {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            } else {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            }
        } catch {
            Workspace.report(error, title: "Couldn't create “\(name)”")
            return
        }
        reveal(url)
        if directory, expanded.insert(relativePath(of: url)).inserted { reloadTree() } else { reloadTree() }
        if !directory { open(url) }
    }

    func rename(_ url: URL) {
        guard let name = Workspace.ask("Rename", detail: url.lastPathComponent, value: url.lastPathComponent, action: "Rename"),
              name != url.lastPathComponent else { return }
        rename(url, to: name)
    }

    /// Renames a file or folder. Its open files with unsaved changes are asked about first, while
    /// they still have their names (a Save goes to the file being renamed, not a new one under the
    /// old name), and nothing changes until every answer is in and the move has worked. A Cancel or
    /// a failed move leaves every tab as it was. Then each open file's tab follows it to the new
    /// name in its place, with its undo history, or opens afresh there if it's now another kind.
    func rename(_ url: URL, to name: String) {
        let destination = url.deletingLastPathComponent().appendingPathComponent(name)
        let open = documents(under: url)
        var discarded: [Document] = [], saved: [Document] = []
        // A LaTeX file saved for a rename that then stops builds where it still is.
        func stop() { saved.forEach { build($0) } }
        for document in open {
            switch askAboutChanges(document) {
            // A LaTeX file builds once it's at its new name, not at the old one the move takes away.
            case .save:
                guard save(document, build: false) else { return stop() }
                saved.append(document)
            case .cancel: return stop()
            case .discard: discarded.append(document)
            case nil: break
            }
        }
        do {
            try FileManager.default.moveItem(at: url, to: destination)
        } catch {
            Workspace.report(error, title: "Couldn't rename “\(url.lastPathComponent)”")
            return stop()
        }
        for document in open {
            let moved = URL(fileURLWithPath: destination.path + document.url.path.dropFirst(url.path.count))
            let wasDiscarded = discarded.contains { $0 === document }
            if wasDiscarded { document.discardDraft() }
            if document.canFollow(to: moved) {
                document.follow(to: moved)
                if wasDiscarded { document.reload() }
                if saved.contains(where: { $0 === document }) { build(document) }
            } else {
                replace(document, with: Document(url: moved))
            }
        }
        if let selected = selectedPath, selected == url.path || selected.hasPrefix(url.path + "/") {
            selectedPath = destination.path + selected.dropFirst(url.path.count)
        }
        saveState()
        reloadTree()
    }

    /// Moves a file or folder to the Trash. It asks first only when something would be lost if the
    /// Trash were emptied: work git doesn't have, or unsaved text in an open file. Edit ▸ Undo puts
    /// it back.
    func trash(_ url: URL) {
        let url = url.standardizedFileURL
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        let path = relativePath(of: url)
        guard trashing.insert(path).inserted else { return }
        let root = self.root
        // Asked fresh, since the agent may have made the file a moment ago, and off the main thread,
        // so a slow repository can't freeze the window.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let status = Git.status(root: root, timeout: Workspace.trashGitTimeout)
            DispatchQueue.main.async {
                guard let self else { return }
                defer { self.trashing.remove(path) }
                // Gone while git answered, with the folder holding it, say: nothing to ask or move.
                guard Workspace.exists(url) else { return }
                // Read now, after git, so text typed meanwhile counts, in every window: one open on
                // a folder inside this one may have it open too.
                let unsaved = self.unsavedNames(under: url)
                if let warning = Workspace.trashWarning(path: path, isDirectory: isDirectory, status: status, unsaved: unsaved) {
                    let alert = NSAlert()
                    alert.messageText = "Move “\(url.lastPathComponent)” to the Trash?"
                    alert.informativeText = warning
                    alert.addButton(withTitle: "Move to Trash").hasDestructiveAction = true
                    alert.addButton(withTitle: "Cancel")
                    guard alert.answer() == .alertFirstButtonReturn, Workspace.exists(url) else { return }
                }
                self.moveToTrash(url)
            }
        }
    }

    /// Whether something is at `url`, a broken symbolic link included.
    nonisolated static func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    /// How long git may take to say what a move to the Trash would lose before the question says it couldn't tell.
    nonisolated static let trashGitTimeout: TimeInterval = 10

    /// The open windows' workspaces, set by the app.
    nonisolated(unsafe) static var openWorkspaces: () -> [Workspace] = { [] }

    /// Every open window's workspace, this one included.
    private var everyWorkspace: [Workspace] {
        let all = Workspace.openWorkspaces()
        return all.contains { $0 === self } ? all : all + [self]
    }

    private func documents(under url: URL) -> [Document] {
        documents.filter { $0.url.path == url.path || $0.url.path.hasPrefix(url.path + "/") }
    }

    /// The names of the files at or inside `url` with unsaved changes in any open window. A file
    /// open in two windows is named once.
    private func unsavedNames(under url: URL) -> [String] {
        Workspace.unsavedPaths(under: url, in: everyWorkspace).sorted().map { ($0 as NSString).lastPathComponent }
    }

    /// The open files at or inside `url` that have unsaved changes.
    func unsavedPaths(under url: URL) -> Set<String> {
        Set(documents(under: url.standardizedFileURL).filter(\.isDirty).map(\.url.path))
    }

    /// How many files at or inside `url` have unsaved changes in any of `workspaces`. A file open
    /// in two windows is one file.
    static func unsavedCount(under url: URL, in workspaces: [Workspace]) -> Int {
        unsavedPaths(under: url, in: workspaces).count
    }

    /// The files at or inside `url` with unsaved changes in any of `workspaces`, each once.
    static func unsavedPaths(under url: URL, in workspaces: [Workspace]) -> Set<String> {
        workspaces.reduce(into: Set<String>()) { $0.formUnion($1.unsavedPaths(under: url)) }
    }

    private func moveToTrash(_ url: URL) {
        let trashed: URL?
        do {
            trashed = try Trash.move(url)
        } catch {
            Workspace.report(error, title: "Couldn't move “\(url.lastPathComponent)” to the Trash")
            return
        }
        // Every window closes its tabs for it, as the question asked about all of them.
        for workspace in everyWorkspace { workspace.closeTrashed(url) }
        if let trashed {
            breakTypingUndo()
            fileUndo.registerUndo(withTarget: self) { $0.putBack(trashed, to: url) }
            fileUndo.setActionName("Move to Trash")
        }
    }

    /// Closes the tabs of the files at or inside `url`, which went to the Trash, and lets their
    /// unsaved changes go, as the question before the move said.
    /// Only a window whose folder held it, or lay inside it, reloads its files.
    func closeTrashed(_ url: URL) {
        let url = url.standardizedFileURL
        for document in documents(under: url) {
            document.discardDraft()
            document.isDirty = false
            close(document)
        }
        reloadIfConcerned(by: url)
    }

    /// Reloads the files when `url` is this window's folder, inside it, or holds it.
    func reloadIfConcerned(by url: URL) {
        let path = url.standardizedFileURL.path, folder = root.standardizedFileURL.path
        if path == folder || path.hasPrefix(folder + "/") || folder.hasPrefix(path + "/") { reloadTree() }
    }

    /// Ends the typing being gathered into one undo step in each open file, so typing after a
    /// change to the files is a step of its own, and ⌘Z can put the two in order.
    private func breakTypingUndo() {
        for document in documents { document.editor?.textView.breakUndoCoalescing() }
    }

    /// Takes a file back out of the Trash, unless something has taken its place.
    private func putBack(_ trashed: URL, to original: URL) {
        let title = "Couldn't put “\(original.lastPathComponent)” back"
        guard FileManager.default.fileExists(atPath: trashed.path) else {
            Workspace.tell(title, "It's no longer in the Trash.")
            return
        }
        guard !FileManager.default.fileExists(atPath: original.path) else {
            Workspace.tell(title, "Something named “\(original.lastPathComponent)” is there now. The one you moved is still in the Trash.")
            return
        }
        do {
            try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: trashed, to: original)
        } catch {
            Workspace.report(error, title: title)
            return
        }
        breakTypingUndo()
        fileUndo.registerUndo(withTarget: self) { $0.trashAgain(original) }
        fileUndo.setActionName("Move to Trash")
        reveal(original)
        for workspace in everyWorkspace { workspace.reloadIfConcerned(by: original) }
    }

    /// Redo of a put-back: the Trash again, at once, so the steps after it can still be redone.
    /// It asks nothing, since a question can't wait inside a redo. So when the move would lose
    /// unsaved text in a window, or the item isn't there any more, it's left as it is and says why
    /// once the redo is over.
    private func trashAgain(_ url: URL) {
        let title = "Couldn't move “\(url.lastPathComponent)” to the Trash again"
        var reason: String?
        if !Workspace.exists(url) {
            reason = "It isn't there any more."
        } else if let unsaved = unsavedNames(under: url).first {
            reason = "“\(unsaved)” has unsaved changes in an open window. Save or close it, then move it to the Trash."
        }
        guard let reason else { return moveToTrash(url) }
        DispatchQueue.main.async { Workspace.tell(title, reason) }
    }

    /// What would be lost if `path` went to the Trash and the Trash were emptied, or nil if
    /// nothing would: git has all of it and no open file has unsaved text.
    /// A nil `status` means git didn't answer in time.
    nonisolated static func trashWarning(path: String, isDirectory: Bool, status: GitStatus?, unsaved: [String]) -> String? {
        var risks: [String] = []
        let state = status?.state(of: path, isDirectory: isDirectory)
        guard let status else {
            risks.append("Git didn't answer in time, so it can't say whether all of it is committed.")
            return finish(risks, unsaved: unsaved)
        }
        if !status.isRepository {
            risks.append("This folder isn't a git repository, so the Trash will hold the only copy.")
        } else if state == .untracked || state == .added {
            risks.append("It isn't committed, so the Trash will hold the only copy.")
        } else if state == .ignored {
            risks.append("Git ignores it, so the Trash will hold the only copy.")
        } else if isDirectory {
            // A folder with an entry of its own is a submodule with changes in it.
            if let own = status.entries[path] ?? status.entries[path + "/"], own != .deleted {
                risks.append("It has changes that aren't committed.")
            }
            let inside = status.entries.filter { $0.key.hasPrefix(path + "/") && $0.value != .deleted }
            func names(_ paths: [String]) -> String {
                paths.prefix(3).map { String($0.dropFirst(path.count + 1)) }.joined(separator: ", ") + (paths.count > 3 ? ", …" : "")
            }
            let new = inside.filter { $0.value == .untracked || $0.value == .added }.keys.sorted()
            if !new.isEmpty {
                risks.append("Some of what's in it isn't committed (\(names(new))), so the Trash will hold the only copy of that.")
            }
            let changed = inside.values.filter { [.modified, .renamed, .conflicted].contains($0) }.count
            if changed > 0 {
                risks.append(changed == 1 ? "1 file in it has changes that aren't committed."
                             : "\(changed) files in it have changes that aren't committed.")
            }
            let ignored = inside.filter { $0.value == .ignored }.keys.sorted()
            if !ignored.isEmpty {
                risks.append("Git ignores some of what's in it (\(names(ignored))), so the Trash will hold the only copy of that.")
            }
        } else if let state, state != .deleted {
            risks.append("It has changes that aren't committed.")
        }
        return finish(risks, unsaved: unsaved)
    }

    private nonisolated static func finish(_ risks: [String], unsaved: [String]) -> String? {
        var risks = risks
        if unsaved.count == 1 {
            risks.append("“\(unsaved[0])” has unsaved changes, which will be lost.")
        } else if unsaved.count > 1 {
            risks.append("\(unsaved.count) open files in it have unsaved changes, which will be lost.")
        }
        guard !risks.isEmpty else { return nil }
        return (risks + ["It moves to the Trash, where you can put it back. Edit ▸ Undo puts it back at once."]).joined(separator: "\n\n")
    }

    // MARK: Errors

    /// Says that something couldn't be done, why, and what to do about it.
    static func report(_ error: Error, title: String) {
        tell(title, explain(error))
    }

    /// Where messages go instead of an alert, in tests.
    nonisolated(unsafe) static var toldInstead: ((String, String) -> Void)?

    static func tell(_ title: String, _ detail: String) {
        if let toldInstead { return toldInstead(title, detail) }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        _ = alert.answer()
    }

    /// What went wrong with a file, in words that point at the cause and the way out.
    nonisolated static func explain(_ error: Error) -> String {
        let error = error as NSError
        guard error.domain == NSCocoaErrorDomain else { return error.localizedDescription }
        switch CocoaError.Code(rawValue: error.code) {
        case .fileWriteNoPermission, .fileReadNoPermission:
            return "Process Code isn't allowed to change it. The file or its folder may be locked or belong to another user "
                + "(the Finder's Get Info shows which), or the app may need access to this folder in System Settings ▸ Privacy & Security ▸ Files and Folders."
        case .fileWriteOutOfSpace:
            return "The disk is full. Free some space, then try again."
        case .fileWriteVolumeReadOnly:
            return "This disk can only be read, so nothing on it can be changed."
        case .fileWriteFileExists:
            return "Something with that name is already there. Choose another name."
        case .fileNoSuchFile, .fileReadNoSuchFile:
            return "It isn't there any more. Something else may have moved or deleted it."
        case .fileWriteInvalidFileName:
            return "That name can't be used for a file. Try one without “:”."
        default:
            return error.localizedDescription
        }
    }

    /// Asks for a name in a small dialog; nil if cancelled or left empty.
    static func ask(_ title: String, detail: String, value: String, action: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = value
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.answer() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}

/// Moving to the Trash, in one place.
enum Trash {
    /// Moves an item to the Trash and says where it went. Tests move it to a folder of their own
    /// instead (AppTestCase), so the real Trash never fills with what they make.
    nonisolated(unsafe) static var move: (URL) throws -> URL? = { url in
        var trashed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
        return trashed as URL?
    }
}

extension NSAlert {
    /// How a question gets its answer: from whoever is at the screen. Tests answer instead
    /// (AppTestCase), since a question nobody can answer stays on screen and hangs the run.
    nonisolated(unsafe) static var answering: @MainActor (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }

    /// Shows the question and waits for its answer.
    func answer() -> NSApplication.ModalResponse { NSAlert.answering(self) }
}

extension NSSavePanel {
    /// How a file panel gets its choice: from whoever is at the screen, or a test.
    nonisolated(unsafe) static var choosing: @MainActor (NSSavePanel) -> NSApplication.ModalResponse = { $0.runModal() }

    /// Shows the panel and waits for a choice.
    func choose() -> NSApplication.ModalResponse { NSSavePanel.choosing(self) }
}
