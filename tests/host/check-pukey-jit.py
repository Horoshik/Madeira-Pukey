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
with tempfile.TemporaryDirectory() as tmp:
    source = Path(tmp) / "main.swift"
    source.write_text(swift, encoding="utf-8")
    subprocess.run(["swift", str(source)], check=True)
