import SwiftUI
import UniformTypeIdentifiers

/// ☰: things used now and then.
struct MainMenu: View {
    /// Goes to a profile, by way of its password when it is locked.
    var enter: (String) -> Void
    @EnvironmentObject private var browser: Browser
    @EnvironmentObject private var profiles: Profiles
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) { ForEach(profiles.list) { chip($0) } }.padding(.vertical, 2)
                        }
                        NavigationLink { ProfilesView() } label: { Label("プロフィール", systemImage: "person.2") }
                    }
                    Section {
                        if browser.split == nil {
                            NavigationLink { SplitPicker(leave: { dismiss() }) } label: { Label("2画面", systemImage: "rectangle.split.1x2") }
                        } else {
                            Button { browser.endSplit(); dismiss() } label: { Label("1画面に戻す", systemImage: "rectangle") }
                        }
                        NavigationLink { KeptView() } label: { Label("保存ページ", systemImage: "archivebox") }
                        NavigationLink { ShotsView() } label: { Label("全体スクショ", systemImage: "camera.viewfinder") }
                        if browser.isLocked { NavigationLink { DownloadsView() } label: { Label("ダウンロード", systemImage: "arrow.down.circle") } }
                    }
                    Section {
                        NavigationLink { ClosedView(leave: { dismiss() }) } label: { Label("最近閉じたタブとグループ", systemImage: "clock.arrow.circlepath") }
                        NavigationLink { HistoryView(leave: { dismiss() }) } label: { Label("履歴", systemImage: "clock") }
                        NavigationLink { SettingsView() } label: { Label("設定", systemImage: "gearshape") }
                    }
                }
                .foregroundStyle(.primary)
                .listRowBackground(Color.card)
            }
            .solidGround()
            .navigationTitle("メニュー")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

extension MainMenu {
    private func chip(_ profile: Profile) -> some View {
        let on = profile.id == profiles.currentID
        return Button { if !on { enter(profile.id) } } label: {
            HStack(spacing: 6) {
                if profile.locked { Image(systemName: profiles.isOpen(profile.id) ? "lock.open" : "lock.fill").font(.caption) }
                Text(profile.name).font(.subheadline.weight(on ? .bold : .medium)).lineLimit(1)
            }
            .padding(.horizontal, 14).frame(height: 38)
            .background(Color(uiColor: profile.tone.bar), in: Capsule())
            .overlay { Capsule().stroke(on ? Color.accent : Color(uiColor: Style.line), lineWidth: on ? 2 : 0.5) }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("profile-chip")
        .accessibilityLabel(profile.name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The tab for the lower half.
struct SplitPicker: View {
    var leave: () -> Void
    @EnvironmentObject private var browser: Browser

    var body: some View {
        let tabs = browser.session.allTabs.filter { $0.id != browser.session.currentID && $0.url != nil }
        List {
            Section {
                ForEach(tabs) { tab in
                    Button { browser.openBeside(tab.id); leave() } label: {
                        HStack(spacing: 12) {
                            Thumbnail(image: browser.pictures.image(Pictures.tab(tab.id)), title: tab.displayTitle)
                                .frame(width: 62, height: 48).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            Text(tab.displayTitle).lineLimit(2)
                        }
                    }
                    .foregroundStyle(.primary)
                }
            } header: { if !tabs.isEmpty { Text("下に出すタブ") } }
            .listRowBackground(Color.card)
        }
        .solidGround()
        .overlay {
            if tabs.isEmpty { ContentUnavailableView("ほかのタブがありません", systemImage: "rectangle.split.1x2", description: Text("リンクの長押しからも、もう1つの画面で開けます。")) }
        }
        .navigationTitle("2画面")
        .navigationBarTitleDisplayMode(.inline)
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
                .listRowBackground(Color.card)
            }
        }
        .solidGround()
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
                .listRowBackground(Color.card)
            }
        }
        .solidGround()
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
    @EnvironmentObject private var profiles: Profiles
    @State private var exporting = false
    @State private var importing = false
    @State private var clearing = false
    @State private var coming: Coming?
    @State private var message: String?

    var body: some View {
        Form {
            Group { parts }.listRowBackground(Color.card)
        }
        .solidGround()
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
                coming = Coming(library: try BookmarkLibrary.read(Data(contentsOf: file)))
            } catch { message = "読み込めませんでした。このアプリで書き出したJSONを選んでください。" }
        }
        .sheet(item: $coming) { coming in
            ImportView(library: coming.library) { message = $0 }.environmentObject(browser)
        }
        .confirmationDialog("サイトのデータを消しますか？", isPresented: $clearing, titleVisibility: .visible) {
            Button("消す", role: .destructive) { Task { await browser.clearSiteData(); message = "消しました。" } }
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} }
    }

    private struct Coming: Identifiable {
        let id = UUID()
        var library: BookmarkLibrary
    }

    @ViewBuilder private var parts: some View {
            Section("見た目") {
                Picker("テーマ", selection: $profiles.theme) { ForEach(Theme.allCases) { Text($0.name).tag($0) } }
            }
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
                if browser.canUndoReplace {
                    Button("入れ替える前のブックマークに戻す") { browser.undoReplace(); message = "元に戻しました。" }
                }
            }
            Section("サイトごとの設定") {
                NavigationLink("消した項目") { HiddenView() }
                NavigationLink("自作JavaScript") { ScriptsView() }
            }
            Section {
                Button("サイトのデータを消す", role: .destructive) { clearing = true }
            } footer: { Text("Cookieとキャッシュを消します。ログインしているサイトからはログアウトします。") }
            Section {
                LabeledContent("バージョン", value: Self.version)
            }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] ?? "") (\(info["CFBundleVersion"] ?? ""))"
    }
}

/// What to do with bookmarks from a file. Adding comes first; replacing needs a long press.
struct ImportView: View {
    var library: BookmarkLibrary
    var done: (String) -> Void
    @EnvironmentObject private var browser: Browser
    @Environment(\.dismiss) private var dismiss
    @State private var replacing = false
    @State private var held: CGFloat = 0

    var body: some View {
        let new = library.bookmarks.count, old = browser.library.bookmarks.count
        VStack(alignment: .leading, spacing: 16) {
            Text("\(new)件のブックマーク").font(.title3.bold())
            if replacing {
                Text("今ある\(old)件が消えて、ファイルの\(new)件に入れ替わります。").fontWeight(.semibold)
                Text("直前の状態は残しておくので、設定から元に戻せます。").font(.subheadline).foregroundStyle(.secondary)
                Text("2秒押し続けて入れ替え")
                    .fontWeight(.semibold).foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 50)
                    .background {
                        GeometryReader { box in
                            ZStack(alignment: .leading) {
                                Color.red.opacity(0.55)
                                Color.red.frame(width: box.size.width * held)
                            }
                        }
                    }
                    .clipShape(Capsule())
                    .onLongPressGesture(minimumDuration: 2, maximumDistance: 60) {
                        browser.replaceBookmarks(with: library)
                        done("\(new)件に入れ替えました。設定の「入れ替える前のブックマークに戻す」で戻せます。")
                        dismiss()
                    } onPressingChanged: { pressing in
                        withAnimation(pressing ? .linear(duration: 2) : .easeOut(duration: 0.2)) { held = pressing ? 1 : 0 }
                    }
                    .accessibilityAddTraits(.isButton).accessibilityIdentifier("replace-bookmarks")
                Button("戻る") { replacing = false }
            } else {
                Button {
                    let added = browser.importBookmarks(library)
                    done("\(added)件を追加しました。")
                    dismiss()
                } label: { Text("今のものに追加").fontWeight(.semibold).frame(maxWidth: .infinity).frame(height: 36) }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                Text("今のブックマークはそのまま残ります。").font(.subheadline).foregroundStyle(.secondary)
                Button("全部入れ替え", role: .destructive) { replacing = true }.padding(.top, 8)
            }
            Spacer()
            Button("やめる") { dismiss() }
        }
        .padding(22).padding(.top, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.page.ignoresSafeArea())
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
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
        var find = {}, findInSite = {}, reload = {}, forward = {}, copy = {}, app = {}, desktop = {}, stopped = {}
        var translate = {}, hide = {}, shoot = {}, keep = {}, keepGroup = {}
        var shootSeen = {}, keepSeen = {}, stopWork = {}
        var zoom: (Int) -> Void = { _ in }
    }

    var title: String
    var canGoForward: Bool
    var stopped: Int
    var isTranslated: Bool
    /// Something is being saved in the background.
    var isWorking: Bool
    var url: URL?
    var actions: Actions
    @EnvironmentObject private var browser: Browser
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack { content.toolbar(.hidden, for: .navigationBar) }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(title.isEmpty ? "このページ" : title).font(.headline).lineLimit(1)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    tile("ページ内検索", "magnifyingglass", actions.find)
                    tile("サイト内を探す", "doc.text.magnifyingglass", actions.findInSite)
                    tile("再読み込み", "arrow.clockwise", actions.reload)
                    tile("進む", "chevron.right", actions.forward).disabled(!canGoForward)
                    tile("URLをコピー", "doc.on.doc", actions.copy)
                    tile("アプリで開く", "arrow.up.forward.app", actions.app)
                    tile("PC版と切り替え", "desktopcomputer", actions.desktop)
                    tile(isTranslated ? "元の言葉に戻す" : "日本語に翻訳", "character.bubble", actions.translate)
                    tile("項目を消す", "eye.slash", actions.hide)
                    tile("全体スクショ", "camera.viewfinder", actions.shoot)
                        .contextMenu { Button("見たまま撮る（画面を使います）", systemImage: "eye") { go(actions.shootSeen) } }
                    tile("ページを保存", "archivebox", actions.keep)
                        .contextMenu { Button("見たまま保存（画面を使います）", systemImage: "eye") { go(actions.keepSeen) } }
                    if browser.session.currentGroup.tabs.count > 1 {
                        tile("グループを保存（\(browser.session.currentGroup.tabs.count)）", "square.stack", actions.keepGroup)
                    }
                }
                if isWorking {
                    Button(role: .destructive) { go(actions.stopWork) } label: { Label("裏の保存をやめる", systemImage: "stop.circle") }
                }
                HStack {
                    Text("文字サイズ")
                    Spacer()
                    Button { zoom(-10) } label: { Image(systemName: "textformat.size.smaller").frame(width: 48, height: 40) }.accessibilityLabel("小さく")
                    Text("\(browser.settings.zoom)%").monospacedDigit().frame(width: 52)
                    Button { zoom(10) } label: { Image(systemName: "textformat.size.larger").frame(width: 48, height: 40) }.accessibilityLabel("大きく")
                }
                Toggle("このタブからアプリへの移動を許可", isOn: Binding(get: { browser.session.current.allowsApps }, set: { _ in browser.toggleApps() }))
                let hidden = browser.rules.hidden(on: url).count
                if hidden > 0 {
                    NavigationLink { HiddenView(url: url).toolbar(.visible, for: .navigationBar) } label: { Label("このサイトで消した項目（\(hidden)）", systemImage: "eye.slash") }
                }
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

    private func go(_ run: @escaping () -> Void) {
        dismiss()
        // After the sheet has gone: some of these need the page on screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: run)
    }

    private func tile(_ name: String, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button { go(run) } label: {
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
            .solidGround()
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
