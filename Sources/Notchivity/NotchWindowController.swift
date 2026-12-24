import AppKit
import Carbon.HIToolbox
import Combine
import NotchivityKit
import SwiftUI

enum NotchState: Equatable { case collapsed, peek, expanded }

/// Geometry of one screen's notch plus that panel's state, shared with its views.
@MainActor
final class NotchGeometry: ObservableObject {
    @Published var state: NotchState = .collapsed
    @Published var notchWidth: CGFloat = 200
    @Published var notchHeight: CGFloat = 37
    @Published var hovering = false
    /// True on screens without a hardware notch, where the collapsed tab is visible.
    @Published var isFake = false
    /// The visible height of this panel's screen, which bounds how far "view all" may grow.
    @Published var screenHeight: CGFloat = 900
    /// The black shape's frame in the panel's top-left coordinates, for hover checks SwiftUI cannot make.
    var shapeFrame: CGRect = .zero
    /// The keyboard-focused PR row's frame in the same coordinates, so "m" pops its menu at that row.
    var focusedRowFrame: CGRect?
    var onHover: (Bool) -> Void = { _ in }
    /// Called when a peek with a URL is clicked, after it has opened its URL.
    var onPeekTap: () -> Void = {}
    /// Called when a peek without a URL is clicked: opens the panel as a completed hover would, or
    /// the checklist for the welcome peek.
    var onPeekExpand: () -> Void = {}
    /// Opens the panel by the keyboard path, for the collapsed notch's accessibility action.
    var onKeyboardOpen: () -> Void = {}

    static let fallbackWidth: CGFloat = 200
}

/// One panel per screen. A screen that appears, or whose frame changes, gets a new panel; the others
/// re-measure in place, so a change elsewhere never closes an open panel.
@MainActor
final class NotchPanels {
    private let model: AppModel
    private var controllers: [NotchWindowController] = []
    private var cancellables: Set<AnyCancellable> = []
    private var hotKey: HotKey?

    init(model: AppModel) {
        self.model = model
        model.openChecklist = { [weak self] in self?.openChecklist() }
        Settings.shared.objectWillChange
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildIfNeeded()
                self?.updateHotKey()
            }
            .store(in: &cancellables)
        // A clicked notification with no link opens the panel, as its peek would.
        NotificationCenter.default.publisher(for: .openNotchPanel)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.lookedAt?.openFromKeyboard() }
            .store(in: &cancellables)
    }

    func show() {
        rebuildIfNeeded()
        updateHotKey()
    }

    /// Registers ⌃⌥N when enabled; calling again retries a registration another app held.
    func updateHotKey() {
        if !Settings.shared.keyboardShortcut {
            hotKey = nil
        } else if hotKey == nil {
            hotKey = HotKey.controlOptionN { [weak self] in self?.toggleFromKeyboard() }
        }
        let taken = Settings.shared.keyboardShortcut && hotKey == nil
        if model.hotKeyTaken != taken { model.hotKeyTaken = taken }
    }

    /// The panel on the screen under the pointer, the one being looked at.
    private var lookedAt: NotchWindowController? {
        let mouse = NSEvent.mouseLocation
        return controllers.first { $0.screenFrame.contains(mouse) } ?? controllers.first
    }

    private func toggleFromKeyboard() { lookedAt?.toggleFromKeyboard() }

    /// Settings' "show": the checklist, open now with its first row focused, as ⌃⌥N would open it.
    private func openChecklist() {
        model.setup.pin(focusFirst: true)
        lookedAt?.openFromKeyboard()
    }

    private var wantedScreens: [NSScreen] {
        let notched = NSScreen.screens.filter { $0.auxiliaryTopLeftArea != nil }
        if Settings.shared.externalDisplays { return NSScreen.screens }
        return notched.isEmpty ? Array(NSScreen.screens.prefix(1)) : notched
    }

    /// For screen-parameter and Settings changes: closes panels whose screen went away or changed
    /// frame, opens panels for new ones, and lays out the rest where they are.
    func rebuildIfNeeded() {
        let wanted = wantedScreens
        controllers.filter { controller in !wanted.contains { $0.frame == controller.screenFrame } }.forEach { $0.close() }
        controllers = wanted.map { screen in
            if let kept = controllers.first(where: { $0.screenFrame == screen.frame }) {
                kept.layout(on: screen)
                return kept
            }
            let added = NotchWindowController(model: model, screen: screen)
            added.anotherPanelExpanded = { [weak self, weak added] in
                self?.controllers.contains { $0 !== added && $0.isExpanded } ?? false
            }
            added.show()
            return added
        }
    }
}

/// A borderless, non-activating, transparent panel centred on one screen's notch. The
/// window is always the size of the largest state; the black shape inside animates between
/// states so it grows out from the centre. Clicks on transparent pixels fall through.
@MainActor
final class NotchWindowController {
    private let model: AppModel
    private var screen: NSScreen
    private let geometry = NotchGeometry()
    private let panel: NotchPanel
    private var cancellables: Set<AnyCancellable> = []
    private var hoverTask: Task<Void, Never>?
    private var menuTracking = false
    private var pointerInside = false

    static let hoverOutDelay: Duration = .milliseconds(250)
    /// Hovering a peek waits this long before expanding, so a click on the peek lands first.
    static let peekHoverDelay = 600
    static let windowSize = NSSize(width: ExpandedView.width + 40, height: 900)

    /// The frame this panel was laid out for, so a screen change can tell which screens moved.
    private(set) var screenFrame: NSRect

    /// Set by `NotchPanels`: whether a panel on another screen is open. Selection, focus and the
    /// keyboard session are shared, so only the last panel to close resets them.
    var anotherPanelExpanded: () -> Bool = { false }

    var isExpanded: Bool { geometry.state == .expanded }

    init(model: AppModel, screen: NSScreen) {
        self.model = model
        self.screen = screen
        screenFrame = screen.frame
        panel = NotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let host = NotchHostingView(rootView: RootView(model: model, geometry: geometry))
        panel.contentView = host
        host.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        host.onRightClick = { [weak self] in self?.model.noteGesture(.rightClick) }
        NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: panel)
            .sink { [weak self] _ in self?.keyboardLost() }
            .store(in: &cancellables)

        for (name, tracking) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            NotificationCenter.default.publisher(for: name)
                .sink { [weak self] _ in self?.menuTrackingChanged(tracking) }
                .store(in: &cancellables)
        }

        geometry.onHover = { [weak self] inside in self?.hoverChanged(inside) }
        geometry.onPeekExpand = { [weak self] in self?.expandFromPeek() }
        geometry.onKeyboardOpen = { [weak self] in self?.toggleFromKeyboard() }
        // The click that opened a peek also started a hover; it should not then expand the panel.
        geometry.onPeekTap = { [weak self] in
            self?.hoverTask?.cancel()
            self?.model.dismissPeek()
        }
        model.$peek.sink { [weak self] peek in self?.peekChanged(peek) }.store(in: &cancellables)
    }

    func show() {
        layout(on: screen)
        panel.orderFrontRegardless()
        if let forced = Self.forcedState {
            if forced == .peek { model.showSamplePeek() }
            geometry.state = forced
        }
    }

    /// A screen that went away or changed frame loses its panel; an open one first closes the usual
    /// way, so the session, selection and a pending ask end with it.
    func close() {
        if geometry.state == .expanded { collapse() }
        hoverTask?.cancel()
        hoverTask = nil
        cancellables.removeAll()
        panel.close()
        panel.contentView = nil
    }

    /// `NOTCHIVITY_STATE=expanded|peek` pins the panel open for screenshots.
    private static var forcedState: NotchState? {
        switch ProcessInfo.processInfo.environment["NOTCHIVITY_STATE"] {
        case "expanded": return .expanded
        case "peek": return .peek
        default: return nil
        }
    }

    /// Measures the notch and the screen and places the panel, without closing it. A screen change
    /// that kept this screen's frame passes the screen's current `NSScreen`.
    func layout(on screen: NSScreen) {
        self.screen = screen
        screenFrame = screen.frame
        let centerX: CGFloat
        let notchWidth: CGFloat
        let notchHeight: CGFloat
        let isFake: Bool
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            notchWidth = right.minX - left.maxX
            notchHeight = left.height
            isFake = false
            centerX = (left.maxX + right.minX) / 2
        } else {
            notchWidth = NotchGeometry.fallbackWidth
            notchHeight = max(screen.frame.maxY - screen.visibleFrame.maxY, 24)
            isFake = true
            centerX = screen.frame.midX
        }
        if geometry.notchWidth != notchWidth { geometry.notchWidth = notchWidth }
        if geometry.notchHeight != notchHeight { geometry.notchHeight = notchHeight }
        if geometry.isFake != isFake { geometry.isFake = isFake }
        if geometry.screenHeight != screen.visibleFrame.height { geometry.screenHeight = screen.visibleFrame.height }
        let size = Self.windowSize
        let targetFrame = NSRect(
            x: centerX - size.width / 2, y: screen.frame.maxY - size.height,
            width: size.width, height: size.height)
        if panel.frame != targetFrame {
            panel.setFrame(targetFrame, display: true)
        }
    }

    /// A context menu takes the pointer off the panel; closing under it would dismiss the menu's owner.
    /// SwiftUI's hover is stale once the menu ends, so where the pointer really is decides.
    private func menuTrackingChanged(_ tracking: Bool) {
        // Menus belong to the expanded panel; an idle one has nothing to protect or close.
        guard tracking ? geometry.state == .expanded : menuTracking else { return }
        menuTracking = tracking
        guard !tracking else { return }
        if pointerOverShape {
            pointerInside = true
            hoverTask?.cancel()
        } else {
            hoverChanged(false)
        }
    }

    private var pointerOverShape: Bool {
        let mouse = NSEvent.mouseLocation, frame = panel.frame
        return geometry.shapeFrame.contains(CGPoint(x: mouse.x - frame.minX, y: frame.maxY - mouse.y))
    }

    private func hoverChanged(_ inside: Bool) {
        guard Self.forcedState == nil else { return }
        pointerInside = inside
        hoverTask?.cancel()
        let inDelay = geometry.state == .peek ? max(Settings.shared.hoverDelayMs, Self.peekHoverDelay) : Settings.shared.hoverDelayMs
        let delay: Duration = inside ? .milliseconds(inDelay) : Self.hoverOutDelay
        hoverTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            if !inside, menuTracking { return }
            geometry.hovering = inside
            // The keyboard opened it, so the pointer passing through does not close it.
            if !inside, panel.acceptsKey { return }
            if inside { expandFromHover() } else { collapse() }
        }
    }

    private func expandFromHover() {
        // A peek the user hovered into has been seen; replaying it on the way out would repeat it.
        if geometry.state == .peek { model.dismissPeek() }
        if geometry.state != .expanded { model.panelOpened(byKeyboard: false) }
        geometry.state = .expanded
        model.refreshIfStale()
    }

    /// A click on a peek with nowhere to go. Broken-source peeks open the checklist that holds the fix;
    /// the welcome peek opens it with the keyboard, as Settings' "show" does, for the optional checks it names.
    private func expandFromPeek() {
        hoverTask?.cancel()
        let kind = model.peek?.kind
        if kind == .welcome { return model.openChecklist() }
        if kind == .fetchBroken || kind == .usageBroken { model.setup.pin() }
        geometry.hovering = true
        expandFromHover()
    }

    // MARK: Keyboard

    /// ⌃⌥N: expand and take the keyboard, or hand it back and collapse.
    func toggleFromKeyboard() {
        if panel.acceptsKey { collapse() } else { openFromKeyboard() }
    }

    /// Expands and takes the keyboard; a panel that already has it stays as it is.
    func openFromKeyboard() {
        guard !panel.acceptsKey else { return }
        hoverTask?.cancel()
        if geometry.state == .peek { model.dismissPeek() }
        model.panelOpened(byKeyboard: true)
        geometry.state = .expanded
        model.refreshIfStale()
        panel.acceptsKey = true
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(panel.contentView)
        model.announceKeyboardOpen()
    }

    private static let ansiLetters: [Int: String] = [
        kVK_ANSI_A: "a", kVK_ANSI_R: "r", kVK_ANSI_F: "f", kVK_ANSI_M: "m", kVK_ANSI_S: "s",
        kVK_ANSI_V: "v", kVK_ANSI_C: "c", kVK_ANSI_P: "p", kVK_Space: " ", kVK_ANSI_Comma: ",",
    ]

    /// The key's letter, from the physical key on layouts whose characters are not ASCII (Cyrillic, Greek, Arabic).
    private static func letter(for event: NSEvent) -> String? {
        if let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty, chars.allSatisfy(\.isASCII) { return chars }
        return ansiLetters[Int(event.keyCode)]
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let typed = Self.letter(for: event)
        // ⌘, as everywhere on macOS. Other chords belong to the system and the frontmost app.
        if event.modifierFlags.contains(.command), typed == "," {
            SettingsWindowController.shared.show(model: model)
            return true
        }
        if !event.modifierFlags.isDisjoint(with: [.command, .control, .option]) { return false }
        let key = Int(event.keyCode)
        let isReturn = key == kVK_Return || key == kVK_ANSI_KeypadEnter
        // Held keys must not repeat an open, a toggle, an ask or a menu.
        if event.isARepeat, isReturn || [" ", "a", "f", "m", "p", "r", "s", "v"].contains(typed) { return true }
        // Every unmodified key is the panel's while it holds the keyboard, so none beeps.
        // The checklist over the dashboard takes the focus keys, Return and Esc for its own rows.
        if model.setup.visible {
            if let step = focusStep(for: key) { model.setup.moveFocus(by: step); return true }
            switch key {
            case kVK_Return, kVK_ANSI_KeypadEnter: model.setup.applyFocused()
            case kVK_Escape: collapse()
            default:
                switch typed {
                case "s": model.setup.skip()
                case "p": model.setup.togglePassed()
                default: break
                }
            }
            return true
        }
        if let step = focusStep(for: key) { model.moveFocus(by: step); return true }
        switch key {
        // Esc first cancels a keyboard ask still in its undo window, then one already posting, then closes.
        case kVK_Escape:
            if model.undoAsk() { break }
            if model.askCancellable { model.cancelAsk() } else { collapse() }
        case kVK_Return, kVK_ANSI_KeypadEnter: act(refusal(), model.openFocused)
        default:
            switch typed {
            case " ": act(refusal(needsSlack: true), model.toggleFocusedSelection)
            case "a": act(refusal(needsSlack: true, asks: true), model.askFromKeyboard)
            case "r": model.refreshAll()
            case "f":
                model.applyKeyFix()
            case "m": act(refusal(), showFocusedMenu)
            case "s": model.setup.pin(focusFirst: true)
            case "v": model.toggleViewAll()
            case "c": model.clearSelection()
            case ",": SettingsWindowController.shared.show(model: model)
            default: break
            }
        }
        return true
    }

    /// The arrows step one row, Page Up and Page Down a list's worth, Home and End to the ends
    /// (the focus clamps, so they overshoot).
    private func focusStep(for key: Int) -> Int? {
        let page = Settings.shared.rowsBeforeOverflow
        let steps = [kVK_UpArrow: -1, kVK_DownArrow: 1, kVK_PageUp: -page, kVK_PageDown: page, kVK_Home: -Int.max / 2, kVK_End: Int.max / 2]
        return steps[key]
    }

    /// Why a key that acts on the highlighted row (or, for an ask, the selection) cannot act now.
    /// `focusedMenu` is nil exactly when no listed row is highlighted.
    private func refusal(needsSlack: Bool = false, asks: Bool = false) -> String? {
        if needsSlack, !model.slackConfigured { return "Slack not set up" }
        if asks, model.pendingAskActive || model.slackStatus?.posting == true { return "ask already in progress" }
        if asks, !model.selectedPRs.isEmpty { return nil }
        return model.focusedMenu == nil ? "no row highlighted" : nil
    }

    /// Runs a key's action, or shows and announces why it did nothing.
    private func act(_ refusal: String?, _ action: () -> Void) {
        if let refusal { model.refuse(refusal) } else { action() }
    }

    /// "m": the highlighted PR's right-click menu, popped up under that row's leading edge (under the
    /// header until the row has reported its frame).
    private func showFocusedMenu() {
        guard let items = model.focusedMenu, let view = panel.contentView else { return }
        model.noteGesture(.rightClick)
        let menu = NSMenu()
        for item in items { menu.addItem(item.map { ClosureMenuItem($0.title, $0.action) } ?? .separator()) }
        let anchor = geometry.focusedRowFrame.map { CGPoint(x: $0.minX, y: $0.maxY) } ?? CGPoint(x: view.bounds.midX, y: geometry.notchHeight + 60)
        menu.popUp(positioning: nil, at: NSPoint(x: anchor.x, y: view.isFlipped ? anchor.y : view.bounds.height - anchor.y), in: view)
    }

    /// Clicking another app (or a row, which brings the browser forward) ends the keyboard
    /// session, legend and keyboard highlight included. Return opens PRs without activating the
    /// browser, so it does not.
    private func keyboardLost() {
        guard panel.acceptsKey else { return }
        panel.acceptsKey = false
        model.endKeyboardSession()
        if !geometry.hovering { collapse() }
    }

    /// Shared by hover-out, Esc, the shortcut and losing key status.
    private func collapse() {
        // A hover queued during a keyboard session must not reopen what Esc just closed.
        let wasExpanded = isExpanded
        let lastToClose = wasExpanded && !anotherPanelExpanded()
        hoverTask?.cancel()
        geometry.hovering = false
        geometry.focusedRowFrame = nil
        if panel.acceptsKey {
            panel.acceptsKey = false
            // Ordering the key panel out returns the keyboard to the frontmost app; it comes
            // straight back as the plain, unkeyable notch.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        // A brush past the notch that never opened it must not cancel a pinned checklist.
        if lastToClose { model.setup.pinned = false }
        showPeekOrCollapse(model.peek)
        if lastToClose { model.panelClosed() }
    }

    /// `$peek` publishes in willSet, so the new value comes from the sink, not from `model.peek`.
    private func peekChanged(_ peek: Event?) {
        guard !geometry.hovering, !panel.acceptsKey, Self.forcedState == nil else { return }
        showPeekOrCollapse(peek)
    }

    /// A peek's clock only starts once it is actually on screen, so one that arrives
    /// mid-hover plays when the hover ends instead of expiring unseen.
    private func showPeekOrCollapse(_ peek: Event?) {
        let wasPeeking = geometry.state == .peek
        geometry.state = peek == nil ? .collapsed : .peek
        if peek != nil { model.peekShown(restart: !wasPeeking) }
    }
}

/// Borderless panels refuse key status. This one takes it only while the keyboard has opened
/// it, so a click on the notch never pulls typing away from the frontmost app.
final class NotchPanel: NSPanel {
    var acceptsKey = false
    override var canBecomeKey: Bool { acceptsKey }
}

/// Accepts the first click without activating the app, and offers keys to the panel first.
final class NotchHostingView<Content: View>: NSHostingView<Content> {
    var onKey: (NSEvent) -> Bool = { _ in false }
    /// Told before the context menu opens, so the first-hover hint stops teaching right-click.
    var onRightClick: () -> Void = {}

    override func rightMouseDown(with event: NSEvent) {
        onRightClick()
        super.rightMouseDown(with: event)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        if !onKey(event) { super.keyDown(with: event) }
    }
}

/// A menu item that runs a closure, for menus built from the shared PR actions.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}
