import QuickLook
import SwiftUI

extension Browser {
    /// Out of the list at once, with a way back for a while.
    func discard<Item>(_ gone: [Item], from shelf: Shelf<Item>, text: String = "削除しました") {
        guard !gone.isEmpty else { return }
        let back = shelf.remove(gone)
        notices.send(.init(text: text, action: "元に戻す", run: back))
        Task {
            try? await Task.sleep(nanoseconds: UInt64((Toast.actionStays + 5) * 1_000_000_000))
            shelf.forget(gone)
        }
    }

    /// With everything that was kept from its links.
    func discard(kept pages: [KeptPage]) {
        let inside = pages.flatMap { kept.items.inside($0.id) }
        discard(pages + inside, from: kept, text: inside.isEmpty ? "削除しました" : "中の\(inside.count)件も一緒に削除しました")
    }
}

/// What a long press on a row offers.
private struct RowMenu: View {
    let browser: Browser
    var url: URL?
    var open: () -> Void
    var send: (() -> Void)?
    var delete: () -> Void

    var body: some View {
        Button("開く", systemImage: "eye", action: open)
        if let url {
            Button("今のサイトを開く", systemImage: "safari") { FullViewer.leave(for: url, browser: browser) }
            Button("URLをコピー", systemImage: "doc.on.doc") {
                UIPasteboard.general.url = url
                browser.notices.send(.init(text: "URLをコピーしました"))
            }
        }
        if let send { Button("写真アプリに送る", systemImage: "photo.badge.plus", action: send) }
        Divider()
        Button("削除", systemImage: "trash", role: .destructive, action: delete)
    }
}

/// Whole-page pictures of this profile.
struct ShotsView: View {
    @EnvironmentObject private var browser: Browser
    var body: some View { ShotsList(shelf: browser.shots) }
}

private struct ShotsList: View {
    @ObservedObject var shelf: Shelf<WholeShot>
    @EnvironmentObject private var browser: Browser

    var body: some View {
        List {
            ForEach(shelf.items) { shot in
                Button { FullViewer.show(.shot(shot), browser: browser) } label: { KeptRow(title: shot.title, url: shot.url, at: shot.at) }
                    .foregroundStyle(.primary)
                    .contextMenu {
                        RowMenu(browser: browser, url: shot.url, open: { FullViewer.show(.shot(shot), browser: browser) },
                                send: { FullViewer.askToSend(shot, browser: browser) }, delete: { browser.discard([shot], from: shelf) })
                    }
                    .listRowBackground(Color.card)
            }
            .onDelete { browser.discard($0.compactMap { shelf.items[safe: $0] }, from: shelf) }
        }
        .solidGround()
        .overlay { if shelf.items.isEmpty { ContentUnavailableView("まだありません", systemImage: "camera.viewfinder", description: Text("右上の「…」から、ページ全体を撮れます。")) } }
        .navigationTitle("全体スクショ")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct KeptRow: View {
    var title: String
    var url: URL
    var at: Date
    var inside = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.isEmpty ? Address.shown(url) : title).lineLimit(2)
            Text("\(Address.shown(url))、\(at.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if inside > 0 { Label("中に\(inside)件", systemImage: "link").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// Pages kept as they were, single or as a group.
struct KeptView: View {
    @EnvironmentObject private var browser: Browser
    var body: some View { KeptList(shelf: browser.kept) }
}

private struct KeptList: View {
    @ObservedObject var shelf: Shelf<KeptPage>
    @EnvironmentObject private var browser: Browser

    private struct Pile: Identifiable {
        var id: UUID
        var name: String?
        var pages: [KeptPage]
    }

    private var piles: [Pile] {
        var result: [Pile] = []
        for page in shelf.items.roots {
            let id = page.set ?? page.id
            // The newest stands first in the list, so a group is turned round to its own order.
            if let i = result.firstIndex(where: { $0.id == id }) { result[i].pages.insert(page, at: 0) } else { result.append(Pile(id: id, name: page.setName, pages: [page])) }
        }
        return result
    }

    var body: some View {
        List {
            ForEach(piles) { pile in
                Section(pile.pages[0].set == nil ? "" : pile.name ?? "グループ") {
                    ForEach(pile.pages) { page in
                        Button { FullViewer.show(.page(page), browser: browser) } label: {
                            HStack(spacing: 12) {
                                Thumbnail(image: shelf.vault.read(page.picture).flatMap(UIImage.init(data:)), title: page.title)
                                    .frame(width: 62, height: 48).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                KeptRow(title: page.title, url: page.url, at: page.at, inside: shelf.items.inside(page.id).count)
                            }
                        }
                        .foregroundStyle(.primary)
                        .contextMenu {
                            RowMenu(browser: browser, url: page.url, open: { FullViewer.show(.page(page), browser: browser) },
                                    delete: { browser.discard(kept: [page]) })
                        }
                    }
                    .onDelete { browser.discard(kept: $0.compactMap { pile.pages[safe: $0] }) }
                }
                .listRowBackground(Color.card)
            }
        }
        .solidGround()
        .overlay { if shelf.items.isEmpty { ContentUnavailableView("まだありません", systemImage: "archivebox", description: Text("右上の「…」から、ページやグループを保存できます。")) } }
        .navigationTitle("保存ページ")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Files a locked profile keeps to itself.
struct DownloadsView: View {
    @EnvironmentObject private var browser: Browser
    var body: some View { DownloadsList(shelf: browser.downloads) }
}

private struct DownloadsList: View {
    @ObservedObject var shelf: Shelf<KeptFile>
    @EnvironmentObject private var browser: Browser
    @State private var shown: URL?

    var body: some View {
        List {
            ForEach(shelf.items) { file in
                Button { shown = browser.openCopy(shelf.vault.read(file.file), name: file.name) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.name).lineLimit(2)
                        Text(file.at.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)
                .contextMenu {
                    RowMenu(browser: browser, open: { shown = browser.openCopy(shelf.vault.read(file.file), name: file.name) },
                            delete: { browser.discard([file], from: shelf) })
                }
                .listRowBackground(Color.card)
            }
            .onDelete { browser.discard($0.compactMap { shelf.items[safe: $0] }, from: shelf) }
        }
        .solidGround()
        .overlay { if shelf.items.isEmpty { ContentUnavailableView("まだありません", systemImage: "arrow.down.circle") } }
        .quickLookPreview($shown)
        .navigationTitle("ダウンロード")
        .navigationBarTitleDisplayMode(.inline)
    }
}
