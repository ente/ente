import EnteAccounts
import EnteComponents
import LocalAuthentication
import SwiftUI

struct AccountSettings: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @ObservedObject var account: AccountModel
    let login: SavedLogin
    @Binding var theme: ThemeMode
    @State private var sessions = false
    @State private var words: String?
    @State private var failure: String?
    @State private var unlock: LAContext?

    var body: some View {
        SettingsPage(Strings.settings, backLabel: Strings.back, back: { dismiss() }) {
            SettingsSection(Strings.account) {
                MenuGroup {
                    InfoRow(login.email, subtitle: login.server) {
                        Avatar(login.email, size: .large)
                    }
                    EnteDivider()
                    MenuRow(Strings.activeSessions, showsChevron: true) { sessions = true }
                    EnteDivider()
                    MenuRow(Strings.recoveryKey, showsChevron: true) { unlock = LAContext() }
                        .disabled(unlock != nil)
                }
            }
            SettingsSection(Strings.appearance) {
                Picker(Strings.appearance, selection: $theme) {
                    Text(Strings.systemTheme).tag(ThemeMode.system)
                    Text(Strings.lightTheme).tag(ThemeMode.light)
                    Text(Strings.darkTheme).tag(ThemeMode.dark)
                }.pickerStyle(.segmented)
            }
            LogoutButton(account: account, login: login)
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(isPresented: $sessions) {
            Sessions(account: account, login: login)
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
        .fullScreenCover(
            isPresented: Binding(get: { words != nil }, set: { if !$0 { words = nil } })
        ) {
            if let words {
                RecoveryKeyScreen(words: words) { self.words = nil }
            }
        }
        .onChange(of: phase) { phase in
            guard phase == .background else { return }
            unlock?.invalidate()
            unlock = nil
            words = nil
        }
    }
}

struct LogoutButton: View {
    let account: AccountModel
    let login: SavedLogin
    @State private var logout = false

    var body: some View {
        ActionButton(Strings.logout, variant: .criticalText) { logout = true }
            .confirmationDialog(
                Strings.logOutOf(login.email), isPresented: $logout, titleVisibility: .visible
            ) {
                Button(Strings.logout, role: .destructive) {
                    Task { await account.logout(login.id) }
                }
            }
    }
}

private struct Sessions: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var account: AccountModel
    let login: SavedLogin
    @State private var devices: [DeviceSession]?
    @State private var failure: AuthenticationError?

    var body: some View {
        SettingsPage(
            Strings.activeSessions, identifier: login.email, backLabel: Strings.back,
            back: { dismiss() }
        ) {
            if let devices {
                ForEach(devices.indices, id: \.self) { index in
                    let device = devices[index]
                    let date = Date(
                        timeIntervalSince1970: Double(device.lastUsedMicros) / 1_000_000)
                    MenuGroup {
                        InfoRow(
                            device.current ? Strings.thisDevice : device.device,
                            subtitle: date.formatted(date: .abbreviated, time: .shortened)
                        ) {
                            Image(systemName: "desktopcomputer")
                        }
                    }
                }
            } else if case .RestartRequired? = failure {
                Text(Strings.sessionExpired)
                ActionButton(Strings.logInAgain) { account.reauthenticate(login) }
            } else if failure != nil {
                ActionButton(Strings.retry, variant: .secondary) { failure = nil }
            } else {
                ProgressView()
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: failure == nil) {
            guard failure == nil else { return }
            do { devices = try await account.devices(for: login) } catch {
                failure = error as? AuthenticationError ?? .Unavailable
            }
        }
    }
}
