import DatumCore
import SwiftUI
import UIKit

// Menus stay see-through and can be moved out of the way, so the model is never hidden for long.

/// A list or form that lets the model show through.
struct GlassList<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View { List { Group { content() }.listRowBackground(Color(.secondarySystemGroupedBackground).opacity(0.45)) }.scrollContentBackground(.hidden) }
}
struct GlassForm<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View { Form { Group { content() }.listRowBackground(Color(.secondarySystemGroupedBackground).opacity(0.45)) }.scrollContentBackground(.hidden) }
}

struct Grabber: View { var body: some View { Capsule().fill(.secondary).frame(width: 40, height: 5) } }

/// The bars at the bottom: swipe them down to put them away, tap or pull the handle to bring them back.
struct Tuck<Content: View>: View {
    @Binding var away: Bool
    @ViewBuilder var content: () -> Content
    private func set(_ v: Bool) { withAnimation(.snappy(duration: 0.2)) { away = v } }
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 16).onEnded { g in
            let d = g.translation
            if abs(d.height) > 24, abs(d.height) > abs(d.width) * 1.5 { set(d.height > 0) }
        }
    }
    var body: some View {
        VStack(spacing: 4) {
            Button { set(!away) } label: { Grabber().frame(width: 96, height: away ? 30 : 18).background(.ultraThinMaterial, in: Capsule()).contentShape(Rectangle()) }
                .buttonStyle(.plain).accessibilityLabel(away ? "Show tools" : "Hide tools")
            if !away { VStack(spacing: 0) { content() }.transition(.move(edge: .bottom).combined(with: .opacity)) }
        }.simultaneousGesture(swipe)
    }
}

/// Keys that work while nothing is being typed. Holding ⌘ on an iPad lists them.
struct Shortcut { var title: String, key: KeyEquivalent, mods: EventModifiers = [], run: () -> Void
    init(_ t: String, _ k: KeyEquivalent, _ m: EventModifiers = [], _ f: @escaping () -> Void) { title = t; key = k; mods = m; run = f }
}
struct Shortcuts: View {
    var list: [Shortcut]
    var body: some View {
        ZStack { ForEach(list.indices, id: \.self) { i in Button(list[i].title, action: list[i].run).keyboardShortcut(list[i].key, modifiers: list[i].mods) } }
            .frame(width: 0, height: 0).opacity(0).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Mouse buttons and wheel.
@MainActor enum Mouse {
    static let middle = UIEvent.ButtonMask.button(3)
    /// A notched wheel zooms; smooth trackpad scrolling keeps moving the view.
    static func wheel(_ v: UIView & UIGestureRecognizerDelegate, _ f: Selector) {
        let g = UIPanGestureRecognizer(target: v, action: f)
        g.allowedScrollTypesMask = .discrete; g.allowedTouchTypes = []; g.delegate = v
        v.addGestureRecognizer(g)
    }
    static func zoom(_ g: UIPanGestureRecognizer, _ c: Camera) {
        let t = g.translation(in: g.view); g.setTranslation(.zero, in: g.view)
        c.stop(); c.zoom(exp(Double(t.y) * 0.006), at: g.location(in: g.view))
    }
}
