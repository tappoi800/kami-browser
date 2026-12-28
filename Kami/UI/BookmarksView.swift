import SwiftUI

struct BookmarksView: View {
    @EnvironmentObject private var browser: Browser
    @Environment(\.dismiss) private var dismiss
    @State private var naming: Naming?
    @State private var name = ""
    @State private var deleting: Folder?

    private enum Naming { case new, folder(UUID) }

    var body: some View {
        NavigationStack {
            List {
                ForEach(browser.library.folders) { folder in
                    NavigationLink(value: folder.id) {
                        Label {
                            VStack(alignment: .leading) {
                                Text(folder.name).fontWeight(.medium)
                                Text("\(folder.items.count)件").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: folder.id == BookmarkLibrary.inboxID ? "tray" : "folder").foregroundStyle(.secondary) }
                    }
                    .contextMenu {
                        Button("全部開く", systemImage: "square.stack") { browser.openFolder(folder.id); dismiss() }.disabled(folder.items.isEmpty)
                        if folder.id != BookmarkLibrary.inboxID {
                            Button("名前を変える", systemImage: "pencil") { name = folder.name; naming = .folder(folder.id) }
                            Button("フォルダを削除", systemImage: "trash", role: .destructive) { deleting = folder }
                        }
                    }
                }
                .onMove { browser.moveFolders(from: $0, to: $1) }
            }
            .listStyle(.plain)
            .navigationTitle("ブックマーク")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UUID.self) { FolderView(id: $0, leave: { dismiss() }) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("新規フォルダ", systemImage: "folder.badge.plus") { name = ""; naming = .new }
                }
                ToolbarItem(placement: .topBarTrailing) { Button("完了") { dismiss() }.fontWeight(.semibold) }
            }
        }
        .alert("フォルダの名前", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { naming in
            TextField("名前", text: $name)
            Button("やめる", role: .cancel) {}
            Button("決定") {
                switch naming {
                case .new: if !name.trimmingCharacters(in: .whitespaces).isEmpty { browser.addFolder(name) }
                case .folder(let id): browser.rename(folder: id, to: name)
                }
            }
        }
        .confirmationDialog("フォルダを削除しますか？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { folder in
            Button("「\(folder.name)」を削除", role: .destructive) { browser.delete(folder: folder.id) }
        } message: { _ in Text("ほかのフォルダに入っていないブックマークは「あとで整理」に移ります。") }
    }
}

struct FolderView: View {
    var id: UUID
    var leave: () -> Void
    @EnvironmentObject private var browser: Browser
    @State private var editing: UUID?
    @State private var note = ""

    private var marks: [Bookmark] { browser.library.bookmarks(in: id) }

    var body: some View {
        Group {
            if marks.isEmpty {
                ContentUnavailableView("まだ何も入っていません", systemImage: "bookmark")
            } else if browser.settings.bookmarkCards {
                cards
            } else {
                list
            }
        }
        .navigationTitle(browser.library.folder(id)?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(browser.settings.bookmarkCards ? "リスト表示" : "カード表示",
                       systemImage: browser.settings.bookmarkCards ? "list.bullet" : "square.grid.2x2") { browser.settings.bookmarkCards.toggle() }
            }
        }
        // At the bottom, where the thumb is.
        .safeAreaInset(edge: .bottom) {
            if !marks.isEmpty {
                Button { browser.openFolder(id); leave() } label: {
                    Text("全部開く（\(marks.count)）").fontWeight(.semibold).frame(maxWidth: .infinity).frame(height: 34)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).padding(.horizontal, 16).padding(.bottom, 6)
            }
        }
        .alert("メモ", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }), presenting: editing) { mark in
            TextField("メモ", text: $note)
            Button("やめる", role: .cancel) {}
            Button("保存") { browser.update(bookmark: mark) { $0.note = note } }
        }
    }

    private var cards: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 20) {
                ForEach(marks) { mark in
                    Button { open(mark) } label: {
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
                }
            }
            .padding(16)
        }
    }

    private var list: some View {
        List {
            ForEach(marks) { mark in
                Button { open(mark) } label: {
                    HStack(spacing: 12) {
                        SiteIcon(image: browser.pictures.image(Pictures.icon(mark.id)), title: mark.title)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mark.title).fontWeight(.medium).lineLimit(2)
                            let more = mark.note.isEmpty ? mark.summary : mark.note
                            if !more.isEmpty { Text(more).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            Text(Address.shown(mark.url)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .foregroundStyle(.primary)
                .contextMenu { menu(mark) }
            }
            .onMove { browser.moveItems(in: id, from: $0, to: $1) }
        }
        .listStyle(.plain)
    }

    private func open(_ mark: Bookmark, inGroup: Bool = false) {
        browser.open(mark.url, title: mark.title, inGroup: inGroup)
        leave()
    }

    @ViewBuilder private func menu(_ mark: Bookmark) -> some View {
        Button("今のグループで開く", systemImage: "plus.square.on.square") { open(mark, inGroup: true) }
        Button("右端に開く", systemImage: "plus") { open(mark) }
        Button("フォルダを選ぶ", systemImage: "folder") {
            CentreDialog.show(FolderPicker(bookmark: mark.id), browser: browser) { if browser.library.bookmark(mark.id) != nil { browser.settle(mark.id) } }
        }
        Button("メモを書く", systemImage: "square.and.pencil") { note = mark.note; editing = mark.id }
        if id != BookmarkLibrary.inboxID {
            Button("このフォルダから外す", systemImage: "folder.badge.minus") { browser.take(mark.id, outOf: id); browser.settle(mark.id) }
        }
        Button("完全に削除", systemImage: "trash", role: .destructive) { browser.delete(bookmark: mark.id) }
    }
}
