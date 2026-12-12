"""Validate the iOS StikJIT slice and exercise the launcher's error handling."""
from pathlib import Path
import hashlib
import plistlib
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[2] / "app"
app = root / "Madeira"
services = plistlib.loads((app / "Info.plist").read_bytes())["NSBonjourServices"]
assert {"_remotepairing._tcp", "_remotepairing-pairable-host._tcp"} <= set(services)
bundle = root / "Frameworks/StikJIT.xcframework/ios-arm64/StikJIT.framework"
info = plistlib.loads((bundle / "Info.plist").read_bytes())
assert info["CFBundleShortVersionString"] == "2.0.1"
assert info["CFBundleSupportedPlatforms"] == ["iPhoneOS"]
assert hashlib.sha256((bundle / "StikJIT").read_bytes()).hexdigest() == (
    "31d70d5ee61351694cc1a1bf40c00acd2da5db30ade5137b382722437d1b73cf"
)
setup = (app / "JITSetup.swift").read_text(encoding="utf-8")
host = (app / "JITBuiltInHost.swift").read_text(encoding="utf-8")
assert "Built-in JIT is unavailable inside LiveContainer" not in host
assert 'appendingPathComponent("LCAppInfo.plist")' in host
assert 'LiveContainerJIT.current.isGuest' in setup
assert "configured.pairingPort = port" in setup
assert "sendBuiltIn(.prepare(" in setup and "sendBuiltIn(\n            .enable(" in setup
assert '"_remotepairing._tcp", "local."' in setup
assert "loopbackAnswered" not in setup
assert setup.count("helperFailure(response.message)") == 2
assert "ConnectionProblem.report(message, hasVPNRoute: LoopbackProbe.vpnInterfaceUp)" in setup
print("PASS: iOS framework, Bonjour declarations and current route for both actions")

if "--static" in sys.argv:
    sys.exit(0)
start = setup.index("    enum ConnectionProblem:")
end = setup.index("\n    }", start) + 6
swift = "import Foundation\n" + setup[start:end] + r'''
let report = ConnectionProblem.report
for cause in ["Timed out connecting to 10.7.0.1:49152.", "Connection refused (os error 61)"] {
    let absent = report(cause, false)
    precondition(absent.problem == .vpn && absent.text.contains(cause))
    let present = report(cause, true)
    precondition(present.problem == nil && present.text.contains(cause))
    precondition(!present.text.contains("Connect LocalDevVPN"))
}
for route in [true, false] {
    let reset = report("Connection reset by peer", route)
    precondition(reset.problem == .pairing && reset.text.contains("Connection reset by peer"))
    for reason in ["DDI not mounted", "Invalid pairing file", "early eof", "Script failed"] {
        let result = report(reason, route)
        precondition(result.problem == nil && result.text == reason)
    }
}
print("PASS: route changes, refused connection, timeout, pairing reset and raw helper failures")
'''
start = host.index("struct LiveContainerJIT {")
swift += host[start:host.index("\n}", start) + 2] + r'''
let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
func guest(_ environment: Bool = false) -> LiveContainerJIT {
    LiveContainerJIT(bundle: dir, hasHostEnvironment: environment)
}
func save(_ settings: [String:Bool]) throws {
    let data = try PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0)
    try data.write(to: dir.appendingPathComponent("LCAppInfo.plist"))
}
precondition(!guest().isGuest && guest().unavailableReason(helperPresent: true) == nil)
precondition(guest(true).isGuest && guest(true).helperSupport == nil)
precondition(guest(true).unavailableReason(helperPresent: true) == nil)
try save([:])
precondition(guest().isGuest && guest().unavailableReason(helperPresent: true) == LiveContainerJIT.setupHint)
try save(["helperProcessesSupport": true])
precondition(guest().helperSupport == true && guest().unavailableReason(helperPresent: true) == nil)
precondition(guest(true).unavailableReason(helperPresent: false) != nil)
try save(["isJITNeeded": true, "helperProcessesSupport": false])
precondition(guest().unavailableReason(helperPresent: true)?.contains("madeira-jit.js") == true)
print("PASS: standalone, LiveProcess, guest settings, missing extension, built-in and external JIT")
'''
swift += '\nimport dnssd\n' + setup[setup.index('@MainActor\nfinal class PhonePairingPort'):setup.index('enum JITMethod:')] + r'''
for bad in ["", "0", "65536", "-1", "1.0", " ", "10.7.0.1:49152"] {
    precondition(PairingPortInput.parse(bad) == nil)
}
precondition(PairingPortInput.parse("52341") == 52341)
precondition(PairingPortInput.parse("65535") == 65535)
print("PASS: foreground Bonjour resolver compiles and port input validation works")
'''
with tempfile.TemporaryDirectory() as tmp:
    source = Path(tmp) / "main.swift"
    source.write_text(swift, encoding="utf-8")
    subprocess.run(["swift", str(source), tmp], check=True)
