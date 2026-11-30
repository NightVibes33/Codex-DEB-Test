# BundleVault15

Native UIKit rootless app for iOS 15+. Reads available app bundle metadata from system, jailbreak and installed-app bundle directories. Access depends on the app's actual filesystem permissions. No additional sandbox escape, entitlement bypass, account data or app data container access is implemented.

The list is read-only. Import your own unencrypted .app directory using Files, then export its Payload archive as IPA or TIPA. Export does not decrypt binaries, modify signing, bypass FairPlay, or authorize downloads. A TIPA is the same archive structure with a different extension; compatibility with TrollStore is not guaranteed. Requires Procursus zip.

Build with Theos and a suitable iOS SDK: make package. Install the resulting rootless DEB with your package manager and refresh icon registration if needed. Source only until compiled and tested. Do not install packages from untrusted sources.

Validation on an actual iOS 15 device: check list visibility, import an authorized unencrypted developer .app, export both suffixes, verify archive layout and contents, reject encrypted and malformed executable fixtures, and confirm that no installed app or personal data is modified.
