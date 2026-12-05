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
export BIMERON_GO=/absolute/path/to/go1.26.9/bin/go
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

## Pins and limits

The Packet Tunnel is built from clean archived Core source at
`76ebf78c8c6296f5a92fa407c741a2dbadfb5a25`, including the resolver linker fix.
Its revision is recorded under `Resources/PacketTunnelCore/manifest.json`.
The CLI used for editor validation retains its independent existing pin at
`baf3d0e1b061b6f1210b0d9aa040c9512fe646a1`. This is a development integration,
not a production shipping artifact. Align these pins and publish a versioned,
verified Core library artifact before release. The archived extension build does
not embed Git metadata; use the bundle manifest for its source revision.

GUI traffic counters come from the connected provider's status response. Logs
currently show system lifecycle transitions; the provider event history is not
yet imported. The extension supports VPN mode with KillSwitch disabled; this
integration does not add support for daemon-only protocols or options.

The technical host and this GUI share the provider identifiers. Do not install
both as competing copies. Replacing the technical host requires an explicit
rollout: stop its tunnel, remove the old app from extension discovery, install the
GUI, approve any system prompt, and verify Start, Stop, reconnect, quit, and chat
connectivity. Keep a local recovery path to the previous VPN during that check.
