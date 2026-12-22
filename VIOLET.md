# Violet for iOS

Violet signs IPA files with your own certificate and installs them on your iPhone. No computer, Apple ID or pairing file.

It is a modified version of SideStore, which is based on AltStore, and is distributed under the same AGPL-3.0 license. The original authors' credits and history remain intact.

## How it works

1. **My Apps → +** picks an IPA. Hold **+** to install from a link, change an app first, or sign without installing.
2. Violet signs it with the certificate saved in **Settings → Certificates**. The P12, its password and the profiles stay in the device's Keychain.
3. iOS downloads the signed app from Violet itself and asks to install it.

iOS only accepts an install from a connection it trusts. On the first install Violet offers a profile holding a certificate made on that device. Its signing key is thrown away as soon as it has been used once, so the profile can't vouch for anything else. People who skip it can use a website instead, which receives the app's name, ID and version but never the app.

## Source

`https://raw.githubusercontent.com/8dj/Violet/source/apps.json` lists Violet's releases. It lives on the `source` branch.

## Build

Pushing to a `build/violet-*` branch builds an unsigned IPA on GitHub Actions. Pushing to `screens/*` runs Violet in a simulator, signs and installs test apps with a throwaway certificate, checks the on-device server and saves screenshots. Never put a certificate, password or profile in the repository.
