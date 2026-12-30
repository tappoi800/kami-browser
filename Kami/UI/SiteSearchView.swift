import SwiftUI

/// Words typed once, looked for on page after page of the site on screen.
struct SiteSearchView: View {
    @ObservedObject var search: SiteSearch
    let page: WebTab
    @EnvironmentObject private var browser: Browser
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    private var url: URL? { page.webView.url }
    /// What is there belongs to this site.
    private var isHere: Bool { search.covers(url) && search.state != .idle }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                field
                ways
                List {
                    if isHere {
                        Section { status }.listRowBackground(Color.card)
                        if !search.hits.isEmpty {
                            Section("見つかったページ（\(search.hits.count)）") {
                                ForEach(search.hits) { row($0) }
                            }
                            .listRowBackground(Color.card)
                        }
                    } else {
                        Section {
                            Text("「アプリで全部調べる」は、このページとリンク先を取ってきて、言葉が入っているページをここに並べます。ログイン中のページや、載ったばかりのページも探せます。")
                            Text("「Googleで一瞬」は、Googleがこのサイトで見つけているページを、一致検索で開きます。")
                        }
                        .font(.subheadline).foregroundStyle(.secondary)
                        .listRowBackground(Color.card)
                    }
                }
                .scrollDismissesKeyboard(.immediately)
            }
            .solidGround()
            .navigationTitle("サイト内を探す")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完了") { dismiss() } } }
        }
        .onAppear {
            search.isShown = true
            if isHere { text = search.typed } else { focused = true }
        }
        .onDisappear { search.isShown = false }
    }

    private var field: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("\(Address.shown(url)) の中を探す", text: $text)
                .focused($focused).submitLabel(.search)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("site-search-field")
                .onSubmit { search.search(text, from: page) }
            if !text.isEmpty {
                Button { text = ""; focused = true } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.accessibilityLabel("消す")
            }
        }
        .padding(.horizontal, 14).frame(height: 46)
        .background(Color.card, in: Capsule())
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private var ways: some View {
        HStack(spacing: 10) {
            Button { focused = false; search.search(text, from: page) } label: { way("アプリで全部調べる", "doc.text.magnifyingglass", strong: true) }
            Button { if let google { leave { browser.openAndGo(google, from: page.id) } } } label: { way("Googleで一瞬", "bolt", strong: false) }
        }
        .buttonStyle(.plain)
        .disabled(google == nil)
        .opacity(google == nil ? 0.45 : 1)
        .padding(.horizontal, 16).padding(.bottom, 8)
    }

    private func way(_ name: String, _ symbol: String, strong: Bool) -> some View {
        Label(name, systemImage: symbol).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity).frame(height: 44)
            .foregroundStyle(strong ? Color.page : .primary)
            .background(strong ? Color.primary : Color.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder private var status: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if search.isReading { ProgressView() }
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline).font(.subheadline.weight(.semibold))
                    Text(counts).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                if search.isReading { Button("止める") { search.pause() } }
            }
            switch search.state {
            case .paused, .stopped: wide("続ける", "play.fill", search.goOn)
            case .near: wide("サイト全体に広げる", "arrow.up.left.and.arrow.down.right", search.widen)
            default: EmptyView()
            }
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 2)
    }

    private func wide(_ name: String, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(name, systemImage: symbol).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).frame(height: 40)
                .background(Color.bar, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private var headline: String {
        switch search.state {
        case .idle: return ""
        case .reading: return search.isWide ? "サイト全体を読んでいます" : "リンク先を読んでいます"
        case .paused: return "ここで止まっています"
        case .near: return search.hits.isEmpty ? "リンク先にはありませんでした" : "リンク先を読み終わりました"
        case .done: return search.hits.isEmpty ? "見つかりませんでした" : "たどれるページを読み終わりました"
        case .refused: return "このサイトは、ページを順に読むことを断っています。見えているページだけ探しました。"
        case .stopped(let why): return why
        }
    }

    private var counts: String {
        var parts = ["\(search.read)ページ読みました"]
        if search.left > 0 { parts.append("残り\(search.left)") }
        if search.failed > 0 { parts.append("読めなかったページ \(search.failed)") }
        return parts.joined(separator: "、")
    }

    private func row(_ hit: SiteText.Hit) -> some View {
        Button { leave { browser.open(hit, words: SiteText.words(search.typed)) } } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(coloured(hit.title.isEmpty ? Address.shown(hit.url) : hit.title)).font(.body.weight(.semibold)).lineLimit(2)
                ForEach(Array(hit.lines.enumerated()), id: \.offset) { Text(coloured($0.element)).font(.subheadline).lineLimit(3) }
                if hit.lines.isEmpty, hit.count == 0 { Text("リンクの文字にあります").font(.subheadline).foregroundStyle(.secondary) }
                Text((hit.url.path.removingPercentEncoding ?? hit.url.path) + (hit.count > 1 ? "、\(hit.count)か所" : ""))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .foregroundStyle(.primary)
        .contextMenu {
            Button("裏で開く", systemImage: "square.on.square") { browser.openBehind(hit.url, from: page.id) }
            Button("URLをコピー", systemImage: "doc.on.doc") {
                UIPasteboard.general.url = hit.url
                browser.notices.send(.init(text: "URLをコピーしました"))
            }
        }
    }

    private func coloured(_ line: String) -> AttributedString {
        var text = AttributedString(line)
        for word in SiteText.words(search.typed) {
            var from = text.startIndex
            while from < text.endIndex, let found = text[from...].range(of: word, options: .caseInsensitive) {
                text[found].backgroundColor = Color.yellow.opacity(0.45)
                from = found.upperBound
            }
        }
        return text
    }

    private var google: URL? {
        // In quotes: these very words, nothing like them.
        let words = text.split(whereSeparator: \.isWhitespace).map { "\"\($0.filter { $0 != "\"" })\"" }.filter { $0.count > 2 }
        guard !words.isEmpty, let host = url?.host else { return nil }
        return SearchEngine.google.url(for: "site:\(host) " + words.joined(separator: " "))
    }

    private func leave(_ run: @escaping () -> Void) {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: run)
    }
}
