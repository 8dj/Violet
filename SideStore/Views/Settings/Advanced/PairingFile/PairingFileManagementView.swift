//
//  PairingFileManagementView.swift
//  SideStore
//
//  Created by Magesh K on 19/09/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import SwiftUI
import UniformTypeIdentifiers
import MinimuxerCommon

private extension Color {
    static let settingsRowBackground = Color.white.opacity(0.15)
    static let settingsDivider = Color.white.opacity(0.15)
}

struct PairingFileManagementView: View {
    @StateObject private var viewModel = PairingFileManagementViewModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                #if os(iOS)
                if #available(iOS 27.0, *) {
                    NavigationLink(destination: VioletSettingsPairing()) {
                        Label("Pair This Device in Settings", systemImage: "iphone.radiowaves.left.and.right")
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                    }.buttonStyle(.borderedProminent)
                } else {
                    Text("Pairing through Apple Settings requires iOS 27 or later. Import a pairing file for this device below.")
                        .font(.footnote).foregroundColor(.secondary)
                }
                #endif
                activeProtocolSection
                pairingFilesSection
                pairingMethodsSection
                managementSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
        .background(Color(uiColor: .settingsBackground).ignoresSafeArea())
        .navigationTitle("Pairing File Management")
        #if !os(tvOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                SwiftUI.Button {
                    viewModel.toggleGlobalHide()
                } label: {
                    Image(systemName: viewModel.isGlobalHideActive ? "eye.slash" : "eye")
                }
                .accessibilityLabel("Toggle Sensitive Information")
            }
        }
        .onAppear {
            viewModel.refresh()
        }
        #if !os(tvOS)
        .fileImporter(
            isPresented: $viewModel.showFileImporter,
            allowedContentTypes: viewModel.allowedPairingTypes
        ) { result in
            viewModel.handleImportResult(result)
        }
        #endif
        .alert(item: $viewModel.activeAlert) { alert in
            switch alert {
            case .deleteConfirmation(let proto):
                return Alert(
                    title: Text("Delete Pairing File?"),
                    message: Text(LocalizedStringKey("Are you sure you want to delete this pairing file? This will remove the pairing credentials for **\(proto.rawValue)**.")),
                    primaryButton: .destructive(Text("Delete")) {
                        viewModel.deletePairingFile(for: proto)
                    },
                    secondaryButton: .cancel()
                )
            case .resetConfirmation:
                return Alert(
                    title: Text("Reset Pairing Files?"),
                    message: Text(LocalizedStringKey("This will delete all stored pairing files (both **Lockdown** and **Remote Pairing**). You will need to re-pair or re-import a pairing file and restart Violet.")),
                    primaryButton: .destructive(Text("Delete and Reset")) {
                        viewModel.resetAllPairingFiles()
                    },
                    secondaryButton: .cancel()
                )
            case .resetCompleted:
                return Alert(
                    title: Text("Pairing Files Reset"),
                    message: Text("All pairing files have been reset. Please restart Violet."),
                    dismissButton: .default(Text("OK"))
                )
            case .importError(let msg):
                return Alert(
                    title: Text("Import Error"),
                    message: Text(LocalizedStringKey(msg)),
                    dismissButton: .default(Text("OK"))
                )
            }
        }
    }

    private var activeProtocolSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ACTIVE PROTOCOL")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color.white.opacity(0.6))
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                HStack {
                    Text("Active Protocol")
                        .font(.system(size: 16))
                        .foregroundColor(.white)

                    Spacer()

                    HStack(spacing: 6) {
                        Circle()
                            .fill(ledColor(for: viewModel.activeProtocol))
                            .frame(width: 7, height: 7)
                            .shadow(color: ledColor(for: viewModel.activeProtocol).opacity(0.8), radius: 3)

                        Text(activeProtocolTagText(for: viewModel.activeProtocol))
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .padding(.horizontal, 16)
                .frame(height: 50)

                Divider()
                    .background(Color.settingsDivider)
                    .padding(.horizontal, 16)

                HStack {
                    Text("Preferred Protocol")
                        .font(.system(size: 16))
                        .foregroundColor(.white)

                    Spacer()

                    HStack(spacing: 6) {
                        Circle()
                            .fill(viewModel.preferredProtocol != nil ? ledColor(for: viewModel.preferredProtocol!) : Color.gray)
                            .frame(width: 7, height: 7)
                            .shadow(color: (viewModel.preferredProtocol != nil ? ledColor(for: viewModel.preferredProtocol!) : Color.gray).opacity(0.8), radius: 3)

                        Text(viewModel.preferredProtocol != nil ? activeProtocolTagText(for: viewModel.preferredProtocol!) : "None")
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .padding(.horizontal, 16)
                .frame(height: 50)
                .contextMenu {
                    if viewModel.preferredProtocol != nil {
                        SwiftUI.Button(role: .destructive) {
                            viewModel.clearPreferred()
                        } label: {
                            Label("Clear Preferred Protocol", systemImage: "star.slash")
                        }
                    }
                }
            }
            .background(Color.settingsRowBackground)
            .cornerRadius(14)
        }
    }

    private var pairingFilesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("PAIRING FILES")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color.white.opacity(0.6))
                .padding(.horizontal, 4)

            VStack(spacing: 12) {
                ForEach(viewModel.supportedProtocols, id: \.rawValue) { proto in
                    pairingFileCard(for: proto)
                }
            }
        }
    }

    private func pairingFileCard(for proto: PairingProtocol) -> some View {
        let fileURL = PairingFileManager.shared.pairingFileURL(for: proto)
        let metadata = PairingFileManager.shared.metadata(for: proto)
        let isInstalled = metadata.exists
        let content = isInstalled ? PairingFileManager.shared.fetchPairingFile(for: proto) : nil

        let parsed = content != nil ? (try? PairingFileManager.shared.parse(content: content!, preferred: proto)) : nil
        let remoteRP = parsed as? RPPairingFile
        let lockdown = parsed as? LockdownPairingFile
        let isValid = parsed != nil

        let fileSize = metadata.size
        let creationDate = metadata.creationDate
        let modDate = metadata.modificationDate

        return VStack(alignment: .leading, spacing: 0) {
            if isInstalled {
                NavigationLink(destination: PairingFileDetailView(mode: proto)) {
                    installedCardHeader(for: proto, isValid: isValid)
                }
                .contextMenu {
                    if isValid {
                        if UserDefaults.standard.isMinimuxerBackendHotswapEnabled && proto != viewModel.activeProtocol {
                            SwiftUI.Button {
                                Task {
                                    await viewModel.activate(proto: proto)
                                }
                            } label: {
                                Label("Activate", systemImage: "bolt.fill")
                            }
                        }

                        if proto != viewModel.preferredProtocol {
                            SwiftUI.Button {
                                viewModel.setPreferred(proto: proto)
                            } label: {
                                Label("Set as Preferred", systemImage: "star.fill")
                            }
                        } else {
                            SwiftUI.Button {
                                viewModel.clearPreferred()
                            } label: {
                                Label("Remove as Preferred", systemImage: "star.slash")
                            }
                        }

                        if proto == viewModel.activeProtocol {
                            SwiftUI.Button { } label: {
                                Label("Currently Active", systemImage: "checkmark.circle.fill")
                            }
                            .disabled(true)
                        }
                    }

                    SwiftUI.Button {
                        viewModel.promptImport(for: proto)
                    } label: {
                        Label("Import / Replace File", systemImage: "square.and.arrow.down")
                    }

                    SwiftUI.Button(role: .destructive) {
                        viewModel.confirmDelete(for: proto)
                    } label: {
                        Label("Delete Pairing File", systemImage: "trash")
                    }
                }

                divider

                VStack(spacing: 0) {
                    infoRow(label: "File Name", value: fileURL.lastPathComponent, isMonospaced: true)
                    divider
                    if proto == viewModel.activeProtocol || proto == viewModel.preferredProtocol {
                        protocolStatusRow(for: proto)
                        divider
                    }
                    if proto == .rppairing {
                        if let id = remoteRP?.identifier, !id.isEmpty {
                            identifierRow(label: "Identifier", value: id, fieldKey: "rp_identifier")
                            divider
                        }
                        infoRow(label: "Key Material", value: (remoteRP?.publicKey != nil && remoteRP?.privateKey != nil) ? "Public & Private Keys OK" : "Incomplete Keys")
                        divider
                    } else {
                        if let sysBUID = lockdown?.systemBUID, !sysBUID.isEmpty {
                            identifierRow(label: "SystemBUID", value: sysBUID, fieldKey: "lockdown_sysbuid")
                            divider
                        }
                        if let hostID = lockdown?.hostID, !hostID.isEmpty {
                            identifierRow(label: "HostID", value: hostID, fieldKey: "lockdown_hostid")
                            divider
                        }
                        if let udid = lockdown?.udid, !udid.isEmpty {
                            identifierRow(label: "Hardware UDID", value: udid, fieldKey: "lockdown_udid")
                            divider
                        }
                        if let wifi = lockdown?.wifiMACAddress, !wifi.isEmpty {
                            identifierRow(label: "WiFi MAC", value: wifi, fieldKey: "lockdown_wifi")
                            divider
                        }
                    }

                    infoRow(label: "File Size", value: ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file))
                    if let created = creationDate {
                        divider
                        infoRow(label: "Date Created", value: formatDate(created))
                    }
                    if let mod = modDate {
                        divider
                        infoRow(label: "Date Modified", value: formatDate(mod))
                    }
                }
            } else {
                SwiftUI.Button {
                    viewModel.promptImport(for: proto)
                } label: {
                    VStack(spacing: 0) {
                        missingCardHeader(for: proto)
                        divider
                        infoRow(label: "File Name", value: fileURL.lastPathComponent, isMonospaced: true)
                    }
                }
                .buttonStyle(.plain)
                .contextMenu {
                    SwiftUI.Button {
                        viewModel.promptImport(for: proto)
                    } label: {
                        Label("Import Pairing File", systemImage: "square.and.arrow.down")
                    }
                }
            }
        }
        .background(Color.settingsRowBackground)
        .cornerRadius(14)
    }

    private func installedCardHeader(for proto: PairingProtocol, isValid: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: proto == .rppairing ? "bolt.horizontal.circle.fill" : "lock.shield.fill")
                .font(.system(size: 22))
                .foregroundColor(proto == .rppairing ? .cyan : .green)

            Text(proto == .rppairing ? "Remote Pairing File" : "Lockdown Pairing File")
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(.white)

            Spacer()

            if isValid {
                Text("Configured")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.green.opacity(0.15))
                    .cornerRadius(6)
            } else {
                Text("Invalid")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.15))
                    .cornerRadius(6)
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color.white.opacity(0.3))
        }
        .padding(.horizontal, 16)
        .frame(height: 56)
    }

    private func missingCardHeader(for proto: PairingProtocol) -> some View {
        HStack(spacing: 12) {
            Image(systemName: proto == .rppairing ? "bolt.horizontal.circle" : "lock.shield")
                .font(.system(size: 22))
                .foregroundColor(Color.white.opacity(0.3))

            Text(proto == .rppairing ? "Remote Pairing File" : "Lockdown Pairing File")
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(Color.white.opacity(0.8))

            Spacer()

            Text("Missing")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.red)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.red.opacity(0.15))
                .cornerRadius(6)

            Image(systemName: "square.and.arrow.down")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.accentColor)
        }
        .padding(.horizontal, 16)
        .frame(height: 56)
    }

    private func identifierRow(label: String, value: String, fieldKey: String) -> some View {
        let isRevealed = !viewModel.isGlobalHideActive || viewModel.revealedFieldKeys.contains(fieldKey)
        let displayValue = isRevealed ? value : "••••••••••••••••"

        return SwiftUI.Button {
            viewModel.toggleReveal(for: fieldKey)
        } label: {
            HStack {
                Text(label)
                    .font(.system(size: 14))
                    .foregroundColor(Color.white.opacity(0.6))
                Spacer()
                Text(displayValue)
                    .font(.system(size: 13, weight: .medium, design: isRevealed ? .monospaced : .default))
                    .foregroundColor(Color.white.opacity(0.9))
            }
            .padding(.horizontal, 16)
            .frame(height: 40)
        }
        .buttonStyle(.plain)
    }

    private func infoRow(label: String, value: String, isMonospaced: Bool = false) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 14))
                .foregroundColor(Color.white.opacity(0.6))
            Spacer()
            Text(value)
                .font(.system(size: 13, weight: .medium, design: isMonospaced ? .monospaced : .default))
                .foregroundColor(Color.white.opacity(0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
    }

    @ViewBuilder
    private func protocolStatusRow(for proto: PairingProtocol) -> some View {
        HStack {
            Text("Status")
                .font(.system(size: 14))
                .foregroundColor(Color.white.opacity(0.6))

            Spacer()

            HStack(spacing: 8) {
                if proto == viewModel.activeProtocol {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(ledColor(for: proto))
                            .frame(width: 7, height: 7)
                            .shadow(color: ledColor(for: proto).opacity(0.8), radius: 3)

                        Text("Active")
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                }

                if proto == viewModel.preferredProtocol {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.yellow)
                            .frame(width: 7, height: 7)
                            .shadow(color: Color.yellow.opacity(0.8), radius: 3)

                        Text("Preferred")
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
    }

    private var pairingMethodsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("PAIRING METHODS")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color.white.opacity(0.6))
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                NavigationLink(destination: WirelessPairView()) {
                    HStack(spacing: 12) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(.white)
                        Text("Wireless Pairing")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(Color.white.opacity(0.4))
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 50)
                }
            }
            .background(Color.settingsRowBackground)
            .cornerRadius(14)
        }
    }

    private var managementSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("MANAGEMENT")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color.white.opacity(0.6))
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                SwiftUI.Button(action: {
                    viewModel.confirmReset()
                }) {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.counterclockwise.circle")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(.red)
                        Text("Reset Pairing Files")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(.red)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 50)
                }
            }
            .background(Color.settingsRowBackground)
            .cornerRadius(14)

            Text("Resetting pairing files removes stored Lockdown and Remote Pairing credentials. You will need to re-pair or re-import a pairing file and restart Violet.")
                .font(.system(size: 12))
                .foregroundColor(Color.white.opacity(0.5))
                .padding(.horizontal, 4)
                .padding(.top, 4)
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.settingsDivider)
            .frame(height: 1)
            .padding(.leading, 16)
    }

    private func ledColor(for proto: PairingProtocol) -> Color {
        switch proto {
        case .lockdown:
            return .green
        case .rppairing:
            return .cyan
        case .unknown:
            return .orange
        }
    }

    private func activeProtocolTagText(for proto: PairingProtocol) -> String {
        switch proto {
        case .lockdown:
            return "lockdown"
        case .rppairing:
            return "rppairing"
        case .unknown:
            return "unknown"
        }
    }

    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

#if os(iOS)
import UserNotifications

struct VioletPairingSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            PairingFileManagementView().toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    SwiftUI.Button("Done") { dismiss() }
                }
            }
        }.navigationViewStyle(.stack)
    }
}

private struct VioletSettingsPairing: View {
    @StateObject private var session = VioletPairingSession()
    @State private var notify = false
    @State private var confirm = false

    var body: some View {
        Form {
            Section("Pair this iPhone or iPad") {
                Text("1. Join a trusted Wi-Fi network. Start pairing here and allow local network access.")
                Text("2. Open Apple Settings → Privacy & Security → Developer Mode. Scroll down and tap Pair with Violet.")
                Text("3. Enter the code from Violet in Settings, then return here to save the pairing file.")
            }
            Section {
                if let pin = session.pin {
                    Text(pin).font(.largeTitle.monospacedDigit()).privacySensitive()
                }
                Text(session.message)
                if session.running {
                    SwiftUI.Button("Stop Pairing", role: .destructive) { session.stop() }
                } else if session.ready {
                    SwiftUI.Button("Save & Use Pairing File") { confirm = true }
                        .alert("Use this pairing file?", isPresented: $confirm) {
                            SwiftUI.Button("Save & Use") { session.save() }
                            SwiftUI.Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Only continue if you entered the code on this device. This replaces any previous Remote Pairing file.")
                        }
                    SwiftUI.Button("Discard", role: .destructive) { session.stop() }
                } else if !session.saving {
                    Toggle("Show code in a notification", isOn: $notify)
                    SwiftUI.Button("Start Pairing") { session.start(notify: notify) }
                }
            } footer: {
                Text("Notifications can show the code on your lock screen. With notifications off, switch back to Violet to see it. Keep this code private.")
            }
        }
        .navigationTitle("Pair with Violet")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { session.stop() }
    }
}

@MainActor
private final class VioletPairingSession: ObservableObject {
    @Published var message = "Ready to pair. Keep this screen open while switching apps."
    @Published var pin: String?
    @Published var running = false
    @Published var ready = false
    @Published var saving = false
    private var taskID = UIBackgroundTaskIdentifier.invalid
    private var token: UUID?
    private var pending: String?
    private var timeout: Task<Void, Never>?
    private let noticeID = "Violet.PairingCode"

    func start(notify: Bool) {
        guard !running, !saving, !ready else { return }
        let id = UUID()
        token = id
        running = true
        message = "Preparing pairing…"
        Task {
            var allowed = false
            if notify {
                allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) == true
            }
            guard token == id else { return }
            advertise(id, notify: allowed)
        }
    }

    private func advertise(_ id: UUID, notify: Bool) {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString + ".plist")
        message = "Starting Violet on your local network…"
        taskID = UIApplication.shared.beginBackgroundTask(withName: "Violet pairing") { [weak self] in
            Task { @MainActor in self?.expire(id) }
        }
        timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000_000)
            if !Task.isCancelled { self?.expire(id) }
        }
        wirelessPairing.onReadyToPair = { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.token == id else { return }
                self.message = notify ? "Open Developer Mode in Settings now. Watch for a code notification." : "Open Developer Mode in Settings now. Switch back here for the code."
            }
        }
        wirelessPairing.onPinReceived = { [weak self] code in
            Task { @MainActor in
                guard let self, self.token == id else { return }
                self.pin = code
                self.message = "Enter this code in Apple Settings."
                guard notify else { return }
                let notice = UNMutableNotificationContent()
                notice.title = "Violet pairing code"
                notice.body = code
                let center = UNUserNotificationCenter.current()
                try? await center.add(UNNotificationRequest(identifier: self.noticeID, content: notice, trigger: nil))
                if self.token != id { self.clearCode() }
            }
        }
        wirelessPairing.start(outPath: output.path) { [weak self] result in
            Task { @MainActor in
                defer { try? FileManager.default.removeItem(at: output) }
                guard let self, self.token == id else { return }
                self.finish()
                do {
                    _ = try result.get()
                    let (contents, parsed) = try PairingFileManager.shared.inspectPairingFile(from: output)
                    guard parsed.mode == .rppairing else { throw VioletError("Unexpected pairing format.") }
                    self.pending = contents
                    self.ready = true
                    self.message = "Pairing completed. Save the file to use it in Violet."
                } catch {
                    self.message = "Pairing failed. Check Wi-Fi and Local Network access. " + error.localizedDescription
                }
            }
        }
    }

    func save() {
        guard let pending, ready, !saving else { return }
        let files = PairingFileManager.shared
        do {
            try files.savePairingFile(contents: pending, preferred: .rppairing)
            files.preferredProtocol = .rppairing
            files.persistedActiveProtocol = .rppairing
            self.pending = nil
            ready = false
            saving = true
            message = "Pairing file saved. Connecting…"
            Task {
                defer { saving = false }
                do {
                    try await minimuxerSwitchPairingProtocol(to: .rppairing)
                    try await ensureMinimuxerReady()
                    message = "Pairing file saved and connected."
                } catch {
                    message = "Pairing file saved. Check the local VPN before installing. " + error.localizedDescription
                }
            }
        } catch { message = "Could not save pairing file. " + error.localizedDescription }
    }

    private func clearCode() {
        pin = nil
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [noticeID])
        center.removeDeliveredNotifications(withIdentifiers: [noticeID])
    }

    private func finish() {
        token = nil
        running = false
        timeout?.cancel()
        timeout = nil
        clearCode()
        wirelessPairing.onReadyToPair = nil
        wirelessPairing.onPinReceived = nil
        if taskID != .invalid {
            UIApplication.shared.endBackgroundTask(taskID)
            taskID = .invalid
        }
    }

    private func expire(_ id: UUID) {
        guard token == id else { return }
        stop()
        message = "Pairing timed out. Start again and switch to Settings promptly."
    }

    func stop() {
        if running {
            finish()
            wirelessPairing.stop()
        }
        pending = nil
        ready = false
        message = "Ready to pair."
    }
}
#endif
