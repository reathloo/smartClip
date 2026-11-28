import AppKit
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, history, privacy, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: L10n.text("General")
        case .history: L10n.text("History")
        case .privacy: L10n.text("Privacy")
        case .about: L10n.text("About SmartClip")
        }
    }
    var symbol: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .history: "clock.arrow.circlepath"
        case .privacy: "hand.raised"
        case .about: "info.circle"
        }
    }
    var subtitle: String {
        switch self {
        case .general: L10n.text("Make SmartClip fit your workflow.")
        case .history: L10n.text("Keep your history for as long as you need it.")
        case .privacy: L10n.text("You decide what gets stored.")
        case .about: L10n.text("Version, requirements, and helpful links.")
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var tab: SettingsTab
    @State private var newExcludedBundle = ""
    @State private var confirmDeleteAll = false
    @State private var confirmDeleteUnpinned = false
    @AppStorage("SUAutomaticallyUpdate") private var automaticallyInstallUpdates = true
    private var theme: ClipPalette { ClipTheme.palette(for: model.appearanceMode) }

    init(model: AppModel, initialTab: SettingsTab = .general) {
        self.model = model
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(tab.title).font(.system(size: 24, weight: .semibold))
                        Text(tab.subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 3)
                    Group {
                        switch tab {
                        case .general: generalSettings
                        case .history: historySettings
                        case .privacy: privacySettings
                        case .about: aboutSettings
                        }
                    }
                    .id(tab)
                    .transition(.opacity)
                    if !model.statusMessage.isEmpty {
                        HStack(alignment: .top, spacing: 8) {
                            Label(model.statusMessage, systemImage: "info.circle")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            if let recovery = model.recoveryAction {
                                Button(recovery.title) { model.performRecovery() }
                                    .buttonStyle(.link).font(.system(size: 11)).fixedSize()
                            }
                        }
                    }
                }
                .padding(.horizontal, 30).padding(.vertical, 26)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background {
                SmartClipWindowBackground(enabled: model.transparentUI, mode: model.appearanceMode, palette: theme)
                    .ignoresSafeArea()
            }
        }
        .tint(theme.accent)
        .background {
            SmartClipWindowBackground(enabled: model.transparentUI, mode: model.appearanceMode, palette: theme)
                .ignoresSafeArea()
        }
        .frame(minWidth: 700, minHeight: 580)
        .preferredColorScheme(model.appearanceMode.colorScheme)
        .environment(\.clipPalette, theme)
        .environment(\.smartClipTranslucent, model.transparentUI)
        .alert("Delete all history?", isPresented: $confirmDeleteAll) {
            Button("Delete all", role: .destructive) { model.deleteAllHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All regular, sensitive, and pinned entries will be permanently removed from SmartClip. Settings and the current macOS clipboard remain unchanged.")
        }
        .alert("Delete history except favorites?", isPresented: $confirmDeleteUnpinned) {
            Button("Delete unpinned", role: .destructive) { model.deleteUnpinnedHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All unpinned entries will be removed. Pinned entries and named favorites remain. Settings and the current macOS clipboard are unchanged.")
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                BrandMark(size: 29)
                Text("SmartClip")
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer()
                AppearancePicker(mode: model.appearanceMode) { mode in
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        model.setAppearanceMode(mode)
                    }
                }
            }
            .padding(.horizontal, 10).padding(.top, 20).padding(.bottom, 27)
            Button {
                model.showingSettings = false
            } label: {
                Label("Clipboard", systemImage: "square.on.square")
                    .font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 11).padding(.vertical, 10)
            }
            .buttonStyle(ResponsiveButtonStyle())
            .accessibilityLabel("Back to clipboard")
            Divider().padding(.vertical, 7)
            ForEach(SettingsTab.allCases) { item in
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 1)) { tab = item }
                } label: {
                    Label(item.title, systemImage: item.symbol)
                        .font(.system(size: 12, weight: tab == item ? .semibold : .regular))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 11).padding(.vertical, 10)
                        .foregroundStyle(tab == item ? theme.accent : Color.primary.opacity(0.75))
                        .background(tab == item ? theme.selection : .clear,
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(ResponsiveButtonStyle()).accessibilityAddTraits(tab == item ? .isSelected : [])
            }
            Spacer()
            Button {
                model.showingSettings = false
            } label: {
                Label("Back to clipboard", systemImage: "chevron.left")
                    .font(.system(size: 11, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 11).padding(.vertical, 9)
            }
            .buttonStyle(ResponsiveButtonStyle())
            .accessibilityLabel("Back to clipboard")
            VStack(alignment: .leading, spacing: 5) {
                Label("Only on this Mac", systemImage: "lock.shield")
                    .font(.system(size: 10, weight: .medium))
                Text("Your clipboard stays with you.")
                    .font(.system(size: 10)).lineSpacing(2)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.bottom, 20)
        }
        .padding(.horizontal, 12)
        .frame(width: 210)
        .frame(maxHeight: .infinity)
        .background {
            if reduceTransparency { theme.sidebar }
            else if model.transparentUI {
                Rectangle().fill(model.appearanceMode == .light
                                 ? Color.white.opacity(0.10)
                                 : Color.black.opacity(0.16))
            } else { Rectangle().fill(.thinMaterial) }
        }
        .overlay(alignment: .trailing) { Rectangle().fill(theme.line).frame(width: 1) }
    }

    private var generalSettings: some View {
        VStack(spacing: 18) {
            SettingsCard("Keyboard shortcut", symbol: "keyboard") {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Open SmartClip").font(.system(size: 12, weight: .medium))
                        Text("Anytime, from any app.").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(model.shortcut?.display ?? "Not set")
                        .font(.system(size: 14, weight: .medium, design: .monospaced))
                        .foregroundStyle(model.shortcut == nil ? Color.secondary : theme.accent)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(theme.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                }
                ShortcutRecorder(model: model).frame(height: 37)
                HStack(spacing: 12) {
                    Button("Use ⌘⇧V") { model.setShortcut(.suggested) }
                        .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(theme.accent)
                    Text("Recommended").font(.system(size: 10)).foregroundStyle(.tertiary)
                    Spacer()
                    if model.shortcut != nil {
                        Button("Remove") { model.setShortcut(nil) }
                            .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            if !model.onboardingComplete { onboardingCard }
            SettingsCard("Appearance", symbol: "circle.lefthalf.filled") {
                settingToggle(
                    "Translucent interface (Experimental)",
                    detail: "Uses a modern frosted-glass background in every appearance.",
                    value: Binding(get: { model.transparentUI }, set: { model.setTransparentUI($0) })
                )
                if reduceTransparency {
                    Text("macOS Reduce Transparency is active, so SmartClip keeps the background solid.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            SettingsCard("Behavior", symbol: "cursorarrow.click") {
                settingToggle("Paste automatically", detail: "Pastes the selected entry into the previously active app.",
                              value: Binding(get: { model.autoPaste }, set: { model.setAutoPaste($0) }))
                Text("Requires Accessibility permission. Without it, the entry is only copied.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Divider().overlay(theme.line)
                settingToggle("Launch at login", detail: "SmartClip waits in your menu bar.",
                              value: Binding(get: { model.autoStartEnabled }, set: { model.setAutoStart($0) }))
                Divider().overlay(theme.line)
                settingToggle("Install updates automatically", detail: "Downloads trusted SmartClip releases and installs them when the app restarts.",
                              value: $automaticallyInstallUpdates)
            }
            SettingsCard("Permissions", symbol: "checkmark.shield") {
                settingRow("Automatic paste", detail: model.accessibilityPermissionGranted
                           ? "Accessibility access is available."
                           : "Accessibility access is needed to paste into the previous app.") {
                    Label(model.accessibilityPermissionGranted ? L10n.text("Ready") : L10n.text("Needs access"),
                          systemImage: model.accessibilityPermissionGranted ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(model.accessibilityPermissionGranted ? theme.accent : Color.orange)
                }
                Divider().overlay(theme.line)
                HStack(spacing: 12) {
                    Button("Check permissions") { model.checkPermissions() }
                    if !model.accessibilityPermissionGranted {
                        Button("Open Accessibility Settings") { model.performRecoveryAction(.openAccessibilitySettings) }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .font(.system(size: 11, weight: .medium))
            }
            if model.onboardingComplete {
                SettingsCard("Capture", symbol: "record.circle") {
                    settingToggle("Pause capture", detail: model.captureStatusLabel,
                                  value: Binding(get: { model.isPaused }, set: { model.setPaused($0) }))
                    HStack(spacing: 14) {
                        Button("15 minutes") { model.pause(for: 15 * 60) }
                        Button("Until next launch") { model.pauseUntilRestart() }
                        if model.isPaused { Button("Resume") { model.setPaused(false) } }
                    }
                    .buttonStyle(.link).font(.system(size: 11))
                }
            }
        }
    }

    private var onboardingCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Ready for your first copy?").font(.system(size: 14, weight: .semibold))
            Text("Capture starts when you click. macOS may then ask for clipboard access.")
                .font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(3)
            Button("Start capture") { model.setMonitoring(true) }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    private var historySettings: some View {
        VStack(spacing: 18) {
            SettingsCard("View", symbol: "rectangle.grid.1x2") {
                settingRow("History layout", detail: "Compact or with larger previews.") {
                    Picker("View", selection: Binding(get: { model.cardView }, set: { model.setCardView($0) })) {
                        Text("List").tag(false)
                        Text("Cards").tag(true)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 145)
                }
                Divider()
                settingRow("Entry timestamps", detail: "Show the exact copy time or elapsed time.") {
                    Picker("Entry timestamps", selection: Binding(
                        get: { model.relativeTimestamps },
                        set: { model.setRelativeTimestamps($0) }
                    )) {
                        Text("Date & time").tag(false)
                        Text("Relative").tag(true)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 185)
                }
            }
            SettingsCard("Storage", symbol: "internaldrive") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(storageUsageLabel).font(.system(size: 12, weight: .medium))
                        Spacer()
                        Text(L10n.text("%@ entries", String(model.storageStatistics.itemCount)))
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    if model.storageLimitBytes > 0 {
                        ProgressView(value: min(1, Double(model.storageStatistics.contentBytes)
                                                / Double(max(1, model.storageLimitBytes))))
                            .tint(model.storageStatistics.contentBytes > model.storageLimitBytes ? .orange : theme.accent)
                    }
                    Text(L10n.text("Disk usage: %@. Pinned entries are never removed automatically.",
                                   formatBytes(model.storageStatistics.diskBytes)))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                settingRow("Storage limit", detail: "Oldest unpinned entries are removed first.") {
                    Picker("Storage limit", selection: Binding(
                        get: { model.storageLimitBytes }, set: { model.setStorageLimitBytes($0) })) {
                        Text("250 MB").tag(Int64(250 * 1_024 * 1_024))
                        Text("500 MB").tag(Int64(500 * 1_024 * 1_024))
                        Text("1 GB").tag(Int64(1_024 * 1_024 * 1_024))
                        Text("Unlimited").tag(Int64(0))
                    }
                    .labelsHidden().frame(width: 130)
                }
                if model.storageLimitBytes > 0 && model.storageStatistics.contentBytes > model.storageLimitBytes {
                    Label("Pinned entries currently exceed this limit and were kept.", systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
            }
            SettingsCard("Automatic deletion", symbol: "clock") {
                settingRow("Regular history", detail: "Time since the most recent copy.") {
                    Picker("Regular history", selection: Binding(get: { model.normalDays }, set: { model.setNormalDays($0) })) {
                        Text("7 days").tag(7)
                        Text("30 days").tag(30)
                        Text("90 days").tag(90)
                        Text("365 days").tag(365)
                        Text("Never").tag(0)
                    }
                    .labelsHidden().frame(width: 125)
                }
                Divider()
                settingRow("Sensitive entries", detail: "Keep for a short time even when pinned.") {
                    Picker("Sensitive entries", selection: Binding(get: { model.sensitiveSeconds }, set: { model.setSensitiveSeconds($0) })) {
                        Text("5 minutes").tag(300)
                        Text("1 hour").tag(3_600)
                        Text("24 hours").tag(86_400)
                    }
                    .labelsHidden().frame(width: 125)
                }
            }
            SettingsCard("Manage history", symbol: "trash") {
                settingRow("Delete history except favorites",
                           detail: "Removes unpinned entries and keeps pinned items and named favorites.") {
                    Button("Delete unpinned", role: .destructive) { confirmDeleteUnpinned = true }
                        .buttonStyle(.bordered).tint(.red)
                        .disabled(model.isCleaningHistory)
                }
                Divider()
                settingRow("Delete all history",
                           detail: "Removes every entry, including favorites and sensitive content.") {
                    Button("Delete all", role: .destructive) { confirmDeleteAll = true }
                        .buttonStyle(.bordered).tint(.red)
                        .disabled(model.isCleaningHistory)
                }
                if model.isCleaningHistory { ProgressView().controlSize(.small) }
                Text("The current macOS clipboard and your settings are not changed.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 14) {
                note("pin", "Pinned entries are retained. The short limit still applies to sensitive content.")
                note("doc.on.clipboard", "Retention limits apply to SmartClip. They do not change the current macOS clipboard.")
            }
            .padding(.horizontal, 4)
        }
    }

    private var privacySettings: some View {
        VStack(spacing: 18) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "lock.shield").font(.system(size: 23, weight: .light)).foregroundStyle(theme.accent)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Local. Encrypted. Private.").font(.system(size: 14, weight: .semibold))
                    Text("Your content is stored encrypted on this Mac. SmartClip needs no account or cloud service.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(3)
                }
            }
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.accent.opacity(0.065), in: RoundedRectangle(cornerRadius: 12))
            SettingsCard("Sensitive content", symbol: "eye.slash") {
                settingToggle("Store sensitive entries",
                              detail: "When disabled, password-manager and detected card-number copies are never added to SmartClip.",
                              value: Binding(get: { model.storeSensitive }, set: { model.setStoreSensitive($0) }))
                if model.storeSensitive {
                    Text("Stored sensitive entries remain encrypted, masked, and use the short retention period.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            SettingsCard("Image recognition", symbol: "viewfinder") {
                settingToggle(
                    "Detect QR codes",
                    detail: "Adds decoded QR content as a separate encrypted history entry.",
                    value: Binding(get: { model.detectQRCodes }, set: { model.setDetectQRCodes($0) })
                )
                Divider()
                settingToggle(
                    "Recognize text in images",
                    detail: "Adds locally recognized text as a separate encrypted history entry.",
                    value: Binding(get: { model.recognizeImageText }, set: { model.setRecognizeImageText($0) })
                )
                Text("Image analysis uses Apple's Vision framework and stays on this Mac.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SettingsCard("Nearby sharing", symbol: "laptopcomputer.and.arrow.down") {
                settingToggle(
                    "Share with nearby Macs",
                    detail: "Finds SmartClip on the same local network. Every transfer requires approval on both Macs.",
                    value: Binding(get: { model.lanSharingEnabled }, set: { model.setLANSharingEnabled($0) })
                )
                if model.lanSharingEnabled {
                    Divider()
                    Label(model.lanSharing.statusMessage,
                          systemImage: model.lanSharing.peers.isEmpty ? "wifi.exclamationmark" : "wifi")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    ForEach(model.lanSharing.peers) { peer in
                        Label(peer.name, systemImage: "desktopcomputer")
                            .font(.system(size: 11, weight: .medium))
                    }
                }
                Text("SmartClip uses a new encrypted session and matching six-digit code for every transfer. Nothing is uploaded.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SettingsCard("Exclude apps", symbol: "app.badge.checkmark") {
                Text("Future copies from these apps are ignored. The source app is estimated at capture time.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineSpacing(2)
                ForEach(model.knownApps, id: \.0) { bundle, name in
                    excludedAppRow(bundle: bundle, name: name)
                }
                ForEach(Array(model.excludedBundles).sorted().filter { bundle in
                    !model.knownApps.contains(where: { $0.0 == bundle })
                }, id: \.self) { bundle in
                    excludedAppRow(bundle: bundle, name: bundle)
                }
                if model.knownApps.isEmpty && model.excludedBundles.isEmpty {
                    Text("Detected apps appear here after you copy something.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 9)
                }
                Divider()
                Text("Add app by bundle ID").font(.system(size: 11, weight: .medium))
                HStack(spacing: 8) {
                    TextField("e.g. com.apple.Terminal", text: $newExcludedBundle)
                        .textFieldStyle(.roundedBorder).onSubmit(addExcludedApp)
                    Button(action: addExcludedApp) { Image(systemName: "plus") }
                        .disabled(newExcludedBundle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .help("Exclude app").accessibilityLabel("Exclude app")
                }
            }
            note("lock.open", "Copying masked content places its original value on the macOS clipboard.")
                .padding(.horizontal, 4)
        }
    }

    private var aboutSettings: some View {
        VStack(spacing: 18) {
            VStack(spacing: 13) {
                BrandMark(size: 68)
                VStack(spacing: 4) {
                    Text("SmartClip").font(.system(size: 22, weight: .semibold))
                    Text(AppInfo.versionLabel)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary).textSelection(.enabled)
                }
                Text("Your local, encrypted clipboard history for Mac.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.vertical, 10).frame(maxWidth: .infinity)

            SettingsCard("System", symbol: "desktopcomputer") {
                settingRow("Requirement", detail: "Optimized for current Macs.") {
                    Text("macOS 14+ · Apple Silicon")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                }
                Divider()
                settingRow("Processing", detail: "No account, cloud service, or telemetry.") {
                    Label("Local", systemImage: "checkmark.shield")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(theme.accent)
                }
            }

            SettingsCard("Links", symbol: "link") {
                Button { model.onCheckForUpdates?() } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(theme.accent).frame(width: 18)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Check for updates").font(.system(size: 12, weight: .medium)).foregroundStyle(.primary)
                            Text("Look for a newer signed SmartClip release.").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(ResponsiveButtonStyle()).accessibilityLabel("Check for updates")
                .padding(.vertical, 2)
                Divider()
                aboutLink("Installation", detail: "Instructions for the unsigned beta.", symbol: "questionmark.circle",
                          url: "https://github.com/reathloo/smartClip/blob/main/docs/INSTALLATION.md")
                Divider()
                aboutLink("Privacy", detail: "What SmartClip stores locally.", symbol: "hand.raised",
                          url: "https://github.com/reathloo/smartClip/blob/main/PRIVACY.md")
            }

            note("exclamationmark.shield", "This free beta has no Apple Developer ID and is not notarized.")
                .padding(.horizontal, 4)
        }
    }

    private func aboutLink(_ title: String, detail: String, symbol: String, url: String) -> some View {
        Link(destination: URL(string: url)!) {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(theme.accent).frame(width: 18)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.text(title)).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary)
                    Text(L10n.text(detail)).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(ResponsiveButtonStyle()).accessibilityLabel(L10n.text("Open %@", L10n.text(title)))
        .padding(.vertical, 2)
    }

    private func excludedAppRow(bundle: String, name: String) -> some View {
        HStack(spacing: 10) {
            SourceAppIcon(bundleID: bundle, size: 25)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                if bundle != name { Text(bundle).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            Toggle(L10n.text("Exclude %@", name), isOn: Binding(
                get: { model.excludedBundles.contains(bundle) },
                set: { model.setExcluded(bundle, excluded: $0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .padding(.vertical, 5)
    }

    private func addExcludedApp() {
        model.setExcluded(newExcludedBundle, excluded: true)
        newExcludedBundle = ""
    }

    private func settingToggle(_ title: String, detail: String, value: Binding<Bool>) -> some View {
        settingRow(title, detail: detail) {
            Toggle(L10n.text(title), isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }

    private func settingRow<Control: View>(_ title: String, detail: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text(title)).font(.system(size: 12, weight: .medium))
                Text(L10n.text(detail)).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control()
        }
    }

    private func note(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: symbol).font(.system(size: 12)).frame(width: 15)
            Text(L10n.text(text)).font(.system(size: 11)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var storageUsageLabel: String {
        let used = formatBytes(model.storageStatistics.contentBytes)
        guard model.storageLimitBytes > 0 else { return L10n.text("%@ encrypted content", used) }
        return L10n.text("%@ of %@", used, formatBytes(model.storageLimitBytes))
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

enum AppInfo {
    static var versionLabel: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? L10n.text("Development")
        guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              !build.isEmpty else { return L10n.text("Version %@", version) }
        return L10n.text("Version %@ · Build %@", version, build)
    }
}

private struct SettingsCard<Content: View>: View {
    @Environment(\.clipPalette) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.smartClipTranslucent) private var translucent
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    init(_ title: String, symbol: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(L10n.text(title), systemImage: symbol)
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            content
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background {
            SmartClipGlassSurfaceBackground()
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(translucent && !reduceTransparency
                          ? Color.white.opacity(colorScheme == .light ? 0.28 : 0.24)
                          : theme.line))
        .shadow(color: .black.opacity(translucent ? 0.13 : 0.035),
                radius: translucent ? 11 : 8, y: translucent ? 5 : 3)
    }
}

private struct ShortcutRecorder: NSViewRepresentable {
    @ObservedObject var model: AppModel
    func makeNSView(context: Context) -> ShortcutRecorderView {
        let view = ShortcutRecorderView(frame: NSRect(x: 0, y: 0, width: 360, height: 37))
        view.onShortcut = { [weak model] shortcut in model?.setShortcut(shortcut) }
        return view
    }
    func updateNSView(_ nsView: ShortcutRecorderView, context: Context) {
        nsView.accentColor = model.appearanceMode.accentNSColor
        nsView.usesTranslucentStyle = model.transparentUI
    }
}
