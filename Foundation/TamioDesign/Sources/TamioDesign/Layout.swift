//
//  Layout.swift
//  TamioDesign
//

import SwiftUI

#if os(macOS)
    import AppKit

    /// The translucent window backdrop: the desktop shows through, blurred.
    /// With frosted glass on, a clearer material that lets more of the
    /// desktop's colour through, under a tint of the window's own colour
    /// that keeps every text on it readable whatever the wallpaper.
    public struct RXWindowBackground: NSViewRepresentable {
        public init() {}

        public func makeNSView(context: Context) -> GlassBackdropView {
            let view = GlassBackdropView()
            view.glass = context.environment.rxGlass
            return view
        }

        public func updateNSView(_ view: GlassBackdropView, context: Context) {
            if view.glass != context.environment.rxGlass { view.glass = context.environment.rxGlass }
        }
    }

    public final class GlassBackdropView: NSVisualEffectView {
        private let tint = NSView()

        var glass = false {
            didSet { update() }
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            blendingMode = .behindWindow
            state = .followsWindowActiveState
            tint.wantsLayer = true
            tint.frame = bounds
            tint.autoresizingMask = [.width, .height]
            addSubview(tint)
            update()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        override public func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            update()
        }

        private func update() {
            material = glass ? RXGlass.material : .underWindowBackground
            tint.isHidden = !glass
            effectiveAppearance.performAsCurrentDrawingAppearance {
                tint.layer?.backgroundColor = RXGlass.tint.cgColor
            }
        }
    }

    /// Lets the user move a hidden-title-bar window by dragging empty chrome,
    /// and zoom it on double-click.
    public struct RXWindowDragArea: NSViewRepresentable {
        public init() {}

        public final class DragView: NSView {
            override public var mouseDownCanMoveWindow: Bool { true }

            override public func mouseDown(with event: NSEvent) {
                if event.clickCount == 2 {
                    window?.performZoom(nil)
                    return
                }
                window?.performDrag(with: event)
            }
        }

        public func makeNSView(context _: Context) -> NSView { DragView() }
        public func updateNSView(_: NSView, context _: Context) {}
    }

#elseif targetEnvironment(macCatalyst)
    import UIKit

    /// The window backdrop on Mac Catalyst. Content sits on the solid `window`
    /// colour: as Apple's guidance has it, only the controls and navigation
    /// that float above content are glass. With `material`, for a menu bar
    /// popover, the view is clear and the AppKit material shows through.
    /// Either way it keeps the UIKit views it sits in clear and hands its
    /// window to `install`, where the app puts the material underneath, for
    /// the sidebar.
    public struct RXWindowBackground: UIViewRepresentable {
        /// Called with every window a backdrop appears in.
        @MainActor public static var install: ((UIWindow) -> Void)?
        let material: Bool

        public init(material: Bool = false) {
            self.material = material
        }

        public final class ClearView: UIView {
            override public func didMoveToWindow() {
                super.didMoveToWindow()
                clearAncestors()
                if let window { RXWindowBackground.install?(window) }
            }

            override public func layoutSubviews() {
                super.layoutSubviews()
                clearAncestors()
            }

            override public func traitCollectionDidChange(_ previous: UITraitCollection?) {
                super.traitCollectionDidChange(previous)
                // Hosting views take their background colour back on a change
                // of appearance.
                DispatchQueue.main.async { [weak self] in self?.clearAncestors() }
            }

            private func clearAncestors() {
                var next = superview
                while let view = next {
                    if view.backgroundColor != .clear { view.backgroundColor = .clear }
                    view.isOpaque = false
                    next = view.superview
                }
            }
        }

        public func makeUIView(context _: Context) -> ClearView {
            let view = ClearView()
            view.backgroundColor = material ? .clear : UIColor(Color.rxWindow)
            view.isUserInteractionEnabled = false
            return view
        }

        public func updateUIView(_: ClearView, context _: Context) {}
    }
#endif

// MARK: - Lists

public extension View {
    /// Inset-grouped lists on `window`, rows on `surface` cards, `accent` tint.
    func rxGroupedList() -> some View {
        scrollContentBackground(.hidden)
            .background(RXBackdrop().ignoresSafeArea())
            .tint(.rxAccent)
    }

    /// A list row on a frosted `surface`.
    func rxListRow() -> some View {
        listRowBackground(Rectangle().fill(.regularMaterial))
    }
}

/// Caps section header for grouped lists.
public struct RXSectionHeader: View {
    let label: CapsLabel
    public init(_ title: LocalizedStringKey) { label = CapsLabel(title) }
    @_disfavoredOverload
    public init(_ title: some StringProtocol) { label = CapsLabel(title) }
    public var body: some View {
        label
            .textCase(nil)
    }
}

/// The page backdrop: the translucent window on the Mac; on iOS, where the desktop
/// cannot show through, a soft tinted gradient that the frosted cards blur.
public struct RXBackdrop: View {
    public init() {}

    public var body: some View {
        #if os(macOS) || targetEnvironment(macCatalyst)
            RXWindowBackground()
        #else
            ZStack {
                Color.rxWindow
                LinearGradient(
                    colors: [Color.rxAccent.opacity(0.10), .clear, Color.rxSeries2.opacity(0.08)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        #endif
    }
}
