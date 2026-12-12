import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum PukeyGame {
    static let appID = "4150720"
    static let project = "PUKEY_GODDESS_SHOT_TRICK"
    static let title = "PUKEY GODDESS SHOT TRICK"
    static let installPath = "Games/Pukey"
    static let launcher = project + ".exe"
    static let shipping = "\(project)/Binaries/Win64/\(project)-Win64-Shipping.exe"
    static let program = installPath + "/" + launcher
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

    static func install(_ zip: URL, drive: URL, progress: (Int) -> Void = { _ in }) throws {
        let access = zip.startAccessingSecurityScopedResource()
        defer { if access { zip.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let destination = drive.appendingPathComponent(installPath, isDirectory: true)
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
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
        if let free = try parent.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, Int64(bytes) > free {
            throw LibraryError.message("Недостатньо місця для розпакування гри.")
        }
        // Both paths belong to this import. A killed import can restart without touching a published game.
        let staging = parent.appendingPathComponent(".pukey-import", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        var lastPercent = -1
        try ItchArchive.unpack(zip, to: staging, checkedEntries: entries) { written, total in
            let percent = Int(Double(written) / Double(total) * 100)
            if percent != lastPercent {
                lastPercent = percent
                progress(percent)
            }
        }
        let root = prefix.isEmpty ? staging : staging.appendingPathComponent(String(prefix.dropLast()))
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

    static func newProfile() -> LibraryEntry {
        var entry = LibraryEntry(title: title, relativePath: program, bits: 64)
        entry.arguments = "-windowed -ResX=960 -ResY=540 -nosplash " +
            "-ini:Engine:[SystemSettings]:r.Streaming.PoolSize=200,[SystemSettings]:r.ScreenPercentage=75," +
            "[SystemSettings]:r.ShadowQuality=0,[SystemSettings]:r.MotionBlurQuality=0,[SystemSettings]:t.MaxFPS=30"
        entry.resolution = "960x540"
        entry.fpsMode = 3
        entry.config = "pool = 384\nswap-mb = 1024\nenv.MADEIRA_WAIT_CHILDREN = 1\nenv.MADEIRA_TOUCH_MOUSE = 1"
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

struct PukeyLauncher: View {
    let play: (LibraryEntry) -> Void
    @ObservedObject private var model = LibraryModel.shared
    @ObservedObject private var jit = JITCoordinator.shared
    @State private var installed = false
    @State private var choosing = false
    @State private var importing = false
    @State private var percent = 0
    @State private var checked = false

    var body: some View {
        VStack(spacing: 20) {
            Text(PukeyGame.title).font(.title2.bold()).multilineTextAlignment(.center)
            if !checked {
                ProgressView("Перевіряю файли…")
            } else if importing {
                ProgressView("Розпаковую й перевіряю гру · \(percent)%", value: Double(percent), total: 100)
                    .frame(maxWidth: 320)
            } else if !installed {
                Button("Вибрати ZIP з грою") { choosing = true }.buttonStyle(.borderedProminent)
            } else if model.startingJIT != nil || jit.busy {
                ProgressView("Активація JIT…")
            } else {
                Button("Запустити гру", action: start).buttonStyle(.borderedProminent)
                Button("Налаштування JIT") { jit.showSetup = true }
            }
            if let error = model.error { Text(error).font(.callout).textSelection(.enabled) }
        }
        .padding()
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.zip]) { result in
            do {
                let url = try result.get()
                importing = true
                percent = 0
                model.error = nil
                let drive = LibraryModel.drive
                Task {
                    do {
                        try await Task.detached(priority: .userInitiated) {
                            try PukeyGame.install(url, drive: drive) { value in
                                DispatchQueue.main.async { percent = value }
                            }
                        }.value
                        installed = true
                        start()
                    } catch { model.error = error.localizedDescription }
                    importing = false
                }
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError {
            } catch { model.error = error.localizedDescription }
        }
        .task {
            guard !checked else { return }
            installed = PukeyGame.valid(LibraryModel.drive.appendingPathComponent(PukeyGame.installPath))
            checked = true
            if installed && LibraryModel.sessionsThisRun == 0 && model.error == nil { start() }
        }
        .onChange(of: jit.showSetup) { _, open in
            if !open && installed && StikJITHelper.ready && model.startingJIT == nil &&
                model.current == nil && LibraryModel.sessionsThisRun == 0 { start() }
        }
    }

    private func start() {
        model.error = nil
        let input = InputSettings.shared
        if input.touchMode { input.touchMode = false }
        if !input.relative { input.relative = true }
        if let entry = model.entries.first(where: { $0.relativePath == PukeyGame.program }) {
            play(entry)
        } else {
            let entry = PukeyGame.newProfile()
            model.save(entry)
            guard model.error == nil else { return }
            play(entry)
        }
    }
}
