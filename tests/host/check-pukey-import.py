"""Exercise the app's Swift importer with local ZIP fixtures on the macOS runner."""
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
source += 'enum LibraryEntry {\n'
source += library[library.index('    static func peMachine('):].split('\n    }', 1)[0] + '\n    }\n}\n'
source += launcher[launcher.index('enum PukeyGame {'):launcher.index('    static func newProfile')] + '}\n'
source += '''
let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let target = work.appendingPathComponent(PukeyGame.installPath)
for name in ["root", "wrapped", "wrong-arch", "missing", "unsafe", "multiple", "crc"] {
    let result = Result { try PukeyGame.install(work.appendingPathComponent(name + ".zip"), drive: work) }
    if name == "root" || name == "wrapped" {
        try result.get()
        precondition(PukeyGame.valid(target))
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
