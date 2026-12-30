import SwiftUI

struct BookmarksView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var browser: Browser

    var body: some View {
        // Where it was the last time, until the profile locks.
        NavigationStack(path: $browser.openFolders) {
            FolderView(id: nil, leave: { dismiss() })
                .navigationDestination(for: UUID.self) { FolderView(id: $0, leave: { dismiss() }) }
        }
    }
}

/// What lies in a folder: folders first, then bookmarks. Without an id: the outermost folders.
struct FolderView: View {
    var id: UUID?
    var leave: () -> Void
    @EnvironmentObject private var browser: Browser
    @State private var words = ""
    @State private var choosing = false
    @State private var chosen: Set<UUID> = []
    @State private var naming: Naming?
    @State private var name = ""
    @State private var editing: UUID?
    @State private var note = ""
    @State private var moving: Moving?
    @State private var deleting: Folder?
    @State private var clearing = false
    @State private var opening: UUID?
    @State private var exporting: BookmarkExport?
    @State private var importing = false
    @State private var watch = RowWatch()
    @State private var lacking: [Bookmark] = []

    private enum Naming { case new, folder(UUID), mark(UUID) }

    private struct Moving: Identifiable {
        let id = UUID()
        var marks: [UUID] = []
        var folder: UUID?
    }

    /// More tabs than this are not opened without asking.
    private static let manyTabs = 20

    private var isSearching: Bool { !words.trimmingCharacters(in: .whitespaces).isEmpty }
    private var marks: [Bookmark] {
        if isSearching { return browser.library.find(words, in: id) }
        return id.map { browser.bookmarks(shownIn: $0) } ?? []
    }
    private var isGathered: Bool { id.map(browser.gathered.contains) ?? false }
    /// Rows remember their place under this, the outermost page too.
    private static let outermost = UUID()

    var body: some View {
        let marks = marks, folders = isSearching || isGathered ? [] : browser.library.folders(in: id)
        ScrollViewReader { reader in
            Group {
                if browser.settings.bookmarkCards, !choosing, id != nil || isSearching { cards(folders, marks) } else { list(folders, marks) }
            }
            .onAppear { comeBack(to: folders.first?.id ?? marks.first?.id, reader) }
            .onDisappear { watch.end() }
        }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { watch.top = $0 }
        .onChange(of: isSearching || choosing) { _, other in watch.pauses = other }
        .overlay {
            if marks.isEmpty, folders.isEmpty {
                if isSearching { ContentUnavailableView.search(text: words) } else { ContentUnavailableView("まだ何も入っていません", systemImage: "bookmark") }
            }
        }
        .searchable(text: $words, placement: .navigationBarDrawer(displayMode: .automatic), prompt: id == nil ? "ブックマークを探す" : "このフォルダの中を探す")
        .navigationTitle(choosing ? "\(chosen.count)件を選択中" : id.map { browser.library.folder($0)?.name ?? "" } ?? "ブックマーク")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { tools(marks) }
        // At the bottom, where the thumb is.
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                LooksBar(looks: browser.looks)
                if choosing { choice(marks) } else { openAll(marks) }
            }
        }
        .modifier(LooksQuestion(lacking: $lacking))
        .onChange(of: words) { chosen = [] }
        .sheet(item: $moving) { moving in
            FolderTree(title: moving.folder == nil ? "\(moving.marks.count)件の移動先" : "フォルダの移動先", moving: moving.folder) { place in
                if let folder = moving.folder { return browser.move(folder: folder, into: place) }
                guard let place else { return }
                browser.move(bookmarks: moving.marks, outOf: id, to: place)
                endChoice()
            }
        }
        .bookmarkFiles(exporting: $exporting, importing: $importing)
        .modifier(Questions(naming: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), title: title, name: $name, decide: decide,
                            editing: $editing, note: $note, deleting: $deleting, opening: $opening, clearing: $clearing, count: chosen.count,
                            open: { browser.openFolder($0); leave() }, clear: { browser.delete(bookmarks: chosen); endChoice() }))
    }

    private func comeBack(to first: UUID?, _ reader: ScrollViewProxy) {
        let place = id ?? Self.outermost
        watch.begin { [weak browser] in browser?.rows[place] = $0 }
        guard !watch.isBack else { return }
        watch.isBack = true
        // At the very top there is nothing to go back to, and the search field stays in view.
        guard let row = browser.rows[place], row != first else { return }
        DispatchQueue.main.async { reader.scrollTo(row, anchor: .top) }
    }

    private var title: String { if case .mark = naming { return "ブックマークの名前" } else { return "フォルダの名前" } }

    private func decide() {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let naming else { return }
        switch naming {
        case .new: browser.addFolder(name, in: id)
        case .folder(let folder): browser.rename(folder: folder, to: name)
        case .mark(let mark): browser.update(bookmark: mark) { $0.title = name }
        }
    }

    private func endChoice() {
        choosing = false
        chosen = []
    }

    // MARK: Around the list

    @ToolbarContentBuilder private func tools(_ marks: [Bookmark]) -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if choosing {
                Button("完了", action: endChoice).fontWeight(.semibold)
            } else {
                Menu {
                    Button("新規フォルダ", systemImage: "folder.badge.plus") { name = ""; naming = .new }
                    Button("まとめて選ぶ", systemImage: "checkmark.circle") { choosing = true }.disabled(marks.isEmpty)
                    if let id, isGathered || !browser.library.folders(in: id).isEmpty {
                        Toggle("まとめて見る", systemImage: "rectangle.stack", isOn: Binding(get: { isGathered }, set: { browser.gather(id, $0) }))
                    }
                    Button(browser.settings.bookmarkCards ? "リスト表示" : "カード表示",
                           systemImage: browser.settings.bookmarkCards ? "list.bullet" : "square.grid.2x2") { browser.settings.bookmarkCards.toggle() }
                    Button("サムネをまとめて取る", systemImage: "photo.on.rectangle") {
                        lacking = browser.looks.lacking(browser.library.everything(in: id))
                        if lacking.isEmpty { browser.notices.send(.init(text: "サムネはもうそろっています")) }
                    }
                    .disabled(browser.looks.isWorking)
                    Divider()
                    Button(id == nil ? "JSONに書き出す" : "このフォルダをJSONに書き出す", systemImage: "square.and.arrow.up") { exporting = .init(folder: id) }
                    if id == nil { Button("JSONを読み込む", systemImage: "square.and.arrow.down") { importing = true } }
                } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("ブックマークの操作")
                if id == nil { Button("完了", action: leave).fontWeight(.semibold) }
            }
        }
    }

    @ViewBuilder private func openAll(_ marks: [Bookmark]) -> some View {
        if let id, !isSearching, !marks.isEmpty {
            Button { open(all: id, marks.count) } label: {
                Text("全部開く（\(marks.count)）").fontWeight(.semibold).frame(maxWidth: .infinity).frame(height: 34)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).padding(.horizontal, 16).padding(.bottom, 6)
        }
    }

    private func choice(_ marks: [Bookmark]) -> some View {
        let all = !marks.isEmpty && chosen.count == marks.count
        return HStack {
            Button(all ? "全部外す" : "全部選ぶ") { chosen = all ? [] : Set(marks.map(\.id)) }
            Spacer()
            Button("移動", systemImage: "folder") { moving = Moving(marks: marks.map(\.id).filter(chosen.contains)) }.disabled(chosen.isEmpty)
            Spacer()
            Button("削除", systemImage: "trash", role: .destructive) { clearing = true }.disabled(chosen.isEmpty)
        }
        .padding(.horizontal, 20).frame(height: 52)
        .background(Color.bar)
    }

    private func open(all folder: UUID, _ count: Int) {
        if count > Self.manyTabs { opening = folder } else { browser.openFolder(folder); leave() }
    }

    // MARK: Rows and cards

    private func list(_ folders: [Folder], _ marks: [Bookmark]) -> some View {
        let ways = places(of: marks)
        return List {
            if !choosing {
                ForEach(folders) { link($0).modifier(Watched(id: $0.id, watch: watch)).listRowInsets(Self.slim) }
                    .onMove { browser.moveFolders(in: id, from: $0, to: $1) }
            }
            ForEach(marks) { mark in
                Button { press(mark) } label: {
                    HStack(spacing: 10) {
                        if choosing {
                            let on = chosen.contains(mark.id)
                            Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Color.accent : .secondary).font(.system(size: 20))
                        }
                        look(mark)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mark.title).font(.subheadline.weight(.medium)).lineLimit(1)
                            let more = [ways[mark.id] ?? "", isSearching ? "" : mark.note].filter { !$0.isEmpty }.joined(separator: "、")
                            Text(Address.shown(mark.url) + (more.isEmpty ? "" : "、" + more)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .foregroundStyle(.primary)
                .accessibilityAddTraits(chosen.contains(mark.id) ? .isSelected : [])
                .contextMenu { if !choosing { menu(mark) } }
                .modifier(Watched(id: mark.id, watch: watch))
                .listRowInsets(Self.slim)
            }
            .onMove(perform: isSearching || choosing || isGathered || id == nil ? nil : { from, to in if let id { browser.moveItems(in: id, from: from, to: to) } })
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 48)
    }

    /// Many rows on one screen, with some air between them.
    private static let slim = EdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 16)

    /// The page's own picture tells pages of one site apart; its icon does not.
    @ViewBuilder private func look(_ mark: Bookmark) -> some View {
        if let image = browser.pictures.image(Pictures.bookmark(mark.id)) {
            Thumbnail(image: image, title: mark.title).frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous)).accessibilityHidden(true)
        } else {
            SiteIcon(image: browser.pictures.image(Pictures.icon(mark.id)), title: mark.title, size: 36)
        }
    }

    private func cards(_ folders: [Folder], _ marks: [Bookmark]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(folders) { folder in
                    link(folder).buttonStyle(.plain).padding(.vertical, 9).modifier(Watched(id: folder.id, watch: watch)).id(folder.id)
                    Divider()
                }
            }
            .padding(.horizontal, 16)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 20) {
                ForEach(marks) { mark in
                    Button { press(mark) } label: {
                        VStack(alignment: .leading, spacing: 0) {
                            Thumbnail(image: browser.pictures.image(Pictures.bookmark(mark.id)), title: mark.title).frame(height: 98)
                            HStack(alignment: .top, spacing: 8) {
                                SiteIcon(image: browser.pictures.image(Pictures.icon(mark.id)), title: mark.title, size: 26)
                                Text(mark.title).font(.footnote.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .padding(9).frame(height: 58, alignment: .top)
                        }
                        .background(Color("Card"))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color(uiColor: Style.line), lineWidth: 0.5) }
                    }
                    .buttonStyle(.plain)
                    .contextMenu { menu(mark) }
                    .modifier(Watched(id: mark.id, watch: watch)).id(mark.id)
                }
            }
            .padding(16)
        }
    }

    private func link(_ folder: Folder) -> some View {
        let inside = browser.library.folders(in: folder.id).count
        return NavigationLink(value: folder.id) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.name).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text((inside > 0 ? "フォルダ\(inside)個、" : "") + "\(folder.items.count)件").font(.caption2).foregroundStyle(.secondary)
                }
            } icon: { Image(systemName: folder.id == BookmarkLibrary.inboxID ? "tray" : "folder").foregroundStyle(.secondary) }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .contextMenu {
            Button("全部開く", systemImage: "square.stack") { open(all: folder.id, browser.bookmarks(shownIn: folder.id).count) }.disabled(browser.bookmarks(shownIn: folder.id).isEmpty)
            Button("JSONに書き出す", systemImage: "square.and.arrow.up") { exporting = .init(folder: folder.id) }
            if folder.id != BookmarkLibrary.inboxID {
                Button("名前を変える", systemImage: "pencil") { name = folder.name; naming = .folder(folder.id) }
                Button("別のフォルダへ移す", systemImage: "folder") { moving = Moving(folder: folder.id) }
                Button("フォルダを削除", systemImage: "trash", role: .destructive) { deleting = folder }
            }
        }
    }

    /// Where each of them lies, when they are not all from this folder.
    private func places(of marks: [Bookmark]) -> [UUID: String] {
        if isSearching {
            var found: [UUID: [String]] = [:]
            for folder in browser.library.folders where !folder.items.isEmpty {
                let path = browser.library.path(of: folder.id)
                folder.items.forEach { found[$0, default: []].append(path) }
            }
            return found.mapValues { $0.joined(separator: "、") }
        }
        guard let id, isGathered else { return [:] }
        return Dictionary(browser.library.gathered(in: id).map { ($0.mark.id, $0.place) }, uniquingKeysWith: { a, _ in a })
    }

    private func press(_ mark: Bookmark) {
        guard choosing else { return open(mark) }
        if chosen.remove(mark.id) == nil { chosen.insert(mark.id) }
    }

    private func open(_ mark: Bookmark, inGroup: Bool = false) {
        browser.open(mark.url, title: mark.title, inGroup: inGroup)
        leave()
    }

    @ViewBuilder private func menu(_ mark: Bookmark) -> some View {
        // The whole title: the row shows one line of it.
        Section(mark.title) {
            Button("URLをコピー", systemImage: "doc.on.doc") {
                UIPasteboard.general.url = mark.url
                browser.notices.send(.init(text: "URLをコピーしました"))
            }
        }
        Button("今のグループで開く", systemImage: "plus.square.on.square") { open(mark, inGroup: true) }
        Button("右端に開く", systemImage: "plus") { open(mark) }
        Button("フォルダを選ぶ", systemImage: "folder") {
            CentreDialog.show(FolderPicker(bookmark: mark.id), pulls: false, browser: browser) { if browser.library.bookmark(mark.id) != nil { browser.settle(mark.id) } }
        }
        Button("名前を変える", systemImage: "pencil") { name = mark.title; naming = .mark(mark.id) }
        Button("メモを書く", systemImage: "square.and.pencil") { note = mark.note; editing = mark.id }
        if let id, id != BookmarkLibrary.inboxID, !isSearching, browser.library.folder(id)?.items.contains(mark.id) == true {
            Button("このフォルダから外す", systemImage: "folder.badge.minus") { browser.take(mark.id, outOf: id); browser.settle(mark.id) }
        }
        Button("完全に削除", systemImage: "trash", role: .destructive) { browser.delete(bookmark: mark.id) }
    }
}

/// Tells which row stands first, once the list has come to rest. While it slides away nothing is taken down.
@MainActor
private final class RowWatch {
    var top: CGFloat = 0
    /// The place was looked up once; after that the list itself keeps it.
    var isBack = false
    var pauses = false { didSet { rows = pauses ? rows : [:] } }
    private var rows: [UUID: CGFloat] = [:]
    private var due = Date.distantPast
    private var isWaiting = false
    private var tell: ((UUID) -> Void)?

    func begin(_ tell: @escaping (UUID) -> Void) { self.tell = tell }
    func end() { tell = nil }

    func moved(_ id: UUID, to y: CGFloat) {
        rows[id] = y
        due = Date().addingTimeInterval(0.2)
        if !isWaiting { wait() }
    }

    func left(_ id: UUID) { rows[id] = nil }

    private func wait() {
        isWaiting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.02, due.timeIntervalSinceNow)) { [weak self] in
            guard let self else { return }
            isWaiting = false
            if due.timeIntervalSinceNow > 0 { return wait() }
            guard !pauses, let first = rows.filter({ $0.value >= self.top - 12 }).min(by: { $0.value < $1.value }) else { return }
            tell?(first.key)
        }
    }
}

private struct Watched: ViewModifier {
    var id: UUID
    var watch: RowWatch

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { watch.moved(id, to: $0) }
            .onDisappear { watch.left(id) }
    }
}

private struct LooksQuestion: ViewModifier {
    @Binding var lacking: [Bookmark]
    @EnvironmentObject private var browser: Browser

    func body(content: Content) -> some View {
        content
            .confirmationDialog("\(lacking.count)件のサムネを取りますか？", isPresented: Binding(get: { !lacking.isEmpty }, set: { if !$0 { lacking = [] } }),
                                titleVisibility: .visible, presenting: lacking) { wanted in
                Button("取る") { browser.looks.fetch(wanted) }
            } message: { _ in Text("それぞれのサイトから取ってきます。サイト側には、開いたときと同じような記録が残ります。") }
    }
}

/// How far the getting of pictures is.
private struct LooksBar: View {
    @ObservedObject var looks: BookmarkLooks

    var body: some View {
        if let now = looks.progress {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("サムネを取っています（\(now.done) / \(now.all)）").font(.footnote.weight(.medium)).monospacedDigit()
                    ProgressView(value: Double(min(now.done, now.all)), total: Double(max(now.all, 1)))
                }
                Button("やめる") { looks.stop() }.font(.footnote.weight(.semibold))
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color(uiColor: Style.line), lineWidth: 0.5) }
            .padding(.horizontal, 16).padding(.bottom, 6)
        }
    }
}

/// The dialogs of a folder, apart from its list.
private struct Questions: ViewModifier {
    @Binding var naming: Bool
    var title: String
    @Binding var name: String
    var decide: () -> Void
    @Binding var editing: UUID?
    @Binding var note: String
    @Binding var deleting: Folder?
    @Binding var opening: UUID?
    @Binding var clearing: Bool
    var count: Int
    var open: (UUID) -> Void
    var clear: () -> Void
    @EnvironmentObject private var browser: Browser

    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: $naming) {
                TextField("名前", text: $name)
                Button("やめる", role: .cancel) {}
                Button("決定", action: decide)
            }
            .alert("メモ", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }), presenting: editing) { mark in
                TextField("メモ", text: $note)
                Button("やめる", role: .cancel) {}
                Button("保存") { browser.update(bookmark: mark) { $0.note = note } }
            }
            .confirmationDialog("フォルダを削除しますか？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { folder in
                Button("「\(folder.name)」を削除", role: .destructive) { browser.delete(folder: folder.id) }
            } message: { _ in Text("中のフォルダは1段外へ、ほかのフォルダに入っていないブックマークは「あとで整理」に移ります。") }
            .confirmationDialog("全部開きますか？", isPresented: Binding(get: { opening != nil }, set: { if !$0 { opening = nil } }),
                                titleVisibility: .visible, presenting: opening) { folder in
                Button("\(browser.bookmarks(shownIn: folder).count)個のタブで開く") { open(folder) }
            }
            .confirmationDialog("\(count)件を完全に削除しますか？", isPresented: $clearing, titleVisibility: .visible) {
                Button("\(count)件を削除", role: .destructive, action: clear)
            } message: { Text("入っている全部のフォルダから消えます。") }
    }
}

/// All folders as a tree, to choose where something goes.
private struct FolderTree: View {
    var title: String
    /// The folder that is being moved: it cannot go into itself, but to the outermost place.
    var moving: UUID?
    var choose: (UUID?) -> Void
    @EnvironmentObject private var browser: Browser
    @Environment(\.dismiss) private var dismiss
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                if moving != nil { row("一番外側", "square.dashed", 0) { choose(nil) } }
                ForEach(browser.library.outline.filter { one in moving.map { browser.library.canMove(folder: $0, into: one.folder.id) } ?? true }, id: \.folder.id) { folder, depth in
                    row(folder.name, folder.id == BookmarkLibrary.inboxID ? "tray" : "folder", depth) { choose(folder.id) }
                }
            }
            .listStyle(.plain)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("新規フォルダ", systemImage: "folder.badge.plus") { name = ""; naming = true } }
                ToolbarItem(placement: .topBarTrailing) { Button("やめる") { dismiss() } }
            }
            .alert("フォルダの名前", isPresented: $naming) {
                TextField("名前", text: $name)
                Button("やめる", role: .cancel) {}
                Button("作って移す") {
                    guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                    choose(browser.addFolder(name))
                    dismiss()
                }
            }
        }
    }

    private func row(_ name: String, _ symbol: String, _ depth: Int, _ run: @escaping () -> Void) -> some View {
        Button { run(); dismiss() } label: {
            Label(name, systemImage: symbol).lineLimit(1).padding(.leading, CGFloat(min(depth, 6)) * 20)
        }
        .foregroundStyle(.primary)
    }
}
