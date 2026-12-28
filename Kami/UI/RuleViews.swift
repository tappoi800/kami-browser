import SwiftUI

/// The parts of a site that were taken away.
struct HiddenView: View {
    var url: URL?
    @EnvironmentObject private var browser: Browser

    var body: some View {
        let parts = url == nil ? browser.rules.hidden : browser.rules.hidden(on: url)
        List {
            Section {
                ForEach(parts) { part in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(part.words).lineLimit(2)
                            Text(part.host).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("戻す") { browser.unhide([part.id]) }
                    }
                }
            } footer: { if !parts.isEmpty { Text("よく形が変わる広告は、また出てくることがあります。") } }
            .listRowBackground(Color.card)
            if parts.count > 1 {
                Section { Button("全部戻す") { browser.unhide(Set(parts.map(\.id))) } }.listRowBackground(Color.card)
            }
        }
        .solidGround()
        .overlay { if parts.isEmpty { ContentUnavailableView("消した項目はありません", systemImage: "eye.slash") } }
        .navigationTitle("消した項目")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ScriptsView: View {
    @EnvironmentObject private var browser: Browser

    var body: some View {
        List {
            Section {
                ForEach(browser.rules.scripts) { script in
                    HStack {
                        NavigationLink { ScriptView(script: script) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(script.name.isEmpty ? "名前なし" : script.name)
                                Text(script.site == "*" ? "すべてのサイト" : script.site).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Toggle("動かす", isOn: Binding(get: { script.on }, set: { on in var new = script; new.on = on; browser.keep(new) })).labelsHidden()
                    }
                }
                .onDelete { $0.compactMap { browser.rules.scripts[safe: $0]?.id }.forEach(browser.delete(script:)) }
                NavigationLink { ScriptView(script: OwnScript(site: OwnScript.host(from: browser.session.current.url?.host ?? ""))) } label: {
                    Label("新しいJavaScript", systemImage: "plus")
                }
            } footer: { Text("ページを読み込み終わったときに動きます。中身の分からないコードは入れないでください。ログイン中のサイトの情報を読み取れてしまいます。") }
            .listRowBackground(Color.card)
        }
        .solidGround()
        .navigationTitle("自作JavaScript")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ScriptView: View {
    @State var script: OwnScript
    @EnvironmentObject private var browser: Browser
    @Environment(\.dismiss) private var dismiss
    @State private var site: String

    init(script: OwnScript) {
        _script = State(initialValue: script)
        _site = State(initialValue: script.site)
    }

    var body: some View {
        Form {
            Group {
                Section {
                    TextField("名前", text: $script.name)
                    TextField("サイト（example.com）", text: $site).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: { Text("「*」にすると、すべてのサイトで動きます。") }
                Section("コード") {
                    CodeField(text: $script.code).frame(minHeight: 260)
                }
            }
            .listRowBackground(Color.card)
        }
        .solidGround()
        .navigationTitle("JavaScript")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("保存") {
                script.site = OwnScript.host(from: site)
                browser.keep(script)
                browser.notices.send(.init(text: "保存しました。次に読み込むページから動きます"))
                dismiss()
            }
            .disabled(OwnScript.host(from: site).isEmpty || script.code.isEmpty)
        }
    }
}

/// Plain text as typed: iOS must not make its curly quotes out of code.
private struct CodeField: UIViewRepresentable {
    @Binding var text: String

    final class Keeper: NSObject, UITextViewDelegate {
        var text: Binding<String>
        init(_ text: Binding<String>) { self.text = text }
        func textViewDidChange(_ view: UITextView) { text.wrappedValue = view.text }
    }

    func makeCoordinator() -> Keeper { Keeper($text) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        view.backgroundColor = .clear
        view.autocapitalizationType = .none
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.accessibilityIdentifier = "script-code"
        view.delegate = context.coordinator
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) { if view.text != text { view.text = text } }
}
