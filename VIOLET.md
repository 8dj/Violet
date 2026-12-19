# Violet for iOS

Independent modification of SideStore and AltStore, distributed under the repository's AGPL-3.0 license. The original authors' credits and source history remain intact. Violet adds local certificate signing and a new icon. Development assisted by Codex.

## Build

Enable GitHub Actions on your fork after reviewing its workflows. Push to `violet/certificate-signing` to start **Build Violet IPA**. Manual dispatch becomes available once the workflow is on the default branch. Download the artifact **Violet-resign-required**. It contains an ad hoc placeholder signature only. Use your usual sideloading tool to sign and install Violet initially. Include the widget and app groups when provisioning it. Never put a certificate, password or pairing file in GitHub.

## Sign and install

The usual **My Apps → +** workflow remains available. For local signing, open **Settings → Certificate Manager**. Choose a trusted unencrypted IPA, P12, password and the matching mobileprovision files. Use exact bundle IDs, including one profile per app extension. Wildcard profiles and changing app IDs are unsupported. Optionally save your identity in the on-device Keychain. Enter your password each session. Tap **Sign App**, then **Save to Files** or **Install on This Device**.

Signing doesn't log into Apple. Save before closing the sheet. Installation requires working device pairing and its normal device connection. Only use profiles authorized for the device. App Store distribution profiles won't install directly. iOS verifies trust, revocation, entitlements and device eligibility. Certificate installs are separate from the Apple ID refresh database and do not automatically renew.

## Device checks

- Cancel pairing and verify local signing and Files export with a matching test identity.
- Try a wrong password, expired profile and missing extension profile. Each should fail before installation.
- On a paired device, install a test app and verify it launches. Confirm the usual account-based import and refresh still work.
