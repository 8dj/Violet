"""Builds Violet for the simulator, signs and installs test apps through its real code, checks the
on-device HTTPS server, and photographs the main screens."""
import base64, json, os, platform, plistlib, re, shutil, subprocess, sys, time, zipfile
from pathlib import Path

root = Path(__file__).resolve().parents[2]
work = Path(os.environ["RUNNER_TEMP"])
problems = []


def run(*args, check=True):
    done = subprocess.run([str(a) for a in args], capture_output=True, text=True)
    if check and done.returncode:
        print("command failed:", args, done.stdout[-1500:], done.stderr[-1500:])
        sys.exit(1)
    return done.stdout


def expect(ok, text):
    print(("ok: " if ok else "FAILED: ") + text, flush=True)
    if not ok:
        problems.append(text)


os.chdir(root)
subprocess.run("git -C Dependencies/SideSign apply ../../scripts/violet-wildcards.patch", shell=True, check=True)
devices = json.loads(run("xcrun", "simctl", "list", "devices", "available", "-j"))["devices"]
phones = [d for runtime in sorted(devices) for d in devices[runtime] if "iPhone" in d["name"]]
phone = next((d for d in reversed(phones) if d["name"].endswith("Pro")), phones[-1])
print("Using", phone["name"], next(r for r in devices if phone in devices[r]))
udid = phone["udid"]
subprocess.run(["xcrun", "simctl", "boot", udid])
start = time.time()


def build(*extra):
    with open(work / "sim.log", "w") as log:
        return subprocess.call(["xcodebuild", "-project", "AltStore.xcodeproj", "-scheme", "SideStore", "-configuration", "Debug", "-sdk",
                                "iphonesimulator", "-destination", f"id={udid}", "-derivedDataPath", str(work / "DD"), "CODE_SIGN_IDENTITY=-",
                                "DEVELOPMENT_TEAM=XYZ0123456", "ORG_IDENTIFIER=com.SideStore", "AD_HOC_CODE_SIGNING_ALLOWED=YES", "COMPILER_INDEX_STORE_ENABLE=NO",
                                "-skipPackagePluginValidation", "-skipMacroValidation", *extra, "build"], stdout=log, stderr=log)


stubs = work / "DD/stubs.o"
flags = [f"OTHER_LDFLAGS=$(inherited) {stubs}"] if stubs.exists() else []
code = build(*flags)
if code and platform.machine() == "x86_64":
    # SideStore's device libraries have no Intel simulator version. Violet never calls them on iOS, so empty stand-ins are enough here.
    names = sorted(set(re.findall(r'^\s+"_([A-Za-z0-9_]+)", referenced from:', (work / "sim.log").read_text(errors="replace"), re.M)))
    if names:
        print("Standing in for", len(names), "device functions")
        source = work / "stubs.c"
        known = set((work / "DD/stubs.txt").read_text().split()) if (work / "DD/stubs.txt").exists() else set()
        known.update(names)
        (work / "DD/stubs.txt").write_text("\n".join(sorted(known)))
        source.write_text("#include <stdlib.h>\n#pragma clang diagnostic ignored \"-Wincompatible-library-redeclaration\"\n" + "".join(f"void {n}(void) {{ abort(); }}\n" for n in sorted(known)))
        subprocess.run(["xcrun", "-sdk", "iphonesimulator", "clang", "-target", "x86_64-apple-ios15.0-simulator", "-c", source, "-o", stubs], check=True)
        code = build(f"OTHER_LDFLAGS=$(inherited) {stubs}")
print("build took", int(time.time() - start), "s")
if code:
    lines = (work / "sim.log").read_text(errors="replace").splitlines()
    for line in sorted({l for l in lines if "error:" in l or l.startswith("ld:") or "referenced from:" in l})[:60]:
        print("::error::" + line[:400])
    print("\n".join(l[:300] for l in lines[-15:]))
    sys.exit(1)
app = work / "DD/Build/Products/Debug-iphonesimulator/SideStore.app"
bundle = plistlib.loads((app / "Info.plist").read_bytes())["CFBundleIdentifier"]

# A throwaway certificate, profile and three small apps.
lab = work / "lab"
shutil.rmtree(lab, ignore_errors=True)
lab.mkdir()
os.chdir(lab)
subprocess.run("""openssl req -x509 -newkey rsa:2048 -nodes -days 300 -keyout key.pem -out cert.pem \
  -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" -addext "basicConstraints=critical,CA:false" \
  -subj "/UID=TESTTEAM01/CN=Apple Development: Violet Test (TESTTEAM01)/OU=TESTTEAM01/O=Violet Test/C=US" 2>/dev/null
openssl pkcs12 -export -inkey key.pem -in cert.pem -out test.p12 -passout pass:test
openssl x509 -in cert.pem -outform der -out cert.der
echo 'int main(void){return 0;}' > app.c && xcrun clang app.c -Wl,-headerpad,0x400 -o App""", shell=True, check=True)
import datetime as d, uuid
now = d.datetime.now(d.timezone.utc).replace(tzinfo=None, microsecond=0)
profile = {"Name": "Test", "UUID": str(uuid.uuid4()).upper(), "TeamIdentifier": ["TESTTEAM01"], "TeamName": "Violet Test", "CreationDate": now - d.timedelta(days=1),
           "ExpirationDate": now + d.timedelta(days=214), "ProvisionedDevices": ["TEST"], "DeveloperCertificates": [Path("cert.der").read_bytes()],
           "Entitlements": {"application-identifier": "TESTTEAM01.*", "com.apple.developer.team-identifier": "TESTTEAM01", "get-task-allow": True, "keychain-access-groups": ["TESTTEAM01.*"]}}
run("xcrun", "simctl", "bootstatus", udid, "-b")
run("xcrun", "simctl", "install", udid, app)
box = Path(run("xcrun", "simctl", "get_app_container", udid, bundle, "data").strip())
test = box / "Documents/VioletTest"
test.mkdir(parents=True, exist_ok=True)
(test / "good.mobileprovision").write_bytes(b"\x30\x80" + plistlib.dumps(profile) + b"\x00")
# The kind resellers sell: made for one app, and Violet itself already uses that app's ID.
single = {**profile, "Entitlements": {**profile["Entitlements"], "application-identifier": "TESTTEAM01." + bundle}}
(test / "single.mobileprovision").write_bytes(b"\x30\x80" + plistlib.dumps(single) + b"\x00")
shutil.copy("test.p12", test)
icons = root / "AltStore/Resources/Icons.xcassets/Modern"
for file, name, ident, version, icon in [("A", "Notes Plus", "com.example.notes", "2.4.1", "Sky"), ("B", "Pixel Player", "com.example.player", "1.9", "Starburst"),
                                         ("C", "Chess Club", "com.example.chess", "3.1", "Vista")]:
    info = {"CFBundleIdentifier": ident, "CFBundleExecutable": "App", "CFBundleName": name, "CFBundleDisplayName": name, "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": version, "CFBundleVersion": "12", "MinimumOSVersion": "15.0", "CFBundleIcons": {"CFBundlePrimaryIcon": {"CFBundleIconFiles": ["AppIcon60x60"]}}}
    with zipfile.ZipFile(test / f"{file}.ipa", "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("Payload/App.app/Info.plist", plistlib.dumps(info))
        z.write("App", "Payload/App.app/App")
        z.write(icons / f"{icon}.imageset/{icon}.png", "Payload/App.app/AppIcon60x60@2x.png")

out = root / "screens"
out.mkdir(exist_ok=True)


def crash_report():
    time.sleep(6)
    reports = sorted((Path.home() / "Library/Logs/DiagnosticReports").glob("SideStore*.ips"), key=lambda f: f.stat().st_mtime)
    if not reports:
        print("no crash report found")
        return
    body = reports[-1].read_text(errors="replace")
    try:
        crash = json.loads(body.split("\n", 1)[1])
        print("CRASH", crash.get("exception"), crash.get("termination"), crash.get("asi"))
        for frame in crash["threads"][crash.get("faultingThread", 0)]["frames"][:30]:
            print("  ", crash["usedImages"][frame["imageIndex"]].get("name"), frame.get("symbol"), frame.get("sourceFile"), frame.get("sourceLine"))
    except Exception as error:
        print("unreadable report", error, body[:2000])


def alive(text):
    running = bundle in run("xcrun", "simctl", "spawn", udid, "launchctl", "list")
    expect(running, f"Violet is still running: {text}")
    if not running:
        crash_report()


def launch(*args, wait=8, limit=90):
    run("xcrun", "simctl", "terminate", udid, bundle, check=False)
    (test / "result.txt").unlink(missing_ok=True)
    run("xcrun", "simctl", "launch", udid, bundle, "-violetFakeInstall", "YES", *args)
    text = ""
    for _ in range(limit):
        time.sleep(1)
        text = (test / "result.txt").read_text() if (test / "result.txt").exists() else ""
        if text.endswith("done"):
            break
    else:
        expect(False, f"Violet finished launching with {args}")
        crash_report()
    time.sleep(wait)
    if len(text) > 4:
        print(text, flush=True)
    alive(" ".join(args) or "plain launch")
    return text


def shoot(name):
    file = out / f"{name}.png"
    run("xcrun", "simctl", "io", udid, "screenshot", file)
    small = work / f"{name}.jpg"
    run("sips", "-s", "format", "jpeg", "-s", "formatOptions", "70", "--resampleWidth", "560", file, "--out", small)
    print(f"SHOT {name} " + base64.b64encode(small.read_bytes()).decode(), flush=True)


run("xcrun", "simctl", "ui", udid, "appearance", "dark")
run("xcrun", "simctl", "status_bar", udid, "override", "--time", "9:41", "--batteryLevel", "100")
launch()
shoot("01-empty")
text = launch("-violetSeed", "YES")
shoot("02-apps")
expect(text.count("ok: ") == 5 and "FAILED" not in text, "Violet and three apps signed, installed and refreshed through Violet's own code")
expect("com.example.notes true" in text, "Violet keeps its copy of each app")
text = launch("-violetVault", "YES", wait=2)
expect(text.count(": true") == 5 and "FAILED" not in text, "certificates move over from Beta 10, stay locked and survive a cleared Keychain")
text = launch("-violetSeed", "YES", "-violetOneApp", "YES", wait=3)
shoot("24-one-app-profile")
expect(text.count("ok: ") == 5 and "FAILED" not in text and "com.example.player true" in text, "a one-app profile installs Violet and other apps under their own IDs")
launch("-violetTab", "3", "-violetScreen", "certificates", wait=3)
shoot("25-one-app-certificate")
launch("-violetScreen", "setup", "-violetStageTrust", "YES", wait=4)
shoot("26-setup-last-step")
text = launch("-violetSource", "YES", "-violetTab", "1")
shoot("03-sources")
expect("source: Violet" in text and "error=none" in text, "Violet's own source loads")

launch("-violetScreen", "setup", wait=3)
shoot("06-setup")
launch("-violetTab", "1", "-violetScreen", "recommended", wait=14)
shoot("18-recommended")
text = launch("-violetStore", "YES", wait=3, limit=420)
shoot("19-store-apps")
failures = [line for line in text.splitlines() if line.startswith("FAILED")]
print("::warning::" + " | ".join(failures) if failures else "every recommended source works")
expect(text.count("ok: ") >= 4, "apps from real sources download, sign and install")
expect("update=true" not in text, "a freshly installed app doesn't ask for an update")
launch("-violetTab", "1", wait=3)
shoot("20-sources-full")

text = launch("-violetServe", "YES", "-violetTab", "3", "-violetScreen", "method")
shoot("04-method")
urls = dict(line.split(": ", 1) for line in text.splitlines() if ": " in line)
expect(urls.get("trusted") == "false", "a new certificate isn't trusted yet")
expect(urls.get("installed") == "false", "a profile that isn't installed isn't mistaken for one that is")
expect(urls.get("valid with its own root") == "true", "the certificate chain is valid")
if "manifest" in urls:
    subprocess.run(["openssl", "x509", "-inform", "der", "-in", test / "root.cer", "-out", "root.pem"], check=True)
    print(run("openssl", "x509", "-in", "root.pem", "-noout", "-text", check=False)[:1400])
    got = subprocess.run(["curl", "-sS", "--cacert", "root.pem", urls["manifest"]], capture_output=True)
    print(got.stdout.decode(errors="replace")[:900], got.stderr.decode()[:500])
    item = plistlib.loads(got.stdout)["items"][0] if got.stdout else {}
    expect(bool(item) and item["assets"][0]["url"] == urls["package"], "manifest served over trusted HTTPS")
    got = subprocess.run(["curl", "-sS", "--cacert", "root.pem", urls["package"]], capture_output=True)
    expect(got.stdout == (test / "A.ipa").read_bytes(), "IPA served over trusted HTTPS")
    refused = subprocess.run(["curl", "-sS", urls["manifest"]], capture_output=True)
    expect(refused.returncode != 0, "HTTPS is refused without the profile")
    got = subprocess.run(["curl", "-sSi", urls["profile"]], capture_output=True).stdout
    expect(b"application/x-apple-aspen-config" in got and b"com.apple.security.root" in got, "profile download works")
    run("xcrun", "simctl", "keychain", udid, "add-root-cert", test / "root.cer")
    text = launch("-violetServe", "YES", "-violetTab", "3", "-violetScreen", "method")
    expect("installed: true" in text, "Violet can tell the profile is installed")
    expect("trusted: true" in text, "Violet notices once the profile is trusted")
    shoot("05-method-ready")
for name, args in [("07-options", ["-violetScreen", "options"]), ("08-error", ["-violetScreen", "error"]),
                   ("09-browse", ["-violetTab", "2"]), ("10-detail", ["-violetTab", "2", "-violetScreen", "detail"]), ("11-settings", ["-violetTab", "3"]),
                   ("12-certificates", ["-violetTab", "3", "-violetScreen", "certificates"]), ("13-icons", ["-violetTab", "3", "-violetScreen", "icons"]), ("21-settings-bottom", ["-violetTab", "3", "-violetScreen", "bottom"]), ("22-credits", ["-violetTab", "3", "-violetScreen", "credits"]), ("23-log", ["-violetTab", "3", "-violetScreen", "log"])]:
    launch(*args, wait=3)
    shoot(name)
run("xcrun", "simctl", "ui", udid, "appearance", "light")
for name, args in [("14-apps-light", []), ("15-sources-light", ["-violetTab", "1"]), ("16-settings-light", ["-violetTab", "3"]), ("17-certificates-light", ["-violetTab", "3", "-violetScreen", "certificates"])]:
    launch(*args, wait=3)
    shoot(name)
for text in problems:
    print("::error::" + text)
sys.exit(1 if problems else 0)
