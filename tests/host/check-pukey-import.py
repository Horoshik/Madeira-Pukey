"""Exercise the Swift importer and launch profile with local fixtures on macOS."""
import struct
import subprocess
import tempfile
import zipfile
from pathlib import Path

app = Path(__file__).resolve().parents[2] / 'app/Madeira'
library = (app / 'Library.swift').read_text()
launcher = (app / 'PukeyLauncher.swift').read_text()
archive = (app / 'SwiftItch/ItchArchive.swift').read_text()

# Compile the Foundation-only parts of the iOS code with the system zlib.
source = archive[:archive.index('// MARK: .7z')]
source += library[library.index('enum LibraryError:'):].split('\n}', 1)[0] + '\n}\n'
source += '''
struct TouchControl {
    enum Action { case key(Int), mouseRight }
    let nx: Double, ny: Double
    var scale: Double = 1
    let action: Action
}
struct LibraryEntry {
    var id = UUID()
    var title: String, relativePath: String, bits: Int
    var arguments = "", resolution = "", fpsMode = 1
    var config: String?, touchControls = false, controlOpacity: Double?, controls: [TouchControl]?
'''
source += library[library.index('    static func peMachine('):].split('\n    }', 1)[0] + '\n    }\n}\n'
source += launcher[launcher.index('enum PukeyGame {'):launcher.index('struct PukeyLauncher: View')]
source += '''
let project = "PUKEY_GODDESS_SHOT_TRICK"
let expected = "Games/Pukey/" + project + "/Binaries/Win64/" + project + "-Win64-Shipping.exe"
let fresh = PukeyGame.profile(in: [])
precondition(fresh.needsSave && fresh.entry.relativePath == expected)
precondition(fresh.entry.arguments.hasPrefix(project + " -windowed -ResX=800 -ResY=450 -nosplash -d3d11 -norhithread "))
precondition(fresh.entry.resolution == "800x450" && !fresh.entry.arguments.contains("-nosound"))
precondition(fresh.entry.config?.contains("d3d11.mipClampBC=1") == true)
precondition(fresh.entry.config?.contains("MADEIRA_WAIT_CHILDREN") == false)
precondition(fresh.entry.config?.contains("arena-mb = 2048") == true)
precondition(fresh.entry.controls?.count == 7 && fresh.entry.touchControls)
precondition(PukeyGame.windowsInstallPath == "C:\\\\Games\\\\Pukey")
var old = LibraryEntry(title: "existing", relativePath: "Games/Pukey/" + project + ".exe", bits: 64)
old.arguments = "-windowed -ResX=800"
old.controlOpacity = 0.43
old.config = "pool = 320"
let upgrade = PukeyGame.profile(in: [old])
precondition(upgrade.needsSave && upgrade.entry.relativePath == expected)
precondition(upgrade.entry.id == old.id && upgrade.entry.arguments == project + " " + old.arguments)
precondition(upgrade.entry.controlOpacity == old.controlOpacity && upgrade.entry.config == old.config)
let again = PukeyGame.profile(in: [old, upgrade.entry])
precondition(!again.needsSave && again.entry.arguments == upgrade.entry.arguments)
precondition(again.entry.relativePath == expected && again.entry.id == old.id)
print("PASS: direct Win64 Shipping launch, project argument, install root and one-time profile upgrade")
var previous = old
previous.relativePath = expected
previous.arguments = project + " -windowed -ResX=960 -ResY=540 -nosplash " +
    "-ini:Engine:[SystemSettings]:r.Streaming.PoolSize=200,[SystemSettings]:r.ScreenPercentage=75," +
    "[SystemSettings]:r.ShadowQuality=0,[SystemSettings]:r.MotionBlurQuality=0,[SystemSettings]:t.MaxFPS=30"
previous.config = "pool = 384\\nswap-mb = 1024\\nenv.MADEIRA_WAIT_CHILDREN = 1\\nenv.MADEIRA_TOUCH_MOUSE = 1"
previous.resolution = "960x540"
let light = PukeyGame.profile(in: [previous])
precondition(light.needsSave && light.entry.id == previous.id && light.entry.controlOpacity == 0.43)
precondition(light.entry.config == fresh.entry.config && light.entry.arguments == fresh.entry.arguments)
precondition(!PukeyGame.profile(in: [light.entry]).needsSave)
let muted = PukeyGame.profile(in: [light.entry], mode: .muted)
precondition(muted.needsSave && muted.entry.arguments.contains("-nosound"))
precondition(!PukeyGame.profile(in: [muted.entry], mode: .muted).needsSave)
let standard = PukeyGame.profile(in: [muted.entry], mode: .standard)
precondition(standard.entry.arguments == previous.arguments && standard.entry.resolution == "960x540")
precondition(standard.entry.config == "pool = 384\\nswap-mb = 1024\\nenv.MADEIRA_TOUCH_MOUSE = 1\\narena-mb = 2048")
var from26 = light.entry
from26.config = from26.config?.replacingOccurrences(of: "arena-mb = 2048\\n", with: "")
let upgrade26 = PukeyGame.profile(in: [from26])
precondition(upgrade26.needsSave && upgrade26.entry.id == from26.id && upgrade26.entry.config == light.entry.config)
from26.config = "pool = 384\\narena-mb=4096"
let explicit = PukeyGame.profile(in: [from26])
precondition(explicit.entry.config == "pool = 384\\narena-mb=4096\\ndxmt = d3d11.mipClampBC=1")
print("PASS: FEX address budget for the 0.2.6 profile and preservation of explicit limits")
previous.relativePath = old.relativePath
previous.arguments = String(previous.arguments.dropFirst(project.count + 1))
let legacy = PukeyGame.profile(in: [previous])
precondition(legacy.entry.arguments == fresh.entry.arguments && legacy.entry.config == fresh.entry.config)
print("PASS: light, muted and standard modes and upgrades from 0.2.4 and 0.2.5")
var progress = PukeyFrameProgress()
progress.sample(frames: 0, elapsed: 4)
precondition(progress.waiting && progress.status(elapsed: 5).contains("5 с"))
progress.sample(frames: 1, elapsed: 7)
precondition(progress.waiting)
progress.sample(frames: 3, elapsed: 8)
precondition(!progress.waiting)
progress.sample(frames: 3, elapsed: 54)
precondition(progress.waiting && progress.status(elapsed: 54).contains("46 с"))
progress.sample(frames: 4, elapsed: 55)
precondition(!progress.waiting)
print("PASS: waiting for first frame, stalled display and recovery")
let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let target = work.appendingPathComponent(PukeyGame.installPath)
for name in ["root", "wrapped", "wrong-arch", "missing", "unsafe", "multiple", "crc"] {
    let result = Result { try PukeyGame.install(work.appendingPathComponent(name + ".zip"), drive: work) }
    if name == "root" || name == "wrapped" {
        try result.get()
        precondition(PukeyGame.valid(target))
        precondition(LibraryEntry.peMachine(work.appendingPathComponent(upgrade.entry.relativePath)) == 0x8664)
        if name == "root" { try FileManager.default.removeItem(at: target) }
    } else {
        if case .success = result { fatalError("Bad archive installed: " + name) }
        precondition(PukeyGame.valid(target))
        let marker = try String(contentsOf: target.appendingPathComponent("marker.txt"), encoding: .utf8)
        precondition(marker == "wrapped")
    }
}
print("PASS: root and nested game ZIPs, x64 checks, required files, traversal, ambiguity, CRC and install preservation")

let fm = FileManager.default
let docs = work.appendingPathComponent("Documents")
let drive = docs.appendingPathComponent("wine/drive_c")
let game = drive.appendingPathComponent(PukeyGame.installPath)
try fm.createDirectory(at: docs, withIntermediateDirectories: true)
let firstScan = try PukeyGame.incoming(in: docs)
precondition(firstScan == nil)
let copied = docs.appendingPathComponent("PUKEY-GODDESS-SHOT-TRICK.ZIP")
try fm.copyItem(at: work.appendingPathComponent("wrapped.zip"), to: copied)
guard let found = try PukeyGame.incoming(in: docs) else { fatalError("Did not discover the copied ZIP") }
precondition(found.resolvingSymlinksInPath().path == copied.resolvingSymlinksInPath().path,
             "Wrong ZIP URL: " + found.path + " expected " + copied.path)
try PukeyGame.install(found, drive: drive)
precondition(PukeyGame.valid(game))
try fm.removeItem(at: game)
let generic = work.appendingPathComponent("download.dat")
try fm.moveItem(at: copied, to: generic)
try PukeyGame.install(generic, drive: drive)
precondition(PukeyGame.valid(game))
let loose = docs.appendingPathComponent("Game folder")
try fm.moveItem(at: game, to: loose)
guard let extracted = try PukeyGame.incoming(in: docs) else { fatalError("Did not discover the game folder") }
precondition(extracted.resolvingSymlinksInPath().path == loose.resolvingSymlinksInPath().path,
             "Wrong directory URL: " + extracted.path + " expected " + loose.path)
try PukeyGame.install(extracted, drive: drive)
precondition(PukeyGame.valid(game) && PukeyGame.valid(loose))
let link = loose.appendingPathComponent("PUKEY_GODDESS_SHOT_TRICK/link")
try fm.createSymbolicLink(at: link, withDestinationURL: docs)
let unsafe = Result { try PukeyGame.install(loose, drive: drive) }
if case .success = unsafe { fatalError("Copied a linked folder") }
precondition(PukeyGame.valid(game))
try fm.removeItem(at: link)
try fm.removeItem(at: game)
for item in try fm.contentsOfDirectory(at: loose, includingPropertiesForKeys: nil) {
    try fm.moveItem(at: item, to: docs.appendingPathComponent(item.lastPathComponent))
}
try PukeyGame.install(docs, drive: drive)
precondition(PukeyGame.valid(game) && PukeyGame.valid(docs))
precondition(!fm.fileExists(atPath: game.appendingPathComponent("wine").path))
print("PASS: Files drop, generic file type, extracted folder, link rejection, loose files and source preservation")
'''

project = 'PUKEY_GODDESS_SHOT_TRICK'
binary = f'{project}/Binaries/Win64/'
paks = f'{project}/Content/Paks/'
pe = b'MZ' + bytes(58) + struct.pack('<I', 64) + b'PE\0\0' + struct.pack('<H', 0x8664)
with tempfile.TemporaryDirectory() as folder:
    work = Path(folder)
    for name in ['root', 'wrapped', 'wrong-arch', 'missing', 'unsafe', 'multiple', 'crc']:
        path = work / (name + '.zip')
        prefix = 'archive/Game/' if name == 'wrapped' else ''
        with zipfile.ZipFile(path, 'w', zipfile.ZIP_DEFLATED) as z:
            z.writestr(prefix + project + '.exe', pe)
            guest = pe[:-2] + struct.pack('<H', 0x14c) if name == 'wrong-arch' else pe
            z.writestr(prefix + binary + project + '-Win64-Shipping.exe', guest)
            for dll in ['tbb12.dll', 'tbbmalloc.dll']:
                z.writestr(prefix + binary + dll, pe)
            for ext in ['.ucas', '.utoc', '.pak']:
                z.writestr(prefix + paks + project + '-Windows' + ext, b'game data')
                if ext != '.pak' and name != 'missing':
                    z.writestr(prefix + paks + 'global' + ext, b'global data')
            z.writestr(prefix + 'marker.txt', name, zipfile.ZIP_STORED)
            if name == 'unsafe':
                z.writestr('../escape', b'x')
            if name == 'multiple':
                z.writestr('other/' + project + '.exe', pe)
        if name == 'crc':
            data = path.read_bytes()
            position = data.index(b'marker.txtcrc') + len(b'marker.txt')
            path.write_bytes(data[:position] + b'bad' + data[position + 3:])
    script = work / 'main.swift'
    script.write_text(source)
    subprocess.run(['xcrun', 'swift', str(script), folder], check=True)
