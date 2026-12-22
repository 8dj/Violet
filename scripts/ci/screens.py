"""Builds Violet for the simulator, fills it with demo data and photographs its main screens."""
import base64, json, os, plistlib, shutil, subprocess, sys, time, uuid
from pathlib import Path

root = Path(__file__).resolve().parents[2]
work = Path(os.environ["RUNNER_TEMP"])


def run(*args, check=True):
    return subprocess.run([str(a) for a in args], check=check, capture_output=True, text=True).stdout


os.chdir(root)
subprocess.run("git -C Dependencies/SideSign apply ../../scripts/violet-wildcards.patch", shell=True, check=True)
devices = json.loads(run("xcrun", "simctl", "list", "devices", "available", "-j"))["devices"]
phones = [d for runtime in sorted(devices) for d in devices[runtime] if "iPhone" in d["name"]]
phone = next((d for d in reversed(phones) if d["name"].endswith("Pro")), phones[-1])
print("Using", phone["name"])
udid = phone["udid"]
subprocess.run(["xcrun", "simctl", "boot", udid])
with open(work / "sim.log", "w") as log:
    code = subprocess.call(["xcodebuild", "-project", "AltStore.xcodeproj", "-scheme", "SideStore", "-configuration", "Release", "-sdk",
                            "iphonesimulator", "-destination", f"id={udid}", "-derivedDataPath", str(work / "DD"), "CODE_SIGN_IDENTITY=-",
                            "CODE_SIGNING_REQUIRED=NO", "DEVELOPMENT_TEAM=XYZ0123456", "ORG_IDENTIFIER=com.SideStore", "build"], stdout=log, stderr=log)
if code:
    lines = (work / "sim.log").read_text(errors="replace").splitlines()
    for line in sorted({l for l in lines if ": error:" in l or l.startswith(("error:", "ld:"))})[:30]:
        print("::error::" + line[:400])
    print("\n".join(l[:300] for l in lines[-15:]))
    sys.exit(1)
app = next((work / "DD/Build/Products/Release-iphonesimulator").glob("*.app"))
bundle = plistlib.loads((app / "Info.plist").read_bytes())["CFBundleIdentifier"]
run("xcrun", "simctl", "bootstatus", udid, "-b")
run("xcrun", "simctl", "install", udid, app)
run("xcrun", "simctl", "ui", udid, "appearance", "dark")
run("xcrun", "simctl", "status_bar", udid, "override", "--time", "9:41", "--batteryLevel", "100")
run("xcrun", "simctl", "launch", udid, bundle, check=False)
time.sleep(12)
out = root / "screens"
out.mkdir(exist_ok=True)


def shoot(name):
    file = out / f"{name}.png"
    run("xcrun", "simctl", "io", udid, "screenshot", file)
    small = work / f"{name}.jpg"
    run("sips", "-s", "format", "jpeg", "-s", "formatOptions", "70", "--resampleWidth", "560", file, "--out", small)
    print(f"SHOT {name} " + base64.b64encode(small.read_bytes()).decode(), flush=True)


shoot("welcome")
data = Path(run("xcrun", "simctl", "get_app_container", udid, bundle, "data").strip())
library = data / "Library/Application Support/VioletLibrary"
icons = root / "AltStore/Resources/Icons.xcassets/Modern"
now = time.time() - 978307200
for i, (name, ident, version, size, days, icon, star) in enumerate([
    ("Notes Plus", "com.example.notes", "2.4.1", 48_300_000, 200, "Sky", True), ("Pixel Player", "com.example.player", "1.9", 112_000_000, None, "Starburst", False),
    ("Emulator", "com.example.emulator", "4.0.2", 63_500_000, 9, "Vista", False), ("Chess Club", "com.example.chess", "3.1", 27_900_000, None, "Storm", False)]):
    folder = library / str(uuid.uuid4()).upper()
    folder.mkdir(parents=True)
    (folder / "App.ipa").write_bytes(b"demo" * 1000)
    shutil.copy(icons / f"{icon}.imageset/{icon}.png", folder / "Icon.png")
    record = {"id": folder.name, "name": name, "bundle": ident, "version": version, "date": now - i * 60, "size": size, "extensions": [ident + ".widget"],
              "details": "Build 12 · iOS 15.0+", "favorite": star}
    if days:
        record.update(expiry=now + days * 86400 + 3600, debug=False, install=True, origin=ident,
                      notes=["Removed: 1 app extension", "Not included in your profile: push notifications"])
    (folder / "info.json").write_text(json.dumps(record))
for name, args in [("home", ["-violetScreen", "home"]), ("sign", ["-violetScreen", "sign"]), ("install", ["-violetScreen", "install"]),
                   ("detail", ["-violetScreen", "detail"]), ("certificates", ["-violetScreen", "certificates"]),
                   ("sources", ["-violetTab", "1"]), ("browse", ["-violetTab", "2"]), ("settings", ["-violetTab", "3"])]:
    run("xcrun", "simctl", "terminate", udid, bundle, check=False)
    run("xcrun", "simctl", "launch", udid, bundle, "-hasCompletedOnboarding", "YES", *args)
    time.sleep(10)
    shoot(name)
run("xcrun", "simctl", "ui", udid, "appearance", "light")
run("xcrun", "simctl", "terminate", udid, bundle, check=False)
run("xcrun", "simctl", "launch", udid, bundle, "-hasCompletedOnboarding", "YES", "-violetScreen", "home")
time.sleep(10)
shoot("home-light")
