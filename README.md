# <img src="assets/brand/bimeron.png" alt="" width="32" height="32" align="absmiddle"> Bimeron Apple

Bimeron Apple is the SwiftUI application project for macOS, with iOS and iPadOS
in development and tvOS planned. It integrates Bimeron Core for profile-based
network connections.

[![macOS UI](https://github.com/bimeron/bimeron-apple/actions/workflows/macos.yml/badge.svg)](https://github.com/bimeron/bimeron-apple/actions/workflows/macos.yml)

**Start here:** [Install on macOS](#install-on-macos) · [Platform status](#platform-status) · [Build and run](#build-and-run) · [Profile editor](#profile-editor-macos) · [Packet Tunnel development build](docs/PACKET_TUNNEL_GUI.md)

This README describes the source revision you are viewing. Development builds
and local acceptance evidence do not imply a public release or App Store availability.

## Install on macOS

For macOS 14 or later on Apple silicon and Intel Macs, the signed and notarized
Bimeron Direct pre-release is available through [Homebrew](https://brew.sh):

```sh
brew install --cask bimeron/tap/bimeron
```

Or download the [v0.5.0 DMG](https://github.com/bimeron/bimeron-apple/releases/download/v0.5.0/bimeron-macos-0.5.0.dmg)
from the [release page](https://github.com/bimeron/bimeron-apple/releases/tag/v0.5.0).
Open the disk image, drag **Bimeron Direct** to **Applications**, eject the image,
and launch the app from Applications. Approve the system extension and VPN
configuration when macOS prompts you, following any instructions in System Settings.

To update or uninstall a Homebrew installation:

```sh
brew update
brew upgrade --cask bimeron/tap/bimeron
# To uninstall:
brew uninstall --cask bimeron/tap/bimeron
```

Bimeron is coming soon to the Mac App Store and to the App Store for iPhone, iPad and Apple TV.

## Platform status

| Platform | Status in this checkout |
| --- | --- |
| macOS | SwiftUI application targeting macOS 14 or later. SwiftPM builds use the development daemon backend; the signed GUI embeds a Packet Tunnel extension. See [build variants](#build-and-run) and their verification limits. |
| iOS / iPadOS | In development. This checkout has no iOS/iPadOS app target or mobile build instructions; the macOS commands below do not build a mobile app. |
| tvOS | Planned. No tvOS app target or build instructions in this checkout. |

## macOS application

The interface supports access keys and `.conf` imports, profile editing and
ordering, appearance settings, connection controls, traffic statistics, a journal,
and a menu bar menu. Start/Stop use the selected backend. The signed Packet Tunnel
GUI controls VPN configurations through `NETunnelProviderManager`; ordinary
unsigned SwiftPM builds retain the daemon backend for development and tests.
These are development integrations with [documented limits](docs/PACKET_TUNNEL_GUI.md#pins-and-limits).

Closing the main window with the red close button or Cmd+W keeps Bimeron and
its menu bar menu running. Choose Open Bimeron from the menu to reopen or bring
forward the single main window. Explicit Quit actions and Cmd+Q retain their
existing behavior. See the [window lifecycle workstream](docs/workstreams/window-lifecycle/README.md)
for verification scope and limitations.

On the Profiles page, Cmd+Z undoes the last deletion and Cmd+Shift+Z redoes it.
Deletion history lasts until the app quits. Shift+Up/Down moves the selected
profile by one row. Profile order is stored in `order.json` alongside profiles
and restored on launch.

## Profile editor (macOS)

See the [profile editor guide](docs/PROFILE_EDITOR.md) for form behavior and
[CoreSource.swift](Sources/BimeronApp/CoreSource.swift) for the reviewed Core revision.
Adding a key, clipboard suggestions, and `.conf` imports
recognize Shadowsocks/SSConf, SOCKS5, HTTP/HTTPS CONNECT, MASQUE, VLESS, VMess,
Trojan, NaiveProxy HTTP/2 and HTTP/3, Hysteria2 (including `hy2://`), AnyTLS,
SSH, and TUIC v5. Editor support does not establish connectivity for every protocol or transport.
Connection support depends on the selected Core revision and backend; see
[Packet Tunnel limits](docs/PACKET_TUNNEL_GUI.md#pins-and-limits).

When a supported link is entered, the profile name appears above the link. SSH
links also reveal optional file pickers for known_hosts and the private key, in
that order. Each path can be typed, pasted as text, filled by pasting a file
from Finder, or selected with the file picker. Existing standard SSH files appear
as placeholders; Use default copies the suggested path into the field. Empty
fields stay unset when saving. Only file paths are stored in the profile, not file contents.

The Protocol tab edits complete links without decoding and rewriting their
parameters. This preserves encoded VMess JSON, QUIC options, and extended
XHTTP settings. Access links and passwords are masked by default. Imported
explicit configurations expose fields for their protocol, including Shadowsocks
plugins, VLESS and Trojan transports, MASQUE CA certificates, and SSH identity
and `known_hosts` files. Optional ShadowTLS v3 settings have their own section.
Other fields and comments remain available in Raw config and survive form edits.

SSH and MASQUE file references are saved as absolute paths during import;
private-key and CA-file contents are not copied into profiles. SSH URI file
options are preserved in the link and given absolute `.conf` overrides. The
referenced files must remain available. Choosing proxy mode removes VPN-only
IPv6 and kill-switch settings. macOS does not support a core kill switch or
per-application routing. Domain rules depend on core-observed DNS and do not
cover every DoH, cached-DNS, or direct-IP connection.

Local checks cover profile structure, source/scheme consistency, and basic
network fields. They do not establish URI parameter validity, credential validity,
transport compatibility, file accessibility by the selected backend, or connectivity.
Tests cover Core example profiles, complete-link round trips, file-backed imports,
file relocation, and profile-library behavior. See the
[WireGuard document guide](docs/workstreams/A08-wireguard.md) for file-pair imports,
editing, and verification limits.

## Build and run

### macOS development requirements

The Swift package targets macOS 14 or later and uses Swift tools version 6.0.
Use Xcode with Swift 6; [macOS CI](.github/workflows/macos.yml) builds and tests
on `macos-26`. Packaging also requires Python 3, Git, an installed Go 1.26.12
toolchain, and a local Bimeron Core Git checkout containing the reviewed revision,
its tag and ancestry, with Go dependencies already cached. See
[Core compatibility](docs/LOCAL_CORE_COMPATIBILITY.md) for the current pin and
local candidate rules.

Before packaging, read the expected commit with `python3 scripts/core_revision.py`.
In a separate Core checkout at that exact commit, run
`GOTOOLCHAIN=local /absolute/path/to/go1.26.12/bin/go mod download`, as CI does.
Keep the reviewed tag and its ancestry available. The toolchain pin lives in
[scripts/go_toolchain.py](scripts/go_toolchain.py); the bundled builder sets
`GOPROXY=off` and cannot fetch missing dependencies itself.

Run the Swift tests from the repository root:

```sh
swift test --no-parallel
```

### Unsigned development app (daemon backend)

```sh
export BIMERON_CORE_SOURCE=/absolute/path/to/bimeron-core
export BIMERON_GO=/absolute/path/to/go1.26.12/bin/go
sh scripts/build-app.sh
open dist/Bimeron.app
```

The builder bundles the reviewed Core CLI and checks the app contents. Start can
request administrator approval to stage and launch the development daemon.
See the [development launch and control guide](docs/workstreams/bundled-core-control/README.md)
for the approval flow and acceptance limits; its historical pin details are
superseded by [current Core compatibility](docs/LOCAL_CORE_COMPATIBILITY.md).

For interface development, use `swift run Bimeron`. This does not assemble the
bundled Core or Packet Tunnel extension.

### Signed Packet Tunnel GUI

Follow the [Packet Tunnel build guide](docs/PACKET_TUNNEL_GUI.md#build-on-a-registered-mac)
for signing identities, provisioning profiles, shared Keychain access, and the
`python3 scripts/build-packet-tunnel-app.py` command. The output is also
`dist/Bimeron.app`; this variant embeds the VPN extension and does not launch the
development daemon for Start/Stop. Its traffic counters come from provider status.
Signing and native VPN acceptance are separate from unsigned composition checks.

For inspection without provisioning or signing, the same guide describes
[`--unsigned-staging`](docs/PACKET_TUNNEL_GUI.md#unsigned-composition-check).
That output is for inspection only.

### Profile storage and imports

Profiles are stored as `.conf` files with owner-only permissions in
`~/Library/Application Support/Bimeron/Profiles/`. Importing leaves the original
file unchanged. An `[AccessKey] File` source containing an access link is read and
inlined as `Key` in the imported copy. SSH `IdentityFile` / `KnownHostsFile` and
MASQUE `CAFile` references instead become absolute paths; their contents are not
copied into the stored profile and the referenced files must remain available.
The Packet Tunnel path separately prepares file-backed keys for the provider at
connection time; see the [integration guide](docs/PACKET_TUNNEL_GUI.md).
