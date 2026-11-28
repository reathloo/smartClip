import AppKit
import ApplicationServices
import Carbon
import Combine
import ServiceManagement

private struct CapturedClip: Sendable {
    let payload: ClipPayload
    let sensitive: Bool
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    @Published var items: [ClipSummary] = [] {
        didSet {
            itemsByID = items.reduce(into: [:]) { $0[$1.id] = $1 }
            itemIDs = items.map(\.id)
        }
    }
    private var itemsByID: [UUID: ClipSummary] = [:]
    private(set) var itemIDs: [UUID] = []
    @Published var search = ""
    @Published var showingSettings = false
    @Published var selectedID: UUID?
    @Published var previewedID: UUID?
    @Published var pendingDeleteID: UUID?
    @Published var focusSearchRequest = 0
    @Published var filter: ClipKind?
    @Published var timeFilter: HistoryTimeFilter = .all
    @Published var sourceBundleFilter: String?
    @Published var favoritesOnly = false
    @Published var sensitiveOnly = false
    @Published var cardView: Bool
    @Published var relativeTimestamps: Bool
    @Published var darkMode: Bool
    @Published var appearanceMode: AppearanceMode
    @Published var transparentUI: Bool
    @Published var statusMessage = ""
    @Published private(set) var copyConfirmationMessage: String?
    @Published private(set) var recoveryAction: RecoveryAction?
    @Published private(set) var pauseMode: PauseMode
    @Published var shortcut: Shortcut?
    @Published var normalDays: Int
    @Published var sensitiveSeconds: Int
    @Published var storeSensitive: Bool
    @Published var detectQRCodes: Bool
    @Published var recognizeImageText: Bool
    @Published var lanSharingEnabled: Bool
    @Published var storageLimitBytes: Int64
    @Published var autoPaste: Bool
    @Published var excludedBundles: Set<String>
    @Published var knownApps: [(String, String)] = []
    @Published var onboardingComplete: Bool
    @Published private(set) var storageReady = false
    @Published private(set) var clipboardAccessDenied = false
    @Published private(set) var hasMoreHistory = false
    @Published private(set) var isLoadingHistory = false
    @Published private(set) var isCleaningHistory = false
    @Published private(set) var storageStatistics = StorageStatistics.empty

    var isPaused: Bool { pauseMode.isPaused }
    var accessibilityPermissionGranted: Bool { AXIsProcessTrusted() }
    var captureStatusLabel: String { isPaused ? pauseMode.label(now: now()) : captureState.label }
    var hasActiveHistoryRefinements: Bool {
        timeFilter != .all || sourceBundleFilter != nil || favoritesOnly || sensitiveOnly
    }

    var captureState: CaptureState {
        if !storageReady { return .unavailable }
        if !onboardingComplete { return .setup }
        if isPaused { return .paused }
        return clipboardAccessDenied ? .denied : .active
    }

    func item(for id: UUID) -> ClipSummary? { itemsByID[id] }

    /// Direct adapter used only by deterministic local fixtures. Production work
    /// crosses the actor-isolated `HistoryStore` seam below.
    private var database: ClipDatabase?
    private var historyStore: HistoryStore?
    private var historyCursor: HistoryCursor?
    private var historyGeneration = 0
    private let historyPageSize = 100
    private var pollTimer: Timer?
    private var purgeTimer: Timer?
    private var pauseTimer: Timer?
    private var searchTask: Task<Void, Never>?
    private var lanSharingObservation: AnyCancellable?
    private var lanSharingStatusObservation: AnyCancellable?
    private let defaults: UserDefaults
    private let pasteboard: NSPasteboard
    private let now: () -> Date
    private let copyConfirmationDelay: TimeInterval
    private let systemIntegrationsEnabled: Bool
    private var lastChangeCount: Int
    var previousApp: NSRunningApplication?
    var onClosePanel: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onCheckForUpdates: (() -> Void)?
    let hotkey = HotkeyManager()
    let lanSharing = LANSharingService()

    init(defaults: UserDefaults = .standard, pasteboard: NSPasteboard = .general,
         database: ClipDatabase? = nil, now: @escaping () -> Date = { .now },
         systemIntegrationsEnabled: Bool = true, copyConfirmationDelay: TimeInterval = 0.7) {
        self.defaults = defaults
        self.pasteboard = pasteboard
        self.database = database
        self.storageReady = database != nil
        self.now = now
        self.copyConfirmationDelay = copyConfirmationDelay
        self.systemIntegrationsEnabled = systemIntegrationsEnabled
        self.lastChangeCount = pasteboard.changeCount
        let hasExistingInstallation = defaults.object(forKey: "onboardingComplete") != nil
        cardView = defaults.bool(forKey: "cardView")
        relativeTimestamps = defaults.object(forKey: "relativeTimestamps") as? Bool ?? false
        let initialAppearance = defaults.string(forKey: "appearanceMode").flatMap(AppearanceMode.init(rawValue:))
            ?? (defaults.object(forKey: "darkMode") as? Bool).map { $0 ? .midnight : .light }
            ?? (hasExistingInstallation ? .light : .midnight)
        appearanceMode = initialAppearance
        darkMode = initialAppearance != .light
        transparentUI = defaults.object(forKey: "transparentUI") as? Bool ?? !hasExistingInstallation
        pauseMode = defaults.bool(forKey: "paused") ? .manual : .active
        recoveryAction = nil
        normalDays = defaults.object(forKey: "normalDays") as? Int ?? 30
        sensitiveSeconds = defaults.object(forKey: "sensitiveSeconds") as? Int ?? 3_600
        storeSensitive = defaults.object(forKey: "storeSensitive") as? Bool ?? true
        detectQRCodes = defaults.bool(forKey: "detectQRCodes")
        recognizeImageText = defaults.bool(forKey: "recognizeImageText")
        lanSharingEnabled = defaults.bool(forKey: "lanSharingEnabled")
        storageLimitBytes = defaults.object(forKey: "storageLimitBytes") as? Int64 ?? 500 * 1_024 * 1_024
        autoPaste = defaults.bool(forKey: "autoPaste")
        excludedBundles = Set(defaults.stringArray(forKey: "excludedBundles") ?? [])
        onboardingComplete = defaults.bool(forKey: "onboardingComplete")
        if let data = defaults.data(forKey: "shortcut") {
            shortcut = try? JSONDecoder().decode(Shortcut.self, from: data)
        }
        if let database {
            storageStatistics = (try? database.statistics()) ?? .empty
        }
        lanSharingObservation = lanSharing.objectWillChange.sink { [weak self] in
            self?.objectWillChange.send()
        }
        lanSharingStatusObservation = lanSharing.$statusMessage.dropFirst().sink { [weak self] message in
            if !message.isEmpty { self?.showStatus(message) }
        }
        lanSharing.onReceive = { [weak self] clip in
            guard let self else { return false }
            return await self.storeReceivedLANClip(clip)
        }
    }

    #if DEBUG
    static func designPreview() -> AppModel {
        let model = AppModel()
        model.cardView = false
        model.pauseMode = .active
        model.onboardingComplete = true
        model.storageReady = true
        model.shortcut = .suggested
        model.normalDays = 30
        model.sensitiveSeconds = 3_600
        model.autoPaste = false
        model.appearanceMode = .light
        model.darkMode = false
        model.transparentUI = false
        model.lanSharingEnabled = false
        model.excludedBundles = ["com.apple.Terminal"]
        model.knownApps = [("com.apple.Safari", "Safari"), ("com.apple.Terminal", "Terminal")]
        return model
    }
    #endif

    func start(databaseURL: URL? = nil,
               keyLoader: @escaping @Sendable () throws -> CryptoStore = { try CryptoStore.loadOrCreate() }) async {
        // Keep the menu and shortcut usable while macOS waits for Keychain approval.
        if let shortcut { setShortcut(shortcut) }
        showStatus(L10n.text("Opening protected history… approve Keychain access if requested."))
        do {
            let crypto = try await Task.detached(priority: .userInitiated) { try keyLoader() }.value
            let url: URL
            if let databaseURL { url = databaseURL }
            else {
                let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                url = support.appendingPathComponent("SmartClip/history.sqlite")
            }
            let store = try await Task.detached(priority: .userInitiated) {
                try HistoryStore(path: url.path, crypto: crypto)
            }.value
            historyStore = store
            _ = try await store.purge(normalDays: normalDays == 0 ? nil : normalDays,
                                      sensitiveSeconds: TimeInterval(sensitiveSeconds), now: now())
            if storageLimitBytes > 0 { _ = try await store.enforceQuota(bytes: storageLimitBytes) }
            await refreshHistory(reset: true)
            knownApps = try await store.knownApps()
            storageStatistics = try await store.statistics()
            storageReady = true
            showStatus(L10n.text("History ready."))
            if lanSharingEnabled && systemIntegrationsEnabled { lanSharing.start() }
        } catch {
            database = nil
            historyStore = nil
            storageReady = false
            showStatus(L10n.text("Could not open history: %@", error.localizedDescription), recovery: .retryStorage)
            return
        }
        pollTimer?.invalidate()
        purgeTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.poll() }
        }
        purgeTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.purgeAsync() }
        }
    }

    isolated deinit {
        pollTimer?.invalidate()
        purgeTimer?.invalidate()
        pauseTimer?.invalidate()
        searchTask?.cancel()
    }

    private func poll() async {
        updateTimedPause()
        guard onboardingComplete, !isPaused, historyStore != nil else { return }
        let denied: Bool
        if #available(macOS 26, *) { denied = pasteboard.accessBehavior == .alwaysDeny }
        else { denied = false }
        // Still notice permission changes without a new copy; resolve the app only for new content.
        guard pasteboard.changeCount != lastChangeCount || denied != clipboardAccessDenied else { return }
        let app = pasteboard.changeCount != lastChangeCount ? NSWorkspace.shared.frontmostApplication : nil
        await processChangesAsync(sourceName: app?.localizedName, sourceBundleID: app?.bundleIdentifier,
                                  accessDenied: denied)
    }

    /// Shared capture path; tests provide an isolated pasteboard and an explicit source.
    func processChanges(sourceName: String?, sourceBundleID: String?, accessDenied: Bool = false) {
        if database != nil {
            processChangesDirect(sourceName: sourceName, sourceBundleID: sourceBundleID,
                                 accessDenied: accessDenied)
        } else {
            Task { await processChangesAsync(sourceName: sourceName, sourceBundleID: sourceBundleID,
                                             accessDenied: accessDenied) }
        }
    }

    /// Deterministic async entry point for startup/integration checks.
    func processChangesAndWait(sourceName: String?, sourceBundleID: String?, accessDenied: Bool = false) async {
        if database != nil {
            processChangesDirect(sourceName: sourceName, sourceBundleID: sourceBundleID,
                                 accessDenied: accessDenied)
        } else {
            await processChangesAsync(sourceName: sourceName, sourceBundleID: sourceBundleID,
                                      accessDenied: accessDenied)
        }
    }

    private func processChangesDirect(sourceName: String?, sourceBundleID: String?, accessDenied: Bool) {
        guard onboardingComplete, !isPaused, let database else { return }
        guard let captured = capturedClipboardChange(sourceName: sourceName, sourceBundleID: sourceBundleID,
                                                     accessDenied: accessDenied) else { return }
        let captures = expandedCaptures(captured)
        guard canStore(captures) else { return }
        do {
            let captureDate = now()
            for (index, capture) in captures.enumerated() {
                try database.capture(capture.payload, sourceName: sourceName,
                                     sourceBundleID: sourceBundleID, sensitive: capture.sensitive,
                                     at: captureDate.addingTimeInterval(Double(index) / 1_000_000))
            }
            try purge()
            if storageLimitBytes > 0 { _ = try database.enforceQuota(bytes: storageLimitBytes) }
            refresh()
            knownApps = try database.knownApps()
            storageStatistics = try database.statistics()
        } catch {
            showStatus(error.localizedDescription)
        }
    }

    private func processChangesAsync(sourceName: String?, sourceBundleID: String?, accessDenied: Bool) async {
        guard onboardingComplete, !isPaused, let historyStore else { return }
        guard let captured = capturedClipboardChange(sourceName: sourceName, sourceBundleID: sourceBundleID,
                                                     accessDenied: accessDenied) else { return }
        let captures = await expandedCapturesAsync(captured)
        guard canStore(captures) else { return }
        do {
            let captureDate = now()
            for (index, capture) in captures.enumerated() {
                _ = try await historyStore.capture(
                    capture.payload, sourceName: sourceName, sourceBundleID: sourceBundleID,
                    sensitive: capture.sensitive,
                    at: captureDate.addingTimeInterval(Double(index) / 1_000_000)
                )
            }
            let quota = storageLimitBytes == 0 ? nil : try await historyStore.enforceQuota(bytes: storageLimitBytes)
            _ = try await historyStore.purge(normalDays: normalDays == 0 ? nil : normalDays,
                                             sensitiveSeconds: TimeInterval(sensitiveSeconds), now: now())
            await refreshHistory(reset: true)
            knownApps = try await historyStore.knownApps()
            storageStatistics = try await historyStore.statistics()
            if let quota, quota.removedCount > 0 {
                showStatus(L10n.text("Storage limit reached. Removed %@ oldest unpinned entries.", String(quota.removedCount)))
            } else if quota?.blockedByPinnedItems == true {
                showStatus(L10n.text("Pinned entries exceed the storage limit. They were kept."))
            }
        } catch is CancellationError {
            return
        } catch {
            showStatus(error.localizedDescription)
        }
    }

    private func capturedClipboardChange(sourceName: String?, sourceBundleID: String?, accessDenied: Bool)
        -> CapturedClip? {
        if clipboardAccessDenied != accessDenied {
            clipboardAccessDenied = accessDenied
            showStatus(accessDenied ? L10n.text("Clipboard access is blocked in System Settings.")
                : L10n.text("Clipboard access is available again."),
                       recovery: accessDenied ? .openClipboardSettings : nil)
        }
        let count = pasteboard.changeCount
        guard count != lastChangeCount else { return nil }
        lastChangeCount = count
        if accessDenied {
            showStatus(L10n.text("Clipboard access is blocked in System Settings."), recovery: .openClipboardSettings)
            return nil
        }
        if let sourceBundleID, excludedBundles.contains(sourceBundleID) { return nil }
        switch ClipboardReader.read(pasteboard) {
        case .captured(let payload, let sensitive): return CapturedClip(payload: payload, sensitive: sensitive)
        case .skipped(let reason):
            if let reason { showStatus(reason) }
            return nil
        }
    }

    private func expandedCaptures(_ captured: CapturedClip) -> [CapturedClip] {
        guard let data = captured.payload.imageData, detectQRCodes || recognizeImageText,
              let result = try? ImageContentAnalyzer.analyze(
                data, detectQRCodes: detectQRCodes, recognizeText: recognizeImageText
              ) else { return [captured] }
        return expandedCaptures(captured, result: result)
    }

    private func expandedCapturesAsync(_ captured: CapturedClip) async -> [CapturedClip] {
        guard let data = captured.payload.imageData, detectQRCodes || recognizeImageText else { return [captured] }
        let detectQRCodes = detectQRCodes
        let recognizeImageText = recognizeImageText
        guard let result = await Task.detached(priority: .utility, operation: {
            try? ImageContentAnalyzer.analyze(
                data, detectQRCodes: detectQRCodes, recognizeText: recognizeImageText
            )
        }).value else { return [captured] }
        return expandedCaptures(captured, result: result)
    }

    private func expandedCaptures(_ captured: CapturedClip, result: ImageAnalysisResult) -> [CapturedClip] {
        let derived = result.derivedTexts.map { text in
            CapturedClip(payload: .text(text), sensitive: ClipClassifier.isSensitive(text: text))
        }
        let imageSensitive = captured.sensitive || derived.contains(where: \.sensitive)
        return [CapturedClip(payload: captured.payload, sensitive: imageSensitive)] + derived
    }

    private func canStore(_ captures: [CapturedClip]) -> Bool {
        if !storeSensitive && captures.contains(where: \.sensitive) {
            showStatus(L10n.text("Sensitive clipboard content was not stored."))
            return false
        }
        return true
    }

    func refresh() {
        guard let database else {
            searchTask?.cancel()
            searchTask = Task { await refreshHistory(reset: true) }
            return
        }
        do {
            let page = try database.page(query: historyQuery,
                                         after: nil, limit: historyPageSize)
            let refreshedItems = page.items
            historyCursor = page.nextCursor
            hasMoreHistory = page.hasMore
            storageStatistics = try database.statistics()
            guard refreshedItems != items else { return }
            items = refreshedItems
        }
        catch { showStatus(error.localizedDescription) }
    }

    func scheduleSearch(_ query: String? = nil) {
        let pendingQuery = query ?? search
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            if search != pendingQuery { search = pendingQuery }
            if database != nil { refresh() }
            else { await refreshHistory(reset: true) }
        }
    }

    func applySearchImmediately(_ query: String? = nil) {
        searchTask?.cancel()
        searchTask = nil
        if let query, search != query { search = query }
        if database != nil { refresh() }
        else { searchTask = Task { await refreshHistory(reset: true) } }
    }

    func resetSearch() {
        search = ""
        filter = nil
        resetHistoryRefinements(refresh: false)
        applySearchImmediately()
    }

    func resetHistoryRefinements(refresh: Bool = true) {
        timeFilter = .all
        sourceBundleFilter = nil
        favoritesOnly = false
        sensitiveOnly = false
        if refresh { applySearchImmediately() }
    }

    private var historyQuery: HistoryQuery {
        HistoryQuery(search: search, kind: filter,
                     copiedSince: timeFilter.startDate(now: now()),
                     sourceBundleID: sourceBundleFilter, favoritesOnly: favoritesOnly,
                     sensitiveOnly: sensitiveOnly)
    }

    func purge() throws {
        guard let database else { return }
        if try database.purge(normalDays: normalDays == 0 ? nil : normalDays,
                              sensitiveSeconds: TimeInterval(sensitiveSeconds), now: now()) > 0 { refresh() }
    }

    private func purgeAsync() async {
        guard let historyStore else { return }
        do {
            if try await historyStore.purge(normalDays: normalDays == 0 ? nil : normalDays,
                                            sensitiveSeconds: TimeInterval(sensitiveSeconds), now: now()) > 0 {
                await refreshHistory(reset: true)
            }
            storageStatistics = try await historyStore.statistics()
        } catch { showStatus(error.localizedDescription) }
    }

    private func refreshHistory(reset: Bool) async {
        guard let historyStore else { return }
        if reset {
            historyGeneration += 1
            historyCursor = nil
            hasMoreHistory = false
        }
        let generation = historyGeneration
        let cursor = reset ? nil : historyCursor
        let query = historyQuery
        isLoadingHistory = true
        defer { if generation == historyGeneration { isLoadingHistory = false } }
        do {
            let page = try await historyStore.page(query, after: cursor, limit: historyPageSize)
            guard !Task.isCancelled, generation == historyGeneration,
                  query == historyQuery else { return }
            if reset {
                items = page.items
            } else {
                let existing = Set(itemIDs)
                items.append(contentsOf: page.items.filter { !existing.contains($0.id) })
            }
            historyCursor = page.nextCursor
            hasMoreHistory = page.hasMore
            storageStatistics = try await historyStore.statistics()
        } catch is CancellationError {
            return
        } catch {
            showStatus(error.localizedDescription)
        }
    }

    func loadMoreHistory() {
        guard hasMoreHistory, !isLoadingHistory else { return }
        if let database {
            do {
                let page = try database.page(query: historyQuery,
                                             after: historyCursor, limit: historyPageSize)
                let existing = Set(itemIDs)
                items.append(contentsOf: page.items.filter { !existing.contains($0.id) })
                historyCursor = page.nextCursor
                hasMoreHistory = page.hasMore
            } catch { showStatus(error.localizedDescription) }
            return
        }
        searchTask = Task { await refreshHistory(reset: false) }
    }

    func payload(for id: UUID) -> ClipPayload? {
        do {
            // Recheck expiry at use time, not just at the periodic cleanup tick.
            try purge()
            return try database?.payload(for: id)
        }
        catch { showStatus(error.localizedDescription); return nil }
    }

    func loadPayload(for id: UUID) async -> ClipPayload? {
        if let database {
            do { return try database.payload(for: id) }
            catch { showStatus(error.localizedDescription); return nil }
        }
        guard let historyStore else { return nil }
        do {
            _ = try await historyStore.purge(normalDays: normalDays == 0 ? nil : normalDays,
                                             sensitiveSeconds: TimeInterval(sensitiveSeconds), now: now())
            return try await historyStore.payload(for: id)
        } catch {
            showStatus(error.localizedDescription)
            return nil
        }
    }

    func loadNote(for id: UUID) async -> String? {
        do {
            if let database { return try database.note(for: id) }
            return try await historyStore?.note(for: id)
        } catch {
            showStatus(error.localizedDescription)
            return nil
        }
    }

    @discardableResult
    func saveNote(_ value: String, for item: ClipSummary) async -> Bool {
        let note = ClipNote.normalized(value)
        do {
            if let database {
                try database.setNote(note, for: item.id)
                if storageLimitBytes > 0 { _ = try database.enforceQuota(bytes: storageLimitBytes) }
                refresh()
            } else if let historyStore {
                try await historyStore.setNote(note, for: item.id)
                if storageLimitBytes > 0 { _ = try await historyStore.enforceQuota(bytes: storageLimitBytes) }
                await refreshHistory(reset: true)
            } else {
                return false
            }
            guard self.item(for: item.id) != nil else {
                showStatus(L10n.text("The entry was removed because the storage limit was reached."))
                return false
            }
            showStatus(note == nil ? L10n.text("Note removed.") : L10n.text("Encrypted note saved."))
            return true
        } catch {
            showStatus(error.localizedDescription)
            return false
        }
    }

    func copy(_ item: ClipSummary) {
        guard database != nil else {
            Task { await copyFromStore(item) }
            return
        }
        guard let payload = payload(for: item.id) else {
            showStatus(L10n.text("The entry is no longer available or has expired."))
            return
        }
        if payload.kind == .files,
           !(payload.filePaths ?? []).allSatisfy({ FileManager.default.fileExists(atPath: $0) }) {
            showStatus(L10n.text("One or more original files are missing."))
            return
        }
        let success = writeToPasteboard(payload, sensitive: item.isSensitive)
        guard success else { showStatus(L10n.text("Copy failed.")); return }
        lastChangeCount = pasteboard.changeCount
        var updatedHistory = true
        do {
            try database?.capture(payload, sourceName: item.sourceName,
                                  sourceBundleID: item.sourceBundleID, sensitive: item.isSensitive, at: now())
            refresh()
        } catch {
            updatedHistory = false
            showStatus(L10n.text("Copied, but history could not be updated: %@", error.localizedDescription))
        }
        finishCopy(updatedHistory ? L10n.text("Copied!") : L10n.text("Copied, but history could not be updated."))
    }

    private func copyFromStore(_ item: ClipSummary) async {
        guard let historyStore, let payload = await loadPayload(for: item.id) else {
            showStatus(L10n.text("The entry is no longer available or has expired."))
            return
        }
        if payload.kind == .files,
           !(payload.filePaths ?? []).allSatisfy({ FileManager.default.fileExists(atPath: $0) }) {
            showStatus(L10n.text("One or more original files are missing."))
            return
        }
        guard writeToPasteboard(payload, sensitive: item.isSensitive) else {
            showStatus(L10n.text("Copy failed."))
            return
        }
        lastChangeCount = pasteboard.changeCount
        do {
            _ = try await historyStore.capture(
                payload, sourceName: item.sourceName, sourceBundleID: item.sourceBundleID,
                sensitive: item.isSensitive, at: now(), quotaBytes: storageLimitBytes == 0 ? nil : storageLimitBytes
            )
            await refreshHistory(reset: true)
            finishCopy(L10n.text("Copied!"))
        } catch {
            finishCopy(L10n.text("Copied, but history could not be updated: %@", error.localizedDescription))
        }
    }

    /// Keeps the confirmation visible before the compact panel dismisses.
    private func finishCopy(_ message: String) {
        showStatus(message)
        copyConfirmationMessage = message
        let close: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            self.copyConfirmationMessage = nil
            self.onClosePanel?()
            if self.autoPaste && self.systemIntegrationsEnabled { self.pasteIntoPreviousApp() }
        }
        if copyConfirmationDelay == 0 { close() }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + copyConfirmationDelay, execute: close) }
    }

    private func writeToPasteboard(_ payload: ClipPayload, sensitive: Bool) -> Bool {
        pasteboard.clearContents()
        let success: Bool
        switch payload.kind {
        case .text, .code, .url, .email:
            success = pasteboard.setString(payload.text ?? "", forType: .string)
        case .image:
            if let data = payload.imageData, let image = NSImage(data: data) {
                success = pasteboard.writeObjects([image])
            } else { success = false }
        case .files:
            success = pasteboard.writeObjects((payload.filePaths ?? []).map { NSURL(fileURLWithPath: $0) })
        }
        if success && sensitive {
            let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
            pasteboard.addTypes([concealed], owner: nil)
            pasteboard.setData(Data(), forType: concealed)
        }
        return success
    }

    private func pasteIntoPreviousApp() {
        guard AXIsProcessTrusted(), let previousApp else {
            showStatus(L10n.text("Accessibility permission is missing for automatic paste. The content was copied."),
                       recovery: .openAccessibilitySettings)
            return
        }
        previousApp.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
            let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
            down?.flags = .maskCommand
            up?.flags = .maskCommand
            down?.post(tap: .cghidEventTap)
            up?.post(tap: .cghidEventTap)
        }
    }

    func openURL(_ item: ClipSummary) {
        guard database != nil else {
            Task {
                guard let text = await loadPayload(for: item.id)?.text,
                      let url = URL(string: text),
                      ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
                if systemIntegrationsEnabled { NSWorkspace.shared.open(url) }
                else { showStatus(L10n.text("Test mode: URL checked; browser not opened.")) }
            }
            return
        }
        guard item.kind == .url, let text = payload(for: item.id)?.text,
              let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        if systemIntegrationsEnabled { NSWorkspace.shared.open(url) }
        else { showStatus(L10n.text("Test mode: URL checked; browser not opened.")) }
    }

    func pin(_ item: ClipSummary) {
        guard database != nil else {
            Task {
                do {
                    try await historyStore?.setPinned(!item.isPinned, for: item.id)
                    if item.isPinned { try await historyStore?.setFavoriteName(nil, for: item.id) }
                    await refreshHistory(reset: true)
                } catch { showStatus(error.localizedDescription) }
            }
            return
        }
        mutate {
            try $0.setPinned(!item.isPinned, for: item.id)
            if item.isPinned { try $0.setFavoriteName(nil, for: item.id) }
        }
    }
    func nameFavorite(_ item: ClipSummary, _ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard database != nil else {
            Task {
                do {
                    try await historyStore?.setFavoriteName(trimmed.isEmpty ? nil : trimmed, for: item.id)
                    if !trimmed.isEmpty { try await historyStore?.setPinned(true, for: item.id) }
                    await refreshHistory(reset: true)
                    showStatus(trimmed.isEmpty ? L10n.text("Favorite name removed.") : L10n.text("Favorite named and pinned."))
                } catch { showStatus(error.localizedDescription) }
            }
            return
        }
        guard mutate({
            try $0.setFavoriteName(trimmed.isEmpty ? nil : trimmed, for: item.id)
            if !trimmed.isEmpty { try $0.setPinned(true, for: item.id) }
        }) else { return }
        showStatus(trimmed.isEmpty ? L10n.text("Favorite name removed.") : L10n.text("Favorite named and pinned."))
    }
    func excludeSourceApp(of item: ClipSummary) {
        guard let bundle = item.sourceBundleID else { return }
        setExcluded(bundle, excluded: true)
        showStatus(L10n.text("%@ will no longer be captured.", item.sourceName ?? bundle))
    }
    func markSensitive(_ item: ClipSummary, _ sensitive: Bool) {
        guard database != nil else {
            Task {
                do {
                    try await historyStore?.setSensitive(sensitive, for: item.id)
                    await purgeAsync()
                    await refreshHistory(reset: true)
                } catch { showStatus(error.localizedDescription) }
            }
            return
        }
        mutate { try $0.setSensitive(sensitive, for: item.id) }
        try? purge()
    }
    func setRetentionOverride(_ seconds: Int?, for item: ClipSummary) {
        guard !item.isSensitive || seconds == nil || Retention.sensitivePresets.contains(seconds!) else {
            showStatus(L10n.text("Sensitive entries can be stored for no more than 24 hours."))
            return
        }
        guard database != nil else {
            Task {
                do {
                    try await historyStore?.setRetentionOverride(seconds: seconds, for: item.id)
                    await purgeAsync()
                    await refreshHistory(reset: true)
                    guard let current = self.item(for: item.id) else {
                        showStatus(L10n.text("The entry was deleted because the selected retention period had already expired."))
                        return
                    }
                    showRetentionStatus(current, seconds: seconds)
                } catch { showStatus(error.localizedDescription) }
            }
            return
        }
        guard mutate({ try $0.setRetentionOverride(seconds: seconds, for: item.id) }) else { return }
        try? purge()
        guard let current = self.item(for: item.id) else {
            showStatus(L10n.text("The entry was deleted because the selected retention period had already expired."))
            return
        }
        showRetentionStatus(current, seconds: seconds)
    }
    private func showRetentionStatus(_ item: ClipSummary, seconds: Int?) {
        if let deletionDate = item.deletionDate(normalDays: normalDays == 0 ? nil : normalDays,
                                                sensitiveSeconds: TimeInterval(sensitiveSeconds)) {
            showStatus(L10n.text("The entry will be deleted on %@.", deletionDate.formatted(date: .abbreviated, time: .shortened)))
        } else {
            showStatus(seconds == nil ? L10n.text("The global retention setting is used.") : L10n.text("The entry will not be deleted automatically."))
        }
    }
    func delete(_ item: ClipSummary) {
        guard database != nil else {
            Task {
                do {
                    try await historyStore?.delete(item.id)
                    if previewedID == item.id { previewedID = nil }
                    await refreshHistory(reset: true)
                } catch { showStatus(error.localizedDescription) }
            }
            return
        }
        mutate { try $0.delete(item.id) }
    }
    func deleteAllHistory() {
        guard let database else {
            Task {
                guard let historyStore else { return }
                isCleaningHistory = true
                defer { isCleaningHistory = false }
                do {
                    let deleted = try await historyStore.deleteAll()
                    previewedID = nil
                    await refreshHistory(reset: true)
                    knownApps = try await historyStore.knownApps()
                    storageStatistics = try await historyStore.statistics()
                    showStatus(deleted == 0 ? L10n.text("History is already empty.") : L10n.text("Deleted all history (%@ entries).", String(deleted)))
                } catch { showStatus(error.localizedDescription) }
            }
            return
        }
        do {
            let deleted = try database.deleteAll()
            refresh()
            showStatus(deleted == 0 ? L10n.text("History is already empty.") : L10n.text("Deleted all history (%@ entries).", String(deleted)))
        } catch {
            showStatus(error.localizedDescription)
        }
    }
    func deleteUnpinnedHistory() {
        if let database {
            do {
                let deleted = try database.deleteUnpinned()
                refresh()
                knownApps = try database.knownApps()
                storageStatistics = try database.statistics()
                showStatus(deleted == 0 ? L10n.text("There is no unpinned history to delete.")
                                        : L10n.text("Deleted %@ unpinned entries. Favorites were kept.", String(deleted)))
            } catch { showStatus(error.localizedDescription) }
            return
        }
        Task {
            guard let historyStore else { return }
            isCleaningHistory = true
            defer { isCleaningHistory = false }
            do {
                let deleted = try await historyStore.deleteUnpinned()
                previewedID = nil
                await refreshHistory(reset: true)
                knownApps = try await historyStore.knownApps()
                storageStatistics = try await historyStore.statistics()
                showStatus(deleted == 0 ? L10n.text("There is no unpinned history to delete.")
                                        : L10n.text("Deleted %@ unpinned entries. Favorites were kept.", String(deleted)))
            } catch { showStatus(error.localizedDescription) }
        }
    }
    @discardableResult
    private func mutate(_ action: (ClipDatabase) throws -> Void) -> Bool {
        guard let database else { return false }
        do { try action(database); refresh(); return true }
        catch { showStatus(error.localizedDescription); return false }
    }

    func setShortcut(_ value: Shortcut?) {
        let result = hotkey.register(value) { [weak self] in self?.onOpenHistory?() }
        if result {
            shortcut = value
            defaults.set(try? JSONEncoder().encode(value), forKey: "shortcut")
            showStatus(value == nil ? L10n.text("Keyboard shortcut disabled.") : L10n.text("Keyboard shortcut saved."))
        } else {
            showStatus(L10n.text("That keyboard shortcut is already in use. Choose another one."), recovery: .openSmartClipSettings)
        }
    }
    var onOpenHistory: (() -> Void)?

    func setMonitoring(_ enabled: Bool) {
        onboardingComplete = enabled
        defaults.set(enabled, forKey: "onboardingComplete")
        lastChangeCount = pasteboard.changeCount
    }
    func setPaused(_ value: Bool) {
        pauseTimer?.invalidate()
        pauseTimer = nil
        pauseMode = value ? .manual : .active
        defaults.set(value, forKey: "paused")
        if !value { lastChangeCount = pasteboard.changeCount }
    }
    func pause(for seconds: TimeInterval) {
        let end = now().addingTimeInterval(seconds)
        defaults.set(false, forKey: "paused")
        pauseMode = .until(end)
        schedulePauseTimer(seconds: seconds)
        showStatus(L10n.text("Capture paused until %@.", end.formatted(date: .omitted, time: .shortened)))
    }
    func pauseUntilRestart() {
        pauseTimer?.invalidate()
        pauseTimer = nil
        defaults.set(false, forKey: "paused")
        pauseMode = .untilRestart
        showStatus(L10n.text("Capture paused until the next launch."))
    }
    func updateTimedPause(at date: Date? = nil) {
        guard case .until(let end) = pauseMode, (date ?? now()) >= end else { return }
        setPaused(false)
        showStatus(L10n.text("Capture resumed automatically."))
    }
    private func schedulePauseTimer(seconds: TimeInterval) {
        pauseTimer?.invalidate()
        pauseTimer = Timer.scheduledTimer(withTimeInterval: max(0.1, seconds), repeats: false) { [weak self] _ in
            Task { @MainActor in self?.updateTimedPause(at: .distantFuture) }
        }
    }
    func setCardView(_ value: Bool) { cardView = value; defaults.set(value, forKey: "cardView") }
    func setRelativeTimestamps(_ value: Bool) {
        relativeTimestamps = value
        defaults.set(value, forKey: "relativeTimestamps")
    }
    func setDarkMode(_ value: Bool) { setAppearanceMode(value ? .midnight : .light) }
    func setAppearanceMode(_ mode: AppearanceMode) {
        appearanceMode = mode
        darkMode = mode != .light
        defaults.set(mode.rawValue, forKey: "appearanceMode")
        defaults.set(darkMode, forKey: "darkMode")
    }
    func setTransparentUI(_ value: Bool) {
        transparentUI = value
        defaults.set(value, forKey: "transparentUI")
    }
    func setNormalDays(_ value: Int) {
        normalDays = value; defaults.set(value, forKey: "normalDays")
        if database != nil { try? purge(); refresh() }
        else { Task { await purgeAsync(); await refreshHistory(reset: true) } }
    }
    func setSensitiveSeconds(_ value: Int) {
        sensitiveSeconds = value; defaults.set(value, forKey: "sensitiveSeconds")
        if database != nil { try? purge(); refresh() }
        else { Task { await purgeAsync(); await refreshHistory(reset: true) } }
    }
    func setStoreSensitive(_ value: Bool) {
        storeSensitive = value
        defaults.set(value, forKey: "storeSensitive")
        showStatus(value ? L10n.text("Sensitive entries will use the selected short retention period.")
                         : L10n.text("Sensitive clipboard content will no longer be stored."))
    }
    func setDetectQRCodes(_ value: Bool) {
        detectQRCodes = value
        defaults.set(value, forKey: "detectQRCodes")
    }
    func setRecognizeImageText(_ value: Bool) {
        recognizeImageText = value
        defaults.set(value, forKey: "recognizeImageText")
    }
    func setLANSharingEnabled(_ value: Bool) {
        lanSharingEnabled = value
        defaults.set(value, forKey: "lanSharingEnabled")
        if value && storageReady && systemIntegrationsEnabled { lanSharing.start() }
        else { lanSharing.stop() }
    }

    func sendToNearbyMac(_ item: ClipSummary, peer: LANSharePeer) {
        Task {
            guard let payload = await loadPayload(for: item.id) else {
                showStatus(L10n.text("The entry is no longer available or has expired."))
                return
            }
            do {
                try await lanSharing.send(payload, sensitive: item.isSensitive, to: peer)
            } catch {
                showStatus(error.localizedDescription)
            }
        }
    }

    func respondToLANPairing(_ prompt: LANPairingPrompt, accepted: Bool) {
        lanSharing.respond(to: prompt, accepted: accepted)
    }

    private func storeReceivedLANClip(_ clip: LANReceivedClip) async -> Bool {
        guard clip.payload.kind != .files else {
            showStatus(LANShareError.unsupportedFiles.localizedDescription)
            return false
        }
        if clip.sensitive && !storeSensitive {
            showStatus(L10n.text("Sensitive clipboard content from %@ was not stored.", clip.peerName))
            return false
        }
        do {
            let sourceName = L10n.text("Shared from %@", clip.peerName)
            if let database {
                try database.capture(clip.payload, sourceName: sourceName, sourceBundleID: nil,
                                     sensitive: clip.sensitive, at: now())
                if storageLimitBytes > 0 { _ = try database.enforceQuota(bytes: storageLimitBytes) }
                refresh()
            } else if let historyStore {
                _ = try await historyStore.capture(
                    clip.payload, sourceName: sourceName, sourceBundleID: nil,
                    sensitive: clip.sensitive, at: now(),
                    quotaBytes: storageLimitBytes == 0 ? nil : storageLimitBytes
                )
                await refreshHistory(reset: true)
                storageStatistics = try await historyStore.statistics()
            } else {
                return false
            }
            showStatus(L10n.text("Received securely from %@.", clip.peerName))
            return true
        } catch {
            showStatus(L10n.text("Could not store entry from %@: %@", clip.peerName, error.localizedDescription))
            return false
        }
    }
    func setStorageLimitBytes(_ value: Int64) {
        storageLimitBytes = max(0, value)
        defaults.set(storageLimitBytes, forKey: "storageLimitBytes")
        if let database {
            do {
                if storageLimitBytes > 0 { _ = try database.enforceQuota(bytes: storageLimitBytes) }
                refresh()
            } catch { showStatus(error.localizedDescription) }
        } else {
            Task {
                guard let historyStore else { return }
                do {
                    if storageLimitBytes > 0 {
                        let result = try await historyStore.enforceQuota(bytes: storageLimitBytes)
                        if result.blockedByPinnedItems {
                            showStatus(L10n.text("Pinned entries exceed the selected limit. They were kept."))
                        } else if result.removedCount > 0 {
                            showStatus(L10n.text("Removed %@ old entries to meet the storage limit.", String(result.removedCount)))
                        }
                    }
                    await refreshHistory(reset: true)
                } catch { showStatus(error.localizedDescription) }
            }
        }
    }

    func select(_ id: UUID?) { selectedID = id }
    func togglePreview() {
        if previewedID != nil { previewedID = nil; return }
        let resolved = HistoryNavigation.selected(in: itemIDs, explicit: selectedID, search: search)
        previewedID = resolved
        if selectedID == nil { selectedID = resolved }
    }
    func closePreview() { previewedID = nil }
    func focusSearch() { focusSearchRequest &+= 1 }
    func moveSelection(_ offset: Int) {
        selectedID = HistoryNavigation.moved(in: itemIDs, explicit: selectedID,
                                             search: search, offset: offset)
    }
    var selectedItem: ClipSummary? {
        guard let id = HistoryNavigation.selected(in: itemIDs, explicit: selectedID, search: search) else {
            return nil
        }
        return item(for: id)
    }
    func setAutoPaste(_ value: Bool) {
        autoPaste = value; defaults.set(value, forKey: "autoPaste")
        if value && systemIntegrationsEnabled && !AXIsProcessTrusted() {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
    }
    func setExcluded(_ bundle: String, excluded: Bool) {
        let trimmed = bundle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if excluded { excludedBundles.insert(trimmed) } else { excludedBundles.remove(trimmed) }
        defaults.set(Array(excludedBundles).sorted(), forKey: "excludedBundles")
    }
    func setAutoStart(_ enabled: Bool) {
        guard systemIntegrationsEnabled else { showStatus(L10n.text("Launch at login is disabled in test mode.")); return }
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            showStatus(enabled ? L10n.text("Launch at login enabled.") : L10n.text("Launch at login disabled."))
        } catch { showStatus(L10n.text("Autostart: %@", error.localizedDescription)) }
    }
    var autoStartEnabled: Bool { SMAppService.mainApp.status == .enabled }

    func checkPermissions() {
        if accessibilityPermissionGranted {
            showStatus(L10n.text("Permissions are ready. SmartClip can paste into the previous app."))
        } else {
            showStatus(L10n.text("Accessibility permission is needed for automatic paste."),
                       recovery: .openAccessibilitySettings)
        }
    }

    func showStatus(_ message: String, recovery: RecoveryAction? = nil) {
        statusMessage = message
        recoveryAction = recovery
    }

    func performRecovery() {
        guard let action = recoveryAction else { return }
        performRecoveryAction(action)
    }

    func performRecoveryAction(_ action: RecoveryAction) {
        switch action {
        case .retryStorage:
            Task { await start() }
        case .openClipboardSettings:
            openSystemSettings("Privacy_Pasteboard")
        case .openAccessibilitySettings:
            openSystemSettings("Privacy_Accessibility")
        case .openSmartClipSettings:
            onOpenSettings?()
        }
    }

    private func openSystemSettings(_ pane: String) {
        guard systemIntegrationsEnabled,
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else {
            showStatus(L10n.text("System Settings are disabled in test mode."))
            return
        }
        NSWorkspace.shared.open(url)
    }
}
