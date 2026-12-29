# Packet Tunnel GUI development build

The signed GUI embeds `BimeronPacketTunnel.appex` and controls its own VPN
configuration directly through `NETunnelProviderManager`. It does not launch the
development daemon for Start/Stop. Ordinary unsigned SwiftPM builds retain the
daemon backend for development and existing tests.

The selected profile is validated locally, with file keys inlined, then stored in
the shared, device-only Keychain access group. VPN preferences contain a random
profile identifier, not the access key. The provider also receives the profile
through the NE start options, matching the tested technical host. The VPN name is
the profile's name, or `Bimeron` for an empty/invalid name. Saving is retried once
with `Bimeron` if macOS rejects the first save. A second failure is surfaced to the
GUI and the newly staged Keychain item is removed.

## Build on a registered Mac

Use a SHA-1 signing identity and development provisioning profiles authorizing
this Mac, the Team, `com.noob-rp.bimeron`, and
`com.noob-rp.bimeron.packet`. Both profiles need `packet-tunnel-provider` and the
shared Keychain group. The build checks the device and certificate before work.

```sh
export BIMERON_CORE_SOURCE=/absolute/path/to/bimeron-core
export BIMERON_GO=/absolute/path/to/go1.26.12/bin/go
export TEAM_ID=9K98XY9KHA
export BUNDLE_ID=com.noob-rp.bimeron
export SIGN_IDENTITY=YOUR_CERTIFICATE_SHA1
export HOST_PROFILE="$HOME/Documents/Bimeron_macOS_Host_Dev.provisionprofile"
export EXTENSION_PROFILE="$HOME/Documents/Bimeron_macOS_Packet_Tunnel_Dev.provisionprofile"
python3 scripts/build-packet-tunnel-app.py
```

Output: `dist/Bimeron.app`. Both bundles carry the existing Bimeron icon. The
extension is signed before the host; nested helper executables are signed too.
The build runs the native Go/C ABI smoke test and verifies the complete signature.
It does not install, launch, or change an active VPN.

## Local development candidate

For a single reviewed local Core commit, pass its full lowercase SHA explicitly.
The signed builder forwards it to the CLI checkout, the provider archive and
both package checks. The provider keeps the development stop acknowledgement
flag and the `-dev` component version. This option leaves the reviewed pin unchanged.

```sh
python3 scripts/build-packet-tunnel-app.py --local-core-revision "$CORE_COMMIT"
python3 scripts/check-app-bundle.py dist/Bimeron.app --signed-entitlements --local-core-revision "$CORE_COMMIT"
```

See [compatibility and evidence limits](LOCAL_CORE_COMPATIBILITY.md).
Run `python3 scripts/test-check-app-bundle.py` for isolated packaging fixtures.
They simulate signing, provisioning and native builds.

## Pins and limits

Both components use [one reviewed revision](../Sources/BimeronApp/CoreSource.swift).
Fetch the tag and its ancestry in the Core checkout. Run `python3 scripts/core_revision.py`
to print the expected SHA. The provider manifest records it under
`Resources/PacketTunnelCore/manifest.json`. The app and Core use independent versions.
The development stop acknowledgement still requires a development Core version.
This recipe enables the explicit development ACK build mode for both CLI and
provider. At the exact v0.6.1 source pin they report `0.6.1-dev`; Direct continues
to report `0.6.1`. Both manifests and executable metadata are checked against the
mode-derived version, and already-development versions keep a single suffix.

GUI traffic counters come from the connected provider's status response. Logs
currently show system lifecycle transitions; the provider event history is not
yet imported. The extension supports VPN mode with KillSwitch disabled; this
integration does not add support for daemon-only protocols or options.

The technical host and this GUI share the provider identifiers. Do not install
both as competing copies. Replacing the technical host requires an explicit
rollout: stop its tunnel, remove the old app from extension discovery, install the
GUI, approve any system prompt, and verify Start, Stop, reconnect, quit, and chat
connectivity. Keep a local recovery path to the previous VPN during that check.

## Window and menu acceptance

Use an isolated library with two same-named profiles and an unreadable file.
The partial-read warning must coexist with the readable rows. Selecting either
row, clearing selection and pressing Escape must issue zero VPN commands.
After removing the selected file and reloading, its namesake must stay unselected.

For an isolated transport fixture, count Start and Stop requests across repeated
Return, double-click and menu activation. One activation in flight permits at
most one request of each kind. Reject a changed target or dependency before
starting. A missing telemetry reply is never a successful Stop. Record the
observed cleanup evidence separately from the system connection status.

Native acceptance remains separate. Close the window, change the fixture
session externally and inspect the menu before reopening the single window.
Check cancellation, leaving VPN running, disconnecting on quit and retry after
a failed Stop.

The app delegate owns the lifetime of monitoring. The model captures the target
UUID and document synchronously for each window or menu command. A switch
requires a known source identity and a verified target. The GUI shares one
15-second monotonic budget from user input through the guarded handoff. This
is a local deadline, not a service-level guarantee. The transport must reject
replacement attempts, missing cleanup evidence and late starts.

Recovery never replays a pending connection. A successful recovery allows a
fresh user action. A legacy session can be stopped manually. Choosing a different
profile cannot stop a legacy session without an attributable cleanup result.

## Development stop acknowledgement

The development extension build requests `APPLE_DEV_STOP_ACK=1`. The pinned
Core archive must support this flag before native testing. Pin updates and
release enablement are separate decisions.

The provider owns `BimeronCoreStopAck.v1` in the existing shared group. The
client reads `enrolled` (UTF-8 `1`) and `current` (JSON containing
`profile_id`, `attempt_id`, `instance_id`, `state` and optional `reason`).
The library UUID is separate from the random NE profile identifier. Initial
enrollment requires no matching manager and both records absent. Partial
records, legacy configurations and unavailable storage block Start.

A switch uses one monotonic GUI deadline across Stop and Start. The development
limit is 15 seconds. A late confirmation can support a subsequent explicit
action. It cannot resume an expired switch. The client checks the original
attempt against the provider record and requires NE disconnected. It forwards
the verified record as `stop_predecessor` for the provider's final check.
A GUI restart never restores a queued destination. A lost owner requires
independent recovery evidence. A disconnected status alone is insufficient.

The isolated PacketTunnelCleanupTests use in-memory records and a simulated
clock. Native acceptance must separately verify provider reachability, teardown,
DNS and route ownership, system starts and interruptions during preference saves.

On first enrollment the GUI adds an insert-only `initial` ticket containing the
new uppercase NE profile UUID. The provider consumes it before creating Core.
A previous installation whose manager and records were all removed cannot be
distinguished from a clean installation. An existing manager without evidence
remains blocked.

Explicit recovery may send `cleanup_only` with the exact active, stopping or timed-out
record after a fresh disconnect. An active record can outlive an expired queue
request. Only the original provider can prove that its handle was detached. The provider checks ownership and eligibility. The GUI rechecks the
persisted record and system status even if the request times out. The reply
itself never authorizes a connection.

When a preference save is interrupted, the new configuration may already be
visible. It carries the predecessor identity in `stop_predecessor_id`. Manual
recovery checks that marker against the confirmed record and a fresh disconnect.
It authorizes a separate explicit Start in this GUI process. It never schedules
the interrupted destination. The old profile is retained until observing the
new provider record. If the GUI exits during this handoff, an obsolete profile
item may remain in the shared group.

Quit joins an existing stop for the same target. If a preference callback stalls,
the GUI stops waiting at its deadline. Further effects remain blocked until the
outstanding operation returns. Its late completion cannot authorize Start.

## Unsigned composition check

Run `python3 scripts/build-packet-tunnel-app.py --unsigned-staging` with
`BIMERON_CORE_SOURCE` and the installed Go 1.26.12 `BIMERON_GO` path. The
staging command prints a fresh temporary bundle path and checks the host,
CLI and embedded app extension together. Use `--local-core-revision` with a
full local SHA to build both components from that commit. Dependencies must
already be cached. Staging skips provisioning and signing and leaves the
regular distribution bundle in place. The bundle is for inspection only.
