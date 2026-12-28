import Photos
import QuickLook
import SwiftUI
import UIKit
import WebKit

/// Whole-page pictures of this profile.
struct ShotsView: View {
    @EnvironmentObject private var browser: Browser
    var body: some View { ShotsList(shelf: browser.shots, isLocked: browser.isLocked) }
}

private struct ShotsList: View {
    @ObservedObject var shelf: Shelf<WholeShot>
    var isLocked: Bool

    var body: some View {
        List {
            ForEach(shelf.items) { shot in
                NavigationLink { ShotView(shot: shot, vault: shelf.vault, isLocked: isLocked) } label: { KeptRow(title: shot.title, url: shot.url, at: shot.at) }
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

private struct ShotView: View {
    var shot: WholeShot
    var vault: Vault
    var isLocked: Bool
    @EnvironmentObject private var browser: Browser
    @State private var asking = false
    @State private var message: String?

    var body: some View {
        LongPicture(names: (0..<shot.parts).map(shot.name), vault: vault)
            .ignoresSafeArea(edges: .bottom)
            .background(Color.page)
            .navigationTitle(shot.title.isEmpty ? Address.shown(shot.url) : shot.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("写真アプリに送る", systemImage: "photo.badge.plus") { if isLocked { asking = true } else { send() } }
            }
            .confirmationDialog("アプリの外に出ます", isPresented: $asking, titleVisibility: .visible) {
                Button("写真アプリに送る") { send() }
            } message: { Text("送ったあとは、このプロフィールの鍵では守られません。") }
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} }
    }

    private func send() {
        let pictures = (0..<shot.parts).compactMap { vault.read(shot.name($0)) }
        Task {
            guard [.authorized, .limited].contains(await PHPhotoLibrary.requestAuthorization(for: .addOnly)) else {
                return message = "写真への追加が許可されていません。iPhoneの設定で変えられます。"
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    for data in pictures { PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil) }
                }
                message = pictures.count > 1 ? "\(pictures.count)枚に分けて送りました。" : "送りました。"
            } catch { message = "送れませんでした。" }
        }
    }
}

/// One picture above the other, only those near the screen in memory. Two fingers make it larger.
private struct LongPicture: UIViewRepresentable {
    var names: [String]
    var vault: Vault

    final class Scroll: UIScrollView, UIScrollViewDelegate {
        let holder = UIView()
        var views: [UIImageView] = [], sizes: [CGSize] = [], names: [String] = []
        var vault: Vault!
        private var width: CGFloat = 0

        override func layoutSubviews() {
            super.layoutSubviews()
            if width != bounds.width, bounds.width > 0 {
                width = bounds.width
                zoomScale = 1
                var y: CGFloat = 0
                for (view, size) in zip(views, sizes) {
                    let height = size.width > 0 ? size.height / size.width * width : 0
                    view.frame = CGRect(x: 0, y: y, width: width, height: height)
                    y += height
                }
                holder.frame = CGRect(x: 0, y: 0, width: width, height: y)
                contentSize = holder.frame.size
            }
            let near = CGRect(origin: contentOffset, size: bounds.size).insetBy(dx: 0, dy: -bounds.height)
            for (i, view) in views.enumerated() {
                let wanted = view.convert(view.bounds, to: self).intersects(near)
                if wanted, view.image == nil { view.image = vault.read(names[i]).flatMap(UIImage.init(data:)) }
                if !wanted { view.image = nil }
            }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { holder }
    }

    func makeUIView(context: Context) -> Scroll {
        let scroll = Scroll()
        scroll.vault = vault
        scroll.names = names
        scroll.sizes = names.map { name in
            guard let data = vault.read(name), let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = facts[kCGImagePropertyPixelWidth] as? Double, let height = facts[kCGImagePropertyPixelHeight] as? Double else { return .zero }
            return CGSize(width: width, height: height)
        }
        scroll.views = names.map { _ in UIImageView() }
        scroll.views.forEach(scroll.holder.addSubview)
        scroll.addSubview(scroll.holder)
        scroll.delegate = scroll
        scroll.maximumZoomScale = 4
        return scroll
    }

    func updateUIView(_ view: Scroll, context: Context) {}
}

/// Pages kept as they were, single or as a group.
struct KeptView: View {
    var leave: () -> Void
    @EnvironmentObject private var browser: Browser
    var body: some View { KeptList(shelf: browser.kept, leave: leave) }
}

private struct KeptList: View {
    @ObservedObject var shelf: Shelf<KeptPage>
    var leave: () -> Void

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
                        NavigationLink { KeptPageView(page: page, shelf: shelf, leave: leave) } label: {
                            HStack(spacing: 12) {
                                Thumbnail(image: shelf.vault.read(page.picture).flatMap(UIImage.init(data:)), title: page.title)
                                    .frame(width: 62, height: 48).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                KeptRow(title: page.title, url: page.url, at: page.at)
                            }
                        }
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

private struct KeptPageView: View {
    var page: KeptPage
    var shelf: Shelf<KeptPage>
    var leave: () -> Void
    @EnvironmentObject private var browser: Browser
    @State private var title: String?

    var body: some View {
        KeptReader(page: page, shelf: shelf, selectors: browser.rules.selectors, title: $title) { url in
            leave()
            browser.open(url)
        }
        .ignoresSafeArea(edges: .bottom)
        .navigationTitle(title ?? page.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu("このページ", systemImage: "ellipsis") {
                Text("\(page.at.formatted(date: .long, time: .shortened))に保存")
                Button("今のサイトを開く", systemImage: "safari") { leave(); browser.open(page.url) }
                Button("URLをコピー", systemImage: "doc.on.doc") { UIPasteboard.general.url = page.url }
            }
        }
    }
}

/// Shows a kept page without its scripts, so that it stays what it was. Links lead to other kept pages first.
private struct KeptReader: UIViewRepresentable {
    var page: KeptPage
    var shelf: Shelf<KeptPage>
    /// Parts taken away stay away here too.
    var selectors: [String: [String]]
    @Binding var title: String?
    var open: (URL) -> Void

    final class Guide: NSObject, WKNavigationDelegate {
        var parent: KeptReader
        init(_ parent: KeptReader) { self.parent = parent }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
            preferences.allowsContentJavaScript = false
            guard action.navigationType == .linkActivated, let url = action.request.url else { return decisionHandler(.allow, preferences) }
            // A place on the same page.
            if url.fragment != nil, Self.plain(url) == webView.url.map(Self.plain) { return decisionHandler(.allow, preferences) }
            decisionHandler(.cancel, preferences)
            let all = parent.shelf.items.filter { Self.plain($0.url) == Self.plain(url) }
            if let kept = all.first(where: { $0.set != nil && $0.set == parent.page.set }) ?? all.first {
                parent.title = kept.title
                parent.load(kept, in: webView)
            } else if ["http", "https"].contains(url.scheme ?? "") { parent.open(url) }
        }

        private static func plain(_ url: URL) -> String { url.absoluteString.components(separatedBy: "#")[0] }
    }

    func makeCoordinator() -> Guide { Guide(self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(WKUserScript(source: PageScript.hide(selectors), injectionTime: .atDocumentStart,
                                                                       forMainFrameOnly: false, in: .kami))
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.isFindInteractionEnabled = true
        view.accessibilityIdentifier = "kept-page"
        load(page, in: view)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    fileprivate func load(_ page: KeptPage, in view: WKWebView) {
        guard let data = shelf.vault.read(page.page) else { return }
        view.load(data, mimeType: "application/x-webarchive", characterEncodingName: "utf-8", baseURL: page.url)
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
