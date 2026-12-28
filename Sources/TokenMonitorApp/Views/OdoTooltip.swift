// INPUT: Tooltip text, TokenBarPalette, preferred placement edge, and AppKit NSView screen anchors.
// OUTPUT: Zero-clipping floating NSPanel tooltip engine (OdoTooltipGeometry, OdoTooltipManager, View.odoTooltip) working reliably across NSPopover, non-activating NSPanel, Main Window, and Settings Window.
// POS: Shared native tooltip infrastructure in Sources/TokenMonitorApp/Views/OdoTooltip.swift.

import AppKit
import SwiftUI
import TokenMonitorCore

public enum OdoTooltipEdge: Equatable, Sendable { case auto, top, bottom }

enum OdoTooltipGeometry {
    static let defaultGap: CGFloat = 6, windowInset: CGFloat = 8, screenInset: CGFloat = 6

    static func computeBubbleOrigin(anchorScreenRect: NSRect, bubbleSize: NSSize, preferredEdge: OdoTooltipEdge, windowFrame: NSRect, visibleScreenFrame: NSRect) -> NSPoint {
        let edge: OdoTooltipEdge = preferredEdge != .auto ? preferredEdge
            : ((windowFrame.height > 0 && (anchorScreenRect.midY - windowFrame.minY) / windowFrame.height > 0.78) ? .bottom : .top)
        let topY = anchorScreenRect.maxY + defaultGap, botY = anchorScreenRect.minY - defaultGap - bubbleSize.height
        let fitsTop = topY + bubbleSize.height <= visibleScreenFrame.maxY - screenInset
        let fitsBot = botY >= visibleScreenFrame.minY + screenInset
        let chosenY: CGFloat = edge == .top
            ? (fitsTop ? topY : (fitsBot ? botY : min(visibleScreenFrame.maxY - screenInset - bubbleSize.height, topY)))
            : (fitsBot ? botY : (fitsTop ? topY : max(visibleScreenFrame.minY + screenInset, botY)))
        var chosenX = anchorScreenRect.midX - bubbleSize.width / 2.0
        let winMinX = windowFrame.minX + windowInset, winMaxX = windowFrame.maxX - windowInset - bubbleSize.width
        if winMaxX >= winMinX { chosenX = min(max(chosenX, winMinX), winMaxX) }
        let scrMinX = visibleScreenFrame.minX + screenInset, scrMaxX = visibleScreenFrame.maxX - screenInset - bubbleSize.width
        if scrMaxX >= scrMinX { chosenX = min(max(chosenX, scrMinX), scrMaxX) }
        return NSPoint(x: round(chosenX), y: round(chosenY))
    }
}

private final class OdoTooltipPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct OdoTooltipBubbleView: View {
    static let shadowPad: CGFloat = 10
    let text: String; let palette: TokenBarPalette
    var body: some View {
        Text(text).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(palette.primaryInk)
            .lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 260)
            .padding(.horizontal, 8.5).padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous).fill(palette.isDark ? palette.cardElevated : palette.cardSurface)
                    .overlay(RoundedRectangle(cornerRadius: 6.5, style: .continuous).strokeBorder(palette.cardBorderHover, lineWidth: 0.9))
                    .shadow(color: Color.black.opacity(palette.isDark ? 0.42 : 0.14), radius: palette.isDark ? 7 : 5, x: 0, y: 2)
            )
            .padding(Self.shadowPad).allowsHitTesting(false)
    }
}

@MainActor
public final class OdoTooltipManager {
    public static let shared = OdoTooltipManager()
    private static let initialDelay: TimeInterval = 0.28, exitGraceDelay: TimeInterval = 0.075, warmWindowGrace: TimeInterval = 0.35

    private var panel: OdoTooltipPanel?
    private var hostingView: NSHostingView<OdoTooltipBubbleView>?
    private weak var currentParentWindow: NSWindow?
    private weak var activeAnchorView: NSView?
    private var activeAnchorID: UUID?
    private var activeText = ""
    private var activePalette = ThemeTokens.palette(for: .light, systemScheme: .light)
    private var activeEdge: OdoTooltipEdge = .auto
    private var pendingShow: DispatchWorkItem?, pendingHide: DispatchWorkItem?
    private var isVisible = false, lastDismissedAt: Date = .distantPast, observersInstalled = false
    private var localMonitor: Any?

    private init() {}

    func handleEnter(anchorID: UUID, anchorView: NSView, text: String, palette: TokenBarPalette, edge: OdoTooltipEdge) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { if activeAnchorID == anchorID { hideImmediately() }; return }
        installObserversIfNeeded()
        pendingShow?.cancel(); pendingShow = nil; pendingHide?.cancel(); pendingHide = nil
        activeAnchorID = anchorID; activeAnchorView = anchorView; activeText = trimmed; activePalette = palette; activeEdge = edge

        if isVisible || Date().timeIntervalSince(lastDismissedAt) <= Self.warmWindowGrace {
            presentActiveTooltip(animated: !isVisible); return
        }
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in guard let self, self.activeAnchorID == anchorID else { return }; self.presentActiveTooltip(animated: true) }
        }
        pendingShow = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.initialDelay, execute: work)
    }

    func handleUpdate(anchorID: UUID, text: String, palette: TokenBarPalette, edge: OdoTooltipEdge) {
        guard activeAnchorID == anchorID else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { hideImmediately(); return }
        let changed = trimmed != activeText || palette != activePalette || edge != activeEdge
        activeText = trimmed; activePalette = palette; activeEdge = edge
        if isVisible && changed { presentActiveTooltip(animated: false) }
    }

    func handleExit(anchorID: UUID) {
        guard activeAnchorID == anchorID else { return }
        pendingShow?.cancel(); pendingShow = nil; activeAnchorID = nil; activeAnchorView = nil
        guard isVisible else { return }
        pendingHide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in guard let self, self.activeAnchorID == nil else { return }; self.hidePanel(recordWarmDismiss: true) }
        }
        pendingHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.exitGraceDelay, execute: work)
    }

    public func hideImmediately() {
        pendingShow?.cancel(); pendingShow = nil; pendingHide?.cancel(); pendingHide = nil
        activeAnchorID = nil; activeAnchorView = nil
        hidePanel(recordWarmDismiss: false)
    }

    private func ensurePanel() -> (OdoTooltipPanel, NSHostingView<OdoTooltipBubbleView>) {
        if let panel, let hostingView { return (panel, hostingView) }
        let hosting = NSHostingView(rootView: OdoTooltipBubbleView(text: "", palette: activePalette))
        let p = OdoTooltipPanel(contentRect: NSRect(x: 0, y: 0, width: 80, height: 32), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true; p.becomesKeyOnlyIfNeeded = true
        p.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 12)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false; p.animationBehavior = .none
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.contentView = hosting
        self.panel = p; self.hostingView = hosting
        return (p, hosting)
    }

    private func presentActiveTooltip(animated: Bool) {
        guard let anchorView = activeAnchorView, let win = anchorView.window, win.isVisible else { hideImmediately(); return }
        let screenRect = win.convertToScreen(anchorView.convert(anchorView.bounds, to: nil))
        guard screenRect.insetBy(dx: -3, dy: -3).contains(NSEvent.mouseLocation) else { hideImmediately(); return }

        let (panel, hosting) = ensurePanel()
        panel.appearance = win.appearance ?? NSAppearance(named: activePalette.isDark ? .darkAqua : .aqua)
        hosting.rootView = OdoTooltipBubbleView(text: activeText, palette: activePalette)
        hosting.invalidateIntrinsicContentSize(); hosting.frame = NSRect(x: 0, y: 0, width: 320, height: 120); hosting.layoutSubtreeIfNeeded()

        let pad = OdoTooltipBubbleView.shadowPad, fit = hosting.fittingSize
        let pSize = NSSize(width: ceil(fit.width), height: ceil(fit.height))
        let bSize = NSSize(width: max(20, pSize.width - pad * 2), height: max(18, pSize.height - pad * 2))
        let visFrame = (win.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = OdoTooltipGeometry.computeBubbleOrigin(anchorScreenRect: screenRect, bubbleSize: bSize, preferredEdge: activeEdge, windowFrame: win.frame, visibleScreenFrame: visFrame)

        panel.setFrame(NSRect(origin: NSPoint(x: origin.x - pad, y: origin.y - pad), size: pSize), display: false)
        hosting.frame = NSRect(origin: .zero, size: pSize); hosting.layoutSubtreeIfNeeded(); panel.displayIfNeeded()

        if currentParentWindow !== win || panel.parent !== win {
            panel.parent?.removeChildWindow(panel)
            win.addChildWindow(panel, ordered: .above); currentParentWindow = win
        }
        let targetLevel = NSWindow.Level(rawValue: max(win.level.rawValue + 1, NSWindow.Level.popUpMenu.rawValue + 12))
        if panel.level != targetLevel { panel.level = targetLevel }

        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && !isVisible {
            panel.alphaValue = 0; panel.order(.above, relativeTo: win.windowNumber)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12; ctx.timingFunction = CAMediaTimingFunction(name: .easeOut); panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1; panel.order(.above, relativeTo: win.windowNumber)
        }
        isVisible = true
    }

    private func hidePanel(recordWarmDismiss: Bool) {
        if recordWarmDismiss { lastDismissedAt = Date() }
        isVisible = false
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel); currentParentWindow = nil
        panel.alphaValue = 0; panel.orderOut(nil)
    }

    private func installObserversIfNeeded() {
        guard !observersInstalled else { return }
        observersInstalled = true
        let nc = NotificationCenter.default
        for name in [NSMenu.didBeginTrackingNotification, NSPopover.willCloseNotification, NSApplication.willHideNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in Task { @MainActor [weak self] in self?.hideImmediately() } }
        }
        nc.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            let w = note.object as? NSWindow
            Task { @MainActor [weak self] in
                guard let self, w == nil || w === self.currentParentWindow || w === self.activeAnchorView?.window else { return }
                self.hideImmediately()
            }
        }
        nc.addObserver(forName: NSApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentParentWindow?.styleMask.contains(.nonactivatingPanel) != true else { return }
                self.hideImmediately()
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]) { [weak self] ev in
            Task { @MainActor [weak self] in self?.hideImmediately() }
            return ev
        }
    }
}

private final class OdoTooltipAnchorNSView: NSView {
    let anchorID = UUID()
    var tooltipText = "", palette = ThemeTokens.palette(for: .light, systemScheme: .light), edge: OdoTooltipEdge = .auto
    private var trackingArea: NSTrackingArea?, isMouseInside = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area); trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event); isMouseInside = true
        OdoTooltipManager.shared.handleEnter(anchorID: anchorID, anchorView: self, text: tooltipText, palette: palette, edge: edge)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event); isMouseInside = false
        OdoTooltipManager.shared.handleExit(anchorID: anchorID)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil && isMouseInside { isMouseInside = false; OdoTooltipManager.shared.handleExit(anchorID: anchorID) }
    }

    func syncContent(text: String, palette: TokenBarPalette, edge: OdoTooltipEdge) {
        self.tooltipText = text; self.palette = palette; self.edge = edge
        if isMouseInside { OdoTooltipManager.shared.handleUpdate(anchorID: anchorID, text: text, palette: palette, edge: edge) }
    }
}

private struct OdoTooltipAnchorRepresentable: NSViewRepresentable {
    let text: String; let palette: TokenBarPalette; let edge: OdoTooltipEdge
    func makeNSView(context: Context) -> OdoTooltipAnchorNSView { let v = OdoTooltipAnchorNSView(frame: .zero); v.syncContent(text: text, palette: palette, edge: edge); return v }
    func updateNSView(_ v: OdoTooltipAnchorNSView, context: Context) { v.syncContent(text: text, palette: palette, edge: edge) }
}

public extension View {
    func odoTooltip(_ text: String, palette: TokenBarPalette, edge: OdoTooltipEdge = .auto) -> some View {
        background(OdoTooltipAnchorRepresentable(text: text, palette: palette, edge: edge).allowsHitTesting(false))
            .accessibilityHint(text)
    }
}
