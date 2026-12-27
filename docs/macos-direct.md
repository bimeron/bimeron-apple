# Direct macOS distribution

Issue [#101](https://github.com/bimeron/bimeron-apple/issues/101) covers a separate Developer ID channel. The existing App Store and development recipes still use the app extension. The direct recipe builds for the native architecture and macOS 14 or later. Increment the integer build number for every replacement.

## Signing prerequisites

Use team `9K98XY9KHA` and two explicit identifiers.

| Bundle | Required capabilities |
| --- | --- |
| `com.noob-rp.bimeron.direct` | Network Extensions, System Extension installation, Keychain access to the team-prefixed host ID |
| `com.noob-rp.bimeron.direct.packet` | Network Extensions |

Both Developer ID profiles must authorize `packet-tunnel-provider-systemextension` and the selected Developer ID Application certificate. The signing Mac must hold its private key. Use Keychain Access to create a certificate signing request if the Account Holder needs to issue the certificate remotely. Only the public request and certificate need to travel. Do not revoke an existing certificate to work around an unrelated development signing error.

Install the certificate, download both Developer ID provisioning profiles and configure a local profile with `xcrun notarytool store-credentials Bimeron`. Keep credentials out of build logs. Use an installed Go 1.26.12 toolchain and a local Core repository with the tag and commit pinned in [CoreSource.swift](../Sources/BimeronApp/CoreSource.swift), including their ancestry. Cache Go dependencies before building. The recipe uses a new output directory and leaves the running app and Core checkout alone.

```sh
export BIMERON_CORE_SOURCE=/path/to/bimeron-core
export BIMERON_GO=/path/to/go1.26.12/bin/go
python3 scripts/test-check-app-bundle.py
python3 scripts/test-direct.py
python3 scripts/build-direct.py /path/to/new-stage --build 1 --unsigned-staging
```

The bundle tests launch a localization probe from a temporary macOS app after deleting its SwiftPM build directory. Before distribution, also launch the packaged app from the mounted image on a clean Mac and confirm the main window and menu icon appear.

Staging checks the native bridge and a real Core handle stop without starting a VPN. It produces an explicitly unsigned disk image for inspection only. The CLI and provider use the same verified descendant of v0.6.0 as the app extension. Compare the CLI version and revision with Contents/Resources/PacketTunnelCore/manifest.json in the staged app. Both must report 0.6.0-dev and the full pinned SHA. Review component provenance and release readiness before distributing.

```sh
export SIGN_IDENTITY=DEVELOPER_ID_APPLICATION_SHA1
export HOST_PROFILE=/path/to/host.provisionprofile
export EXTENSION_PROFILE=/path/to/packet.provisionprofile
export NOTARY_PROFILE=Bimeron
python3 scripts/build-direct.py /path/to/new-release --build 1
```

Release builds check the identity and profiles, sign nested executables first with hardened runtime and timestamps, create and sign the disk image, submit it to Apple for notarization and require acceptance, stapling and Gatekeeper checks. A failed command leaves intermediate files for diagnosis. Never distribute an intermediate file. The script does not publish artifacts or modify App Store Connect.

## Installation and verification

1. On a clean test Mac, check the downloaded image using `xcrun stapler validate` and `spctl --assess --type open --context context:primary-signature`. Open the image, drag Bimeron Direct into Applications and eject the image. The direct bundle uses a distinct filename to avoid replacing the App Store bundle.
2. Launch from Applications. Under Profiles choose **Enable VPN extension**. Approve the network extension in System Settings and restart only if requested. Deny once and verify that retry works. Authorize the VPN configuration when macOS asks.
3. Import a synthetic profile. Confirm the direct configuration name, connect, check traffic, disconnect, switch profiles, quit and relaunch. Check that the App Store profile library, configuration and Keychain remain untouched. Repeat across logout and an update with a higher build number. Test a second macOS account separately.
4. Verify that querying a disconnected provider only reads the stop receipt and never starts VPN. Test timeouts, an unavailable Keychain, a missing receipt and an interrupted stop. A successful stop requires both the matching provider receipt and disconnected NE status. If the provider remains unavailable, unlock the Mac and retry. As a last resort remove only the disconnected Bimeron Direct VPN configuration in System Settings. Never infer successful cleanup from a timeout.
5. Check the installed app with `codesign --verify --deep --strict` and `spctl --assess --type execute`. Validate a quarantined copy offline as well. A staging smoke test does not cover system activation or a live tunnel.

## Provider boundary

The host uses its own sandbox, preferences and data protection Keychain. It supplies inline profile data through the NE start options. The system provider cannot use the GUI user's login Keychain. A per-configuration random capability stays in the user Keychain and travels only in start options and NE messages. The private provider container stores only stop records under names derived from the capability and configuration UUID. The writer compares the previous record under a file lock before atomic replacement. A matching confirmed record can be read after process restart. A missing response cannot authorize a switch.

The build adapts the Swift provider in an isolated Git archive. The Go source and the original Core repository are unchanged. The adapter uses the existing StopSession and leaves the app-extension build path untouched. Recheck the adapter against each future Core revision.
