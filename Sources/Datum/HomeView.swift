import DatumCore
import SwiftUI
import UniformTypeIdentifiers

struct HomeView: View {
    @EnvironmentObject private var store: Store
    @State private var open: SharedURL?
    @State private var scanning = false
    @State private var importing = false
    @State private var about = false
    @State private var name = ""
    @State private var naming = false
    @State private var renaming: Store.Entry?
    @State private var busy = false
    @State private var deleting: Store.Entry?
    @State private var trash = false
    var body: some View {
        NavigationStack {
            ScrollView {
                HStack(spacing: 12) {
                    big("New Design", "plus.square", .orange) { name = ""; naming = true }.keyboardShortcut("n")
                    big("3D Scan", "viewfinder", .blue) { scanning = true }
                    big("Import", "square.and.arrow.down", .green) { importing = true }.keyboardShortcut("o")
                }.padding([.horizontal, .top])
                if store.entries.isEmpty {
                    ContentUnavailableView { Label("No Designs Yet", systemImage: "cube.transparent") } description: { Text("Start with a sketch, scan something, or open the example.") } actions: { Button("Open the Example") { example() }.buttonStyle(.bordered) }.padding(.top, 60)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 14)], spacing: 16) {
                    ForEach(store.entries) { e in
                        Button { open = SharedURL(url: e.url) } label: { card(e) }.buttonStyle(.plain)
                            .contextMenu {
                                if let s = e.size { Button("Copy Size", systemImage: "ruler") { UIPasteboard.general.string = s.extent.note(e.name, s.unit) } }
                                Button("Rename", systemImage: "pencil") { name = e.name; renaming = e }; Button("Duplicate", systemImage: "plus.square.on.square") { store.duplicate(e) }
                                Button("Delete", systemImage: "trash", role: .destructive) { deleting = e }
                            }
                    }
                }.padding()
            }
            .navigationTitle("3D Datum")
            .toolbar { Menu { Button("Example Design", systemImage: "cube") { example() }; Button("Recently Deleted", systemImage: "trash") { trash = true }; Button("About", systemImage: "info.circle") { about = true } } label: { Image(systemName: "ellipsis.circle") } }
            .overlay { if busy { ProgressView("Opening…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)) } }
        }
        .fullScreenCover(item: $open, onDismiss: store.refresh) { EditorHost($0.url) }
        .sheet(isPresented: $scanning) { ScanView(done: scanned) }
        .sheet(isPresented: $about) { AboutView() }
        .sheet(isPresented: $trash) { TrashView() }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.types) { if case .success(let u) = $0 { bring(u) } }
        .alert("New Design", isPresented: $naming) { TextField("Name", text: $name); Button("Cancel", role: .cancel) {}; Button("Create") { make(name) } }
        .alert("Rename Design", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) { TextField("Name", text: $name); Button("Cancel", role: .cancel) {}; Button("Rename") { if let e = renaming { store.rename(e, to: name) } } }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) { Button("Delete", role: .destructive) { if let e = deleting { store.delete(e) } } } message: { Text("It stays in Recently Deleted for 30 days.") }
        .alert("Something went wrong", isPresented: Binding(get: { store.problem != nil }, set: { if !$0 { store.problem = nil } })) { Button("OK") {} } message: { Text(store.problem ?? "") }
        .onReceive(NotificationCenter.default.publisher(for: Workspace.sizeChanged)) { _ in store.refresh() }
        .onChange(of: store.incoming) { _, u in if let u { store.incoming = nil; bring(u) } }
    }
    static let types: [UTType] = ["step", "stp", "igs", "iges", "brep", "stl", "obj", "ply", "usdz", "dxf"].compactMap { UTType(filenameExtension: $0) } + [.data]
    private func big(_ t: String, _ i: String, _ c: Color, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { VStack(spacing: 8) { Image(systemName: i).font(.title); Text(t).font(.subheadline.weight(.semibold)) }.frame(maxWidth: .infinity).padding(.vertical, 18).background(c.opacity(0.16), in: RoundedRectangle(cornerRadius: 16)) }.foregroundStyle(c)
    }
    private func card(_ e: Store.Entry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack { RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemBackground)); if let i = UIImage(contentsOfFile: e.url.appendingPathComponent("thumb.jpg").path) { Image(uiImage: i).resizable().scaledToFill() } else { Image(systemName: "cube").font(.largeTitle).foregroundStyle(.tertiary) } }.frame(height: 130).clipShape(RoundedRectangle(cornerRadius: 14))
            Text(e.name).font(.subheadline.weight(.medium)).lineLimit(1)
            if let s = e.size { Text(s.extent.text(inches: Extent.usesInches(s.unit))).font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7) }
            Text(e.date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
        }.contentShape(Rectangle())
    }
    private func make(_ n: String, _ f: (inout Design, URL) throws -> Void = { _, _ in }) { do { open = SharedURL(url: try store.create(n, fill: f)) } catch { store.problem = error.localizedDescription } }

    private func scanned(_ m: TriMesh, _ n: String, _ usd: URL?) {
        // Wait for the scanner's own screen to close first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            make("\(n) \(Date().formatted(.dateTime.month(.abbreviated).day().hour().minute()).replacingOccurrences(of: ":", with: "."))") { d, files in
                try m.ply().write(to: files.appendingPathComponent("scan.ply"))
                if let u = usd { try? FileManager.default.copyItem(at: u, to: files.appendingPathComponent("scan.usdz")) }
                d.meshes = [MeshItem(name: "Scan", file: "scan.ply")]
            }
        }
    }
    private func bring(_ u: URL) {
        let ext = u.pathExtension.lowercased(), n = u.deletingPathExtension().lastPathComponent
        busy = true
        DispatchQueue.main.async {
            defer { busy = false }
            make(n) { d, files in
                let f = try Store.keep(u, in: files), at = files.appendingPathComponent(f)
                switch ext {
                case "step", "stp", "igs", "iges", "brep": d.features = [Feature(name: n, kind: .importFile(ImportFeature(file: f)))]
                case "stl", "obj", "ply": d.meshes = [MeshItem(name: n, file: f)]
                case "usdz": let p = at.deletingPathExtension().appendingPathExtension("ply"); try TriMesh.usd(at).uprightMillimetres().ply().write(to: p); d.meshes = [MeshItem(name: n, file: p.lastPathComponent)]
                case "dxf": var s = Sketch(); _ = try s.addDXF(String(decoding: Data(contentsOf: at), as: UTF8.self)); d.features = [Feature(name: n, kind: .sketch(SketchFeature(plane: .xy, sketch: s)))]
                default: throw Failure("3D Datum opens STEP, IGES, BREP, STL, OBJ, PLY, USDZ and DXF files.")
                }
            }
        }
    }
    private func example() { make("Example Bracket") { d, _ in d = Example.bracket(d.name) } }
}

struct TrashView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List { ForEach(store.deleted, id: \.url) { e in HStack { VStack(alignment: .leading) { Text(e.name); Text("Deleted \(e.date, format: .relative(presentation: .named))").font(.caption).foregroundStyle(.secondary) }; Spacer(); Button("Restore") { store.restore(e.url, e.name) }.buttonStyle(.bordered) } } }
                .overlay { if store.deleted.isEmpty { ContentUnavailableView("Nothing Here", systemImage: "trash") } }.navigationTitle("Recently Deleted").navigationBarTitleDisplayMode(.inline).toolbar { Button("Done") { dismiss() } }
        }
    }
}
struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section { LabeledContent("Version", value: "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""))"); Link("Source code", destination: URL(string: "https://github.com/shotnine/3ddatum")!) } footer: { Text("3D Datum is free and open source. Designs stay on this device, in Files › On My iPhone › 3D Datum.") }
                Section("Licenses") { Text("3D Datum is under the GNU LGPL 2.1.\n\nThe modelling kernel is Open CASCADE Technology 8.0.2, © OPEN CASCADE SAS, used under the LGPL 2.1 with the Open CASCADE exception. Its source is at github.com/Open-Cascade-SAS/OCCT, and the build script in 3D Datum's repository lets you build 3D Datum with a changed copy.").font(.footnote) }
            }.navigationTitle("About").navigationBarTitleDisplayMode(.inline).toolbar { Button("Done") { dismiss() } }
        }
    }
}
