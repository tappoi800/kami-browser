import SwiftUI

/// Typing words or an address: for a new tab, for the group in use, or for the tab on screen.
struct SearchView: View {
    enum Mode { case newTab, inGroup, here }
    var mode: Mode
    var leave: () -> Void

    @EnvironmentObject private var browser: Browser
    @State private var text = ""
    /// Only for this search: the usual one is chosen in the settings.
    @State private var chosen: SearchEngine?
    @FocusState private var focused: Bool

    private var engine: SearchEngine { chosen ?? browser.settings.engine }

    private var title: String {
        switch mode {
        case .newTab: return "新しいタブ"
        case .inGroup: return "今のグループに追加"
        case .here: return "このタブ"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.title3.bold())
                Spacer()
                Button("やめる", action: leave)
            }
            .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 8)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("検索、またはURLを入力", text: $text)
                    .focused($focused).keyboardType(.webSearch).submitLabel(.go)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("search-field")
                    .onSubmit { go(text) }
                if !text.isEmpty {
                    Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.accessibilityLabel("消す")
                }
            }
            .padding(.horizontal, 14).frame(height: 48)
            .background(Color.bar, in: Capsule())
            .padding(.horizontal, 14)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(SearchEngine.allCases) { one in
                        let on = engine == one
                        Button(one.name) { chosen = one }
                            .font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(height: 36)
                            .foregroundStyle(on ? Color.page : .primary)
                            .background(on ? Color.primary : Color.bar, in: Capsule())
                            .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 14)
            }
            .buttonStyle(.plain).padding(.vertical, 10)
            List {
                ForEach(suggestions) { item in
                    Button { go(item.url.absoluteString) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: item.symbol).foregroundStyle(.secondary).frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).lineLimit(1)
                                Text(Address.shown(item.url)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
            .listStyle(.plain)
        }
        .background(Color.page)
        .onAppear {
            if mode == .here { text = browser.session.current.url?.absoluteString ?? "" }
            focused = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
            // The address on screen is there to be replaced or copied.
            if mode == .here, let field = note.object as? UITextField { DispatchQueue.main.async { field.selectAll(nil) } }
        }
    }

    private struct Suggestion: Identifiable {
        var url: URL
        var title: String
        var symbol: String
        var id: String { symbol + url.absoluteString }
    }

    private var suggestions: [Suggestion] {
        let words = mode == .here && text == browser.session.current.url?.absoluteString ? "" : text.trimmingCharacters(in: .whitespaces)
        var result: [Suggestion] = []
        if !words.isEmpty {
            result += browser.library.bookmarks
                .filter { $0.title.localizedCaseInsensitiveContains(words) || $0.url.absoluteString.localizedCaseInsensitiveContains(words) }
                .prefix(6).map { Suggestion(url: $0.url, title: $0.title, symbol: "bookmark") }
        }
        let known = Set(result.map(\.url))
        result += browser.history.matching(words, limit: 20).filter { !known.contains($0.url) }
            .map { Suggestion(url: $0.url, title: $0.title.isEmpty ? Address.shown($0.url) : $0.title, symbol: "clock") }
        return result
    }

    private func go(_ typed: String) {
        guard let url = Address.url(from: typed, engine: engine) else { return }
        if mode == .here, let page = browser.page { page.load(url) } else { browser.open(url, inGroup: mode == .inGroup) }
        leave()
    }
}
