import EnteAccounts
import EnteComponents
import LocalAuthentication
import SwiftUI

struct AccountSettings: View {
    @Environment(\.entePalette) private var palette
    @Environment(\.scenePhase) private var phase
    @ObservedObject var account: AccountModel
    let login: SavedLogin
    @Binding var theme: ThemeMode
    let leave: (@escaping () -> Void) -> Void
    @State private var words: String?
    @State private var failure: String?
    @State private var unlock: LAContext?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    AccountLabel(
                        email: login.email,
                        detail: login.server == LoginStore.defaultServer ? "" : login.server,
                        size: .contact)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                Section {
                    NavigationLink {
                        Sessions(account: account, login: login, leave: leave)
                    } label: {
                        TileLabel(
                            title: Strings.activeSessions, symbol: "laptopcomputer.and.iphone",
                            color: .blue)
                    }
                    Button {
                        unlock = LAContext()
                    } label: {
                        HStack {
                            TileLabel(
                                title: Strings.recoveryKey, symbol: "key.fill", color: .orange)
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color(.tertiaryLabel))
                                .accessibilityHidden(true)
                        }
                    }
                    .disabled(unlock != nil)
                    Picker(selection: $theme) {
                        Text(Strings.systemTheme).tag(ThemeMode.system)
                        Text(Strings.lightTheme).tag(ThemeMode.light)
                        Text(Strings.darkTheme).tag(ThemeMode.dark)
                    } label: {
                        TileLabel(
                            title: Strings.appearance, symbol: "circle.lefthalf.filled",
                            color: .purple)
                    }
                    .pickerStyle(.menu)
                    .tint(palette.mutedText)
                }
                .listRowBackground(palette.surface)
                AccountList(account: account, leave: leave)
                LogoutButton(account: account, login: login, leave: leave)
                    .listRowBackground(palette.surface)
            }
            .doodleList()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        leave {}
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Strings.close)
                }
            }
            .navigationDestination(
                isPresented: Binding(get: { words != nil }, set: { if !$0 { words = nil } })
            ) {
                ScrollView {
                    if let words { ProtectedRecoveryKey(words: words).padding(EnteSpacing.xl) }
                }
                .background { Doodle() }
                .navigationTitle(Strings.recoveryKey)
                .navigationBarTitleDisplayMode(.large)
            }
        }
        .task(id: unlock) {
            guard let context = unlock else { return }
            defer { if unlock === context { unlock = nil } }
            do {
                let authenticated = try await context.evaluatePolicy(
                    .deviceOwnerAuthentication, localizedReason: Strings.showRecoveryKey)
                guard authenticated, unlock === context, !Task.isCancelled else { return }
                let key = try await account.recoveryWords(for: login)
                guard unlock === context, !Task.isCancelled, phase != .background else { return }
                words = key
            } catch let error as LAError
                where [.userCancel, .appCancel, .systemCancel].contains(error.code)
            {
                return
            } catch {
                guard unlock === context, !Task.isCancelled else { return }
                failure =
                    error is LAError
                    ? error.localizedDescription : AccountModel.storageMessage(error)
            }
        }
        .alert(
            Strings.recoveryKeyUnavailable,
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
        ) {
            Button(Strings.ok, role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
        .onChange(of: phase) { phase in
            guard phase == .background else { return }
            unlock?.invalidate()
            unlock = nil
            words = nil
        }
    }
}

private struct LogoutButton: View {
    @Environment(\.entePalette) private var palette
    let account: AccountModel
    let login: SavedLogin
    let leave: (@escaping () -> Void) -> Void
    @State private var logout = false

    var body: some View {
        Button {
            logout = true
        } label: {
            Text(Strings.logout).foregroundStyle(palette.danger).frame(maxWidth: .infinity)
        }
        .confirmationDialog(
            Strings.logOutOf(login.email), isPresented: $logout, titleVisibility: .visible
        ) {
            Button(Strings.logout, role: .destructive) {
                leave { Task { await account.logout(login.id) } }
            }
        }
    }
}

private struct Sessions: View {
    @Environment(\.entePalette) private var palette
    @ObservedObject var account: AccountModel
    let login: SavedLogin
    let leave: (@escaping () -> Void) -> Void
    @State private var devices: [DeviceSession]?
    @State private var failure: AuthenticationError?

    var body: some View {
        List {
            Section {
                if let devices {
                    ForEach(devices.indices, id: \.self) { index in
                        let device = devices[index]
                        let date = Date(
                            timeIntervalSince1970: Double(device.lastUsedMicros) / 1_000_000)
                        TileLabel(
                            title: device.current ? Strings.thisDevice : device.device,
                            subtitle: Strings.lastActive(
                                date.formatted(date: .abbreviated, time: .shortened)),
                            symbol: device.current ? "iphone" : "rectangle.connected.to.line.below",
                            color: device.current ? palette.primaryDark : .gray)
                    }
                } else if case .RestartRequired? = failure {
                    Text(Strings.sessionExpired)
                    Button(Strings.logInAgain) { leave { account.reauthenticate(login) } }
                } else if let failure {
                    Text(failure.accountError.message)
                    Button(Strings.retry) { self.failure = nil }
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .listRowBackground(palette.surface)
        }
        .doodleList()
        .navigationTitle(Strings.activeSessions)
        .navigationBarTitleDisplayMode(.large)
        .task(id: failure == nil) {
            guard failure == nil else { return }
            do { devices = try await account.devices(for: login) } catch {
                failure = error as? AuthenticationError ?? .Unavailable
            }
        }
    }
}
