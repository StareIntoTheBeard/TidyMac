import SwiftUI

@main
struct TidyMacApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView().frame(minWidth: 560, minHeight: 640)
        }
        .windowResizability(.contentMinSize)
    }
}

@MainActor
final class Model: ObservableObject {
    @Published var categories: [CleanCategory] = []
    @Published var scanning = false
    @Published var cleaning = false
    @Published var status = "Press Scan to see what can be cleaned."
    @Published var disk = diskUsage()
    @Published var desktopPlan: [(URL, String)] = []
    @Published var excluded: Set<URL> = []

    func selectedSize(_ c: CleanCategory) -> Int64 {
        c.selected ? c.items.filter { !excluded.contains($0.url) }.reduce(0) { $0 + $1.size } : 0
    }
    var selectedTotal: Int64 { categories.reduce(0) { $0 + selectedSize($1) } }
    func toggleItem(_ url: URL) {
        if excluded.contains(url) { excluded.remove(url) } else { excluded.insert(url) }
    }
    func setAll(_ c: CleanCategory, on: Bool) {
        for i in c.items { if on { excluded.remove(i.url) } else { excluded.insert(i.url) } }
    }

    func scan() {
        scanning = true; status = "Scanning…"
        Task {
            let result = await Scanner.scan()
            categories = result
            scanning = false
            disk = diskUsage()
            status = "Found \(fmt(result.reduce(0) { $0 + $1.total })) that can be cleaned."
        }
    }

    func clean() {
        cleaning = true
        let snapshot = categories
        let skip = excluded
        Task.detached {
            let r = Scanner.clean(snapshot, excluded: skip)
            await MainActor.run {
                self.cleaning = false
                self.status = "Freed \(fmt(r.freed))" + (r.failures > 0 ? " (\(r.failures) items skipped — may need Full Disk Access)" : "") + ". Items were moved to Trash."
                self.scan()
            }
        }
    }

    func toggle(_ id: String) {
        if let i = categories.firstIndex(where: { $0.id == id }) { categories[i].selected.toggle() }
    }
}

struct ContentView: View {
    @StateObject private var m = Model()
    @State private var confirm = false
    @State private var showDesktop = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if m.categories.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "sparkles").font(.system(size: 44)).foregroundStyle(.tint)
                    Text(m.status).foregroundStyle(.secondary)
                    if m.scanning { ProgressView() }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(m.categories) { c in CategoryRow(m: m, cat: c) }
                }.listStyle(.inset)
            }
            Divider()
            footer
        }
        .onAppear { m.scan() }
        .confirmationDialog("Clean \(fmt(m.selectedTotal))?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Clean", role: .destructive) { m.clean() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(m.categories.contains { $0.selected && $0.permanent }
                 ? "Everything is moved to Trash except the Trash itself, which is deleted permanently."
                 : "Items are moved to the Trash so you can restore them.")
        }
        .sheet(isPresented: $showDesktop) { DesktopSheet(m: m) }
    }

    var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("TidyMac").font(.title.bold())
                Spacer()
                Button { m.desktopPlan = DesktopOrganizer.plan(); showDesktop = true } label: {
                    Label("Organize Desktop", systemImage: "macwindow")
                }
            }
            ProgressView(value: Double(m.disk.used), total: Double(max(m.disk.total, 1)))
            Text("\(fmt(m.disk.used)) used of \(fmt(m.disk.total))").font(.caption).foregroundStyle(.secondary)
        }.padding()
    }

    var footer: some View {
        HStack {
            Text(m.status).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            Spacer()
            Button("Rescan") { m.scan() }.disabled(m.scanning || m.cleaning)
            Button("Clean \(fmt(m.selectedTotal))") { confirm = true }
                .buttonStyle(.borderedProminent)
                .disabled(m.selectedTotal == 0 || m.scanning || m.cleaning)
        }.padding()
    }
}

struct CategoryRow: View {
    @ObservedObject var m: Model
    let cat: CleanCategory
    @State private var open = false

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            HStack {
                Button("Select all") { m.setAll(cat, on: true) }
                Button("Deselect all") { m.setAll(cat, on: false) }
                Spacer()
            }.buttonStyle(.link).font(.caption)
            ForEach(cat.items) { item in
                HStack {
                    Toggle("", isOn: Binding(
                        get: { !m.excluded.contains(item.url) },
                        set: { _ in m.toggleItem(item.url) }
                    )).labelsHidden().toggleStyle(.checkbox)
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { NSWorkspace.shared.activateFileViewerSelecting([item.url]) } label: {
                        Image(systemName: "magnifyingglass")
                    }.buttonStyle(.borderless).help("Reveal in Finder")
                    Text(fmt(item.size)).foregroundStyle(.secondary).monospacedDigit()
                }.font(.caption)
            }
        } label: {
            HStack(spacing: 10) {
                Toggle("", isOn: Binding(get: { cat.selected }, set: { _ in m.toggle(cat.id) })).labelsHidden()
                Image(systemName: cat.symbol).frame(width: 22).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(cat.title).font(.headline)
                    Text(cat.detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(fmt(m.selectedSize(cat))).monospacedDigit()
                    .foregroundStyle(m.selectedSize(cat) == 0 ? .secondary : .primary)
            }
        }.padding(.vertical, 4)
    }
}

struct DesktopSheet: View {
    @ObservedObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @State private var result: String?

    var grouped: [(String, Int)] {
        Dictionary(grouping: m.desktopPlan, by: { $0.1 }).map { ($0.key, $0.value.count) }.sorted { $0.0 < $1.0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Organize Desktop").font(.title2.bold())
            if m.desktopPlan.isEmpty {
                Text("Your Desktop has no loose files. Nice.")
            } else {
                Text("\(m.desktopPlan.count) loose files will move into folders inside Desktop/Tidy. Nothing is deleted.")
                ForEach(grouped, id: \.0) { g in
                    HStack { Image(systemName: "folder"); Text(g.0); Spacer(); Text("\(g.1)").foregroundStyle(.secondary) }
                }
            }
            if let result { Text(result).foregroundStyle(.green) }
            HStack {
                Spacer()
                Button("Close") { dismiss() }
                Button("Organize") {
                    let n = DesktopOrganizer.organize(m.desktopPlan)
                    result = "Moved \(n) files."
                    m.desktopPlan = []
                }.buttonStyle(.borderedProminent).disabled(m.desktopPlan.isEmpty)
            }
        }.padding(24).frame(width: 380)
    }
}
