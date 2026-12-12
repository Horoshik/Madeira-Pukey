import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum PukeyGame {
    static let appID = "4150720"
    static let project = "PUKEY_GODDESS_SHOT_TRICK"
    static let title = "PUKEY GODDESS SHOT TRICK"
    static let installPath = "Games/Pukey"
    static let launcher = project + ".exe"
    // The root bootstrap checks the host architecture and asks Wine for the
    // ARM64 redist. Its RCDATA 201/202 specify this x64 program and project.
    static let shippingName = project + "-Win64-Shipping.exe"
    static let shipping = "\(project)/Binaries/Win64/\(shippingName)"
    static let program = installPath + "/" + shipping
    static let windowsInstallPath = "C:\\" + installPath.replacingOccurrences(of: "/", with: "\\")
    private static let legacyProgram = installPath + "/" + launcher
    static let required = [launcher, shipping, "\(project)/Binaries/Win64/tbb12.dll",
                           "\(project)/Binaries/Win64/tbbmalloc.dll"] +
        ["global.ucas", "global.utoc", "\(project)-Windows.pak", "\(project)-Windows.ucas",
         "\(project)-Windows.utoc"].map { "\(project)/Content/Paks/" + $0 }

    static func valid(_ root: URL) -> Bool {
        required.allSatisfy {
            let info = try? root.appendingPathComponent($0).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            return info?.isRegularFile == true && (info?.fileSize ?? 0) > 0
        } && [launcher, shipping].allSatisfy { LibraryEntry.peMachine(root.appendingPathComponent($0)) == 0x8664 }
    }

    /// Look only in Documents or the selected folder. Files may have already
    /// expanded the ZIP into a directory with the archive's name.
    static func incoming(in folder: URL) throws -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: folder.appendingPathComponent(launcher).path) { return folder }
        let items = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                               options: [.skipsHiddenFiles])
        var folders: [URL] = []
        var archives: [URL] = []
        for item in items {
            guard let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink != true else { continue }
            if values.isDirectory == true {
                if fm.fileExists(atPath: item.appendingPathComponent(launcher).path) { folders.append(item) }
            } else if item.pathExtension.lowercased() == "zip" {
                archives.append(item)
            }
        }
        let named = archives.filter { $0.lastPathComponent.lowercased().contains("pukey") }
        let candidates = !named.isEmpty ? named : (folders.isEmpty ? archives : folders)
        guard candidates.count <= 1 else {
            throw LibraryError.message("Знайдено кілька копій. Вибери потрібний ZIP або папку вручну.")
        }
        return candidates.first
    }

    private static func unpack(_ zip: URL, to staging: URL, progress: (Int) -> Void) throws -> URL {
        guard ItchArchive.isZip(zip) else {
            throw LibraryError.message("Вибери ZIP з усією грою або папку з \(launcher).")
        }
        let entries = try ItchArchive.entries(zip, maxEntries: 40_000, maxDirectoryBytes: 16 << 20)
        let candidates = entries.filter { !$0.directory && ($0.name as NSString).lastPathComponent == launcher }
        guard candidates.count == 1, let candidate = candidates.first else {
            throw LibraryError.message("ZIP має містити одну повну теку гри з \(launcher).")
        }
        let prefix = String(candidate.name.dropLast(launcher.count))
        let names = Set(entries.filter { !$0.directory && $0.size > 0 }.map(\.name))
        guard required.allSatisfy({ names.contains(prefix + $0) }) else {
            throw LibraryError.message("У ZIP бракує Shipping EXE, DLL або контейнерів гри.")
        }
        var bytes: UInt64 = 0
        for entry in entries {
            let (next, overflow) = bytes.addingReportingOverflow(entry.size)
            guard !overflow && next <= UInt64(Int64.max) else { throw ItchArchiveError.damaged("size") }
            bytes = next
        }
        if let free = try staging.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, Int64(bytes) > free {
            throw LibraryError.message("Недостатньо місця для розпакування гри.")
        }
        var lastPercent = -1
        try ItchArchive.unpack(zip, to: staging, checkedEntries: entries) { written, total in
            let percent = Int(Double(written) / Double(total) * 100)
            if percent != lastPercent {
                lastPercent = percent
                progress(percent)
            }
        }
        return prefix.isEmpty ? staging : staging.appendingPathComponent(String(prefix.dropLast()))
    }

    private static func copyGame(_ folder: URL, to staging: URL, progress: (Int) -> Void) throws {
        guard valid(folder) else {
            throw LibraryError.message("Вибери папку, де поруч лежать \(launcher), Engine та \(project).")
        }
        let fm = FileManager.default
        // A player may paste the loose files into Documents itself. Copy the
        // game's own paths only, never the wine prefix or the staging directory.
        let names = [launcher, "Engine", project, "README.md"].filter {
            fm.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        for (index, name) in names.enumerated() {
            let source = folder.appendingPathComponent(name)
            try fm.copyItem(at: source, to: staging.appendingPathComponent(name))
            progress((index + 1) * 100 / names.count)
        }
        guard let contents = fm.enumerator(at: staging, includingPropertiesForKeys: [.isSymbolicLinkKey]) else {
            throw LibraryError.message("Не вдалося перевірити скопійовану папку.")
        }
        for case let file as URL in contents {
            if try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                throw LibraryError.message("Папка гри містить символічне посилання. Вибери повну копію гри.")
            }
        }
    }

    static func install(_ selection: URL, drive: URL, progress: (Int) -> Void = { _ in }) throws {
        let access = selection.startAccessingSecurityScopedResource()
        defer { if access { selection.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let destination = drive.appendingPathComponent(installPath, isDirectory: true)
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".pukey-import-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        var coordinationError: NSError?
        var result: Result<URL, Error>?
        NSFileCoordinator().coordinate(readingItemAt: selection, options: .withoutChanges, error: &coordinationError) { url in
            result = Result {
                var source = url
                if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                    guard let found = try incoming(in: url) else {
                        throw LibraryError.message("У папці немає гри. Вибери папку з \(launcher) або ZIP гри.")
                    }
                    source = found
                }
                if try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                    try copyGame(source, to: staging, progress: progress)
                    return staging
                }
                return try unpack(source, to: staging, progress: progress)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw LibraryError.message("Не вдалося прочитати файл. Збережи його на iPhone.") }
        let root = try result.get()
        guard valid(root) else { throw LibraryError.message("Перевірка x64 EXE та файлів гри не пройшла.") }
        // Keep any previously imported, incomplete copy and its possible saves.
        if fm.fileExists(atPath: destination.path) {
            let backup = parent.appendingPathComponent("Pukey-backup-" + UUID().uuidString)
            try fm.moveItem(at: destination, to: backup)
            do { try fm.moveItem(at: root, to: destination) }
            catch { try? fm.moveItem(at: backup, to: destination); throw error }
        } else {
            try fm.moveItem(at: root, to: destination)
        }
    }

    enum Mode: String, CaseIterable {
        case light, muted, standard
        static let key = "PukeyLaunchMode"
        var label: String {
            switch self {
            case .light: return "Легкий"
            case .muted: return "Без звуку"
            case .standard: return "Стандартний"
            }
        }
        var resolution: String { self == .standard ? "960x540" : "800x450" }
        var arguments: String {
            let size = resolution.replacingOccurrences(of: "x", with: " -ResY=")
            let render = self == .standard ? "" : " -d3d11 -norhithread"
            let audio = self == .muted ? " -nosound" : ""
            let pool = self == .standard ? 200 : 128
            return "\(PukeyGame.project) -windowed -ResX=\(size) -nosplash\(render)\(audio) " +
                "-ini:Engine:[SystemSettings]:r.Streaming.PoolSize=\(pool),[SystemSettings]:r.ScreenPercentage=75," +
                "[SystemSettings]:r.ShadowQuality=0,[SystemSettings]:r.MotionBlurQuality=0,[SystemSettings]:t.MaxFPS=30"
        }
    }

    static func profile(in entries: [LibraryEntry], mode: Mode = .light) -> (entry: LibraryEntry, needsSave: Bool) {
        let saved = entries.first(where: { $0.relativePath == program })
            ?? entries.first(where: { $0.relativePath == legacyProgram })
        guard let saved else { return (newProfile(mode: mode), true) }
        var entry = saved
        if entry.relativePath == legacyProgram {
            entry.relativePath = program
            entry.arguments = entry.arguments.isEmpty ? project : project + " " + entry.arguments
        }
        // Change only presets we generated. Preserve custom arguments and the
        // user's controls, UUID, frame limit, JIT pool and swap settings.
        let known = Mode.allCases.contains { $0.arguments == entry.arguments }
        if known {
            entry.arguments = mode.arguments
            entry.resolution = mode.resolution
        }
        let config = updatedConfig(entry.config ?? "", mode: known ? mode : nil)
        if config != (entry.config ?? "") { entry.config = config }
        let changed = saved.relativePath != entry.relativePath || saved.arguments != entry.arguments ||
            saved.config != entry.config || saved.resolution != entry.resolution
        return (entry, changed)
    }

    private static func updatedConfig(_ text: String, mode: Mode?) -> String {
        // The bootstrap is no longer the main process. Waiting on its children
        // can leave an empty desktop behind if a helper outlives the game.
        let clamp = "dxmt = d3d11.mipClampBC=1"
        var lines = text.components(separatedBy: "\n").filter {
            let line = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return line != "env.MADEIRA_WAIT_CHILDREN = 1" && !(mode != nil && line == clamp)
        }
        // The 4 GiB FEX band left the iPhone 12 only a 1510 MiB hole.
        // Leave space for Binned3's 1536 MiB and subsequent game mappings.
        let hasArena = lines.contains { line in
            line.components(separatedBy: "=").first?.trimmingCharacters(in: .whitespacesAndNewlines) == "arena-mb"
        }
        if mode != nil && !hasArena { lines.append("arena-mb = 2048") }
        if let mode, mode != .standard { lines.append(clamp) }
        return lines.joined(separator: "\n")
    }

    static func newProfile(mode: Mode = .light) -> LibraryEntry {
        var entry = LibraryEntry(title: title, relativePath: program, bits: 64)
        entry.arguments = mode.arguments
        entry.resolution = mode.resolution
        entry.fpsMode = 3
        entry.config = updatedConfig("pool = 384\nswap-mb = 1024\nenv.MADEIRA_TOUCH_MOUSE = 1", mode: mode)
        entry.touchControls = true
        entry.controlOpacity = 0.65
        entry.controls = [
            TouchControl(nx: 0.17, ny: 0.57, scale: 0.72, action: .key(0x57)),
            TouchControl(nx: 0.10, ny: 0.72, scale: 0.72, action: .key(0x41)),
            TouchControl(nx: 0.17, ny: 0.86, scale: 0.72, action: .key(0x53)),
            TouchControl(nx: 0.24, ny: 0.72, scale: 0.72, action: .key(0x44)),
            TouchControl(nx: 0.88, ny: 0.73, action: .mouseRight),
            TouchControl(nx: 0.78, ny: 0.82, scale: 0.85, action: .key(0x0D)),
            TouchControl(nx: 0.11, ny: 0.16, scale: 0.75, action: .key(0x1B))
        ]
        return entry
    }
}

// A Wine desktop update can be a Windows dialog. Count DXMT/GL presents
// separately and keep the desktop and its controls accessible while waiting.
struct PukeyFrameProgress {
    private(set) var count: UInt64 = 0
    private(set) var lastChange: TimeInterval = 0
    private(set) var waiting = false

    mutating func sample(frames: UInt64, elapsed: TimeInterval) {
        if frames != count {
            count = frames
            lastChange = elapsed
        }
        waiting = (count < 3 && elapsed >= 3) || elapsed - lastChange >= 45
    }

    func status(elapsed: TimeInterval) -> String {
        let seconds = max(0, Int(elapsed - lastChange))
        if count == 0 { return "Очікую перший кадр · \(seconds) с" }
        if seconds >= 45 { return "Без нових кадрів \(seconds) с · усього \(count)" }
        return "Кадрів · \(count)"
    }
}

struct PukeyLauncher: View {
    let play: (LibraryEntry) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var model = LibraryModel.shared
    @ObservedObject private var jit = JITCoordinator.shared
    @State private var installed = false
    @State private var choosing = false
    @State private var folderPicker = false
    @State private var importing = false
    @State private var percent = 0
    @State private var checked = false
    @AppStorage(PukeyGame.Mode.key) private var mode = PukeyGame.Mode.light

    var body: some View {
        VStack(spacing: 20) {
            Text(PukeyGame.title).font(.title2.bold()).multilineTextAlignment(.center)
            if !checked {
                ProgressView("Перевіряю файли…")
            } else if importing {
                ProgressView("Імпорт гри · \(percent)%", value: Double(percent), total: 100)
                    .frame(maxWidth: 320)
            } else if !installed {
                Menu {
                    Button("ZIP-архів", systemImage: "doc.zipper") {
                        folderPicker = false
                        choosing = true
                    }
                    Button("Розпакована папка", systemImage: "folder") {
                        folderPicker = true
                        choosing = true
                    }
                } label: {
                    Label("Вибрати ZIP з грою", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                Text("Або скопіюй ZIP чи папку гри у «Файли» → «На моєму iPhone» → Pukey Madeira й повернися сюди.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
            } else if model.startingJIT != nil || jit.busy {
                ProgressView("Активація JIT…")
            } else {
                PukeyModePicker()
                Button("Запустити гру", action: start).buttonStyle(.borderedProminent)
                Button("Налаштування JIT") { jit.showSetup = true }
                if LibraryModel.sessionsThisRun > 0 {
                    PukeyLogLink()
                }
            }
            if let error = model.error {
                let detail = Text(error).font(.callout).textSelection(.enabled)
                ViewThatFits(in: .vertical) {
                    detail.fixedSize(horizontal: false, vertical: true)
                    ScrollView { detail }
                }
            }
        }
        .padding()
        // Some file providers expose ZIPs as generic data. Verify the actual
        // bytes and game contents in the importer, independent of the UTI.
        .fileImporter(isPresented: $choosing, allowedContentTypes: folderPicker ? [.folder] : [.zip, .archive, .data]) { result in
            Task { @MainActor in
                do { importGame(try result.get()) }
                catch let error as CocoaError where error.code == .userCancelled { return }
                catch { model.error = error.localizedDescription }
            }
        }
        .task {
            guard !checked else { return }
            checkFiles()
            checked = true
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && checked && !choosing && !installed { checkFiles() }
        }
        .onChange(of: jit.showSetup) { _, open in
            if !open && installed && StikJITHelper.ready && model.startingJIT == nil &&
                model.current == nil && LibraryModel.sessionsThisRun == 0 { start() }
        }
    }

    private func checkFiles() {
        guard !importing, model.current == nil else { return }
        installed = PukeyGame.valid(LibraryModel.drive.appendingPathComponent(PukeyGame.installPath))
        if installed {
            if LibraryModel.sessionsThisRun == 0 && model.error == nil { start() }
            return
        }
        do {
            if let source = try PukeyGame.incoming(in: LibraryModel.documents) {
                importGame(source)
            }
        } catch { model.error = error.localizedDescription }
    }

    private func importGame(_ url: URL) {
        guard !importing, !installed, model.current == nil else { return }
        importing = true
        percent = 0
        model.error = nil
        let drive = LibraryModel.drive
        Task {
            defer { importing = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try PukeyGame.install(url, drive: drive) { value in
                        DispatchQueue.main.async { percent = value }
                    }
                }.value
                installed = true
                start()
            } catch {
                model.error = error.localizedDescription
            }
        }
    }

    private func start() {
        model.error = nil
        let input = InputSettings.shared
        if input.touchMode { input.touchMode = false }
        if !input.relative { input.relative = true }
        let (entry, needsSave) = PukeyGame.profile(in: model.entries, mode: mode)
        if needsSave {
            model.save(entry)
            guard model.error == nil else { return }
        }
        play(entry)
    }
}

struct PukeyModePicker: View {
    @AppStorage(PukeyGame.Mode.key) private var mode = PukeyGame.Mode.light
    var body: some View {
        Picker("Режим запуску", selection: $mode) {
            ForEach(PukeyGame.Mode.allCases, id: \.self) { item in
                Text(item.label).tag(item)
            }
        }.pickerStyle(.segmented).frame(maxWidth: 390)
    }
}

struct PukeyLogLink: View {
    var body: some View {
        ShareLink(item: LogStore.shared.logURL) {
            Label("Поділитися журналом", systemImage: "square.and.arrow.up")
        }
    }
}

struct PukeySessionTools: View {
    @ObservedObject private var model = LibraryModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                VStack(alignment: .leading) {
                    Text(model.pukeyFrameStatus).font(.headline.monospacedDigit())
                    if let memory = JITPoolMeter.text(JITPoolMeter.current) {
                        Text(memory).font(.caption.monospacedDigit())
                    }
                }
            }
            Button(model.liveLogs ? "Сховати журнал" : "Показати журнал") { model.togglePukeyLogs() }
            PukeyLogLink()
            Text("Режим наступного запуску").font(.headline)
            PukeyModePicker()
            Text("Зміна діятиме після повного закриття та повторного відкриття Pukey Madeira.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
