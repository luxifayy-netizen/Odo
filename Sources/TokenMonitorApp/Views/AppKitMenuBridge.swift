// INPUT: SwiftUI custom button labels, imperative NSMenu builders, and AppearanceThemeMode for NSPopover frame styling.
// OUTPUT: Native NSMenu popup bridge (ActionMenuItem, NativeMenuTrigger) and ΔRGB=0 NSPopover arrow frame background sync (PopoverChromeSyncView).
// POS: AppKit/SwiftUI chrome & popup menu bridge in Sources/TokenMonitorApp/Views/AppKitMenuBridge.swift.

import AppKit
import SwiftUI
import TokenMonitorCore

public final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void
    public init(title: String, image: NSImage? = nil, isChecked: Bool = false, isEnabled: Bool = true, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(handleAction), keyEquivalent: "")
        self.target = self; self.image = image; self.state = isChecked ? .on : .off; self.isEnabled = isEnabled
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func handleAction() { handler() }
}

public final class AnchorBox { public weak var nsView: NSView?; public init() {} }

public struct MenuAnchorProbe: NSViewRepresentable {
    public let box: AnchorBox
    public init(box: AnchorBox) { self.box = box }
    public func makeNSView(context: Context) -> NSView { let v = NSView(frame: .zero); box.nsView = v; return v }
    public func updateNSView(_ nsView: NSView, context: Context) { box.nsView = nsView }
}

public enum NativeMenuAlignment: Sendable { case leading(inset: CGFloat = 0), trailing(inset: CGFloat = 0) }

public struct NativeMenuTrigger<Label: View>: View {
    private let isDisabled: Bool
    private let alignment: NativeMenuAlignment
    private let onHoverChanged: ((Bool) -> Void)?
    private let buildMenu: () -> NSMenu
    private let label: () -> Label
    @State private var anchorBox = AnchorBox()

    public init(isDisabled: Bool = false, alignment: NativeMenuAlignment = .leading(), onHoverChanged: ((Bool) -> Void)? = nil, buildMenu: @escaping () -> NSMenu, @ViewBuilder label: @escaping () -> Label) {
        self.isDisabled = isDisabled; self.alignment = alignment; self.onHoverChanged = onHoverChanged; self.buildMenu = buildMenu; self.label = label
    }

    public var body: some View {
        Button {
            guard !isDisabled else { return }
            let menu = buildMenu(); menu.autoenablesItems = false; menu.font = NSFont.systemFont(ofSize: 12.5, weight: .regular)
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.async {
                if let anchor = anchorBox.nsView, anchor.window != nil {
                    menu.appearance = anchor.window?.appearance ?? anchor.effectiveAppearance; menu.update()
                    let menuW = Self.estimatedMenuWidth(menu)
                    let originX: CGFloat = switch alignment { case .leading(let i): i; case .trailing(let i): anchor.bounds.width - i - menuW }
                    menu.popUp(positioning: nil, at: NSPoint(x: originX, y: anchor.isFlipped ? anchor.bounds.height + 4 : -4), in: anchor)
                } else {
                    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
                }
                onHoverChanged?(false)
            }
        } label: {
            label().background(MenuAnchorProbe(box: anchorBox))
        }
        .buttonStyle(.plain).disabled(isDisabled).onHover { onHoverChanged?($0) }
    }

    private static func estimatedMenuWidth(_ menu: NSMenu) -> CGFloat {
        if menu.size.width > 40 { return max(menu.minimumWidth, ceil(menu.size.width)) }
        let font = menu.font ?? NSFont.systemFont(ofSize: 12.5, weight: .regular)
        let maxW = menu.items.compactMap { item -> CGFloat? in
            guard !item.isSeparatorItem else { return nil }
            return (item.title as NSString).size(withAttributes: [.font: font]).width + (item.image != nil ? 22 : 0) + (item.hasSubmenu ? 16 : 0) + 38
        }.max() ?? 140
        return max(menu.minimumWidth, ceil(maxW))
    }
}

public struct PopoverChromeSyncView: NSViewRepresentable {
    public let mode: AppearanceThemeMode
    public init(mode: AppearanceThemeMode) { self.mode = mode }
    public func makeNSView(context: Context) -> ChromeProbeNSView { let v = ChromeProbeNSView(); v.mode = mode; return v }
    public func updateNSView(_ v: ChromeProbeNSView, context: Context) { v.mode = mode; v.syncPopoverFrameBackground() }

    public final class ChromeProbeNSView: NSView {
        private static let fillID = NSUserInterfaceItemIdentifier("TokenBar.PopoverArrowFill")
        public var mode: AppearanceThemeMode = .system

        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow(); syncPopoverFrameBackground()
            DispatchQueue.main.async { [weak self] in self?.syncPopoverFrameBackground() }
        }
        public override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); syncPopoverFrameBackground() }
        public override func layout() { super.layout(); syncPopoverFrameBackground() }

        public func syncPopoverFrameBackground() {
            guard let win = window, let content = win.contentView, let frame = content.superview,
                  String(describing: type(of: frame)).contains("Popover") else { return }
            let target = ThemeTokens.appKitAppearance(for: mode)
            if win.appearance != target { win.appearance = target }
            if !win.allowsToolTipsWhenApplicationIsInactive { win.allowsToolTipsWhenApplicationIsInactive = true }
            let fillView: PopoverFillLayerView = (frame.subviews.first { $0.identifier == Self.fillID } as? PopoverFillLayerView) ?? {
                let v = PopoverFillLayerView(frame: frame.bounds); v.identifier = Self.fillID; v.autoresizingMask = [.width, .height]
                frame.addSubview(v, positioned: .below, relativeTo: content); return v
            }()
            fillView.frame = frame.bounds; fillView.fillColor = ThemeTokens.nsCanvasColor(for: mode); fillView.needsDisplay = true
        }
    }
}

public final class PopoverFillLayerView: NSView {
    public var fillColor: NSColor = .windowBackgroundColor { didSet { needsDisplay = true } }
    public override func draw(_ dirtyRect: NSRect) { fillColor.setFill(); dirtyRect.fill() }
}
