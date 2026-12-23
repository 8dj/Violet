import Foundation
import SideSign

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
func check(_ value: Bool, _ message: String) { if !value { print("FAILED: \(message)"); exit(1) } else { print("ok: \(message)") } }
func fails(_ message: String, _ work: () async throws -> Void) async {
    do { try await work(); check(false, message) } catch { check(true, "\(message) → \(error.localizedDescription)") }
}

let p12 = try Data(contentsOf: file("test.p12"))
let good = try Data(contentsOf: file("good.mobileprovision"))
let old = try Data(contentsOf: file("old.mobileprovision"))
var options = VioletOptions()
options.id = "com.example.clone"
options.name = "Renamed"
options.minimum = "14.0"
options.fileSharing = true

let result = try await VioletSigning.sign(ipa: file("App.ipa"), p12: p12, password: "test", profiles: [old, good],
                                          options: options, tweaks: [file("tweak.dylib"), file("ellekit.dylib"), file("extra.deb")])
print("notes:", result.notes)
check(result.bundle == "com.example.clone" && result.origin == "com.example.app", "bundle ID changed and original remembered")
let out = file("out")
let app = try VioletSigning.unpack(result.url, into: out)
let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Info.plist")), format: nil) as! [String: Any]
check(info["CFBundleDisplayName"] as? String == "Renamed", "renamed")
check(info["MinimumOSVersion"] as? String == "14.0", "minimum iOS changed")
check(info["UISupportedDevices"] == nil, "device limit removed")
check(info["UIFileSharingEnabled"] as? Bool == true, "file sharing on")
check(!FileManager.default.fileExists(atPath: app.appendingPathComponent("Watch").path), "Watch app removed")
let schemes = (info["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
check(schemes == ["demo", "sidestore-com.example.clone"], "old markers replaced, the app's own links kept")
check((info["UTExportedTypeDeclarations"] as? [[String: Any]])?.last?["UTTypeIdentifier"] as? String == "io.sidestore.Installed.com.example.clone", "installed marker added")
let bundle = ALTApplication(fileURL: app)!
check(bundle.appExtensions.map(\.bundleIdentifier) == ["com.example.clone.share"], "covered extension kept and renamed")
check(bundle.entitlements["application-identifier"] as? String == "TESTTEAM01.com.example.clone", "app entitlement is concrete")
check(bundle.appExtensions.first!.entitlements["application-identifier"] as? String == "TESTTEAM01.com.example.clone.share", "extension entitlement is concrete")
let libraries = try VioletMachO.libraries(Data(contentsOf: bundle.executableURL!))
check(libraries.contains("@executable_path/Frameworks/tweak.dylib") && libraries.contains("@executable_path/Frameworks/packed.dylib"), "tweaks linked")
let linked = try VioletMachO.libraries(Data(contentsOf: app.appendingPathComponent("Frameworks/tweak.dylib")))
check(linked.contains("@loader_path/ellekit.dylib"), "Substrate dependency redirected")
check(FileManager.default.fileExists(atPath: app.appendingPathComponent("Extra.bundle/info.txt").path), "tweak resources copied")

// Reinstalling starts from the unpacked copy Violet kept.
let kept = file("kept/App.app")
var again = VioletOptions()
again.id = "com.example.clone"
_ = try await VioletSigning.sign(ipa: app, p12: p12, password: "test", profiles: [good], options: again) { signed in
    try FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: signed, to: kept)
}
let second = try PropertyListSerialization.propertyList(from: Data(contentsOf: kept.appendingPathComponent("Info.plist")), format: nil) as! [String: Any]
check((second["UTExportedTypeDeclarations"] as? [[String: Any]])?.count == 1 && second["CFBundleDisplayName"] as? String == "Renamed", "signing again keeps changes and adds nothing twice")

// Resellers often sell a profile made for one app. It still has to sign every other app, under that app's own ID.
let single = try Data(contentsOf: file("single.mobileprovision"))
let loose = file("loose/App.app")
let result2 = try await VioletSigning.sign(ipa: file("App.ipa"), p12: p12, password: "test", profiles: [single], options: VioletOptions()) { signed in
    try FileManager.default.createDirectory(at: loose.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: signed, to: loose)
}
let other = ALTApplication(fileURL: loose)!
check(result2.bundle == "com.example.app" && other.bundleIdentifier == "com.example.app", "one-app profile keeps the app's own ID")
check(other.entitlements["application-identifier"] as? String == "TESTTEAM01.com.reseller.only", "one-app profile's identifier is what gets signed")
check(other.entitlements["keychain-access-groups"] as? [String] == ["TESTTEAM01.com.example.app"], "each app gets its own keychain group")
check(other.appExtensions.isEmpty, "extensions the one-app profile can't cover are left out")

await fails("wrong password") { _ = try await VioletSigning.sign(ipa: file("App.ipa"), p12: p12, password: "no", profiles: [good], options: options) }
await fails("only an expired profile") { _ = try await VioletSigning.sign(ipa: file("App.ipa"), p12: p12, password: "test", profiles: [old], options: options) }
var other = options
other.id = "org.other.app"
await fails("uncovered bundle ID") { _ = try await VioletSigning.sign(ipa: file("App.ipa"), p12: p12, password: "test", profiles: [good], options: other) }
await fails("tweak without its hooking library") {
    _ = try await VioletSigning.sign(ipa: file("App.ipa"), p12: p12, password: "test", profiles: [good], options: options, tweaks: [file("tweak.dylib")])
}

// Serve the signed file exactly as the phone does and read it back.
let server = try VioletServer(file: result.url) { _ in }
try await server.run()
let original = try Data(contentsOf: result.url)
let (whole, response) = try await URLSession.shared.data(from: server.package)
check((response as? HTTPURLResponse)?.statusCode == 200 && whole == original, "installer serves the whole IPA")
var range = URLRequest(url: server.package)
range.setValue("bytes=10-19", forHTTPHeaderField: "Range")
let (part, partial) = try await URLSession.shared.data(for: range)
check((partial as? HTTPURLResponse)?.statusCode == 206 && part == original.subdata(in: 10..<20), "installer serves ranges")
let (_, wrong) = try await URLSession.shared.data(from: server.base.appendingPathComponent("app.ipa"))
check((wrong as? HTTPURLResponse)?.statusCode == 404, "installer hides the IPA without its token")
let manifest = try VioletServer.manifest(service: "https://api.palera.in/genPlist", package: server.package, bundle: result.bundle, name: "A & B+", version: "1.0")
do {
    let (data, _) = try await URLSession.shared.data(from: manifest)
    let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    let item = (plist?["items"] as? [[String: Any]])?.first
    let url = (item?["assets"] as? [[String: Any]])?.first { $0["kind"] as? String == "software-package" }?["url"] as? String
    print("manifest:", String(decoding: data, as: UTF8.self))
    if url != server.package.absoluteString { print("::warning::Install service returned an unexpected manifest") } else { print("ok: install service manifest") }
} catch { print("::warning::Install service unavailable: \(error.localizedDescription)") }
try FileManager.default.copyItem(at: app, to: file("Signed.app"))
