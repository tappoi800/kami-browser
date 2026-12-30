import SwiftUI
import UIKit

/// A card in the middle of the screen. Pressing beside it closes it, and pulling it down where `pulls` allows that:
/// not where a long list in it is scrolled the same way.
struct CentreDialog<Content: View>: View {
    var pulls = true
    var close: () -> Void
    @ViewBuilder var content: () -> Content
    @GestureState private var pulled: CGFloat = 0

    var body: some View {
        ZStack {
            Color.black.opacity(0.42).ignoresSafeArea().onTapGesture(perform: close).accessibilityHidden(true)
            VStack(spacing: 0) {
                if pulls { Capsule().fill(.secondary.opacity(0.5)).frame(width: 36, height: 4).padding(.top, 7) }
                content()
            }
            .background(Color.page, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .frame(maxWidth: 420)
            .padding(20)
            .offset(y: pulled)
            .animation(.easeOut(duration: 0.18), value: pulled == 0)
            .simultaneousGesture(DragGesture(minimumDistance: 12, coordinateSpace: .global)
                .updating($pulled) { value, state, _ in state = max(0, value.translation.height) }
                .onEnded { if $0.translation.height > 110 || $0.predictedEndTranslation.height > 260 { close() } }, including: pulls ? .all : .subviews)
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, close)
    }
}

extension CentreDialog where Content == AnyView {
    /// Shows a card over whatever is on screen. `after` runs once it has closed, however it was closed.
    @MainActor
    static func show<V: View>(_ view: V, pulls: Bool = true, browser: Browser, after: @escaping () -> Void = {}) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              var top = scene.ownWindow?.rootViewController else { return }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        weak var shown: UIViewController?
        var closed = false
        let close: () -> Void = {
            guard !closed else { return }
            closed = true
            shown?.dismiss(animated: true, completion: after)
        }
        let content = AnyView(view.environmentObject(browser).environment(\.closeDialog, close))
        let host = UIHostingController(rootView: CentreDialog(pulls: pulls, close: close) { content })
        host.view.backgroundColor = .clear
        host.modalPresentationStyle = .overFullScreen
        host.modalTransitionStyle = .crossDissolve
        shown = host
        top.present(host, animated: true)
    }
}

private struct CloseDialogKey: EnvironmentKey { static let defaultValue: () -> Void = {} }
extension EnvironmentValues {
    var closeDialog: () -> Void {
        get { self[CloseDialogKey.self] }
        set { self[CloseDialogKey.self] = newValue }
    }
}

/// A list that is as tall as its rows, and scrolls once it would fill the screen.
private struct Rows<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        ViewThatFits(in: .vertical) {
            VStack(spacing: 0, content: content)
            ScrollView { VStack(spacing: 0, content: content) }
        }
        .frame(maxHeight: 340)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct FolderRow: View {
    var folder: Folder
    var symbol: String
    var on = false
    var depth = 0

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(on ? Color.accent : .secondary).font(.system(size: 20)).frame(width: 28)
            Text(folder.name).fontWeight(.medium).lineLimit(1)
            Spacer()
            Text("\(folder.items.count)件").font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.leading, CGFloat(min(depth, 6)) * 20)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) { Rectangle().fill(Color(uiColor: Style.line)).frame(height: 0.5) }
    }
}

/// Which folders a bookmark is in: any number of them.
struct FolderPicker: View {
    var bookmark: UUID
    @EnvironmentObject private var browser: Browser
    @Environment(\.closeDialog) private var close
    @State private var newName = ""

    var body: some View {
        let mark = browser.library.bookmark(bookmark)
        VStack(alignment: .leading, spacing: 10) {
            Text("ブックマークの追加先").font(.headline)
            Text(mark?.title ?? "").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            Rows {
                ForEach(browser.library.outline.filter { $0.folder.id != BookmarkLibrary.inboxID }, id: \.folder.id) { folder, depth in
                    let on = folder.items.contains(bookmark)
                    Button {
                        if on { browser.take(bookmark, outOf: folder.id) } else { choose(folder.id) }
                    } label: { FolderRow(folder: folder, symbol: on ? "checkmark.square.fill" : "square", on: on, depth: depth) }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            HStack {
                TextField("新規フォルダ名", text: $newName).textFieldStyle(.roundedBorder).submitLabel(.done).onSubmit(create)
                Button("作成", action: create).disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("選ばなければ「あとで整理」に入ります。").font(.footnote).foregroundStyle(.secondary)
            HStack {
                Button("完了", action: close).buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                Spacer()
                Button("ブックマークを削除", role: .destructive) { browser.delete(bookmark: bookmark); close() }.font(.subheadline)
            }
        }
        .padding(18)
    }

    private func choose(_ folder: UUID) {
        browser.put(bookmark, in: folder)
        browser.take(bookmark, outOf: BookmarkLibrary.inboxID)
    }

    private func create() {
        guard !newName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        choose(browser.addFolder(newName))
        newName = ""
    }
}

/// Where a whole group is saved: a folder there is, or a new one.
struct GroupSaver: View {
    var group: UUID
    var count: Int
    @State var name: String
    @EnvironmentObject private var browser: Browser
    @Environment(\.closeDialog) private var close

    init(group: UUID, count: Int, name: String) {
        self.group = group
        self.count = count
        _name = State(initialValue: name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("グループの保存先").font(.headline)
            Text("\(count)個のタブを、並び順のまま入れます。").font(.subheadline).foregroundStyle(.secondary)
            HStack {
                TextField("新しいフォルダの名前", text: $name).textFieldStyle(.roundedBorder).submitLabel(.done).onSubmit(create)
                Button("新規作成", action: create).buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            }
            Rows {
                ForEach(browser.library.outline, id: \.folder.id) { folder, depth in
                    Button { save(folder.id) } label: { FolderRow(folder: folder, symbol: "folder", depth: depth) }
                        .buttonStyle(.plain)
                }
            }
            Button("やめる", action: close).padding(.vertical, 6)
        }
        .padding(18)
    }

    private func create() { save(browser.addFolder(name)) }

    private func save(_ folder: UUID) {
        close()
        browser.save(group: group, in: folder)
    }
}
