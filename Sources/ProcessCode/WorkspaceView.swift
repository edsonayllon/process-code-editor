import AppKit
import SwiftUI

/// The window: sidebar, and beside it the open file above the terminal.
struct WorkspaceView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = Settings.shared
    /// The terminal's share of the height when a drag on its bar began.
    @State private var dragStartFraction: CGFloat = 0
    /// The sidebar's width when a drag on the line beside it began.
    @State private var dragStartWidth: CGFloat = 0

    var body: some View {
        GeometryReader { window in
            HStack(spacing: 0) {
                // It slides out whole, at its full width, rather than being squeezed, and the
                // content beside it follows its edge (Workspace.sidebarShown).
                if workspace.sidebarShown {
                    HStack(spacing: 0) {
                        SidebarView(workspace: workspace)
                            .frame(width: workspace.sidebarWidth)
                        Divider1(axis: .vertical)
                    }
                    .transition(.move(edge: .leading))
                }
                VStack(spacing: 0) {
                    // In full screen the top bar is in the window's title bar strip instead.
                    if !workspace.isFullScreen {
                        TopBar(workspace: workspace)
                        Divider1(axis: .horizontal).fadesInFocusMode(workspace)
                    }
                    panes
                }
            }
            // The handle for the sidebar's line is laid over everything, so the sidebar and editor on
            // each side of it can't take the pointer.
            // It's put there once the sidebar has slid in, not ahead of it over the content.
            .overlay(alignment: .leading) {
                if workspace.sidebarArrived {
                    SplitHandle(axis: .vertical) { phase in
                        switch phase {
                        case .began: dragStartWidth = workspace.sidebarWidth
                        case .moved(let right):
                            workspace.sidebarWidth = min(max(dragStartWidth + right, 200), min(480, window.size.width - Theme.minContentWidth))
                        case .ended: workspace.saveState()
                        }
                    }
                    .frame(width: SplitHandle.thickness)
                    .offset(x: workspace.sidebarWidth + 0.5 - SplitHandle.thickness / 2)
                }
            }
        }
        .overlay(alignment: .top) { if workspace.isFullScreen { Divider1(axis: .horizontal).fadesInFocusMode(workspace) } }
        // The content runs under the title bar, except in full screen, where the title bar is a
        // strip of its own in front of the window, holding the top bar, and the content starts
        // below it. That's the strip's own height (WorkspaceWindowController sets it), not the
        // window's safe area, which changes partway into full screen: when SwiftUI had laid the
        // window out first, the content stayed at the top and the terminal's bar was behind the strip.
        .padding(.top, workspace.isFullScreen ? Theme.barHeight : 0)
        .ignoresSafeArea()
        .background(Theme.background.ignoresSafeArea())
        // In a window the system's buttons sit over the top bar, and fade with it.
        .background(SystemButtonsFade(hidden: workspace.barsHidden && !workspace.isFullScreen))
    }

    /// The editor above the terminal, or either one alone.
    private var panes: some View {
        GeometryReader { area in
            VStack(spacing: 0) {
                if workspace.editorShown, let document = workspace.activeDocument {
                    HStack(spacing: 0) {
                        if let side = workspace.sideDocument {
                            // Two files, half the width each, with their names above them.
                            let width = max((area.size.width - 1) / 2, 0)
                            DocumentPane(document: document, workspace: workspace, atSide: false)
                                .id(document.id)
                                .frame(width: width)
                            Divider1(axis: .vertical)
                            DocumentPane(document: side, workspace: workspace, atSide: true)
                                .id(side.id)
                                .frame(width: width)
                        } else {
                            DocumentView(document: document, workspace: workspace)
                                .id(document.id)
                        }
                    }
                        .frame(height: workspace.terminalVisible ? max(area.size.height * (1 - workspace.terminalFraction), 80) : nil)
                    // The handle for this line is laid over it by the terminal panel (SplitHandle).
                    if workspace.terminalVisible { Divider1(axis: .horizontal) }
                }
                if workspace.terminalVisible || !workspace.editorShown {
                    // The editor and terminal on each side of the line take the pointer, so the
                    // handle is an AppKit strip laid over the line, above both of them.
                    let split = workspace.editorShown && workspace.activeDocument != nil
                    TerminalPanel(workspace: workspace, width: area.size.width, resize: split ? { phase in
                        switch phase {
                        case .began: dragStartFraction = workspace.terminalFraction
                        case .moved(let down):
                            workspace.terminalFraction = min(max(dragStartFraction - down / max(area.size.height, 1), 0.12), 0.88)
                        case .ended: workspace.saveState()
                        }
                    } : nil)
                }
            }
        }
    }
}

// MARK: Top bar

/// Across the top of the content: the open files as tabs, then how the active one is viewed,
/// the agent launcher and the terminal switch.
struct TopBar: View {
    @ObservedObject var workspace: Workspace
    /// In full screen the bar sits in the window's title bar strip, after the window's buttons,
    /// and holds the sidebar's button whether the sidebar is shown or not.
    var inTitleBar = false
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        HStack(spacing: 8) {
            if inTitleBar {
                // Laid out as the sidebar's own bar is in a window: the window's buttons at the
                // left, the sidebar's button at the sidebar's right edge, and the tabs starting
                // where the content does.
                HStack(spacing: 8) {
                    WindowButtons(workspace: workspace)
                        .frame(width: WindowButtons.width, height: 16)
                    if workspace.sidebarShown { Spacer(minLength: 0) }
                    Button { workspace.sidebarVisible.toggle() } label: { Image(systemName: "sidebar.left") }
                        .buttonStyle(IconButtonStyle(glass: true))
                        .help(workspace.sidebarVisible ? "Hide Sidebar (⌘B)" : "Show Sidebar (⌘B)")
                }
                .frame(width: workspace.sidebarShown ? workspace.sidebarWidth - 12 - 19 : nil)
                .padding(.trailing, workspace.sidebarShown ? 17 : 0)
            } else if !workspace.sidebarShown {
                // Room for the window's buttons, which the sidebar otherwise holds, measured where
                // AppKit put them, so the sidebar's button follows them at the bar's spacing.
                Color.clear.frame(width: max(0, workspace.windowButtonsEnd - 12))
                Button { workspace.sidebarVisible = true } label: { Image(systemName: "sidebar.left") }
                    .buttonStyle(IconButtonStyle(glass: true))
                    .help("Show Sidebar (⌘B)")
                    // It's put straight in its place by the window's buttons, where the sidebar's
                    // own button passes on its way out: it comes in once that one has gone by, and
                    // gives way at once to the one sliding back in. With nothing sliding (Reduce
                    // Motion, or a window not on screen) it's there at once too.
                    .transition(!workspace.sidebarSliding ? .identity
                                : .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.16)),
                                              removal: .opacity.animation(.easeOut(duration: 0.08))))
            }
            // The folder's name stays at the start of the bar, ahead of any open files, so it's
            // always clear which folder the window is.
            FolderName(name: workspace.name)
                .layoutPriority(1)
                .padding(.leading, 8)
                .allowsHitTesting(false)
            if workspace.documents.isEmpty {
                Spacer(minLength: 8)
            } else {
                TabStrip(items: workspace.documents, activeID: workspace.activeDocumentID,
                         isSelected: { ($0.id == workspace.activeDocumentID || $0.id == workspace.sideDocumentID) && workspace.editorShown },
                         glass: true, newTab: { workspace.newItem(directory: false) }, newTabHelp: "New File (⌘N)") { document, whole in
                    let atSide = document.id == workspace.sideDocumentID
                    Tab(title: document.name, selected: (document.id == workspace.activeDocumentID || atSide) && workspace.editorShown,
                        dirty: document.isDirty, help: workspace.relativePath(of: document.url), closable: whole,
                        select: { workspace.activate(document) }, close: { workspace.close(document) })
                        .contextMenu {
                            if atSide {
                                Button("Close Side Pane") { workspace.closeSide() }
                            } else {
                                Button("Move to the Side") { workspace.open(document.url, toSide: true) }
                                    .disabled(workspace.documents.count < 2)
                            }
                            Divider()
                            Button("Close Tab") { workspace.close(document) }
                            Button("Close Other Tabs") { workspace.closeTabs(keeping: document) }
                                .disabled(workspace.documents.count < 2)
                            Button("Close All Tabs") { workspace.closeTabs() }
                        }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if workspace.editorShown, let document = workspace.activeDocument, document.hasPreview {
                DocumentControls(document: document, workspace: workspace)
            }
            if workspace.editorShown, let first = workspace.activeDocument?.video, let second = workspace.sideDocument?.video {
                CompareControls(first: first, second: second)
            }
            // Keeps its name until the folder's has shrunk as far as it goes.
            AgentButton(workspace: workspace).layoutPriority(2)
            Button { workspace.toggleTerminal() } label: { Image(systemName: "rectangle.bottomthird.inset.filled") }
                .buttonStyle(IconButtonStyle(active: workspace.terminalVisible, glass: true))
                .disabled(workspace.documents.isEmpty)
                .help(workspace.terminalVisible ? "Hide Terminal (⇧⌘J)" : "Show Terminal (⇧⌘J)")
        }
        .padding(.leading, inTitleBar ? 19 : 12)
        .padding(.trailing, 12)
        .frame(height: Theme.barHeight)
        // The sidebar's edge runs on up through the strip, so its button sits in the sidebar's
        // column rather than floating over the bar.
        .overlay(alignment: .leading) {
            // It rides out with the sidebar to the screen's edge, fading as it goes.
            if inTitleBar {
                Theme.border.frame(width: 1)
                    .offset(x: workspace.sidebarShown ? workspace.sidebarWidth : 0)
                    .opacity(workspace.sidebarShown ? 1 : 0)
            }
        }
        .fadesInFocusMode(workspace)
        .background {
            if inTitleBar {
                BarHover(workspace: workspace, reachesUp: true)
            } else {
                WindowDragArea()
                BarHover(workspace: workspace)
            }
        }
        // The strip has a grey backdrop of its own; over it the bar is on the content's colour, as
        // in a window, so in focus mode the screen is one colour to the top. Above the sidebar it's
        // the sidebar's colour, so the sidebar's column is one colour to the top as well.
        .background {
            if inTitleBar {
                Theme.background.allowsHitTesting(false)
                Theme.sidebar.frame(width: workspace.sidebarShown ? workspace.sidebarWidth : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// The window's close, minimise and zoom buttons, for the top bar in full screen: there the
/// system shows its own only while the menu bar is down, and these are always on screen.
private struct WindowButtons: NSViewRepresentable {
    let workspace: Workspace
    /// The system's spacing for a window with a full (unified) toolbar: 14 pt buttons, 23 pt apart.
    /// The compact toolbar's 20 crowds them.
    static let pitch: CGFloat = 23
    static let width: CGFloat = pitch * 2 + 14

    final class Group: NSView {
        weak var workspace: Workspace?
        private var hovering = false

        private var workspaceWindow: NSWindow? {
            NSApp.windows.first { ($0.windowController as? WorkspaceWindowController)?.workspace === workspace }
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
            let kinds: [(NSWindow.ButtonType, Selector)] = [(.closeButton, #selector(close)), (.miniaturizeButton, #selector(close)), (.zoomButton, #selector(leaveFullScreen))]
            for (index, kind) in kinds.enumerated() {
                guard let button = NSWindow.standardWindowButton(kind.0, for: style) else { continue }
                button.target = self
                button.action = kind.1
                // A full screen window can't be minimised.
                if kind.0 == .miniaturizeButton { button.isEnabled = false }
                button.setFrameOrigin(NSPoint(x: CGFloat(index) * WindowButtons.pitch, y: 1))
                addSubview(button)
            }
        }

        required init?(coder: NSCoder) { fatalError() }

        @objc private func close() { workspaceWindow?.performClose(nil) }
        @objc private func leaveFullScreen() { workspaceWindow?.toggleFullScreen(nil) }

        // The buttons ask the view around them whether the pointer is over the group, to show
        // their symbols on all three at once.
        @objc func _mouseInGroup(_ button: NSButton) -> Bool { hovering }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
        }

        override func mouseEntered(with event: NSEvent) { setHovering(true) }
        override func mouseExited(with event: NSEvent) { setHovering(false) }

        private func setHovering(_ value: Bool) {
            hovering = value
            subviews.forEach { $0.needsDisplay = true }
        }
    }

    func makeNSView(context: Context) -> Group {
        let group = Group(frame: NSRect(x: 0, y: 0, width: WindowButtons.width, height: 16))
        group.workspace = workspace
        return group
    }

    func updateNSView(_ group: Group, context: Context) {}
}

/// The folder's name in the top bar: as wide as the name, up to a limit past which it's cut short
/// in the middle, and shorter still when the bar runs out of room, down to a least width. Ahead of
/// the tabs, which scroll.
struct FolderName: View {
    let name: String
    static let minWidth: CGFloat = 48
    static let maxWidth: CGFloat = 220

    var body: some View {
        // A frame with a least and a greatest width takes whatever it's offered between them, so
        // a short name got the full 220 and left a gap before the tabs. The cap goes on what the
        // name is offered instead, and the frame keeps only the least width.
        WidthCap(max: Self.maxWidth) {
            Text(name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(minWidth: Self.minWidth, alignment: .leading)
        }
    }
}

/// Offers its content no more than `max` across, and is as wide as the content then is.
private struct WidthCap: Layout {
    let max: CGFloat

    private func capped(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: Swift.min(proposal.width ?? max, max), height: proposal.height)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(capped(proposal)) ?? .zero
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Where each tab of a `TabStrip` sits, as in Finder and Safari. The tabs share the room equally
/// between a least width their names can be read at and a greatest one. Past the room for all of
/// them at the least, they form a row that scrolls point by point under the fingers, and where
/// it runs out of room the tabs pile up instead of leaving: at either end of the track, and on
/// either side of the active tab, which stays in the track wherever the row is scrolled to. Each
/// tab in a pile shows as a thin sliver, up to a few, and the next one out is cut off where the
/// pile or the active tab starts.
struct TabLayout: Equatable {
    /// Where one tab is drawn (`x`, at the full width), and the part of the track it shows in,
    /// from `lo` to `hi`, the rest being under its neighbours or the active tab.
    struct Slot: Equatable {
        var x: CGFloat
        var lo: CGFloat
        var hi: CGFloat
        var shown: CGFloat { hi - lo }
    }

    var width: CGFloat
    var slots: [Slot]
    /// The scroll, kept in range: how far the row has moved back past its start. Where the tabs
    /// are drawn follows the scroll as given, even past either end.
    var offset: CGFloat
    var maxOffset: CGFloat
    var trackWidth: CGFloat

    /// A tab in a pile shows as a sliver this wide, up to a few deep.
    static let sliver: CGFloat = 7
    static let maxSlivers = 3
    private static func pile(_ count: Int) -> CGFloat { CGFloat(min(count, maxSlivers)) * sliver }

    static func width(total: Int, room: CGFloat, minWidth: CGFloat, maxWidth: CGFloat) -> CGFloat {
        guard total > 0 else { return 0 }
        return min(room, min(maxWidth, max(minWidth, room / CGFloat(total)))).rounded(.down)
    }

    /// `active` stays in the track; the tabs before it pile up against its start and those after it
    /// against its end.
    static func make(total n: Int, active a: Int?, room: CGFloat, offset: CGFloat, minWidth: CGFloat, maxWidth: CGFloat) -> TabLayout {
        let w = width(total: n, room: room, minWidth: minWidth, maxWidth: maxWidth)
        // With no room at all, every tab is still given a slot, showing nothing: the strip reads
        // one slot per tab.
        guard n > 0, w > 0 else {
            return TabLayout(width: 0, slots: Array(repeating: Slot(x: 0, lo: 0, hi: 0), count: max(n, 0)),
                             offset: 0, maxOffset: 0, trackWidth: 0)
        }
        let maxOffset = max(0, CGFloat(n) * w - room)
        // Thinner slivers where the track is barely wider than a tab, so a pile at each end still
        // fits beside it and no tab is put before the track's start.
        let sliver = min(Self.sliver, max(0, room - w) / CGFloat(2 * maxSlivers))
        func pile(_ count: Int) -> CGFloat { CGFloat(min(count, maxSlivers)) * sliver }
        // Past either end, as the scroll view bounces, the row follows it out and back.
        let o = offset
        let a = a.flatMap { (0..<n).contains($0) ? $0 : nil }
        // Where the row puts each tab, held inside the track with room for the piles at its ends.
        var x = (0..<n).map { i in min(max(CGFloat(i) * w - o, pile(i)), room - w - pile(n - 1 - i)) }
        if let a {
            for i in 0..<a { x[i] = max(pile(i), min(x[i], x[a] - pile(a - i))) }
            for i in a + 1..<n { x[i] = min(room - w - pile(n - 1 - i), max(x[i], x[a] + pile(i - a))) }
            // In order still, where the piles meet.
            for i in (0..<a).reversed() { x[i] = min(x[i], x[i + 1]) }
            for i in a + 1..<n { x[i] = max(x[i], x[i - 1]) }
        }
        // Before the active tab (or everywhere, with none) a tab shows until the next one starts;
        // after it, from where the one before ends.
        let slots = (0..<n).map { i -> Slot in
            if let a, i > a {
                return Slot(x: x[i], lo: min(x[i - 1] + w, x[i] + w), hi: x[i] + w)
            }
            if let a, i == a { return Slot(x: x[i], lo: x[i], hi: x[i] + w) }
            let end = i + 1 < n ? x[i + 1] : x[i] + w
            return Slot(x: x[i], lo: x[i], hi: max(x[i], min(end, x[i] + w)))
        }
        return TabLayout(width: w, slots: slots, offset: min(max(o, 0), maxOffset), maxOffset: maxOffset, trackWidth: min(CGFloat(n) * w, room))
    }

    /// The scroll that brings tab `index` out where it would be in the row, clear of the piles,
    /// moving no further than that.
    func offset(revealing index: Int) -> CGFloat {
        let n = slots.count
        guard (0..<n).contains(index) else { return offset }
        let natural = CGFloat(index) * width
        let lead = index == 0 ? 0 : Self.pile(Self.maxSlivers)
        let trail = index == n - 1 ? 0 : Self.pile(Self.maxSlivers)
        var o = offset
        if natural - o < lead { o = natural - lead }
        if natural - o > trackWidth - width - trail { o = natural - (trackWidth - width - trail) }
        return min(max(o, 0), maxOffset)
    }
}

/// The row a `TabStrip`'s scroll view scrolls through. Nothing is drawn in it: the tabs are laid
/// over the scroll view, in the track's own coordinates, so the scroll view never moves them itself
/// a frame before they're put back where the scroll says. Over them, scrolling would reach the
/// tabs and stop there, so this hands it on to the scroll view.
struct TabScrollRow: NSViewRepresentable {
    final class Row: NSView {
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.forward(event, in: event.window) ?? event
            }
        }

        isolated deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        /// Hands `event` to the scroll view when it's over something drawn on top of it in the same
        /// view (the tabs), and returns nil then. Anything else goes on as it came: an event the
        /// scroll view gets anyway, or one for a view of its own over the strip.
        func forward(_ event: NSEvent, in eventWindow: NSWindow?) -> NSEvent? {
            guard let window, eventWindow === window, let scroll = enclosingScrollView,
                  scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) else { return event }
            let frame = window.contentView?.superview ?? window.contentView
            guard let hit = frame?.hitTest(event.locationInWindow), !hit.isDescendant(of: scroll),
                  scroll.isDescendant(of: hit) else { return event }
            scroll.scrollWheel(with: event)
            return nil
        }
    }

    func makeNSView(context: Context) -> Row { Row() }
    func updateNSView(_ row: Row, context: Context) {}
}

/// The open files or terminals as tabs, laid out as Finder's are: one capsule track holding tabs
/// of equal width with a thin line between each two, the selected one a glass pill, and a + after
/// the track. The track itself is a flat plate, as Finder's and Safari's are, so the selected tab
/// is the one glass thing in it. Past the room for every tab, the row scrolls in a system scroll
/// view, with its momentum and its bounce at the ends, and from where it's scrolled to each tab is
/// drawn at its place in the track, piled up at the ends and beside the active tab (`TabLayout`).
/// The tabs are laid over the scroll view rather than in it (`TabScrollRow`): in it, the scroll
/// view moved them with the row a frame before they were put back, and the piles and the active
/// tab shook as the row scrolled.
struct TabStrip<Item: Identifiable, Content: View>: View {
    let items: [Item]
    /// Always in the track, and scrolled to where it would be in the row when it changes.
    let activeID: Item.ID?
    let isSelected: (Item) -> Bool
    var glass = false
    let newTab: () -> Void
    let newTabHelp: String
    /// A tab, and whether enough of it shows for its close button.
    @ViewBuilder let tab: (Item, Bool) -> Content
    @State private var hovered: Item.ID?
    /// Where the scroll view is scrolled to, as it reports it.
    @State private var offset: CGFloat = 0
    @State private var position = ScrollPosition(x: 0)

    static var minTabWidth: CGFloat { 120 }
    static var maxTabWidth: CGFloat { 220 }
    /// The track's height: the bar's control height in the top bar, the flat buttons' 28 plus the
    /// track's edge in the terminal's.
    static func height(glass: Bool) -> CGFloat { glass ? Theme.barControlHeight : 32 }
    private var plusWidth: CGFloat { glass ? Theme.barControlHeight : 28 }

    var body: some View {
        GeometryReader { area in
            // The + goes when there isn't room for it and one tab beside it; ⌘N and ⌘T still work.
            let showsPlus = area.size.width >= Self.minTabWidth + 4 + 8 + plusWidth
            let room = max(0, area.size.width - 4 - (showsPlus ? 8 + plusWidth : 0))
            let active = items.firstIndex { $0.id == activeID }
            let layout = TabLayout.make(total: items.count, active: active, room: room, offset: offset,
                                        minWidth: Self.minTabWidth, maxWidth: Self.maxTabWidth)
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    // The whole row, for the scroll view to scroll through. The tabs are over it.
                    TabScrollRow()
                        .frame(width: layout.width * CGFloat(items.count))
                        .frame(maxHeight: .infinity)
                }
                .scrollPosition($position)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, new in offset = new }
                .overlay(alignment: .leading) {
                    ZStack(alignment: .leading) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            let slot = layout.slots[index]
                            // Enough of it shows for the close button at its leading end.
                            let whole = slot.lo - slot.x <= 6 && slot.hi - slot.x >= 24
                            tab(item, whole)
                                .frame(width: layout.width)
                                // Only its own part of the track; under its neighbours it's hidden.
                                .mask(alignment: .leading) {
                                    Rectangle().frame(width: max(0, slot.shown)).offset(x: slot.lo - slot.x)
                                }
                                .onHover { inside in
                                    if inside { hovered = item.id } else if hovered == item.id { hovered = nil }
                                }
                                .offset(x: slot.x)
                                .allowsHitTesting(slot.shown > 0.5)
                                // What shows of each tab is on top of what's hidden: the active tab over
                                // all, and toward it, each over the one before.
                                .zIndex(index == active ? Double(items.count + 1)
                                        : active.map { index > $0 ? Double(items.count - index) : Double(index) } ?? Double(index))
                        }
                        // A line where one tab's part of the track meets the next, gone beside a pill so
                        // the pill stands alone. In a pile they're all that shows of its tabs.
                        ForEach(Array(items.enumerated().dropFirst()), id: \.element.id) { index, item in
                            let slot = layout.slots[index]
                            Theme.border.frame(width: 1, height: 16)
                                .offset(x: slot.lo - 0.5)
                                .opacity(slot.shown > 0.5 && !lit(item) && !lit(items[index - 1]) ? 1 : 0)
                                .allowsHitTesting(false)
                                .zIndex(Double(items.count + 2))
                        }
                    }
                    .frame(width: layout.trackWidth, alignment: .leading)
                    .frame(maxHeight: .infinity)
                }
                .frame(width: layout.trackWidth)
                .clipShape(Capsule())
                .tabTrack()
                .onAppear { if let active { position.scrollTo(x: layout.offset(revealing: active)) } }
                .onChange(of: activeID) {
                    if let active { withAnimation(.easeOut(duration: 0.2)) { position.scrollTo(x: layout.offset(revealing: active)) } }
                }
                if showsPlus {
                    Button(action: newTab) { Image(systemName: "plus") }
                        .buttonStyle(IconButtonStyle(glass: glass))
                        .help(newTabHelp)
                }
            }
            .frame(height: area.size.height)
        }
        .frame(height: Self.height(glass: glass))
    }

    private func lit(_ item: Item) -> Bool { isSelected(item) || hovered == item.id }
}

/// A tab in either bar's `TabStrip`: its title in the middle, a pill when selected, and a close
/// button at its leading end on hover, where an unsaved file shows a dot.
struct Tab: View {
    let title: String
    let selected: Bool
    var dirty = false
    var help = ""
    /// Off while the close button is under a neighbouring tab, so a click on the sliver that
    /// shows picks the tab instead of closing it.
    var closable = true
    /// The track's height less its edge.
    var height: CGFloat = TabStrip<Document, EmptyView>.height(glass: true) - 4
    let select: () -> Void
    let close: () -> Void
    @State private var hovering = false

    var body: some View {
        ZStack {
            Text(title)
                .font(.system(size: 13, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? Theme.text : Theme.secondary)
                .lineLimit(1)
                // Cut short at the end, so a narrow tab still shows how the name starts.
                .truncationMode(.tail)
                // Clear of the close button at either end, so the title stays centred.
                .padding(.horizontal, 26)
            Button(action: close) {
                ZStack {
                    Circle().fill(Theme.text).frame(width: 7, height: 7).opacity(dirty && !hovering ? 1 : 0)
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.secondary)
                        .opacity(hovering && closable ? 1 : 0)
                }
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(closable)
            .help("Close")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 6)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .tabPill(selected: selected, hovering: hovering)
        .contentShape(Capsule())
        .onHover { hovering = $0 }
        .onTapGesture(perform: select)
        .help(help)
    }
}

/// Code / side by side / result, and for LaTeX the build.
private struct DocumentControls: View {
    @ObservedObject var document: Document
    let workspace: Workspace
    @State private var showingLog = false

    var body: some View {
        HStack(spacing: 8) {
            if document.isTeX {
                switch document.build {
                case .running:
                    ProgressView().controlSize(.small).frame(width: Theme.barControlHeight, height: Theme.barControlHeight)
                case .failed(let log):
                    Button { showingLog = true } label: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.deleted)
                    }
                    .buttonStyle(IconButtonStyle(glass: true))
                    .help("The build failed. Click for details.")
                    .popover(isPresented: $showingLog, arrowEdge: .bottom) {
                        ScrollView {
                            Text(log.isEmpty ? "The build failed." : log)
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                        }
                        .frame(width: 560, height: 320)
                    }
                default:
                    EmptyView()
                }
                Button { if workspace.save(document) == false { } } label: { Image(systemName: "hammer") }
                    .buttonStyle(IconButtonStyle(glass: true))
                    .disabled(document.build == .running)
                    .help("Save and Build PDF (⌘S)")
            }
            HStack(spacing: 0) {
                mode(.code, icon: "chevron.left.forwardslash.chevron.right", help: "Source")
                mode(.split, icon: "rectangle.split.2x1", help: "Side by Side")
                mode(.preview, icon: document.isTeX ? "doc.richtext" : "eye", help: document.isTeX ? "PDF" : "Preview")
            }
            .padding(2)
            .glassEffect(.regular, in: Capsule())
        }
    }

    private func mode(_ mode: Document.Mode, icon: String, help: String) -> some View {
        Button { document.mode = mode } label: {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(document.mode == mode ? Theme.text : Theme.secondary)
                .frame(width: 40, height: Theme.barControlHeight - 4)
                .background(Color.primary.opacity(document.mode == mode ? Theme.pickedPlate : 0), in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help + " (⇧⌘V cycles)")
    }
}

/// For two videos side by side: plays and stops them as one, and takes both back to the start.
private struct CompareControls: View {
    @ObservedObject var first: VideoController
    @ObservedObject var second: VideoController

    var body: some View {
        let playing = first.isPlaying || second.isPlaying
        HStack(spacing: 0) {
            button("backward.end.fill", help: "Both Back to the Start") { VideoController.restart(first, second) }
            button(playing ? "pause.fill" : "play.fill", help: playing ? "Pause Both" : "Play Both from the Same Moment") {
                VideoController.togglePlaying(first, second)
            }
        }
        .padding(2)
        .glassEffect(.regular, in: Capsule())
        .disabled(first.failed || second.failed)
    }

    private func button(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.text)
                .frame(width: 40, height: Theme.barControlHeight - 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Starts the coding agent in a new terminal tab; the arrow picks which agent that is.
private struct AgentButton: View {
    let workspace: Workspace
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        HStack(spacing: 0) {
            Button { workspace.startAgent() } label: {
                // Just the symbol when the bar runs out of room; the tooltip still names the agent.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill").font(.system(size: 11))
                        Text(settings.agent?.name ?? "Choose Agent").font(.system(size: 13, weight: .medium)).fixedSize()
                    }
                    Image(systemName: "play.fill").font(.system(size: 11))
                }
                .foregroundStyle(Theme.text)
                .padding(.leading, 14)
                .padding(.trailing, 10)
                .frame(height: Theme.barControlHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Start \(settings.agent?.name ?? "an agent") in a new terminal tab (⇧⌘A)")

            Rectangle().fill(Theme.border).frame(width: 1, height: 16)

            Menu {
                ForEach(Agent.presets) { agent in
                    Toggle(agent.name, isOn: Binding(get: { settings.agentID == agent.id }, set: { _ in settings.agentID = agent.id }))
                }
                if !settings.customAgentCommand.trimmingCharacters(in: .whitespaces).isEmpty {
                    Toggle(settings.customAgentCommand, isOn: Binding(get: { settings.agentID == Agent.customID },
                                                                    set: { _ in settings.agentID = Agent.customID }))
                }
                Divider()
                Button("Other…") { NSApp.sendAction(#selector(AppDelegate.showSettings(_:)), to: nil, from: nil) }
            } label: {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .foregroundStyle(Theme.secondary)
            .frame(width: 32, height: Theme.barControlHeight)
            .help("Choose which agent starts")
        }
        .padding(.leading, 2)
        .glassEffect(.regular.interactive(), in: Capsule())
    }
}

// MARK: The open file

/// One of two files side by side, under its name. The one at the side has a button to put it away.
private struct DocumentPane: View {
    @ObservedObject var document: Document
    let workspace: Workspace
    let atSide: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(document.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(workspace.relativePath(of: document.url))
                Spacer(minLength: 0)
                if atSide {
                    Button { workspace.closeSide() } label: { Image(systemName: "xmark") }
                        .buttonStyle(IconButtonStyle())
                        .help("Close Side Pane")
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .frame(height: 32)
            DocumentView(document: document, workspace: workspace)
        }
        .background(Theme.background)
    }
}

/// The active file: its text, its rendered result, or both.
private struct DocumentView: View {
    @ObservedObject var document: Document
    let workspace: Workspace

    var body: some View {
        VStack(spacing: 0) {
            if document.changedOnDisk {
                HStack(spacing: 12) {
                    Text("This file changed on disk while you were editing it.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.text)
                    Spacer()
                    Button("Keep Mine") { document.changedOnDisk = false }
                    Button("Reload") { document.reload() }
                }
                .controlSize(.small)
                .padding(.horizontal, 16)
                .frame(height: 36)
                .background(Theme.modified.opacity(0.14))
            }
            content
        }
        .background(Theme.background)
    }

    @ViewBuilder private var content: some View {
        switch document.kind {
        case .text:
            if let editor = document.editor {
                if !document.hasPreview || document.mode == .code {
                    EditorHost(controller: editor)
                } else if document.mode == .preview {
                    preview
                } else {
                    HStack(spacing: 0) {
                        EditorHost(controller: editor)
                        Divider1(axis: .vertical)
                        preview
                    }
                }
            }
        case .pdf:
            PDFPreview(url: document.url, revision: document.revision)
        case .image:
            ImagePreview(url: document.url, revision: document.revision)
        case .video:
            if let video = document.video { VideoPreview(controller: video) }
        case .unsupported(let message):
            MessageView(icon: "doc", title: message) {
                Button("Open in Default App") { NSWorkspace.shared.open(document.url) }
            }
        }
    }

    @ViewBuilder private var preview: some View {
        if document.isMarkdown {
            MarkdownPreview(document: document) { workspace.open($0) }
        } else if let pdf = document.pdfURL {
            PDFPreview(url: pdf, revision: document.revision)
        } else {
            MessageView(icon: "doc.richtext", title: "No PDF yet", detail: "Saving the file builds it.") {
                Button("Build") { workspace.save(document) }
            }
        }
    }
}

// MARK: Terminal

/// The terminal with its tabs. One button, a double click on its bar or ⌘J gives it the whole
/// window and brings the editor back.
private struct TerminalPanel: View {
    @ObservedObject var workspace: Workspace
    /// How wide the panel is, to know whether there's room for margins.
    let width: CGFloat
    /// Dragging the line above the panel resizes the split, when there's an editor above it.
    var resize: ((SplitHandle.Drag) -> Void)?
    @ObservedObject private var settings = Settings.shared

    /// The editor is showing above the terminal.
    private var underEditor: Bool { workspace.editorShown && workspace.activeDocument != nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                if workspace.terminals.count > 1 {
                    TabStrip(items: workspace.terminals, activeID: workspace.activeTerminalID,
                             isSelected: { $0.id == workspace.activeTerminalID },
                             newTab: { workspace.newTerminal() }, newTabHelp: "New Terminal Tab (⌘T)") { session, whole in
                        TerminalTab(session: session, selected: session.id == workspace.activeTerminalID, closable: whole,
                                    select: { workspace.select(session) }, close: { workspace.close(session) })
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 4)
                } else {
                    // One terminal needs no tabs, as one window needs none in Finder or Safari:
                    // only the + that opens a second.
                    Button { workspace.newTerminal() } label: { Image(systemName: "plus") }
                        .buttonStyle(IconButtonStyle())
                        .help("New Terminal Tab (⌘T)")
                    Spacer(minLength: 4)
                }
                // Only where there's room for margins is there anything to switch.
                if Settings.sideMargin(available: width - 12, readable: settings.readableWidth) > 0 {
                    Button { settings.margins.toggle() } label: {
                        Image(systemName: settings.margins ? "arrow.left.and.right" : "arrow.right.and.arrow.left")
                    }
                    .buttonStyle(IconButtonStyle())
                    .help(settings.margins ? "Use the Full Width (⇧⌘M)" : "Show Margins (⇧⌘M)")
                }
                // Only with the terminal alone do the bars fade.
                if workspace.focusModePossible {
                    Button { settings.spotlight.toggle() } label: {
                        Image(systemName: settings.spotlight ? "lightbulb.fill" : "lightbulb")
                    }
                    .buttonStyle(IconButtonStyle())
                    .help(settings.spotlight ? "Turn Off Spotlight: Keep the Bars Shown" : "Turn On Spotlight: Fade the Bars Away")
                }
                if !workspace.documents.isEmpty {
                    let maximized = workspace.terminalMaximized
                    Button { workspace.toggleTerminalMaximized() } label: {
                        Image(systemName: maximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    }
                    .buttonStyle(IconButtonStyle())
                    .help(maximized ? "Bring Back the Editor (⌘J)" : "Fill the Window with the Terminal (⌘J)")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: Theme.terminalBarHeight)
            // At the top of the content, the tabs line up with the go-to-file field beside them.
            .padding(.top, underEditor ? 0 : Theme.terminalBarTop(fullScreen: workspace.isFullScreen))
            .fadesInFocusMode(workspace)
            // With the bars faded, the folder's name stays, over the terminal's text and starting
            // where it starts, so one focused window can be told from another.
            .overlay(alignment: .leading) {
                Text(workspace.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .padding(.leading, 12 + (settings.margins ? Settings.sideMargin(available: width - 12, readable: settings.readableWidth) : 0))
                    // Below the room above the bar too, so it's on the tabs' line.
                    .padding(.top, underEditor ? 0 : Theme.terminalBarTop(fullScreen: workspace.isFullScreen))
                    .opacity(workspace.barsHidden ? 1 : 0)
                    .animation(.easeInOut(duration: 0.25), value: workspace.barsHidden)
                    .allowsHitTesting(false)
            }
            .background(BarDoubleClick { if !workspace.documents.isEmpty { workspace.toggleTerminalMaximized() } })
            .background(BarHover(workspace: workspace))

            if let session = workspace.activeTerminal {
                AgentMissingBar(session: session)
                // Under the editor the text starts where the code does; alone, the column is centred.
                ReadableColumn(leading: underEditor ? settings.codeLeading : 12, centred: !underEditor, onMarginClick: session.focus) {
                    // Its place's size here is the one it settles at, not the ones it passes through
                    // as the sidebar slides.
                    GeometryReader { place in
                        TerminalHost(session: session, focusToken: workspace.terminalFocusToken,
                                     holdsWidth: workspace.sidebarSliding, settledWidth: place.size.width)
                    }
                }
                // Room between the tabs' track and the first line of text.
                .padding(.top, 6)
                .padding(.bottom, 8)
            } else {
                MessageView(icon: "terminal", title: "No terminal open") {
                    Button("New Terminal") { workspace.newTerminal() }
                }
            }
        }
        .background(Theme.background)
        .overlay(alignment: .top) {
            if let resize {
                // It covers the top of the bar, so it passes on the bar's double-click.
                SplitHandle(resize: resize, doubleClick: { if !workspace.documents.isEmpty { workspace.toggleTerminalMaximized() } })
                    .frame(height: SplitHandle.thickness)
                    .offset(y: -SplitHandle.thickness / 2)
            }
        }
    }
}

/// Keeps the terminal's wide text readable: in a pane wider than a line reads well at, the
/// content is held to a centred column with empty margins either side. A narrower pane is filled
/// as before. The editor has no margins. The width changes in one step, because every width in
/// between would resize the terminal. Not `centred`, the column starts at `leading` and all the
/// spare room is at the right.
private struct ReadableColumn<Content: View>: View {
    /// Space always kept at the left, margins or not.
    var leading: CGFloat = 0
    var centred = true
    /// A click in a margin goes to the content, as it would if the text reached that far.
    var onMarginClick: () -> Void = {}
    @ViewBuilder let content: Content
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        GeometryReader { area in
            let spare = settings.margins ? max(0, area.size.width - leading - settings.readableWidth).rounded(.down) : 0
            let margin = settings.margins ? Settings.sideMargin(available: area.size.width - leading, readable: settings.readableWidth) : 0
            HStack(spacing: 0) {
                edge(width: leading + (centred ? margin : 0))
                content
                edge(width: centred ? margin : spare)
            }
        }
    }

    private func edge(width: CGFloat) -> some View {
        Color.clear
            .frame(width: width)
            .contentShape(Rectangle())
            .onTapGesture(perform: onMarginClick)
    }
}

private struct TerminalTab: View {
    @ObservedObject var session: TerminalSession
    let selected: Bool
    var closable = true
    let select: () -> Void
    let close: () -> Void

    var body: some View {
        Tab(title: session.title, selected: selected, closable: closable, height: TabStrip<TerminalSession, EmptyView>.height(glass: false) - 4,
            select: select, close: close)
    }
}

/// Fades the window's close, minimise and zoom buttons with the top bar, in a window. They're
/// faded rather than hidden, so they stay where they are and still take a click.
private struct SystemButtonsFade: NSViewRepresentable {
    let hidden: Bool

    final class FadeView: NSView {
        var faded = false {
            didSet { if faded != oldValue { apply(animated: true) } }
        }

        // The first update comes before the view is in its window; it catches up here.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply(animated: false)
        }

        private func apply(animated: Bool) {
            guard let window else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = animated ? 0.25 : 0
                for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                    window.standardWindowButton(kind)?.animator().alphaValue = faded ? 0 : 1
                }
            }
        }
    }

    func makeNSView(context: Context) -> FadeView { FadeView() }

    func updateNSView(_ view: FadeView, context: Context) { view.faded = hidden }
}

/// Tells the workspace when the pointer is on a bar, which shows the bars in focus mode. It sits
/// behind the bar rather than in it, so the bar can fade out and still be found, and it lets
/// clicks through.
struct BarHover: NSViewRepresentable {
    let workspace: Workspace
    /// The bar is at the top of the screen, so the menu bar above it counts as on it: the bars
    /// stay while the menu bar is down.
    var reachesUp = false

    func makeNSView(context: Context) -> BarHoverView {
        let view = BarHoverView()
        view.workspace = workspace
        view.reachesUp = reachesUp
        return view
    }

    func updateNSView(_ view: BarHoverView, context: Context) {}
}

final class BarHoverView: NSView {
    weak var workspace: Workspace?
    var reachesUp = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { workspace?.registerBarArea(self) }
    }

    override func mouseEntered(with event: NSEvent) { workspace?.pointerEnteredBar() }

    var containsPointer: Bool {
        guard let window, !isHiddenOrHasHiddenAncestor else { return false }
        var area = window.convertToScreen(convert(bounds, to: nil))
        if reachesUp, let screen = window.screen { area.size.height = screen.frame.maxY - area.minY }
        return area.contains(NSEvent.mouseLocation)
    }
}

extension View {
    /// Fades a bar out in focus mode, in place, so nothing around it moves.
    func fadesInFocusMode(_ workspace: Workspace) -> some View {
        opacity(workspace.barsHidden ? 0 : 1)
            .animation(.easeInOut(duration: 0.25), value: workspace.barsHidden)
    }
}

/// Catches a double click on the empty part of the terminal's bar.
private struct BarDoubleClick: NSViewRepresentable {
    let action: () -> Void

    final class ClickView: NSView {
        var action: () -> Void = {}
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { action() }
        }
    }

    func makeNSView(context: Context) -> ClickView { ClickView() }
    func updateNSView(_ view: ClickView, context: Context) { view.action = action }
}

/// The grab area for a line between panes that resizes them: a strip laid over the line, half on
/// each side. It's an AppKit view so that it, and not the text and scroll views on either side,
/// gets the pointer.
struct SplitHandle: NSViewRepresentable {
    enum Drag {
        case began
        /// How far the pointer has moved since the drag began, in points: down for a horizontal
        /// line, right for a vertical one.
        case moved(CGFloat)
        case ended
    }

    /// How wide the grab area is, across the line.
    static let thickness: CGFloat = 10

    /// `.horizontal` is the line between editor and terminal, `.vertical` the one beside the sidebar.
    var axis: Divider1.Axis = .horizontal
    let resize: (Drag) -> Void
    /// What a double-click on the lower half of a horizontal line's handle does (over the terminal's bar).
    var doubleClick: () -> Void = {}

    final class HandleView: NSView {
        var axis: Divider1.Axis = .horizontal
        var resize: (Drag) -> Void = { _ in }
        var doubleClick: () -> Void = {}
        private var start: NSPoint?

        /// The first click into an inactive window grabs the line too.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            // Only the lower half lies over the bar; the upper half is over the editor.
            if axis == .horizontal, event.clickCount == 2, convert(event.locationInWindow, from: nil).y < bounds.midY {
                doubleClick()
                return
            }
            start = event.locationInWindow
            resize(.began)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            let point = event.locationInWindow
            // Window coordinates grow upwards and rightwards.
            resize(.moved(axis == .horizontal ? start.y - point.y : point.x - start.x))
        }

        override func mouseUp(with event: NSEvent) {
            guard start != nil else { return }
            start = nil
            resize(.ended)
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: axis == .horizontal ? .resizeUpDown : .resizeLeftRight)
        }
    }

    func makeNSView(context: Context) -> HandleView { HandleView() }
    func updateNSView(_ view: HandleView, context: Context) {
        if view.axis != axis {
            view.axis = axis
            view.window?.invalidateCursorRects(for: view)
        }
        view.resize = resize
        view.doubleClick = doubleClick
    }
}

/// Above a terminal whose agent isn't installed: what's wrong, and the button that installs it.
private struct AgentMissingBar: View {
    @ObservedObject var session: TerminalSession

    var body: some View {
        if session.agentMissing, let agent = session.agent {
            HStack(spacing: 8) {
                Text("\(agent.name) isn't installed on this Mac yet.")
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button("Install \(agent.name)", action: session.installAgent)
                    .help(agent.id == "claude" ? "Runs Anthropic's installer in this terminal" : "Installs it with Homebrew, or npm, in this terminal")
                Button {
                    session.agentMissing = false
                } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.tertiary)
                .help("Hide")
            }
            .font(.system(size: 11))
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: Theme.radius))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }
}
