import SwiftUI
import AppKit
import CadenceDesign

/// Puts the app's own header where the window's title bar would be.
///
/// `.windowStyle(.hiddenTitleBar)` hides the title, but the content still
/// began *below* the title bar: the traffic lights sat alone in a band with
/// the back button and the search field stranded underneath — issue #15.
/// `.fullSizeContentView`, plus `RootView` ignoring the top safe area, is what
/// actually runs the content to the top of the window.
///
/// Nothing is drawn here. `TitleBarView` already reserves the lights' width.
@MainActor
enum WindowChrome {

    static func apply(to window: NSWindow) {
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // A restored window would skip straight to whatever frame macOS
        // cached at last quit — including a loaded library — rather than
        // ever showing the real, live loading state. Nothing about this app
        // needs that continuity, so it's off rather than left to chance.
        window.isRestorable = false
        installTallTitleBar(on: window)
    }

    /// AppKit centres the traffic lights in a standard ~28pt title bar, so
    /// against Cadence's 52pt header the hand-moved buttons this used to ship
    /// never quite matched other Mac apps — the cluster sat a touch high, and
    /// the resize / full-screen re-layout hooks didn't always keep up.
    ///
    /// An *empty* `NSToolbar` in the `.unified` style raises the title-bar
    /// band to the standard unified height — ~52pt, which `titleBarHeight` is
    /// set to match — and AppKit then keeps the lights centred in it across
    /// resize and full screen with no per-button math. That unified height is
    /// fixed: the header can't grow past it without going back to positioning
    /// the buttons by hand. `titlebarAppearsTransparent` keeps the toolbar
    /// from drawing any material over the header behind it (the search field,
    /// issue #15's fix) — the regression the first unified-toolbar attempt
    /// shipped was a *non*-transparent bar.
    static func installTallTitleBar(on window: NSWindow) {
        let toolbar: NSToolbar
        if let existing = window.toolbar {
            toolbar = existing
        } else {
            toolbar = NSToolbar(identifier: "CadenceChrome")
            toolbar.delegate = sharedToolbarDelegate
            window.toolbar = toolbar
        }
        toolbar.showsBaselineSeparator = false
        window.toolbarStyle = .unified
        toolbar.isVisible = !window.styleMask.contains(.fullScreen)
        observeFullScreen(of: window)
    }

    /// In full screen AppKit lifts the toolbar out of the window into its own
    /// strip pinned to the top of the screen, and paints it opaque grey — over
    /// Cadence's header, which still runs to the top of the content. There
    /// are no traffic lights to make room for in full screen, so the empty
    /// toolbar is hidden for its duration and the header stays the top edge,
    /// as it does in a window. `TrafficLightSpacer` drops its width to match.
    private static func observeFullScreen(of window: NSWindow) {
        let id = ObjectIdentifier(window)
        guard fullScreenObservers[id] == nil else { return }
        let center = NotificationCenter.default
        let hide = center.addObserver(forName: NSWindow.willEnterFullScreenNotification,
                                      object: window, queue: .main) { [weak window] _ in
            MainActor.assumeIsolated { window?.toolbar?.isVisible = false }
        }
        let show = center.addObserver(forName: NSWindow.didExitFullScreenNotification,
                                      object: window, queue: .main) { [weak window] _ in
            MainActor.assumeIsolated { window?.toolbar?.isVisible = true }
        }
        let close = center.addObserver(forName: NSWindow.willCloseNotification,
                                       object: window, queue: .main) { _ in
            MainActor.assumeIsolated {
                fullScreenObservers.removeValue(forKey: id)?.forEach(center.removeObserver)
            }
        }
        fullScreenObservers[id] = [hide, show, close]
    }

    private static var fullScreenObservers: [ObjectIdentifier: [NSObjectProtocol]] = [:]

    /// An empty toolbar still needs a delegate to be well-formed. Retained for
    /// the process lifetime — one window, one toolbar.
    private static let sharedToolbarDelegate = EmptyToolbarDelegate()

    private final class EmptyToolbarDelegate: NSObject, NSToolbarDelegate {
        func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [] }
        func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [] }
        func toolbar(_ toolbar: NSToolbar,
                     itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                     willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? { nil }
    }
}

/// Applies the chrome to whichever window this view lands in. A representable
/// rather than something in `AppDelegate`, so a second window gets it too.
///
/// The unified toolbar keeps the traffic lights placed correctly across
/// resize and full-screen on its own, so unlike the hand-positioned version
/// this needs no notification observers — just one application once the view
/// has a window.
struct WindowChromeConfigurator: NSViewRepresentable {

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        // The view has no window until it is in the hierarchy.
        Task { @MainActor in
            guard let window = view.window else { return }
            WindowChrome.apply(to: window)
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let window = view.window else { return }
        WindowChrome.apply(to: window)
    }
}

/// Holds the traffic lights' width at the leading edge of a header — and lets
/// it go in full screen, where the window has no lights, so the header's
/// first control moves to the edge the way it does in other Mac apps.
struct TrafficLightSpacer: View {
    @State private var isFullScreen = false

    var body: some View {
        Color.clear
            .frame(width: isFullScreen ? 0 : Tokens.Layout.trafficLightInset, height: 1)
            .background(WindowFullScreenReader(isFullScreen: $isFullScreen))
    }
}

/// Reports whether the window hosting it is in full screen. It follows
/// *will* enter / *will* exit so the header re-lays out alongside AppKit's
/// own transition rather than snapping once it has finished.
private struct WindowFullScreenReader: NSViewRepresentable {
    @Binding var isFullScreen: Bool

    func makeCoordinator() -> Coordinator { Coordinator(isFullScreen: $isFullScreen) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        Task { @MainActor in context.coordinator.attach(to: view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.isFullScreen = $isFullScreen
        context.coordinator.attach(to: view.window)
    }

    @MainActor
    final class Coordinator {
        var isFullScreen: Binding<Bool>
        private weak var window: NSWindow?
        private var tokens: [NSObjectProtocol] = []

        init(isFullScreen: Binding<Bool>) { self.isFullScreen = isFullScreen }

        func attach(to window: NSWindow?) {
            guard let window, window !== self.window else { return }
            detach()
            self.window = window
            isFullScreen.wrappedValue = window.styleMask.contains(.fullScreen)
            let center = NotificationCenter.default
            tokens = [
                center.addObserver(forName: NSWindow.willEnterFullScreenNotification,
                                   object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.isFullScreen.wrappedValue = true }
                },
                center.addObserver(forName: NSWindow.willExitFullScreenNotification,
                                   object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.isFullScreen.wrappedValue = false }
                },
            ]
        }

        private func detach() {
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens = []
        }

        isolated deinit {
            tokens.forEach(NotificationCenter.default.removeObserver)
        }
    }
}
