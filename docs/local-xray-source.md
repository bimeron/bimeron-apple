# macOS local Xray sources (A06)

Present LocalXrayView(store:existing:initialFile:onSave:) with one LocalXrayStore actor per dedicated private directory. Use initialFile for a new file draft. Review does not write a draft. Confirm even a singleton array. Choosing an entry in an existing group commits immediately and calls onSave. The host owns the outer list, ordering and restoration of its focus. Add Profile routes local JSON and JSONC files to this sheet. Profiles lists saved Xray sources separately from VPN profiles.

LocalXraySource keeps the original UTF-8 bytes up to 4 MiB, including JSONC comments. LocalXrayCatalog blanks comments outside strings and uses Foundation JSON parsing. Array slots retain their original zero-based indices, including unavailable and duplicate entries. Remarks only suggest a name. The app checks basic outbound protocols, HTTPS DNS and the compact v1 envelope size (65,536 bytes per object). This is preliminary. Foundation can collapse duplicate object keys and normalize numbers. C01 has no Apple CheckSettings ABI. Never treat this preview as authorization to run.

LocalXrayStore atomically replaces a binary property list named UUID.xray containing the bytes, origin, name, revision, selection and optional group file URL. The directory must be private to the user. Revisions protect against stale snapshots within the single actor. A URL alone does not grant durable sandbox access. Failed reads or writes leave the previous saved copy intact. Rereading a file group cannot convert it to an object. Any byte change clears the group selection. Single file objects use their imported copy.

Before any future start, reload the saved choice and inspect fresh bytes (read the backing file for file groups). Call checkedIndex and validate only that slot from the same immutable snapshot through Core. Never reopen by path after checking. Keep source bytes, names, digest and index out of VPN preferences. This model does not activate a tunnel.

The xrayByteBoundary fixture times a single 4 MiB read, UTF-8 check and SHA-256 digest with a stub inspector. It excludes disk writes and Core parsing and has no timing threshold.

## Offline Core admission

The catalogue runs local checks. Check with Core sends a single saved selection to the bundled executable's offline `xray-admit` command, after a probe sends an empty object and receives the version 1 `entry_invalid` result. An older or incompatible executable receives no private record and reports verification unavailable. The supported response is one UTF-8 JSON line with `version` and `code` and no stderr.

The CLI command first appeared in Core `aede047`. Older Apple pins remain usable with local catalogue checks. Core acceptance applies only to offline admission. The app rechecks the saved revision, selection and backing bytes before presenting acceptance. It does not start Packet Tunnel or a worker.

### Executable identity and the handoff

In development builds the offline check copies the bundled executable to a private temporary directory and compares its SHA-256 with the bundle manifest. Apple checks the copy's digest and file identity before each CLI invocation, including between the capability probe and private input, and again after admission. The store then checks the saved revision, selection and backing bytes immediately before the synchronous handoff. The temporary directory is removed after the check.

Sandboxed distribution archives set `RLUseSignedCore` in the host Info.plist. The app validates the Apple signature, app identity and nested code with strict checks across all architectures. App Store export re-signs the CLI, so that channel requires the exact CodeDirectory hash in the host resource seal. Direct verifies the CoreInstall manifest against its SHA-256 in the host seal and compares its CLI digest with the complete signed executable. A single CodeDirectory hash covers only one Universal 2 slice. It launches only the embedded helper. The full SHA-256, device and inode must remain unchanged across signature verification, the probe, private input and completion. A failed signature or seal check never falls back to the development path.

Set `BIMERON_TEST_SIGNED_APP` to an expanded distribution app and run `swift test --filter localXrayChecksResignedDistributionCore` to verify its signature and reject replacement in a disposable copy. The inherited sandbox requires a sandboxed parent for execution.

The app supplies an empty handoff. Tests substitute IPC and observe only the admitted envelope. Manifest comparison checks consistency with the local bundle. It does not authenticate a development bundle or establish that a real worker can start. Foundation launches by path, so this offline path does not provide an atomic verify-and-execute primitive against a process with the same user privileges. Native verification of the signed bundle, offline CLI invocation and provider IPC remains separate.

The shared SwiftPM run can exercise the real offline CLI on synthetic input. Set
`BIMERON_TEST_XRAY_CLI_PATH` to an approved unsigned staged executable and
`BIMERON_TEST_XRAY_CLI_SHA256` to its manifest digest, then filter for
`localXrayBundledCLIAdmitsSyntheticRecord`. With both variables absent the test
is skipped. The test only invokes `xray-admit`.
