import SwiftUI
import UniformTypeIdentifiers

/// ☰: things used now and then.
struct MainMenu: View {
    @EnvironmentObject private var browser: Browser
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                NavigationLink { ClosedView(leave: { dismiss() }) } label: { Label("最近閉じたタブとグループ", systemImage: "clock.arrow.circlepath") }
                NavigationLink { HistoryView(leave: { dismiss() }) } label: { Label("履歴", systemImage: "clock") }
                NavigationLink { SettingsView() } label: { Label("設定", systemImage: "gearshape") }
            }
            .navigationTitle("メニュー")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct ClosedView: View {
    var leave: (() -> Void)?
    @EnvironmentObject private var browser: Browser
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(browser.session.closed) { entry in
                Button {
                    browser.reopen(entry.id, go: true)
                    leave?() ?? dismiss()
                } label: {
                    Label {
                        VStack(alignment: .leading) {
                            Text(entry.name).lineLimit(1)
                            Text("\(entry.pages.count)個のタブ、\(entry.closedAt.formatted(.relative(presentation: .named)))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: entry.pages.count > 1 ? "square.stack" : "square") }
                }
                .foregroundStyle(.primary)
            }
        }
        .overlay { if browser.session.closed.isEmpty { ContentUnavailableView("まだありません", systemImage: "clock.arrow.circlepath") } }
        .navigationTitle("最近閉じたタブとグループ")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if !browser.session.closed.isEmpty { Button("消去") { browser.forgetClosed() } } }
    }
}

struct HistoryView: View {
    var leave: () -> Void
    @EnvironmentObject private var browser: Browser
    @State private var words = ""
    @State private var asking = false

    var body: some View {
        List {
            ForEach(browser.history.matching(words, limit: 300)) { visit in
                Button { browser.open(visit.url, title: visit.title); leave() } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(visit.title.isEmpty ? Address.shown(visit.url) : visit.title).lineLimit(1)
                        Text("\(Address.shown(visit.url))、\(visit.at.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .foregroundStyle(.primary)
                .swipeActions { Button("削除", role: .destructive) { browser.remove(visit: visit.id) } }
            }
        }
        .searchable(text: $words, prompt: "履歴を探す")
        .navigationTitle("履歴")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("全部消す") { asking = true }.disabled(browser.history.visits.isEmpty) }
        .confirmationDialog("履歴を全部消しますか？", isPresented: $asking, titleVisibility: .visible) {
            Button("全部消す", role: .destructive) { browser.clearHistory() }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var browser: Browser
    @State private var exporting = false
    @State private var importing = false
    @State private var clearing = false
    @State private var message: String?

    var body: some View {
        Form {
            Section("検索") {
                Picker("検索エンジン", selection: $browser.settings.engine) {
                    ForEach(SearchEngine.allCases) { Text($0.name).tag($0) }
                }
            }
            Section {
                Toggle("新しいタブを強いブロックで始める", isOn: $browser.settings.strongByDefault)
            } header: { Text("移動ブロック") } footer: {
                Text("強いブロックでは、同じサイトの中だけ移動できます。URL欄の盾で、タブごとに切り替えられます。")
            }
            Section("ブックマーク") {
                Button("JSONに書き出す") { exporting = true }
                Button("JSONを読み込む") { importing = true }
            }
            Section {
                Button("サイトのデータを消す", role: .destructive) { clearing = true }
            } footer: { Text("Cookieとキャッシュを消します。ログインしているサイトからはログアウトします。") }
            Section {
                LabeledContent("バージョン", value: Self.version)
            }
        }
        .navigationTitle("設定")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $exporting, document: BookmarkFile(library: browser.library), contentType: .json,
                      defaultFilename: "ブックマーク") { result in
            if case .failure(let error) = result { message = error.localizedDescription }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let file = try result.get()
                let open = file.startAccessingSecurityScopedResource()
                defer { if open { file.stopAccessingSecurityScopedResource() } }
                message = "\(try browser.importBookmarks(Data(contentsOf: file)))件を追加しました。"
            } catch { message = "読み込めませんでした。このアプリで書き出したJSONを選んでください。" }
        }
        .confirmationDialog("サイトのデータを消しますか？", isPresented: $clearing, titleVisibility: .visible) {
            Button("消す", role: .destructive) { Task { await browser.clearSiteData(); message = "消しました。" } }
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] ?? "") (\(info["CFBundleVersion"] ?? ""))"
    }
}

struct BookmarkFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    var library: BookmarkLibrary

    init(library: BookmarkLibrary) { self.library = library }
    init(configuration: ReadConfiguration) throws {
        library = try BookmarkLibrary.read(configuration.file.regularFileContents ?? Data())
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try library.exported())
    }
}

/// …: the page on screen.
struct PageMenu: View {
    struct Actions {
        var find = {}, reload = {}, forward = {}, copy = {}, app = {}, desktop = {}, stopped = {}
        var zoom: (Int) -> Void = { _ in }
    }

    var title: String
    var canGoForward: Bool
    var stopped: Int
    var actions: Actions
    @EnvironmentObject private var browser: Browser
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(title.isEmpty ? "このページ" : title).font(.headline).lineLimit(1)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    tile("ページ内検索", "magnifyingglass", actions.find)
                    tile("再読み込み", "arrow.clockwise", actions.reload)
                    tile("進む", "chevron.right", actions.forward).disabled(!canGoForward)
                    tile("URLをコピー", "doc.on.doc", actions.copy)
                    tile("アプリで開く", "arrow.up.forward.app", actions.app)
                    tile("PC版と切り替え", "desktopcomputer", actions.desktop)
                }
                HStack {
                    Text("文字サイズ")
                    Spacer()
                    Button { zoom(-10) } label: { Image(systemName: "textformat.size.smaller").frame(width: 48, height: 40) }.accessibilityLabel("小さく")
                    Text("\(browser.settings.zoom)%").monospacedDigit().frame(width: 52)
                    Button { zoom(10) } label: { Image(systemName: "textformat.size.larger").frame(width: 48, height: 40) }.accessibilityLabel("大きく")
                }
                Toggle("このタブからアプリへの移動を許可", isOn: Binding(get: { browser.session.current.allowsApps }, set: { _ in browser.toggleApps() }))
                if stopped > 0 {
                    Button { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: actions.stopped) } label: {
                        Label("止めた移動を見る（\(stopped)）", systemImage: "shield")
                    }
                }
            }
            .padding(18).padding(.top, 12)
        }
        .background(Color.page)
    }

    private func zoom(_ step: Int) {
        browser.settings.zoom = min(200, max(50, browser.settings.zoom + step))
        actions.zoom(browser.settings.zoom)
    }

    private func tile(_ name: String, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button {
            dismiss()
            // After the sheet has gone: some of these need the page on screen.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: run)
        } label: {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 20))
                Text(name).font(.caption).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).frame(height: 76)
            .background(Color.bar, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// What the block stopped on this page.
struct StoppedView: View {
    struct Item: Identifiable {
        var id = UUID()
        var url: URL
        var reason: MoveBlock.Reason
    }

    var items: [Item]
    var open: (URL, MoveBlock.Reason) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(items) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.url.scheme?.hasPrefix("http") == true ? Address.shown(item.url) : item.url.absoluteString).lineLimit(1)
                        Text(name(item.reason)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("開く") { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { open(item.url, item.reason) } }
                }
            }
            .overlay { if items.isEmpty { ContentUnavailableView("このページで止めたものはありません", systemImage: "shield") } }
            .navigationTitle("止めた移動")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func name(_ reason: MoveBlock.Reason) -> String {
        switch reason {
        case .veil: return "透明な広告"
        case .advert: return "広告からの移動"
        case .popup: return "勝手に開くタブ"
        case .unasked: return "勝手な移動"
        case .strong: return "別サイトへの移動（強いブロック）"
        case .app: return "アプリへの移動"
        }
    }
}
