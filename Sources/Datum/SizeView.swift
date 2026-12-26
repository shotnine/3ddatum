import DatumCore
import SwiftUI

/// Always on screen while modelling: the outer size in mm and inches. Tap for details, hold to copy.
struct SizeChip: View {
    @ObservedObject var w: Workspace
    var open: () -> Void
    var body: some View {
        if let f = w.focus {
            let inch = Extent.usesInches(w.design.unit)
            Button(action: open) {
                VStack(alignment: .leading, spacing: 1) {
                    if f.name != w.design.name { Text(f.name).font(.caption2).foregroundStyle(.secondary) }
                    Text(f.extent.text(inches: inch)).font(.footnote.weight(.semibold).monospacedDigit()).foregroundStyle(.primary)
                    Text(f.extent.text(inches: !inch)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }.lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 10).padding(.vertical, 6).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain).opacity(w.working ? 0.5 : 1)
            .contextMenu {
                Button("Copy Size", systemImage: "doc.on.doc") { UIPasteboard.general.string = f.extent.note(f.name, w.design.unit) }
                Button("Copy in mm") { UIPasteboard.general.string = f.extent.text(inches: false) }
                Button("Copy in Inches") { UIPasteboard.general.string = f.extent.text(inches: true) }
            }
            .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton).accessibilityLabel("Size of \(f.name)").accessibilityValue(f.extent.both(w.design.unit))
        }
    }
}

/// Width, depth and height in both systems, and a button that copies them.
struct SizeRows: View {
    let name: String, extent: Extent, unit: LengthUnit
    @State private var copied = false
    var body: some View {
        row("Width (X)", extent.size.x); row("Depth (Y)", extent.size.y); row("Height (Z)", extent.size.z)
        Button {
            UIPasteboard.general.string = extent.note(name, unit)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            copied = true
            Task { try? await Task.sleep(for: .seconds(2)); copied = false }
        } label: { Label(copied ? "Copied" : "Copy Size", systemImage: copied ? "checkmark" : "doc.on.doc") }
    }
    private func row(_ t: String, _ mm: Double) -> some View {
        let i = Extent.usesInches(unit), a = Extent.number(mm, inches: i) + (i ? " in" : " mm"), b = Extent.number(mm, inches: !i) + (i ? " mm" : " in")
        return LabeledContent(t) { VStack(alignment: .trailing) { Text(a).foregroundStyle(.primary); Text(b).font(.caption).foregroundStyle(.secondary) }.monospacedDigit().textSelection(.enabled) }
    }
}

struct SizeView: View {
    @ObservedObject var w: Workspace
    var export: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            GlassList {
                let l = w.pieces
                if let e = Extent.around(l.map(\.extent)) {
                    Section(l.count > 1 ? "Everything Together" : w.design.name) { SizeRows(name: w.design.name, extent: e, unit: w.design.unit) }
                    if l.count > 1 { ForEach(l) { p in Section(p.name) { SizeRows(name: p.name, extent: p.extent, unit: w.design.unit) } } }
                    if w.editing == nil {
                        Section {
                            if l.contains(where: { $0.scan == nil }) { Button("Export for Printing", systemImage: "square.and.arrow.up", action: export) }
                            ForEach(l.filter { $0.scan != nil }) { p in
                                if let m = p.scan.flatMap({ w.meshes[$0] }) { ShareLink(item: ExportFile(name: "\(p.name).stl", make: { m.stl() }), subject: Text("\(p.name), \(p.extent.both(w.design.unit))"), preview: SharePreview("\(p.name).stl")) { Label("Send \(p.name) as STL", systemImage: "square.and.arrow.up") } }
                            }
                        }
                    }
                    Section { Text("The smallest box around the part, as it stands in the design. Hidden bodies don't count.").font(.footnote).foregroundStyle(.secondary) }
                } else { ContentUnavailableView("Nothing to Measure", systemImage: "ruler", description: Text("Make a solid body or show a hidden one.")) }
            }.navigationTitle("Size").navigationBarTitleDisplayMode(.inline).toolbar { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
    }
}
