# Direct macOS distribution

Issue [#101](https://github.com/bimeron/bimeron-apple/issues/101) covers a separate Developer ID channel. The existing App Store and development recipes still use the app extension. The direct recipe targets macOS 14 or later. Releases always include arm64 and x86_64. Unsigned staging defaults to the native architecture. Increment the integer build number for every replacement.

## Release on the configured Mac

From the Apple project root, run one command after release authorization.

```sh
python3 scripts/build-direct.py --release
```

Insert the configured YubiKey before starting. Enter the PIN only in the macOS prompt and touch the key when required. Never send a PIN to an agent, command, file or environment variable. The script reads only the public PIV 9C certificate with ykman. It matches both configured fingerprints against the local DER and the token, even when Keychain lists no identities. Only the exact SHA-1 is passed to codesign. Failed checks stop the build.

The output parent, product version and integer build number come from the private local configuration. The recipe creates a new release directory containing the final DMG and its `.dmg.sha256` sidecar. Distribute only after successful completion. No upload to a release site or App Store Connect is performed.

### Agent handoff and recovery

1. Use `python3 scripts/build-direct.py --preflight` for a key-free check of local files, profiles, toolchain, Core ancestry and Rosetta. This does not sign, submit, or test the token or notary credentials. Keep the existing private configuration. Do not print it or run a normal GUI launch on an active VPN.
2. On release, the recipe signs inside out and seals the entire signed CLI digest in the host manifest. It verifies the signed image, profiles, signatures and every Mach-O on the mounted volume. Both host slices load localization and menu icons before AppDelegate starts. Each runs DistributionCore validation and LocalXrayAdmission with a temporary synthetic record, then a separate copy with a thinned CLI must fail validation. No VPN, saved profiles or normal window are used. A crash, timeout or wrong result blocks submission.
3. If interrupted after `submission.json` appears, keep the directory and run the following command. It never submits. The journal binds the unique upload name and SHA-256 to Apple's ID. If the ID was lost, exactly one matching name in notary history is required. On missing or ambiguous history, wait for the record or investigate with the release owner. Never delete the journal or start a second submission.

```sh
python3 scripts/build-direct.py --resume /path/to/retained-release-directory
```

4. Only Accepted proceeds to staple a fresh copy. The script validates the ticket, Gatekeeper on the DMG and mounted app, signatures, profiles and architecture coverage before creating the final file and checksum. Preserve the submitted image for recovery. If a failure occurred before the journal was created, retain the failed directory under another name for diagnosis before rebuilding.

## Signing prerequisites

Use team `9K98XY9KHA` and two explicit identifiers.

| Bundle | Required capabilities |
| --- | --- |
| `com.noob-rp.bimeron.direct` | Network Extensions, System Extension installation, Keychain access to the team-prefixed host ID |
| `com.noob-rp.bimeron.direct.packet` | Network Extensions |

Both Developer ID profiles must authorize `packet-tunnel-provider-systemextension` and the selected Developer ID Application certificate. The signing Mac must hold its private key. Use Keychain Access to create a certificate signing request if the Account Holder needs to issue the certificate remotely. Only the public request and certificate need to travel. Do not revoke an existing certificate to work around an unrelated development signing error.

Configure the Keychain profile with `xcrun notarytool store-credentials Bimeron`. The signing Mac needs Xcode, Rosetta, ykman (also bundled with YubiKey Manager), Go 1.26.12, cached Go dependencies and a local Core repository containing the tag, revision and ancestry in [CoreSource.swift](../Sources/BimeronApp/CoreSource.swift).

Keep `~/.config/bimeron/direct.json` owned by the operator with mode 0600. Keep the reviewed Core repository, profiles and public certificate in operator-controlled local storage. The JSON contains only the following non-secret settings.

| Fields | Values |
| --- | --- |
| `version`, `build`, `output` | Product version string, integer build number, existing parent directory |
| `BIMERON_CORE_SOURCE`, `BIMERON_GO`, `ykman` | Repository and executable paths |
| `HOST_PROFILE`, `EXTENSION_PROFILE`, `certificate` | Developer ID profiles and public DER paths |
| `SIGN_IDENTITY`, `sha256` | Approved DER SHA-1 and SHA-256 as uppercase hex without separators |
| `NOTARY_PROFILE` | Keychain alias, normally `Bimeron` |

## Key-free staging

```sh
export BIMERON_CORE_SOURCE=/path/to/bimeron-core
export BIMERON_GO=/path/to/go1.26.12/bin/go
python3 scripts/test-check-app-bundle.py
python3 scripts/test-direct.py
python3 scripts/build-direct.py /path/to/new-stage --build 3 --universal2 --unsigned-staging
```

CI runs these tests and the Universal 2 staging build. Staging checks the native bridge and stop path, both provider slices, every packaged Mach-O and both host resource probes. It creates an unsigned image for inspection only. Signed admission requires a signed host. Test the main window and menu icon separately on a clean Mac.

## Installation and verification

1. On a clean test Mac, check the downloaded image using `xcrun stapler validate` and `spctl --assess --type open --context context:primary-signature`. Open the image, drag Bimeron Direct into Applications and eject the image. The direct bundle uses a distinct filename to avoid replacing the App Store bundle.
2. Launch from Applications. Under Profiles choose **Enable VPN extension**. Approve the network extension in System Settings and restart only if requested. Deny once and verify that retry works. Authorize the VPN configuration when macOS asks.
3. Import a synthetic profile. Confirm the direct configuration name, connect, check traffic, disconnect, switch profiles, quit and relaunch. Check that the App Store profile library, configuration and Keychain remain untouched. Repeat across logout and an update with a higher build number. Test a second macOS account separately.
4. Verify that querying a disconnected provider only reads the stop receipt and never starts VPN. Test timeouts, an unavailable Keychain, a missing receipt and an interrupted stop. A successful stop requires both the matching provider receipt and disconnected NE status. If the provider remains unavailable, unlock the Mac and retry. As a last resort remove only the disconnected Bimeron Direct VPN configuration in System Settings. Never infer successful cleanup from a timeout.
5. Check the installed app with `codesign --verify --deep --strict` and `spctl --assess --type execute`. Validate a quarantined copy offline as well. A staging smoke test does not cover system activation or a live tunnel.

## Provider boundary

The host uses its own sandbox, preferences and data protection Keychain. It supplies inline profile data through the NE start options. The system provider cannot use the GUI user's login Keychain. A per-configuration random capability stays in the user Keychain and travels only in start options and NE messages. The private provider container stores only stop records under names derived from the capability and configuration UUID. The writer compares the previous record under a file lock before atomic replacement. A matching confirmed record can be read after process restart. A missing response cannot authorize a switch.

The build adapts the Swift provider in an isolated Git archive. The Go source and the original Core repository are unchanged. The adapter uses the existing StopSession and leaves the app-extension build path untouched. Recheck the adapter against each future Core revision.

### Required VPN purpose descriptions

Both the host and the embedded `.systemextension` must contain a nonempty
`NSSystemExtensionUsageDescription` in their own `Contents/Info.plist`. A host-only
value does not satisfy the system extension category check. The Direct recipe
writes the VPN purpose from the existing English/Russian localization tables into
both default plists and both bundles' `Contents/Resources/{en,ru}.lproj/InfoPlist.strings`
before signing. Metadata validation also runs against the mounted signed image.
CI tests the assembled staging package and rejects missing, empty or whitespace-only
values in either bundle or language. Native activation still requires a correctly
signed and provisioned system extension.

### Mach service and provider application group

The provider alone claims `9K98XY9KHA.com.noob-rp.bimeron.direct` in
`com.apple.security.application-groups`. The existing Mach service remains
`9K98XY9KHA.com.noob-rp.bimeron.direct.packet`; it is inside that group namespace.
The host gains no application group, and neither IPC messages nor acknowledgement
storage move to a shared container. The service must be ASCII without embedded
NUL and shorter than `BOOTSTRAP_MAX_NAME_LEN` (128 bytes including the terminator).

[Apple's macOS app-group guidance](https://developer.apple.com/documentation/xcode/accessing-app-group-containers)
permits Team ID groups without portal registration or a provisioning grant.
The existing Developer ID profiles are retained. The validator distinguishes an
absent grant (macOS implicit Team ID support) from a conflicting explicit group
allowlist, which fails. A `group.` identifier would require profile authorization
and is outside this recipe.

[Apple DTS](https://developer.apple.com/forums/thread/721701) warns that an
unprovisioned group can clear the runtime entitlements-validated flag. Keeping
the GUI outside the group preserves its data protection Keychain entitlement
boundary. This packaging validation cannot prove runtime activation or that
flag's behavior on a target OS. Native acceptance must check activation and the
provider's actual runtime requirements; do not infer them from notarization.

Before signing, the recipe checks the assembled plists, planned entitlements and
unchanged profiles together. After signing and on the mounted image it reads
actual entitlements for every architecture, checks their equality, the selected
Developer ID certificate, profiles, bundle identities, class, versions, usage
and group/service relationship. CI also runs the unsigned package regression.

## Startup, recovery and release identity

The reviewed Core release is [v0.6.1](https://github.com/bimeron/bimeron-core/releases/tag/v0.6.1),
commit `45ec5fbe262c9e1edef7f260e1a48398196cbe2b`. The source check requires the
canonical tag to resolve to that exact commit. CLI and bridge builds derive the
same version from the reviewed tag; About displays the packaged provider manifest,
so changing the source pin cannot relabel a previously built app.

Profiles and the menu show checking while the first status observation is pending.
A completed failed observation exposes the actual error and enables a read-only
retry. A new preparation failure cannot reuse the previous Start's error as its
explanation. English and Russian connection states and action errors omit the
implementation name; About and technical diagnostics retain component identity.

An explicit Start can wait for one read-only `ack-v1` response until the existing
overall deadline minus three seconds, reserving time for save, reload, revalidation
and dispatch. Polling, Stop and recovery keep their existing three-second read
budget. There is no Start retry or automatic connection. Matching ownership,
confirmed predecessor cleanup, disconnected state and extension readiness remain
required. Late cleanup confirmation clears only the error or dialog owned by that
exact recovery attempt and leaves unrelated warnings intact.

The in-app log records fixed operation stages and outcomes, allowlisted error
domains and numeric codes. It excludes descriptions, userInfo, profile identifiers,
tokens and provider payloads. Dispatch acceptance is not a connected-state or
cleanup confirmation. These entries are in the in-app journal, not unified logging;
exports that exclude free text also exclude their plain-text payloads.
