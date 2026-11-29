# iPhone 6s jailbreak recovery inventory

Historical evidence: September 24, 2026. Current recovery evidence: November 29, 2026. This document is an inventory, not an installer. It does not establish that every historical package remains available, licensed, or compatible. The original bootstrap and complete package database have not been recovered. No package is installed by this commit.

- 67 historical package owners identified from tweak library records.
- 11 packages confirmed installed during the recovery, excluding transitive dependencies.
- CircleApps15 was associated with previous SpringBoard crashes; no verified repair exists.
- IPonCC recovered after obtaining the original CCSupport package.
- OpenSSH CC Toggle remains blocked by an unresolved dependency. TrollStore launch remains unresolved.

## Package inventory

| Package identifier | Historical version | Confirmed restored version | Status | Historical libraries |
|---|---|---|---|---|
| com.0xkuj.3dappversionspoofer | Unknown | Not verified | Historical record; original source and compatibility unverified | 3DAppVersionSpoofer.dylib |
| com.0xkuj.iparanger | Unknown | 2.3.1 | Restored; installed state confirmed | Not recorded |
| com.cannathea.afc2d-arm64 | Unknown | Not verified | Historical record; original source and compatibility unverified | afc2dService.dylib |
| com.cureux.cc26 | Unknown | Not verified | Historical record; original source and compatibility unverified | CC26.dylib |
| com.cydiageek.chargingbanner | Unknown | 1.0.0 | Restored; installed state confirmed | ChargingBanner.dylib |
| com.cydiageek.downloadpercent | 1.0.0 | Not verified | Historical record; original source and compatibility unverified | DownloadPercent.dylib |
| com.dave1482.powerapp | Unknown | 7.0 | Restored; installed state confirmed | Not recorded |
| com.hoangdus.speedster | 2.1.2 | Not verified | Historical record; original source and compatibility unverified | Speedster.dylib |
| com.iamdega.mginspector | Unknown | 1.0.0 | Restored; installed state confirmed | Not recorded |
| com.icraze.keepmyjb | Unknown | Not verified | Historical record; original source and compatibility unverified | KeepMyJB.dylib |
| com.michaelmelita1.interactivesiri | 0.3 | Not verified | Historical record; original source and compatibility unverified | InteractiveSiri.dylib |
| com.michaelmelita1.little16 | 0.0.9 | Not verified | Historical record; original source and compatibility unverified | Little16.dylib |
| com.nahtedetihw.airpodscompanion | Unknown | Not verified | Historical record; original source and compatibility unverified | AirpodsCompanion.dylib |
| com.nightvibes.misaka15compat | 0.1.0 | Not verified | Historical record; original source and compatibility unverified | Misaka15Compat.dylib |
| com.opa334.altlist | 1.0.11 | Not verified | Historical record; original source and compatibility unverified | Not recorded |
| com.opa334.ccsupport | Unknown | 1.3.13-2 | Restored; installed state confirmed | CCSupport.dylib |
| com.opa334.cranelite | 1.3.18-2 | Not verified | Historical record; original source and compatibility unverified | Crane.dylib, CraneSB.dylib, CraneSupport.dylib |
| com.opa334.libsandy | Unknown | Not verified | Historical record; original source and compatibility unverified | SandyProxy.dylib |
| com.ps.chatgptweblegacycompat | Unknown | Not verified | Historical record; original source and compatibility unverified | ChatGPTWebLegacyCompat.dylib |
| com.ps.gboardall | Unknown | Not verified | Historical record; original source and compatibility unverified | GboardAll.dylib |
| com.ps.polyfills | 2.32.0 | Not verified | Historical record; original source and compatibility unverified | Polyfills.dylib |
| com.ps.polyfillsregexp | 1.3.1 | Not verified | Historical record; original source and compatibility unverified | Not recorded |
| com.rpetrich.rocketbootstrap | Unknown | Not verified | Historical record; original source and compatibility unverified | RocketBootstrap.dylib |
| com.ryannair05.cylinder | 1.1.2 | 1.1.2 | Restored; installed state confirmed | Cylinder.dylib |
| com.spark.libsparkapplist | Unknown | Not verified | Historical record; original source and compatibility unverified | SparkAppListSB.dylib |
| com.spark.snowboard | Unknown | Not verified | Historical record; original source and compatibility unverified | AAASnowBoardStub.dylib, Snowboard.dylib |
| com.sugiuta.circleapps15 | 1.0.2 | Not verified | Hold: prior SpringBoard crash association; root cause unconfirmed | CircleAppsiPad.dylib, CircleAppsiPhone.dylib |
| com.tigisoftware.appdatamanager | Unknown | Not verified | Historical record; original source and compatibility unverified | ct_AppsManagerCrack.dylib |
| com.tigisoftware.filza | Unknown | Not verified | Historical record; original source and compatibility unverified | ct_FilzaCrack.dylib |
| ellekit | 1.2 | 1.1.3 | Restored; installed state confirmed | Not recorded |
| git | Unknown | 2.39.1 | Restored; installed state confirmed | Not recorded |
| idevicerestore | Unknown | 1.0.0+git20220628.7d622d9 | Restored; installed state confirmed | Not recorded |
| me.tomt000.stageduo | Unknown | Not verified | Historical record; original source and compatibility unverified | DynamicStage.dylib, StageDaemon.dylib |
| net.limneos.libbulletin | Unknown | Not verified | Historical record; original source and compatibility unverified | libbulletin.dylib |
| net.limneos.nfcwriterx-rootless | Unknown | Not verified | Historical record; original source and compatibility unverified | NFCSpringBoard.dylib, NFCWriterDaemon.dylib, ct_NFCWriterXSCrack.dylib |
| preferenceloader | 2.2.8 | 2.2.6-1 | Restored; installed state confirmed | PreferenceLoader.dylib |
| u.blanxd.iponcc | Unknown | 1.6 | Restored; installed state confirmed | Not recorded |
| ws.hbang.common | 2.0 | Not verified | Historical record; original source and compatibility unverified | CepheiSpringBoard.dylib |
| xyz.cypwn.appdata | Unknown | Not verified | Historical repack; obtain legitimate original if available | AppData.dylib |
| xyz.cypwn.applist | Unknown | Not verified | Historical repack; obtain legitimate original if available | AppList.dylib |
| xyz.cypwn.appstoretrollern | Unknown | Not verified | Historical repack; obtain legitimate original if available | appstoretroller.dylib |
| xyz.cypwn.appsyncunified | Unknown | Not verified | Historical repack; obtain legitimate original if available | AppSyncUnified-FrontBoard.dylib, AppSyncUnified-installd.dylib |
| xyz.cypwn.arthurbrowserpro | Unknown | Not verified | Historical repack; obtain legitimate original if available | ArthurBrowserPro.dylib |
| xyz.cypwn.autorc | Unknown | Not verified | Historical repack; obtain legitimate original if available | AutoRevenueCat.dylib |
| xyz.cypwn.carbridge13 | Unknown | Not verified | Historical repack; obtain legitimate original if available | CarBridge.dylib, CarBridgeDashboard.dylib |
| xyz.cypwn.choicy | 1.5.3-2 | Not verified | Historical repack; obtain legitimate original if available | Choicy.dylib, ChoicySB.dylib |
| xyz.cypwn.choicylauncher | 0.0.2 | Not verified | Historical repack; obtain legitimate original if available | ChoicyMenu.dylib |
| xyz.cypwn.cydown | Unknown | Not verified | Historical repack; obtain legitimate original if available | CyDown.dylib, CyDownDebGetter.dylib, CyDownPP.dylib |
| xyz.cypwn.eneko | Unknown | Not verified | Historical repack; obtain legitimate original if available | Eneko.dylib |
| xyz.cypwn.erika | Unknown | Not verified | Historical repack; obtain legitimate original if available | Erika.dylib |
| xyz.cypwn.explosiveicons | 1.1.1 | Not verified | Historical repack; obtain legitimate original if available | ExplosiveIcons.dylib |
| xyz.cypwn.exsto15 | 0.0.9 | Not verified | Historical repack; obtain legitimate original if available | Exsto15.dylib |
| xyz.cypwn.filzacrackrootless | Unknown | Not verified | Historical repack; obtain legitimate original if available | FilzaCrack.dylib |
| xyz.cypwn.fivecolumnscc | 1.0~beta4 | Not verified | Historical repack; obtain legitimate original if available | FiveColumnsCC.dylib |
| xyz.cypwn.icleanerpro | Unknown | Not verified | Historical repack; obtain legitimate original if available | ct_iCleanerProCrack.dylib |
| xyz.cypwn.icleanerprocrack | Unknown | Not verified | Historical repack; obtain legitimate original if available | iCleanerProCrack.dylib |
| xyz.cypwn.ipad2phone | Unknown | Not verified | Historical repack; obtain legitimate original if available | ipad2phone.dylib |
| xyz.cypwn.limneos | Unknown | Not verified | Historical repack; obtain legitimate original if available | LimneosCrack.dylib |
| xyz.cypwn.macosnotifications | Unknown | Not verified | Historical repack; obtain legitimate original if available | MacOSNotifications.dylib |
| xyz.cypwn.macpass | Unknown | Not verified | Historical repack; obtain legitimate original if available | MacPass.dylib |
| xyz.cypwn.nazuna | 1.0k | Not verified | Historical repack; obtain legitimate original if available | 0nazuna.dylib, Nazuna.dylib |
| xyz.cypwn.nebbs | Unknown | Not verified | Historical repack; obtain legitimate original if available | 1NebbsCrack.dylib |
| xyz.cypwn.satella | Unknown | Not verified | Historical repack; obtain legitimate original if available | Satella.dylib |
| xyz.cypwn.sentinel | Unknown | Not verified | Historical repack; obtain legitimate original if available | Sentinel.dylib |
| xyz.cypwn.settingsbuttons | Unknown | Not verified | Historical repack; obtain legitimate original if available | SettingsButtons.dylib |
| xyz.cypwn.snail | Unknown | Not verified | Historical repack; obtain legitimate original if available | 0Snail.dylib |
| xyz.cypwn.sonus15 | Unknown | Not verified | Historical repack; obtain legitimate original if available | Sonus15.dylib |
| xyz.cypwn.spotify | Unknown | Not verified | Historical repack; obtain legitimate original if available | EeveeSpotify.dylib |
| xyz.cypwn.stella | 1.1.5 | Not verified | Historical repack; obtain legitimate original if available | Stella.dylib |
| xyz.cypwn.stopautolaunchapps | Unknown | Not verified | Historical repack; obtain legitimate original if available | 0Hello3Q.dylib |
| xyz.cypwn.systemmemoryresetfix | Unknown | Not verified | Historical repack; obtain legitimate original if available | mmaintenanced_hook.dylib |
| xyz.cypwn.tweakhub | Unknown | Not verified | Historical repack; obtain legitimate original if available | TweakHub.dylib |
| xyz.cypwn.vol15 | Unknown | Not verified | Historical repack; obtain legitimate original if available | Vol15.dylib |
| xyz.cypwn.waktos2 | 1.0 | Not verified | Historical repack; obtain legitimate original if available | Waktos.dylib |
| xyz.cypwn.webkitcompat | Unknown | Not verified | Historical repack; obtain legitimate original if available | WebKitCompat.dylib |
| xyz.cypwn.xinam1ne | Unknown | Not verified | Historical repack; obtain legitimate original if available | Xinam1ne.dylib |

## Evidence

- [Historical ownership records](https://github.com/NightVibes33/Codex-DEB-Test/actions/runs/36011097286)
- [Historical package versions](https://github.com/NightVibes33/Codex-DEB-Test/actions/runs/36012412504)
- [Historical dependency versions](https://github.com/NightVibes33/Codex-DEB-Test/actions/runs/36015033178)
- [First restore](https://github.com/NightVibes33/Codex-DEB-Test/actions/runs/46231487405)
- [Second restore](https://github.com/NightVibes33/Codex-DEB-Test/actions/runs/46231839099)
- [CCSupport and IPonCC restore](https://github.com/NightVibes33/Codex-DEB-Test/actions/runs/46232032834)

Preserve existing personal data and saved package files. Do not blindly reinstall old packages associated with crashes, replace working SSH packages, or disable package verification. Obtain legitimate original packages from their developers and check firmware compatibility.
