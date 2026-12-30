import SwiftUI
import UniformTypeIdentifiers

/// What goes into a file: everything, or one folder with all it holds.
struct BookmarkExport: Identifiable {
    var id = UUID()
    var folder: UUID?
}

struct BookmarkFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

extension View {
    /// Writing bookmarks to a file, and taking in one that was arranged elsewhere.
    func bookmarkFiles(exporting: Binding<BookmarkExport?>, importing: Binding<Bool>) -> some View {
        modifier(BookmarkFiles(exporting: exporting, importing: importing))
    }
}

private struct BookmarkFiles: ViewModifier {
    @Binding var exporting: BookmarkExport?
    @Binding var importing: Bool
    @EnvironmentObject private var browser: Browser
    @State private var asking = false
    @State private var writing = false
    @State private var file: BookmarkFile?
    @State private var name = "ブックマーク"
    @State private var coming: Coming?
    @State private var message: String?
    /// Those that came in without a picture.
    @State private var lacking: [Bookmark] = []

    private struct Coming: Identifiable {
        let id = UUID()
        var plan: BookmarkPlan
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: exporting?.id) {
                guard let wanted = exporting else { return }
                exporting = nil
                do { file = BookmarkFile(data: try browser.library.plan(of: wanted.folder).json()) } catch { message = error.localizedDescription; return }
                name = wanted.folder.flatMap { browser.library.folder($0)?.name.replacingOccurrences(of: "/", with: "-") } ?? "ブックマーク"
                if browser.isLocked { asking = true } else { writing = true }
            }
            .confirmationDialog("鍵のかかっていないファイルになります", isPresented: $asking, titleVisibility: .visible) {
                Button("書き出す") { writing = true }
            } message: { Text("ファイルを開ける人は、誰でも中身を見られます。") }
            .fileExporter(isPresented: $writing, document: file, contentType: .json, defaultFilename: name) { result in
                if case .failure(let error) = result { message = error.localizedDescription }
                file = nil
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .plainText]) { result in
                do {
                    let file = try result.get()
                    let open = file.startAccessingSecurityScopedResource()
                    defer { if open { file.stopAccessingSecurityScopedResource() } }
                    coming = Coming(plan: try BookmarkPlan(Data(contentsOf: file)))
                } catch { message = "読み込めませんでした。\n" + error.localizedDescription }
            }
            .sheet(item: $coming) { coming in ImportView(plan: coming.plan) {
                lacking = browser.looks.isWorking ? [] : browser.looks.lacking(browser.library.bookmarks)
                message = $0 + (lacking.isEmpty ? "" : "\n\nアイコンがまだない\(lacking.count)件は、サムネと一緒に、それぞれのサイトから取ってこられます。サイト側には、開いたときと同じような記録が残ります。")
            } }
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                if !lacking.isEmpty { Button("アイコンも取る") { browser.looks.fetch(lacking); lacking = [] } }
                Button("OK") { lacking = [] }
            }
    }
}

/// What to do with a file: how much is in it, and where it goes, stand first.
struct ImportView: View {
    var plan: BookmarkPlan
    var done: (String) -> Void
    @EnvironmentObject private var browser: Browser
    @EnvironmentObject private var profiles: Profiles
    @Environment(\.dismiss) private var dismiss
    @State private var asking = false
    @State private var trouble: String?

    var body: some View {
        let count = plan.addresses.count, missing = browser.library.missing(in: plan)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("「\(profiles.current.name)」に入れます").font(.title3.bold())
                VStack(alignment: .leading, spacing: 4) {
                    Text("ブックマーク \(count)件、フォルダ \(plan.folderCount)個").fontWeight(.semibold)
                    Text("同じURLは1件と数えています。").font(.footnote).foregroundStyle(.secondary)
                    if plan.skipped > 0 { Text("URLとして読めないものが\(plan.skipped)件あり、それは入りません。").font(.footnote).foregroundStyle(Color.accent) }
                }
                way("この形に並べ直す", strong: true, missing == 0
                    ? "今のフォルダを、ファイルのとおりに作り直します。"
                    : "今のフォルダを、ファイルのとおりに作り直します。ファイルにない\(missing)件は「あとで整理」に入ります。") {
                    if browser.library.folders.count > 1 || missing > 0 { asking = true } else { take(anew: true) }
                }
                way("追加する", strong: false, "今のフォルダは残して、足りない分だけ足します。「あとで整理」にあったものは、ファイルで決めたフォルダへ移ります。") { take(anew: false) }
                Text("どちらも、今の状態をバックアップしてから入れます。設定の「前の状態に戻す」で戻せます。").font(.footnote).foregroundStyle(.secondary)
                Button("やめる") { dismiss() }.padding(.top, 4)
            }
            .padding(22).padding(.top, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.page.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .confirmationDialog("今のフォルダを作り直しますか？", isPresented: $asking, titleVisibility: .visible) {
            Button("並べ直す", role: .destructive) { take(anew: true) }
        } message: { Text("ブックマークは1件も消えません。") }
        .alert(trouble ?? "", isPresented: Binding(get: { trouble != nil }, set: { if !$0 { trouble = nil } })) { Button("OK") {} }
    }

    private func way(_ name: String, strong: Bool, _ text: String, _ run: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: run) {
                Text(name).fontWeight(.semibold).frame(maxWidth: .infinity).frame(height: 50)
                    .foregroundStyle(strong ? Color.page : .primary)
                    .background(strong ? Color.primary : Color.bar, in: Capsule())
            }
            .buttonStyle(.plain)
            Text(text).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func take(anew: Bool) {
        do {
            let new = try browser.follow(plan, anew: anew)
            var text = (anew ? "並べ直しました。" : "追加しました。") + "新しく入ったのは\(new)件で、全部で\(browser.library.bookmarks.count)件です。"
            if browser.isLocked { text += "\n\n読み込んだファイルには鍵がかかっていません。件数を確かめ終わったら、ファイルのほうは消すと安心です。" }
            dismiss()
            // After the sheet has gone.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { done(text) }
        } catch { trouble = "バックアップを作れなかったので、何も変えずに止めました。空き容量を確かめてください。" }
    }
}

/// The bookmarks as they were before files were taken in.
struct BackupsView: View {
    @EnvironmentObject private var browser: Browser
    @State private var backups: [Browser.Backup] = []
    @State private var chosen: Browser.Backup?

    var body: some View {
        List {
            Section {
                ForEach(backups) { one in
                    Button { chosen = one } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(one.date.formatted(date: .abbreviated, time: .shortened))
                            Text("ブックマーク \(one.library.bookmarks.count)件、フォルダ \(one.library.folders.count)個").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                }
            } footer: { if !backups.isEmpty { Text("JSONを読み込む前と、ここで戻す前の状態です。新しい5回分を残します。") } }
            .listRowBackground(Color.card)
        }
        .solidGround()
        .overlay { if backups.isEmpty { ContentUnavailableView("まだありません", systemImage: "clock.arrow.circlepath", description: Text("JSONを読み込むと、その前の状態がここに残ります。")) } }
        .navigationTitle("前の状態に戻す")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { backups = browser.backups }
        .confirmationDialog("この状態に戻しますか？", isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }),
                            titleVisibility: .visible, presenting: chosen) { one in
            Button("戻す") {
                do {
                    try browser.restore(one)
                    browser.notices.send(.init(text: "ブックマークを戻しました"))
                } catch { browser.notices.send(.init(text: "今の状態を残せなかったので、戻しませんでした")) }
                backups = browser.backups
            }
        } message: { _ in Text("今の状態もここに残すので、また戻せます。") }
    }
}
