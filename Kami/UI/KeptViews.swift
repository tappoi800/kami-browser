import QuickLook
import SwiftUI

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
                    .listRowBackground(Color.card)
            }
            .onDelete { $0.compactMap { shelf.items[safe: $0] }.forEach(shelf.remove) }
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
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.isEmpty ? Address.shown(url) : title).lineLimit(2)
            Text("\(Address.shown(url))、\(at.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
        for page in shelf.items {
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
                                KeptRow(title: page.title, url: page.url, at: page.at)
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                    .onDelete { $0.compactMap { pile.pages[safe: $0] }.forEach(shelf.remove) }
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
                .listRowBackground(Color.card)
            }
            .onDelete { $0.compactMap { shelf.items[safe: $0] }.forEach(shelf.remove) }
        }
        .solidGround()
        .overlay { if shelf.items.isEmpty { ContentUnavailableView("まだありません", systemImage: "arrow.down.circle") } }
        .quickLookPreview($shown)
        .navigationTitle("ダウンロード")
        .navigationBarTitleDisplayMode(.inline)
    }
}
