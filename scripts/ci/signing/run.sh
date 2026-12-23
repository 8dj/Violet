#!/bin/bash
# Builds a throwaway certificate, profile, app and tweaks, then signs them with Violet's code.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; root="$here/../../.."
work="$(mktemp -d)"; cd "$work"
cp "$root"/AltStore/Violet/{Signing,VioletIdentity,VioletTweaks,VioletServer,VioletTrust}.swift "$here/Sources/SigningCheck/"

openssl req -x509 -newkey rsa:2048 -nodes -days 30 -keyout key.pem -out cert.pem \
  -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" -addext "basicConstraints=critical,CA:false" \
  -subj "/UID=TESTTEAM01/CN=Apple Distribution: Violet Test (TESTTEAM01)/OU=TESTTEAM01/O=Violet Test/C=US" 2>/dev/null
openssl pkcs12 -export -inkey key.pem -in cert.pem -out test.p12 -passout pass:test
openssl x509 -in cert.pem -outform der -out cert.der
python3 - <<'P'
import plistlib,datetime as d,uuid
now=d.datetime.now(d.timezone.utc).replace(tzinfo=None,microsecond=0)
def profile(name,start,end,app="com.example.*"):
    p={"Name":name,"UUID":str(uuid.uuid4()).upper(),"TeamIdentifier":["TESTTEAM01"],"TeamName":"Violet Test","CreationDate":now+d.timedelta(days=start),
       "ExpirationDate":now+d.timedelta(days=end),"ProvisionedDevices":["TEST"],"DeveloperCertificates":[open("cert.der","rb").read()],
       "Entitlements":{"application-identifier":"TESTTEAM01."+app,"com.apple.developer.team-identifier":"TESTTEAM01","get-task-allow":False,"keychain-access-groups":["TESTTEAM01.*"]}}
    open(name+".mobileprovision","wb").write(b"\x30\x80"+plistlib.dumps(p)+b"\x00")
profile("good",-1,30); profile("old",-60,-1); profile("single",-1,30,"com.reseller.only")
def info(path,id,exe,**k):
    plistlib.dump({"CFBundleIdentifier":id,"CFBundleExecutable":exe,"CFBundleName":exe,"CFBundleShortVersionString":"1.0","CFBundleVersion":"1","MinimumOSVersion":"17.0",**k},open(path,"wb"))
import os
for f in ["Payload/App.app/PlugIns/Share.appex","Payload/App.app/PlugIns/Stray.appex","Payload/App.app/Watch/W.app","deb/Library/MobileSubstrate/DynamicLibraries","deb/Library/Application Support/Extra.bundle"]: os.makedirs(f)
info("Payload/App.app/Info.plist","com.example.app","App",UISupportedDevices=["iPhone99,1"],CFBundleURLTypes=[{"CFBundleURLSchemes":["demo","sidestore-old"]},{"CFBundleURLSchemes":["sidestore-com.example.app"]}])
info("Payload/App.app/PlugIns/Share.appex/Info.plist","com.example.app.share","Share")
info("Payload/App.app/PlugIns/Stray.appex/Info.plist","net.stray.widget","Stray")
info("Payload/App.app/Watch/W.app/Info.plist","com.example.app.watch","W")
open("deb/Library/Application Support/Extra.bundle/info.txt","w").write("hi")
P
echo '#include <stdio.h>
int main(void){puts("app ran");return 0;}' > app.c
echo '#include <stdio.h>
int hook(void){return 1;}' > hook.c
echo '#include <stdio.h>
int hook(void); __attribute__((constructor)) static void go(void){ if(hook()) puts("tweak loaded"); }' > tweak.c
echo '#include <stdio.h>
__attribute__((constructor)) static void go(void){ puts("deb tweak loaded"); }' > packed.c
# Real apps are page-aligned and normally have spare header space. This tiny one needs it added.
clang app.c -Wl,-headerpad,0x400 -o Payload/App.app/App
for x in Share Stray; do cp Payload/App.app/App "Payload/App.app/PlugIns/$x.appex/$x"; done
cp Payload/App.app/App Payload/App.app/Watch/W.app/W
clang -dynamiclib hook.c -install_name /Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate -o ellekit.dylib
clang -dynamiclib tweak.c ellekit.dylib -install_name /Library/MobileSubstrate/DynamicLibraries/tweak.dylib -o tweak.dylib
clang -dynamiclib packed.c -install_name /packed.dylib -o deb/Library/MobileSubstrate/DynamicLibraries/packed.dylib
(cd deb && COPYFILE_DISABLE=1 tar czf ../data.tar.gz .)
echo 2.0 > debian-binary; (cd /tmp && true)
python3 - <<'P'
out=b"!<arch>\n"
for n in ["debian-binary","data.tar.gz"]:
    b=open(n,"rb").read(); out+=f"{n:<16}{0:<12}{0:<6}{0:<6}{'100644':<8}{len(b):<10}`\n".encode()+b+(b"\n" if len(b)%2 else b"")
open("extra.deb","wb").write(out)
P
zip -qr App.ipa Payload
swift run --package-path "$here" SigningCheck "$work"

# The Mac's own tool must agree that nothing changed after signing. A test certificate isn't trusted, so ignore only that.
for item in "Signed.app/Frameworks/tweak.dylib" "Signed.app/PlugIns/Share.appex" "Signed.app"; do
  text="$(codesign --verify --strict --verbose=4 "$item" 2>&1 || true)"; echo "$text"
  # Any answer other than "fine" or "untrusted" is a failure, including ones this script does not know.
  echo "$text" | grep -qiE "NOT_TRUSTED|valid on disk" || { echo "codesign rejected $item"; exit 1; }
  if echo "$text" | grep -qiE "invalid signature|modified|missing|altered|not signed|unsealed|malformed"; then echo "codesign rejected $item"; exit 1; fi
done
codesign -dvv Signed.app 2>&1 | grep "TeamIdentifier=TESTTEAM01"
# Re-sign for this Mac only, then run it to prove the tweaks really load.
find Signed.app/Frameworks -name '*.dylib' -exec codesign -f -s - {} \;
codesign -f -s - Signed.app/App
./Signed.app/App | tee ran.txt
grep -q "app ran" ran.txt; grep -q "^tweak loaded" ran.txt; grep -q "deb tweak loaded" ran.txt
echo "Signing, tweak and installer checks passed"
