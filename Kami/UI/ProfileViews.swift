import SwiftUI

private let noKeyText = "このプロフィールの鍵が、このiPhoneにありません。iCloudキーチェーンがオンか確かめてください。"
private let codeText = "コードはこの1回しか表示されません。スクショや紙で残してください。"

/// Asks for the password of a locked profile.
struct UnlockView: View {
    var profile: Profile
    @EnvironmentObject private var profiles: Profiles
    @Environment(\.closeDialog) private var close
    @State private var password = ""
    @State private var message = ""
    @State private var working = false
    @State private var forgot = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if forgot {
                RecoverView(profile: profile, leave: { forgot = false })
            } else {
                Label(profile.name, systemImage: "lock.fill").font(.headline)
                SecureField("パスワード", text: $password)
                    .textFieldStyle(.roundedBorder).focused($focused).submitLabel(.go).onSubmit(open)
                    .accessibilityIdentifier("unlock-password")
                if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.red) }
                HStack {
                    Button("開く", action: open).buttonStyle(.borderedProminent).buttonBorderShape(.capsule).disabled(password.isEmpty || working)
                    Button("やめる", action: close).padding(.leading, 8)
                    Spacer()
                    Button("忘れた") { forgot = true }.font(.subheadline)
                }
            }
        }
        .padding(18)
        .onAppear { focused = true }
    }

    private func open() {
        guard !password.isEmpty, !working else { return }
        working = true
        Task {
            switch await profiles.unlock(profile.id, password: password) {
            case .done: close()
            case .wrong: message = "パスワードが違います。"
            case .waiting(let seconds): message = "何度か間違えたため、あと\(seconds)秒待ってください。"
            case .noKey: message = noKeyText
            }
            password = ""
            working = false
        }
    }
}

/// Forgotten: Google or the recovery code proves who it is, then a new password is set. Everything inside stays.
private struct RecoverView: View {
    var profile: Profile
    var leave: () -> Void
    @EnvironmentObject private var profiles: Profiles
    @Environment(\.closeDialog) private var close
    @State private var google = GoogleIdentity()
    @State private var code = ""
    @State private var proven = false
    @State private var password = NewPassword()
    @State private var message = ""
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(proven ? "新しいパスワード" : "パスワードを忘れたとき").font(.headline)
            if proven {
                PasswordFields(password: $password)
                Button("決定", action: set).buttonStyle(.borderedProminent).buttonBorderShape(.capsule).disabled(!password.isGood || working)
            } else {
                let hasGoogle = profiles.hasGoogle(profile.id) && GoogleIdentity.clientID != nil, hasCode = profiles.hasCode(profile.id)
                if hasGoogle { Button("登録したGoogleアカウントで確認", action: askGoogle).buttonStyle(.bordered).disabled(working) }
                if hasCode {
                    TextField("復旧コード", text: $code).textFieldStyle(.roundedBorder).textInputAutocapitalization(.characters).autocorrectionDisabled()
                    Button("コードで確認", action: askCode).buttonStyle(.bordered).disabled(code.isEmpty || working)
                }
                if !hasGoogle && !hasCode {
                    Text("Googleアカウントも復旧コードも登録されていないため、開けません。").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.red) }
            Button("戻る", action: leave)
        }
    }

    private func askGoogle() {
        working = true
        Task {
            defer { working = false }
            do {
                guard let subject = try await google.subject() else { return }
                if profiles.isGoogle(subject, of: profile.id) { proven = true; message = "" } else { message = "登録したGoogleアカウントと違います。" }
            } catch { message = error.localizedDescription }
        }
    }

    private func askCode() {
        working = true
        Task {
            if await profiles.isCode(code, of: profile.id) { proven = true; message = "" } else {
                let wait = profiles.wait(profile.id)
                message = wait > 0 ? "何度か間違えたため、あと\(wait)秒待ってください。" : "コードが違います。"
            }
            working = false
        }
    }

    private func set() {
        working = true
        Task {
            defer { working = false }
            guard await profiles.changePassword(profile.id, to: password.first) else { return message = "保存できませんでした。" }
            _ = await profiles.unlock(profile.id, password: password.first)
            close()
        }
    }
}

struct NewPassword {
    var first = "", second = ""
    static let least = 4
    var isGood: Bool { first.count >= Self.least && first == second }
    var hint: String {
        if first.count < Self.least { return "\(Self.least)文字以上にしてください。" }
        return first == second ? "" : "2つの欄が違います。"
    }
}

struct PasswordFields: View {
    @Binding var password: NewPassword
    var body: some View {
        // No fill-in: iOS would offer to keep this password beside those of sites.
        SecureField("パスワード", text: $password.first).textContentType(.oneTimeCode).accessibilityIdentifier("new-password")
        SecureField("もう一度", text: $password.second).textContentType(.oneTimeCode).accessibilityIdentifier("new-password-again")
        if !password.hint.isEmpty, !password.first.isEmpty { Text(password.hint).font(.footnote).foregroundStyle(.secondary) }
    }
}

struct TonePicker: View {
    @Binding var tone: Tone
    var body: some View {
        HStack(spacing: 12) {
            ForEach(Tone.allCases) { one in
                Button { tone = one } label: {
                    Circle().fill(Color(uiColor: one.bar)).frame(width: 34, height: 34)
                        .overlay { Circle().stroke(one == tone ? Color.accent : Color(uiColor: Style.line), lineWidth: one == tone ? 3 : 1) }
                }
                .buttonStyle(.plain).accessibilityLabel(one.name).accessibilityAddTraits(one == tone ? .isSelected : [])
            }
        }
    }
}

/// All profiles, and making a new one.
struct ProfilesView: View {
    @EnvironmentObject private var profiles: Profiles
    @EnvironmentObject private var browser: Browser

    var body: some View {
        List {
            Group {
                Section {
                    ForEach(profiles.list) { profile in
                        if profiles.isOpen(profile.id) {
                            NavigationLink { ProfileView(id: profile.id) } label: { row(profile) }
                        } else {
                            row(profile).foregroundStyle(.secondary)
                        }
                    }
                } footer: { Text("鍵のかかったプロフィールは、開いてから変えられます。") }
                Section { NavigationLink { NewProfileView() } label: { Label("新しいプロフィール", systemImage: "plus") } }
                Section {
                    NavigationLink { ImportProfileView() } label: { Label("書き出したファイルを読み込む", systemImage: "square.and.arrow.down") }
                    NavigationLink { RestoreView() } label: { Label("iCloudから戻す", systemImage: "icloud.and.arrow.down") }
                }
            }
            .listRowBackground(Color.card)
        }
        .solidGround()
        .navigationTitle("プロフィール")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ profile: Profile) -> some View {
        HStack(spacing: 12) {
            Circle().fill(Color(uiColor: profile.tone.bar)).frame(width: 24, height: 24).overlay { Circle().stroke(Color(uiColor: Style.line)) }
            Text(profile.name)
            Spacer()
            if profile.locked { Image(systemName: profiles.isOpen(profile.id) ? "lock.open" : "lock.fill").foregroundStyle(.secondary) }
        }
    }
}

struct NewProfileView: View {
    @EnvironmentObject private var profiles: Profiles
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var tone = Tone.violet
    @State private var locked = true
    @State private var password = NewPassword()
    @State private var google = GoogleIdentity()
    @State private var subject: String?
    @State private var wantsCode = false
    @State private var code: String?
    @State private var message = ""
    @State private var working = false

    var body: some View {
        Form {
            Group {
                Section {
                    TextField("名前", text: $name).accessibilityIdentifier("profile-name")
                    TonePicker(tone: $tone)
                }
                Section {
                    Toggle("パスワードで守る", isOn: $locked)
                    if locked { PasswordFields(password: $password) }
                } footer: { if locked { Text("最後に触ってから30分たつか、アプリを終了すると鍵がかかります。中身は暗号化して保存します。") } }
                if locked {
                    Section {
                        if GoogleIdentity.clientID != nil {
                            Button(subject == nil ? "Googleアカウントを登録" : "Googleアカウントを登録しました", action: register).disabled(working)
                        }
                        Toggle("復旧コードも作る", isOn: $wantsCode)
                    } header: { Text("忘れたときの備え") } footer: {
                        Text("どちらもないと、パスワードを忘れたときに開けなくなります。Googleは、忘れたときの確認にだけ使います。")
                    }
                }
                if !message.isEmpty { Text(message).foregroundStyle(.red) }
                Section {
                    Button("作る", action: make).disabled(working || (locked && !password.isGood)).accessibilityIdentifier("make-profile")
                }
            }
            .listRowBackground(Color.card)
        }
        .solidGround()
        .navigationTitle("新しいプロフィール")
        .navigationBarTitleDisplayMode(.inline)
        .alert("復旧コード", isPresented: Binding(get: { code != nil }, set: { if !$0 { code = nil; dismiss() } }), presenting: code) { code in
            Button("コピーして閉じる") { UIPasteboard.general.string = code }
            Button("閉じる") {}
        } message: { Text("\($0)\n\n\(codeText)") }
    }

    private func register() {
        working = true
        Task {
            defer { working = false }
            do { if let found = try await google.subject() { subject = found; message = "" } } catch { message = error.localizedDescription }
        }
    }

    private func make() {
        working = true
        Task {
            defer { working = false }
            guard let new = await profiles.add(name: name, tone: tone, password: locked ? password.first : nil, google: subject) else {
                return message = "作れませんでした。iPhoneのロックを解除した状態で、もう一度試してください。"
            }
            password = NewPassword()
            if locked, wantsCode, let made = await profiles.makeCode(new.id) { code = made } else { dismiss() }
        }
    }
}

struct ProfileView: View {
    var id: String
    @EnvironmentObject private var profiles: Profiles
    @Environment(\.dismiss) private var dismiss
    @State private var google = GoogleIdentity()
    @State private var password = NewPassword()
    @State private var message: String?
    @State private var deleting = false
    @State private var cloudThere = true
    @State private var registered = false

    var body: some View {
        let profile = profiles.profile(id) ?? .main
        Form {
            Group {
                Section {
                    TextField("名前", text: Binding(get: { profile.name }, set: { name in profiles.update(id) { $0.name = name } }))
                    TonePicker(tone: Binding(get: { profile.tone }, set: { tone in profiles.update(id) { $0.tone = tone } }))
                }
                Section {
                    Toggle("iCloudに保存", isOn: Binding(get: { profile.inCloud }, set: { on in profiles.update(id) { $0.inCloud = on } }))
                } footer: {
                    Text(cloudThere ? "ブックマーク、サムネ、タブの構成を保存します。履歴、スクショ、保存ページ、ダウンロードは送りません。"
                         : "今はiCloudを使えません。iPhoneの設定で、iCloud Driveがオンか確かめてください。")
                    if profile.locked { Text("暗号化したまま保存します。鍵はiCloudキーチェーンに入るので、オフだと機種変のあとに開けません。") }
                }
                if profile.locked {
                    Section("パスワードを変える") {
                        PasswordFields(password: $password)
                        Button("変える") { change() }.disabled(!password.isGood)
                    }
                    Section("忘れたときの備え") {
                        if GoogleIdentity.clientID != nil {
                            Button(registered ? "Googleアカウントを登録し直す" : "Googleアカウントを登録", action: register)
                        }
                        Button(profiles.hasCode(id) ? "復旧コードを作り直す" : "復旧コードを作る") {
                            Task { message = await profiles.makeCode(id).map { "\($0)\n\n\(codeText)" } ?? "作れませんでした。" }
                        }
                    }
                    Section { Button("今すぐ鍵をかける") { profiles.lock(id) } }
                }
                if id == profiles.currentID { Section { NavigationLink("ファイルに書き出す") { ExportProfileView() } } }
                if !profile.isMain { Section { Button("プロフィールを削除", role: .destructive) { deleting = true } } }
            }
            .listRowBackground(Color.card)
        }
        .solidGround()
        .navigationTitle(profile.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            registered = profiles.hasGoogle(id)
            cloudThere = await profiles.cloud.isThere()
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} }
        .confirmationDialog("「\(profile.name)」を削除しますか？", isPresented: $deleting, titleVisibility: .visible) {
            Button("削除", role: .destructive) { dismiss(); profiles.delete(id) }
        } message: { Text("ブックマーク、タブ、履歴、スクショ、保存ページ、ログイン状態がすべて消えます。iCloudの分も消えます。元には戻せません。") }
    }

    private func change() {
        Task {
            message = await profiles.changePassword(id, to: password.first) ? "パスワードを変えました。" : "変えられませんでした。"
            password = NewPassword()
        }
    }

    private func register() {
        Task {
            do {
                guard let subject = try await google.subject() else { return }
                registered = profiles.setGoogle(id, subject)
                message = registered ? "登録しました。" : "登録できませんでした。"
            } catch { message = error.localizedDescription }
        }
    }
}

struct ExportProfileView: View {
    @EnvironmentObject private var profiles: Profiles
    @State private var password = NewPassword()
    @State private var file: URL?
    @State private var message = ""
    @State private var working = false

    var body: some View {
        Form {
            Group {
                Section { PasswordFields(password: $password) } header: { Text("ファイルのパスワード") } footer: {
                    Text("ファイルはこのパスワードで暗号化します。忘れると読み込めません。")
                }
                Section {
                    if let file {
                        ShareLink(item: file) { Label("保存先を選ぶ", systemImage: "square.and.arrow.up") }
                    } else {
                        Button(working ? "書き出しています" : "書き出す", action: make).disabled(!password.isGood || working)
                    }
                    if !message.isEmpty { Text(message).foregroundStyle(.red) }
                } footer: {
                    Text("全体スクショ、保存ページ、ダウンロードは、機種変では自動で引き継がれません。変える前にここで書き出してください。サイトのログイン状態と履歴は入りません。")
                }
            }
            .listRowBackground(Color.card)
        }
        .solidGround()
        .navigationTitle("ファイルに書き出す")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { if let file { try? FileManager.default.removeItem(at: file) } }
    }

    private func make() {
        working = true
        Task {
            do { file = try await profiles.export(password: password.first); message = "" } catch { message = "書き出せませんでした。空き容量を確かめてください。" }
            working = false
        }
    }
}

struct ImportProfileView: View {
    @EnvironmentObject private var profiles: Profiles
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false
    @State private var file: URL?
    @State private var password = ""
    @State private var message = ""
    @State private var working = false

    var body: some View {
        Form {
            Group {
                Section {
                    Button(file?.lastPathComponent ?? "ファイルを選ぶ") { choosing = true }
                    SecureField("ファイルのパスワード", text: $password).textContentType(.oneTimeCode)
                    Button(working ? "読み込んでいます" : "読み込む", action: read).disabled(file == nil || password.isEmpty || working)
                    if !message.isEmpty { Text(message).foregroundStyle(.red) }
                } footer: { Text("今あるプロフィールはそのままで、新しいプロフィールとして入ります。鍵付きだったものは、ファイルのパスワードで開きます。") }
            }
            .listRowBackground(Color.card)
        }
        .solidGround()
        .navigationTitle("ファイルを読み込む")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { if case .success(let url) = $0 { file = url } }
    }

    private func read() {
        guard let file else { return }
        working = true
        Task {
            let open = file.startAccessingSecurityScopedResource()
            defer { if open { file.stopAccessingSecurityScopedResource() } }
            do {
                _ = try await profiles.importProfile(file, password: password)
                dismiss()
            } catch { message = (error as? ProfileFile.Trouble)?.localizedDescription ?? "読み込めませんでした。" }
            working = false
        }
    }
}

/// Copies that other installations left in iCloud.
struct RestoreView: View {
    @EnvironmentObject private var profiles: Profiles
    @State private var copies: [CloudCopy.Copy]?
    @State private var message: String?
    @State private var working = false

    var body: some View {
        List {
            ForEach(copies ?? []) { copy in
                Button { bring(copy) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(copy.device)
                        Text("\(copy.at.formatted(date: .abbreviated, time: .shortened))、\(copy.profiles.map(\.name).joined(separator: "、"))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(working)
                .listRowBackground(Color.card)
            }
            .onDelete { at in
                at.compactMap { copies?[safe: $0] }.forEach(profiles.cloud.forget)
                copies?.remove(atOffsets: at)
            }
        }
        .solidGround()
        .overlay {
            if working || copies == nil { ProgressView() } else if copies?.isEmpty == true {
                ContentUnavailableView("戻せる保存がありません", systemImage: "icloud", description: Text("入れ直したばかりのときは、届くまで少しかかることがあります。"))
            }
        }
        .navigationTitle("iCloudから戻す")
        .navigationBarTitleDisplayMode(.inline)
        .task { copies = await profiles.cloud.copies() }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} }
    }

    private func bring(_ copy: CloudCopy.Copy) {
        working = true
        Task {
            do {
                let count = try await profiles.bringBack(copy)
                message = count > 0 ? "戻しました。鍵付きのプロフィールは、前のパスワードで開きます。" : "新しく戻すものはありませんでした。"
            } catch { message = error.localizedDescription }
            working = false
        }
    }
}
