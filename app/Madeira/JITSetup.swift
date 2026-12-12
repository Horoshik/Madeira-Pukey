// SPDX-License-Identifier: GPL-3.0-or-later
// Madeira Converter Exception: see LICENSE-EXCEPTION.md

import Foundation
import dnssd
import Security
import SwiftUI
import UniformTypeIdentifiers

/// Look up the phone's own RemotePairing SRV record from the foreground
/// process. LiveProcess and other extensions may have different visibility.
/// LocalOnly excludes other Bonjour devices, and we only use the port.
@MainActor
final class PhonePairingPort {
    static let shared = PhonePairingPort()
    private var browser: DNSServiceRef?
    private var resolver: DNSServiceRef?
    private var pending: [(UInt16?) -> Void] = []
    private var deadline: DispatchWorkItem?

    func find(_ reply: @escaping (UInt16?) -> Void) {
        pending.append(reply)
        guard pending.count == 1 else { return }
        var ref: DNSServiceRef?
        let result = DNSServiceBrowse(
            &ref, 0, UInt32.max, "_remotepairing._tcp", "local.",
            { ref, flags, _, error, name, type, domain, _ in
                MainActor.assumeIsolated {
                    let owner = PhonePairingPort.shared
                    guard owner.browser == ref else { return }
                    guard error == 0 else { owner.finish(nil); return }
                    guard flags & UInt32(kDNSServiceFlagsAdd) != 0,
                          let name, let type, let domain else { return }
                    owner.resolve(name: name, type: type, domain: domain)
                }
            }, nil)
        guard result == 0, let ref else { finish(nil); return }
        browser = ref
        guard DNSServiceSetDispatchQueue(ref, .main) == 0 else { finish(nil); return }
        let timeout = DispatchWorkItem { [weak self] in self?.finish(nil) }
        deadline = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: timeout)
    }

    private func resolve(name: UnsafePointer<CChar>, type: UnsafePointer<CChar>, domain: UnsafePointer<CChar>) {
        guard resolver == nil else { return }
        var ref: DNSServiceRef?
        let result = DNSServiceResolve(
            &ref, 0, UInt32.max, name, type, domain,
            { ref, _, _, error, _, _, port, _, _, _ in
                MainActor.assumeIsolated {
                    let owner = PhonePairingPort.shared
                    guard owner.resolver == ref else { return }
                    owner.finish(error == 0 && port != 0 ? UInt16(bigEndian: port) : nil)
                }
            }, nil)
        guard result == 0, let ref else { finish(nil); return }
        resolver = ref
        if DNSServiceSetDispatchQueue(ref, .main) != 0 { finish(nil) }
    }

    private func finish(_ result: UInt16?) {
        deadline?.cancel()
        deadline = nil
        if let resolver { DNSServiceRefDeallocate(resolver) }
        if let browser { DNSServiceRefDeallocate(browser) }
        resolver = nil
        browser = nil
        let replies = pending
        pending.removeAll()
        for reply in replies { reply(result) }
    }
}

enum PairingPortInput {
    static let key = "PukeyRemotePairingPort"
    static func parse(_ text: String) -> UInt16? {
        guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }),
              let port = UInt16(text), port > 0 else { return nil }
        return port
    }
}

enum JITMethod: String, CaseIterable, Identifiable {
    case automatic
    case stikDebug
    case builtIn

    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .stikDebug: return "StikDebug"
        case .builtIn: return "Built-in StikJIT"
        }
    }
}

/// Where Built-in StikJIT's pairing file came from.
enum JITPairingSource: String {
    /// Made by Madeira on this device (iOS 27, OnDevicePairing).
    case onDevice
    /// Imported from a file made on a computer.
    case imported
}

/// This iPhone's remote pairing file for Built-in StikJIT. It is a credential
/// for the device itself, so it lives in the Keychain (this device only, while
/// unlocked), as the Steam sign-in token does, and never in Documents, where
/// the Files app and every Windows program in Madeira could read it. Its bytes
/// go only to the bundled helper, over XPC, for one request. A copy an earlier
/// build left at Documents/StikJIT/pairingFile.plist moves into the Keychain
/// and is deleted; an installer that already holds this device's pairing file
/// (SideInstaller) hands it over by writing it there.
enum JITPairingFileStore {
    private static let service = "MadeiraJITPairing"
    private static let account = "rppairing"
    private static let sourceKey = "madeiraJITPairingSource"

    static var isImported: Bool { (try? data()) != nil }

    /// Files stored before on-device pairing existed were all imported.
    static var source: JITPairingSource? {
        guard isImported else { return nil }
        return UserDefaults.standard.string(forKey: sourceKey).flatMap(JITPairingSource.init(rawValue:)) ?? .imported
    }

    static func data() throws -> Data {
        moveLegacyFile()
        var result: AnyObject?
        let status = SecItemCopyMatching([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ] as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, !data.isEmpty else {
            throw NSError(domain: "MadeiraJIT", code: 11,
                          userInfo: [NSLocalizedDescriptionKey: L("No pairing file is stored for this device.")])
        }
        return data
    }

    static func importFile(from source: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try store(try Data(contentsOf: source), source: .imported)
    }

    /// Validates an RPPairing plist and makes it the pairing file.
    static func store(_ data: Data, source: JITPairingSource) throws {
        guard !data.isEmpty,
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = plist as? [String: Any],
              let publicKey = dictionary["public_key"] as? Data, publicKey.count == 32,
              let privateKey = dictionary["private_key"] as? Data, privateKey.count == 32,
              let identifier = dictionary["identifier"] as? String, !identifier.isEmpty else {
            throw NSError(domain: "MadeiraJIT", code: 10,
                          userInfo: [NSLocalizedDescriptionKey:
                            L("That is not a StikDebug remote pairing file. Create one with iloader and try again.")])
        }
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(item as CFDictionary)
        var add = item
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: "MadeiraJIT", code: 12,
                          userInfo: [NSLocalizedDescriptionKey:
                            "The pairing file could not be saved in the Keychain (\(status)). Unlock this device and try again."])
        }
        UserDefaults.standard.set(source.rawValue, forKey: sourceKey)
    }

    /// Documents/StikJIT/pairingFile.plist, where builds before the Keychain kept it,
    /// and where an installer leaves one for Madeira to take in.
    private static var legacyFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StikJIT", isDirectory: true)
    }

    private static func moveLegacyFile() {
        let manager = FileManager.default
        let file = legacyFolder.appendingPathComponent("pairingFile.plist")
        guard manager.fileExists(atPath: file.path), let data = try? Data(contentsOf: file) else { return }
        let kept = UserDefaults.standard.string(forKey: sourceKey).flatMap(JITPairingSource.init(rawValue:)) ?? .imported
        // Deleted only once the Keychain holds it (a locked device keeps it for later).
        if (try? store(data, source: kept)) != nil {
            try? manager.removeItem(at: file)
            if (try? manager.contentsOfDirectory(atPath: legacyFolder.path))?.isEmpty == true {
                try? manager.removeItem(at: legacyFolder)
            }
            LogStore.shared.log("[jit] pairing file moved from Documents into the Keychain")
        }
    }
}

@MainActor
final class JITCoordinator: ObservableObject {
    static let shared = JITCoordinator()

    enum CoordinatorError: LocalizedError {
        case setupRequired(String)
        case pairingMissing
        case scriptMissing

        var errorDescription: String? {
            switch self {
            case .setupRequired(let message): return message
            case .pairingMissing: return L("Pair this device or import its pairing file first.")
            case .scriptMissing: return L("Madeira's JIT script is missing from this installation. Reinstall Madeira.")
            }
        }
    }

    /// Why the built-in helper could not reach this device, read from its error.
    enum ConnectionProblem: Equatable {
        /// A network error for which the current route needs to be checked.
        case vpn
        /// The device closed the connection, usually because it no longer accepts this
        /// pairing (every new pairing replaces the last).
        case pairing

        init?(helperMessage: String) {
            let text = helperMessage.lowercased()
            let has = { (needles: [String]) in needles.contains(where: text.contains) }
            if has(["connectionreset", "connection reset", "device refused connection"]) {
                self = .pairing
            } else if has(["connectionrefused", "connection refused", "timedout", "timed out",
                           "networkunreachable", "network unreachable", "hostunreachable", "host unreachable", "no route"]) {
                self = .vpn
            } else {
                return nil
            }
        }

        var message: String {
            switch self {
            case .vpn:
                return "Служба iPhone не відповіла через LocalDevVPN. Перевір Wi-Fi та доступ до локальної мережі."
            case .pairing:
                return "iPhone закрив з’єднання. Якщо це повторюється, створи нове сполучення через Pair in Madeira."
            }
        }

        /// The optional shortcut probes lockdownd. StikJIT talks to a different
        /// service, so a previous probe cannot diagnose its current failure.
        static func report(_ reason: String, hasVPNRoute: Bool) -> (problem: Self?, text: String) {
            guard let problem = Self(helperMessage: reason) else { return (nil, reason) }
            if problem == .vpn && hasVPNRoute {
                return (nil, "Маршрут LocalDevVPN є. StikJIT повідомив про помилку.\n\(reason)")
            }
            return (problem, problem.message + "\n" + reason)
        }
    }

    @Published var method: JITMethod {
        didSet { UserDefaults.standard.set(method.rawValue, forKey: "madeiraJITMethod") }
    }
    @Published private(set) var connectionProblem: ConnectionProblem?
    @Published var showSetup = false
    @Published private(set) var busy = false
    @Published private(set) var status: String?
    @Published private(set) var error: String?
    @Published private(set) var txmPresent: Bool?
    @Published private(set) var pairingImported = JITPairingFileStore.isImported
    @Published private(set) var pairingSource = JITPairingFileStore.source
    @Published private(set) var portNote: String?
    @Published var portInput = UserDefaults.standard.string(forKey: PairingPortInput.key) ?? "" {
        didSet {
            portNote = nil
            if portInput.isEmpty { UserDefaults.standard.removeObject(forKey: PairingPortInput.key) }
            else if let port = PairingPortInput.parse(portInput) {
                UserDefaults.standard.set(String(port), forKey: PairingPortInput.key)
            }
        }
    }
    var invalidPort: Bool { !portInput.isEmpty && PairingPortInput.parse(portInput) == nil }

    private init() {
        method = UserDefaults.standard.string(forKey: "madeiraJITMethod")
            .flatMap(JITMethod.init(rawValue:)) ?? .automatic
    }

    var resolvedMethod: JITMethod {
        guard method == .automatic else { return method }
        if LiveContainerJIT.current.isGuest { return .builtIn }
        return StikJITHelper.isAvailable ? .stikDebug : .builtIn
    }

    var automaticDescription: String {
        if LiveContainerJIT.current.isGuest {
            return "Madeira використовує JIT, підключений під час запуску LiveContainer. Якщо його немає, застосунок звертається до вбудованого розширення."
        }
        return StikJITHelper.isAvailable
            ? L("StikDebug is installed, so Madeira will open it directly.")
            : L("StikDebug was not detected, so Madeira will use its built-in helper.")
    }

    func refreshPairingStatus() {
        pairingImported = JITPairingFileStore.isImported
        pairingSource = JITPairingFileStore.source
    }

    func enable(completion: @escaping (Result<Void, Error>) -> Void) {
        guard SigningStatus.current.debuggable else {
            completion(.failure(NSError(
                domain: "MadeiraJIT", code: 11,
                userInfo: [NSLocalizedDescriptionKey: SigningStatus.notDebuggableMessage])))
            return
        }
        if StikJITHelper.ready {
            completion(.success(()))
            return
        }
        error = nil
        status = nil
        connectionProblem = nil
        if LiveContainerJIT.current.isGuest, resolvedMethod == .builtIn,
           let reason = MadeiraBuiltInJIT.unavailableReason {
            error = reason
            showSetup = true
            completion(.failure(CoordinatorError.setupRequired(reason)))
            return
        }
        ensureLoopback(then: { [weak self] restoreOnFailure in
            self?.enableResolved { result in
                // Nothing will hold the network open now: put back what the shortcut changed.
                if restoreOnFailure, case .failure = result {
                    JITNetworkShortcut.shared.restoreIfNeeded {}
                }
                completion(result)
            }
        }, stopped: { [weak self] message in
            // The shortcut itself failed: say so (no connect action, which would only run
            // it again), skip a JIT attempt that cannot reach the device, and put back
            // whatever it changed before it stopped.
            self?.status = nil
            self?.error = message
            JITNetworkShortcut.shared.restoreIfNeeded {}
            completion(.failure(NSError(domain: "MadeiraJIT", code: 14,
                                        userInfo: [NSLocalizedDescriptionKey: message])))
        })
    }

    /// LocalDevVPN's loopback first (milliseconds when it already works). When it does
    /// not answer and the Madeira JIT shortcut is on, the shortcut turns Cellular Data
    /// off without Wi-Fi and connects LocalDevVPN, and the loopback is checked again
    /// while the VPN settles. Either way JIT is then attempted, so a failure still gets
    /// the usual explanation. `proceed`'s argument: the shortcut ran.
    private func ensureLoopback(then proceed: @escaping (Bool) -> Void, stopped: @escaping (String) -> Void) {
        let vpnWasUp = LoopbackProbe.vpnInterfaceUp
        LoopbackProbe.check { [weak self] probe in
            LogStore.shared.log(String(format: "[jit-loopback] %@ in %.0f ms (vpn-interface=%d, %@)",
                                       probe.reachable ? "reachable" : "unreachable", probe.milliseconds,
                                       vpnWasUp ? 1 : 0, probe.detail))
            guard let self, !probe.reachable, JITNetworkShortcut.shared.enabled else { proceed(false); return }
            status = "Running the \(JITNetworkShortcut.name) shortcut…"
            JITNetworkShortcut.shared.start { [weak self] outcome in
                if case .failed(let why) = outcome {
                    stopped("Your \(JITNetworkShortcut.name) shortcut stopped: \(why) Check its steps in Shortcuts, then try again.")
                    return
                }
                // LocalDevVPN's Connect returns before its tunnel routes (about 5 s
                // on the 18 Pro): go on the moment lockdownd answers.
                self?.status = L("Waiting for LocalDevVPN…")
                let waitStart = CFAbsoluteTimeGetCurrent()
                LoopbackProbe.waitUntilReachable(within: 15) { probe in
                    LogStore.shared.log(String(format: "[jit-loopback] after the shortcut: %@ after %.1f s (vpn-interface=%d, %@)",
                                               probe.reachable ? "reachable" : "unreachable",
                                               CFAbsoluteTimeGetCurrent() - waitStart,
                                               LoopbackProbe.vpnInterfaceUp ? 1 : 0, probe.detail))
                    proceed(true)
                }
            }
        }
    }

    /// JIT setup's connect action with the Madeira JIT shortcut on: the shortcut connects
    /// LocalDevVPN (turning Cellular Data off without Wi-Fi); then the loopback is checked.
    func connectWithShortcut() {
        busy = true
        error = nil
        status = "Running the \(JITNetworkShortcut.name) shortcut…"
        JITNetworkShortcut.shared.start { [weak self] outcome in
            if case .failed(let why) = outcome {
                self?.busy = false
                self?.status = nil
                self?.error = "The \(JITNetworkShortcut.name) shortcut did not run: \(why)."
                return
            }
            LoopbackProbe.waitUntilReachable(within: 15) { [weak self] probe in
                self?.busy = false
                if probe.reachable {
                    self?.connectionProblem = nil
                    self?.status = L("LocalDevVPN reaches this device.")
                } else {
                    self?.status = nil
                    self?.error = ConnectionProblem.vpn.message
                }
            }
        }
    }

    private func enableResolved(_ completion: @escaping (Result<Void, Error>) -> Void) {
        switch resolvedMethod {
        case .automatic:
            assertionFailure("Automatic must resolve to a concrete JIT method")
        case .stikDebug:
            guard StikJITHelper.isAvailable else {
                let message = L("StikDebug is not installed. Install it or choose Built-in StikJIT.")
                error = message
                showSetup = true
                completion(.failure(CoordinatorError.setupRequired(message)))
                return
            }
            busy = true
            status = L("Waiting for StikDebug…")
            StikJITHelper.enableJIT { [weak self] result in
                Task { @MainActor in
                    self?.busy = false
                    self?.status = (try? result.get()).map { _ in L("StikDebug is attached.") }
                    if case .failure(let failure) = result { self?.error = failure.localizedDescription }
                    completion(result)
                }
            }
        case .builtIn:
            guard JITPairingFileStore.isImported else {
                let message = L("Pair this device or import its pairing file to finish Built-in StikJIT setup.")
                error = message
                showSetup = true
                completion(.failure(CoordinatorError.setupRequired(message)))
                return
            }
            enableBuiltIn(completion: completion)
        }
    }

    func importPairingFile(_ source: URL) {
        do {
            try JITPairingFileStore.importFile(from: source)
            OnDevicePairing.shared.cancel()
            refreshPairingStatus()
            status = L("Pairing file imported.")
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// OnDevicePairing finished: its file becomes the pairing file and Built-in StikJIT the method.
    func storeOnDevicePairing(_ data: Data) throws {
        try JITPairingFileStore.store(data, source: .onDevice)
        refreshPairingStatus()
        method = .builtIn
        status = L("Paired in Madeira.")
        error = nil
    }

    private func sendBuiltIn(_ request: MadeiraJITRequest, started: @escaping () -> Void = {},
                             completion: @escaping (Result<MadeiraJITRequest.Response, Error>) -> Void) {
        let action = status
        func send(_ port: UInt16?, _ note: String) {
            var configured = request
            configured.pairingPort = port
            portNote = note
            status = action
            LogStore.shared.log("[jit-port] \(note)")
            MadeiraBuiltInJIT.send(configured, started: started, completion: completion)
        }
        if invalidPort {
            completion(.failure(CoordinatorError.setupRequired("Вкажи порт від 1 до 65535 або очисти поле для автопошуку.")))
        } else if let port = PairingPortInput.parse(portInput) {
            send(port, "Вручну · \(port)")
        } else {
            portNote = nil
            status = "Шукаю порт сполучення на iPhone…"
            PhonePairingPort.shared.find { port in
                if let port { send(port, "Bonjour · \(port)") }
                else { send(nil, "Порт шукає StikJIT") }
            }
        }
    }

    func prepareBuiltIn() {
        connectionProblem = nil
        guard SigningStatus.current.debuggable else {
            error = SigningStatus.notDebuggableMessage
            return
        }
        guard MadeiraBuiltInJIT.isAvailable else {
            error = MadeiraBuiltInJIT.unavailableReason
            return
        }
        guard let pairing = try? JITPairingFileStore.data() else {
            error = CoordinatorError.pairingMissing.localizedDescription
            return
        }
        busy = true
        error = nil
        status = L("Checking LocalDevVPN and the Developer Disk Image…")
        sendBuiltIn(.prepare(pairingData: pairing)) { [weak self] result in
            guard let self else { return }
            busy = false
            switch result {
            case .success(let response):
                LogStore.shared.log("[jit-built-in] check: \(response.message)",
                                    level: response.success ? .success : .error)
                txmPresent = response.txmPresent
                status = response.success ? response.message : nil
                error = response.success ? nil : helperFailure(response.message)
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
    }

    func enableBuiltIn(completion: @escaping (Result<Void, Error>) -> Void = { _ in }) {
        connectionProblem = nil
        if StikJITHelper.ready {
            status = "JIT уже активний. Натисни Done."
            error = nil
            completion(.success(()))
            return
        }
        guard SigningStatus.current.debuggable else {
            let message = SigningStatus.notDebuggableMessage
            error = message
            completion(.failure(CoordinatorError.setupRequired(message)))
            return
        }
        guard MadeiraBuiltInJIT.isAvailable else {
            let failure = NSError(
                domain: "MadeiraJIT", code: 12,
                userInfo: [NSLocalizedDescriptionKey:
                    MadeiraBuiltInJIT.unavailableReason ?? L("Built-in JIT is unavailable.")])
            error = failure.localizedDescription
            completion(.failure(failure))
            return
        }
        guard let pairing = try? JITPairingFileStore.data() else {
            error = CoordinatorError.pairingMissing.localizedDescription
            completion(.failure(CoordinatorError.pairingMissing))
            return
        }
        guard let script = StikJITHelper.scriptData else {
            error = CoordinatorError.scriptMissing.localizedDescription
            completion(.failure(CoordinatorError.scriptMissing))
            return
        }

        busy = true
        error = nil
        status = L("Starting Madeira's JIT helper…")
        var readinessTimer: Timer?
        var readinessFinished = false
        sendBuiltIn(
            .enable(targetPID: getpid(), pairingData: pairing,
                    scriptBase64: script.base64EncodedString()),
            started: { [weak self] in
                self?.status = L("Waiting for Madeira's JIT helper to attach…")
                readinessTimer = StikJITHelper.waitForDebugger { [weak self] result in
                    guard !readinessFinished else { return }
                    readinessFinished = true
                    self?.busy = false
                    switch result {
                    case .success:
                        self?.status = L("Built-in JIT is attached.")
                        self?.error = nil
                    case .failure(let failure):
                        self?.error = failure.localizedDescription
                    }
                    completion(result)
                }
            },
            completion: { [weak self] result in
                switch result {
                case .success(let response):
                    self?.txmPresent = response.txmPresent
                    LogStore.shared.log("[jit-built-in] \(response.message)",
                                        level: response.success ? .success : .error)
                    if !response.success && !readinessFinished, let self {
                        readinessFinished = true
                        readinessTimer?.invalidate()
                        busy = false
                        let message = helperFailure(response.message)
                        error = message
                        completion(.failure(NSError(
                            domain: "MadeiraJIT", code: 13,
                            userInfo: [NSLocalizedDescriptionKey: message])))
                    }
                case .failure(let failure):
                    if !readinessFinished {
                        readinessFinished = true
                        readinessTimer?.invalidate()
                        self?.busy = false
                        self?.error = failure.localizedDescription
                        completion(.failure(failure))
                    }
                }
            })
    }

    private func helperFailure(_ message: String) -> String {
        let report = ConnectionProblem.report(message, hasVPNRoute: LoopbackProbe.vpnInterfaceUp)
        connectionProblem = report.problem
        return report.text
    }

    func resetDDI() {
        busy = true
        error = nil
        status = L("Resetting the Developer Disk Image cache…")
        MadeiraBuiltInJIT.send(.resetDDI) { [weak self] result in
            self?.busy = false
            switch result {
            case .success(let response):
                self?.status = response.success ? response.message : nil
                self?.error = response.success ? nil : response.message
            case .failure(let failure):
                self?.error = failure.localizedDescription
            }
        }
    }
}

/// LocalDevVPN, which built-in JIT and StikDebug reach the device through: open it to
/// connect when it is installed, otherwise its App Store page.
enum LocalDevVPN {
    static let appStore = URL(string: "https://apps.apple.com/us/app/localdevvpn/id6755608044")!
    /// `enable` connects the VPN; `scheme` has LocalDevVPN return to Madeira a second later.
    static let connect = URL(string: "localdevvpn://enable?scheme=madeira")!

    static var isInstalled: Bool { UIApplication.shared.canOpenURL(URL(string: "localdevvpn://")!) }
    static var actionTitle: String { isInstalled ? L("Connect LocalDevVPN") : L("Get LocalDevVPN") }

    static func open() {
        let installed = isInstalled
        LogStore.shared.log("[jit] LocalDevVPN \(installed ? "connect" : "app-store")")
        UIApplication.shared.open(installed ? connect : appStore)
    }
}

/// The fix a JIT connection problem offers: pair again (rejected pairing) and LocalDevVPN.
/// With the Madeira JIT shortcut on, LocalDevVPN is connected by the shortcut, never by
/// its link: `retry` enables JIT again (which runs the shortcut when the loopback does not
/// answer); without it the shortcut runs on its own.
@MainActor func jitConnectionActions(_ problem: JITCoordinator.ConnectionProblem,
                                     retry: (() -> Void)? = nil,
                                     then dismiss: @escaping () -> Void = {}) -> some View {
    Group {
        if problem == .pairing {
            Button(OnDevicePairing.isSupported ? L("Pair Again") : L("Open JIT Setup")) {
                dismiss()
                if OnDevicePairing.isSupported { OnDevicePairing.shared.start() }
                JITCoordinator.shared.showSetup = true
            }
        }
        if JITNetworkShortcut.shared.enabled {
            Button("Connect with \(JITNetworkShortcut.name)") {
                dismiss()
                if let retry { retry() } else { JITCoordinator.shared.connectWithShortcut() }
            }
        } else if !LoopbackProbe.vpnInterfaceUp {
            Button(LocalDevVPN.actionTitle) { dismiss(); LocalDevVPN.open() }
        }
    }
}

struct JITSettingsSection: View {
    @ObservedObject private var coordinator = JITCoordinator.shared
    @ObservedObject private var onboarding = OnboardingModel.shared
    @ObservedObject private var shortcut = JITNetworkShortcut.shared

    var body: some View {
        Section {
            Picker("JIT method", selection: $coordinator.method) {
                ForEach(JITMethod.allCases) { method in
                    Text(method.title).tag(method)
                }
            }
            Button {
                coordinator.showSetup = true
            } label: {
                Label("JIT setup", systemImage: "bolt.badge.clock")
            }
            if onboarding.available {
                Button {
                    onboarding.rerun()
                } label: {
                    Label("Run setup again", systemImage: "wand.and.stars")
                }
            }
            if coordinator.method == .automatic {
                Text(coordinator.automaticDescription)
                    .font(.caption).foregroundStyle(.secondary)
            }
            if JITShortcutFile.supported, let url = JITShortcutFile.url {
                Button {
                    LogStore.shared.log("[jit-shortcut] add: iCloud link")
                    UIApplication.shared.open(JITShortcutFile.iCloudLink)
                } label: {
                    Label("Add the \(JITNetworkShortcut.name) shortcut", systemImage: "plus.square.on.square")
                }
                ShareLink(item: url) {
                    Label("No internet connection? Add local copy", systemImage: "square.and.arrow.up")
                }
            }
            Toggle("\(JITNetworkShortcut.name) shortcut", isOn: $shortcut.enabled)
        } header: {
            Text("JIT")
        } footer: {
            Text("When LocalDevVPN can't reach this device, Enable JIT runs your \(JITNetworkShortcut.name) shortcut: it turns Cellular Data off when there's no Wi-Fi and connects LocalDevVPN, then puts both back once the game has started. Each run opens Shortcuts for a moment.")
        }
    }
}

struct JITSetupView: View {
    @ObservedObject private var coordinator = JITCoordinator.shared
    @ObservedObject private var pairing = OnDevicePairing.shared
    @State private var importing = false
    @State private var hasVPNRoute = LoopbackProbe.vpnInterfaceUp
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    private let container = LiveContainerJIT.current
    @FocusState private var editingPort: Bool

    private var builtInActions: some View {
        Section {
            LabeledContent("Маршрут LocalDevVPN", value: hasVPNRoute ? "Є" : "Не виявлено")
            HStack {
                Text("Порт сполучення")
                Spacer()
                TextField("Авто", text: $coordinator.portInput)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .focused($editingPort)
                    .frame(width: 88)
                    .accessibilityLabel("Порт сполучення")
                if !coordinator.portInput.isEmpty {
                    Button("Авто") { coordinator.portInput = ""; editingPort = false }
                        .buttonStyle(.borderless)
                }
            }.disabled(coordinator.busy)
            if coordinator.invalidPort {
                Text("Введи номер від 1 до 65535 або натисни «Авто».").foregroundStyle(.red)
            } else if let note = coordinator.portNote {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            Button("Check setup") { editingPort = false; coordinator.prepareBuiltIn() }
                .disabled(coordinator.busy || !coordinator.pairingImported || coordinator.invalidPort)
            Button("Enable JIT") { editingPort = false; coordinator.enableBuiltIn() }
                .disabled(coordinator.busy || !coordinator.pairingImported || coordinator.invalidPort)
        } footer: {
            if !coordinator.pairingImported {
                Text("Спочатку вибери Pair in Madeira або імпортуй файл сполучення нижче.")
            } else {
                Text("Залиш поле порожнім для автопошуку або введи порт RemotePairing цього iPhone. Після перезапуску iPhone порт може змінитися.")
            }
        }
    }

    @ViewBuilder private var containerSection: some View {
        Section("LiveContainer") {
            LabeledContent("Helper Process Support", value: container.helperSupport.map { $0 ? "Увімкнено" : "Вимкнено" } ?? "Невідомо")
            if StikJITHelper.ready {
                Label("JIT активний. Натисни Done.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if let reason = MadeiraBuiltInJIT.unavailableReason {
                Text(reason)
            } else {
                Text("Для вбудованого JIT залиш Helper Process Support увімкненим. Дозволь LiveContainer доступ до локальної мережі.")
            }
            DisclosureGroup("Зовнішній JIT через StikDebug") {
                Text(LiveContainerJIT.externalHint)
                if let url = Bundle.main.url(forResource: "madeira-jit", withExtension: "js") {
                    ShareLink(item: url) { Label("Зберегти madeira-jit.js", systemImage: "square.and.arrow.up") }
                }
            }
        }
    }

    private var pairingLabel: String {
        switch coordinator.pairingSource {
        case .onDevice: return L("Paired in Madeira")
        case .imported: return L("File imported")
        case nil: return L("Not set up")
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if container.isGuest { containerSection }
                if coordinator.method != .stikDebug && (!container.isGuest || MadeiraBuiltInJIT.isAvailable) {
                    builtInActions
                }
                if coordinator.busy {
                    Section { HStack { ProgressView(); Text(coordinator.status ?? "Working…") } }
                } else if let error = coordinator.error, !container.isGuest || error != MadeiraBuiltInJIT.unavailableReason {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                            .textSelection(.enabled)
                        if let problem = coordinator.connectionProblem { jitConnectionActions(problem) }
                    }
                } else if let status = coordinator.status {
                    Section { Label(status, systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                }
                Section {
                    Picker("Method", selection: $coordinator.method) {
                        ForEach(JITMethod.allCases) { method in
                            Text(method.title).tag(method)
                        }
                    }
                    if coordinator.method == .automatic {
                        Text(coordinator.automaticDescription)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    LabeledContent("Memory+", value: EntitlementStatus.check().increasedMemory
                                   ? "Активно" : "Відсутнє в підписі")
                    LabeledContent("StikDebug",
                                   value: StikJITHelper.isAvailable ? L("Installed") : L("Not detected"))
                    LabeledContent("Built-in helper", value: MadeiraBuiltInJIT.isAvailable
                                   && MadeiraBuiltInJIT.helperIdentifier != nil ? "Available" : "Unavailable")
                } header: {
                    Text("JIT method")
                } footer: {
                    if !container.isGuest {
                        Text("Automatic uses StikDebug when it is installed. Madeira does not silently change methods after a failure.")
                    }
                }

                if coordinator.method != .stikDebug && (!container.isGuest || MadeiraBuiltInJIT.isAvailable) {
                    Section {
                        LabeledContent("Pairing", value: pairingLabel)
                        if OnDevicePairing.isSupported {
                            Button(coordinator.pairingSource == .onDevice ? L("Pair in Madeira again") : L("Pair in Madeira")) {
                                pairing.start()
                            }
                            .disabled(pairing.active)
                            OnDevicePairingPanel()
                        }
                        Button("Import pairing file") { importing = true }
                        Link("How to create a pairing file",
                             destination: URL(string: "https://github.com/StikDebug/StikDebug-Guide/blob/main/pairing_file.md")!)
                        if !hasVPNRoute {
                            Button(LocalDevVPN.actionTitle) { LocalDevVPN.open() }
                        }
                    } header: {
                        Text("Built-in StikJIT")
                    } footer: {
                        Text(OnDevicePairing.isSupported
                             ? "Pair in Madeira or import a pairing file made on a computer, connect LocalDevVPN, then check setup. The pairing file is kept in this device's Keychain."
                             : "Import this device's pairing file, connect LocalDevVPN, then check setup. The pairing file is kept in this device's Keychain. Pairing in Madeira needs iOS 27 or later.")
                    }

                    Section {
                        Button("Reset Developer Disk Image", role: .destructive) {
                            coordinator.resetDDI()
                        }.disabled(coordinator.busy)
                    }
                } else if coordinator.method == .stikDebug {
                    Section {
                        if StikJITHelper.isAvailable {
                            Button("Enable JIT with StikDebug") { coordinator.enable() { _ in } }
                        } else {
                            Link("Install StikDebug",
                                 destination: URL(string: "https://github.com/StikDebug/StikDebug/releases/latest")!)
                        }
                    } footer: {
                        Text("StikDebug needs a pairing file and an active LocalDevVPN connection. Madeira sends its own script automatically.")
                    }
                }

                if let txm = coordinator.txmPresent {
                    Section { LabeledContent("TXM/SPTM", value: txm ? L("Present") : L("Not present")) }
                }
            }
            .navigationTitle("JIT setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { coordinator.showSetup = false; dismiss() }
                }
            }
        }
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [.propertyList, .data]) { result in
            if case .success(let url) = result {
                coordinator.importPairingFile(url)
            } else if case .failure(let failure) = result {
                LogStore.shared.log("[jit-built-in] pairing import failed: \(failure.localizedDescription)",
                                    level: .error)
            }
        }
        .onAppear { coordinator.refreshPairingStatus() }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                hasVPNRoute = LoopbackProbe.vpnInterfaceUp
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }
}
