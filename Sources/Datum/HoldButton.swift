import DatumCore
import SwiftUI

/// Works while a thumb rests on it and the other hand draws. A quick tap keeps it on.
struct HoldButton: View {
    @ObservedObject var m: SketchModel
    let kind: DirectionLock
    private var title: String { kind == .axis ? "Axis" : "Angle" }
    var body: some View {
        let on = m.lock == kind || m.keyLock == kind
        VStack(spacing: 2) {
            Image(systemName: m.latched == kind ? "lock.fill" : kind == .axis ? "arrow.up.and.down.and.arrow.left.and.right" : "angle").font(.system(size: 20, weight: .semibold)).frame(height: 24)
            Text(title).font(.system(size: 11, weight: .semibold))
        }
        .frame(width: 64, height: 64).foregroundStyle(on ? .white : .primary)
        .background { if on { Circle().fill(.orange) } else { Circle().fill(.ultraThinMaterial) } }
        .overlay(Touch(down: { m.press(kind) }, up: { m.release(kind) }))
        .accessibilityElement(children: .ignore).accessibilityLabel("\(title) lock").accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { m.press(kind); m.release(kind) }
    }
    /// SwiftUI gestures can wait on each other; plain touches start at once, whatever the other hand does.
    struct Touch: UIViewRepresentable {
        var down: () -> Void, up: () -> Void
        final class Pad: UIView {
            var down: () -> Void = {}, up: () -> Void = {}
            private var held = false
            private func letGo() { if held { held = false; up() } }
            override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent?) { if !held { held = true; down() } }
            override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent?) { letGo() }
            override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent?) { letGo() }
        }
        func makeUIView(context: Context) -> Pad { let v = Pad(); v.backgroundColor = .clear; return v }
        func updateUIView(_ v: Pad, context: Context) { v.down = down; v.up = up }
    }
}
