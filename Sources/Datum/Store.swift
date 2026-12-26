import DatumCore
import SwiftUI

/// Designs live in Documents/Designs/<name>.datum folders, so they show up in the Files app.
@MainActor final class Store: ObservableObject {
    struct Entry: Identifiable, Hashable { var url: URL; var name: String; var date: Date; var size: Size?; var id: URL { url } }
    struct Size: Codable, Hashable { var extent: Extent; var unit: LengthUnit }
    static let sizeFile = "size.json"
    @Published var entries: [Entry] = []
    @Published var incoming: URL?
    @Published var problem: String?
    static let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Designs", isDirectory: true)

    init() { try? FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true); refresh() }

    func refresh() {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let l = (try? FileManager.default.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []
        entries = l.filter { $0.pathExtension == "datum" }.map { u in
            let d = (try? u.appendingPathComponent("design.json").resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast
            return Entry(url: u, name: u.deletingPathExtension().lastPathComponent, date: d, size: (try? Data(contentsOf: u.appendingPathComponent(Self.sizeFile))).flatMap { try? JSONDecoder().decode(Size.self, from: $0) })
        }.sorted { $0.date > $1.date }
    }
    static func clean(_ n: String) -> String {
        let t = n.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\n")).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return String((t.isEmpty || t.hasPrefix(".") ? "Untitled" : t).prefix(80))
    }
    static func freeURL(_ name: String) -> URL {
        let n = clean(name)
        var u = root.appendingPathComponent("\(n).datum", isDirectory: true), k = 2
        while FileManager.default.fileExists(atPath: u.path) { u = root.appendingPathComponent("\(n) \(k).datum", isDirectory: true); k += 1 }
        return u
    }
    func create(_ name: String, fill: (inout Design, URL) throws -> Void = { _, _ in }) throws -> URL {
        let u = Self.freeURL(name)
        try FileManager.default.createDirectory(at: u.appendingPathComponent("files"), withIntermediateDirectories: true)
        var d = Design(name: u.deletingPathExtension().lastPathComponent)
        d.unit = Locale.current.measurementSystem == .us ? .inch : .mm
        if let s = UserDefaults.standard.string(forKey: "unit"), let q = LengthUnit(rawValue: s) { d.unit = q }
        do { try fill(&d, u.appendingPathComponent("files")); try Self.save(d, u) } catch { try? FileManager.default.removeItem(at: u); throw error }
        refresh()
        return u
    }
    static func save(_ d: Design, _ u: URL) throws {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        try e.encode(d).write(to: u.appendingPathComponent("design.json"), options: .atomic)
    }
    static func load(_ u: URL) throws -> Design {
        do { return try JSONDecoder().decode(Design.self, from: Data(contentsOf: u.appendingPathComponent("design.json"))) }
        catch { throw Failure("This design can't be opened. It may come from a newer version of 3D Datum.") }
    }
    func rename(_ e: Entry, to n: String) {
        guard Self.clean(n) != e.name else { return }
        do { try FileManager.default.moveItem(at: e.url, to: Self.freeURL(n)) } catch { problem = error.localizedDescription }
        refresh()
    }
    func duplicate(_ e: Entry) { do { try FileManager.default.copyItem(at: e.url, to: Self.freeURL(e.name + " copy")) } catch { problem = error.localizedDescription }; refresh() }
    /// Deleted designs wait in Recently Deleted for 30 days.
    static let trash = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Trash", isDirectory: true)
    func delete(_ e: Entry) {
        do {
            try FileManager.default.createDirectory(at: Self.trash, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: e.url, to: Self.trash.appendingPathComponent("\(Int(Date().timeIntervalSince1970))~\(e.url.lastPathComponent)"))
        } catch { problem = error.localizedDescription }
        refresh()
    }
    var deleted: [(url: URL, name: String, date: Date)] {
        ((try? FileManager.default.contentsOfDirectory(at: Self.trash, includingPropertiesForKeys: nil)) ?? []).compactMap { u in
            let p = u.lastPathComponent.split(separator: "~", maxSplits: 1)
            guard p.count == 2, let t = Double(p[0]) else { return nil }
            let d = Date(timeIntervalSince1970: t)
            if Date().timeIntervalSince(d) > 30 * 86400 { try? FileManager.default.removeItem(at: u); return nil }
            return (u, String(p[1]).replacingOccurrences(of: ".datum", with: ""), d)
        }.sorted { $0.date > $1.date }
    }
    func restore(_ u: URL, _ name: String) { do { try FileManager.default.moveItem(at: u, to: Self.freeURL(name)) } catch { problem = error.localizedDescription }; refresh() }

    /// Copies a picked file into a design. Returns the name it has there.
    static func keep(_ src: URL, in files: URL) throws -> String {
        let open = src.startAccessingSecurityScopedResource()
        defer { if open { src.stopAccessingSecurityScopedResource() } }
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        let base = clean(src.deletingPathExtension().lastPathComponent), ext = src.pathExtension.lowercased()
        var n = "\(base).\(ext)", k = 2
        while FileManager.default.fileExists(atPath: files.appendingPathComponent(n).path) { n = "\(base) \(k).\(ext)"; k += 1 }
        try FileManager.default.copyItem(at: src, to: files.appendingPathComponent(n))
        return n
    }
}
