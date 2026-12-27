import AppKit
import AVFoundation
import Combine
import ServiceManagement
import ApplicationServices

@MainActor final class SettingsModel: ObservableObject {
    enum Preparation: Equatable {
        case checking, installing(Double), ready, failed(String)
    }

    private let defaults: UserDefaults
    @Published private(set) var microphone: AVAuthorizationStatus = .notDetermined
    @Published private(set) var requestingAccess = false
    @Published private(set) var accessibilityAllowed = false
    @Published private(set) var preparation: Preparation = .checking
    @Published private(set) var language: Language
    @Published var hold: HoldDuration {
        didSet { defaults.set(hold.rawValue, forKey: "holdDuration") }
    }
    @Published private(set) var loginStatus: SMAppService.Status = .notRegistered
    @Published var loginFailure: String?
    @Published var busy = false
    @Published var paused = false
    @Published private(set) var protectionRequested: Bool
    @Published private(set) var protectionActive = false
    private(set) var engine: SpeechEngine?
    private var setup: Task<Void, Never>?
    private var progressMonitor: Task<Void, Never>?
    private var generation = UUID()

    var onChange: () -> Void = {}
    var done: () -> Void = {}
    var preview: () -> Void = {}
    var resume: () -> Void = {}
    var configureMouse: (Bool) -> Bool = { _ in false }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        protectionRequested = defaults.bool(forKey: "middleClickProtection")
        language = Language(rawValue: defaults.string(forKey: "language") ?? "") ?? .mandarin
        hold = HoldDuration(rawValue: defaults.integer(forKey: "holdDuration")) ?? .normal
    }

    var isReady: Bool { microphone == .authorized && engine != nil }
    var loginEnabled: Bool { loginStatus == .enabled || loginStatus == .requiresApproval }

    func refresh() {
        microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        accessibilityAllowed = AXIsProcessTrusted()
        loginStatus = SMAppService.mainApp.status
        onChange()
    }

    func reconnectMouse() {
        guard !busy, !paused else { return }
        protectionActive = configureMouse(protectionRequested)
    }

    func setProtection(_ requested: Bool) {
        guard !busy else { return }
        protectionRequested = requested
        defaults.set(requested, forKey: "middleClickProtection")
        reconnectMouse()
        if requested && !protectionActive { requestAccessibility() }
    }

    func requestAccessibility() {
        let key = "AXTrustedCheckOptionPrompt"  // kAXTrustedCheckOptionPrompt is a mutable C global.
        accessibilityAllowed = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        if !accessibilityAllowed { showAccessibility() }
    }

    func showAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func askForMicrophone() {
        guard !requestingAccess else { return }
        if microphone == .denied || microphone == .restricted {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        guard microphone == .notDetermined else { return }
        requestingAccess = true
        Task { [weak self] in
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            self?.requestingAccess = false
            self?.refresh()
        }
    }

    func choose(_ value: Language) {
        guard value != language, !busy else { return }
        language = value
        defaults.set(value.rawValue, forKey: "language")
        prepare()
    }

    func prepare() {
        setup?.cancel()
        progressMonitor?.cancel()
        let id = UUID()
        generation = id
        engine = nil
        preparation = .checking
        onChange()
        setup = Task { [weak self, language] in
            do {
                let result = try await SpeechEngine.prepare(language) { progress in
                    guard let self, self.generation == id else { return }
                    self.watch(progress, id: id)
                }
                guard let self, self.generation == id else { return }
                self.engine = result
                self.preparation = .ready
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.generation == id else { return }
                self.preparation = .failed((error as? DictationFailure ?? .assets).localizedDescription)
            }
            self?.progressMonitor?.cancel()
            self?.onChange()
        }
    }

    private func watch(_ progress: Progress, id: UUID) {
        preparation = .installing(0)
        onChange()
        progressMonitor = Task { [weak self] in
            while !Task.isCancelled, let self, self.generation == id {
                self.preparation = .installing(max(0, min(1, progress.fractionCompleted)))
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
        }
    }

    func setLogin(_ enable: Bool) {
        guard enable != loginEnabled else { return }
        do {
            if enable { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            loginFailure = "请把随声移到“应用程序”后重新打开，再试一次。\n\(error.localizedDescription)"
        }
        refresh()
    }

    func showLoginItems() { SMAppService.openSystemSettingsLoginItems() }

    #if TESTING
    func usePreviewState(_ auth: AVAuthorizationStatus, stage: Preparation, accessibility: Bool = false) {
        microphone = auth
        preparation = stage
        accessibilityAllowed = accessibility
    }
    #endif
}
