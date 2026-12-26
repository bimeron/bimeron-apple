# macOS development Core compatibility

The source of truth is [CoreSource.swift](../Sources/BimeronApp/CoreSource.swift).
The host compiles the approved daemon revision into its handshake and launch guard.
The CLI, Packet Tunnel and CI read the same full commit. Fetch the reviewed tag
and its history as well as the selected commit. A shallow checkout that cannot
prove ancestry fails the source check.

The current source is a development descendant of `v0.6.0`. It restores the
Apple stop acknowledgement, diagnostics, GeoData and offline Xray contracts.
The unmodified tag lacks those contracts. A source build derives its version
from the reviewed tag after checking the exact tag target and ancestry. An exact
match uses the tag without the leading v. A reviewed descendant adds `-dev`.
Both component manifests record the complete source SHA. The CLI reports Git
build metadata. The provider uses an isolated Git archive, so its source SHA
comes from the build recipe. The builder checks the linked bridge version,
required ABI exports and the provider executable's Go build information.

When advancing the pin, review the new commit and tag independently, update the
three literals together and rerun the package tests. The current development
app extension requires a development version for its stop acknowledgement.
An exact release build must have compatible Core support before that gate can pass.

## Downloaded CLI updates

Source builds need no prebuilt Core release assets. The separate CLI update
verifier requires both `bimeron-vX.Y.Z-macos-arm64.zip` and
`bimeron-vX.Y.Z-macos-amd64.zip`, `apple-update-manifest.json` and its
`.sig` file. Core provides `scripts/build-apple-release.go` and
`scripts/apple-release-manifest.go` for preparation and verification. Signing
and independent trust approval remain separate steps. The generic desktop
update manifest cannot authorize an Apple update.

Core v0.6.0 sets `apple_reviewed` to false and accepts app versions from 0.1.0
up to but excluding 0.1.1. Keep that policy in force for downloads. A future
compatible update needs a reviewed policy including the app version. Update
the embedded Packet Tunnel as part of the signed app.

## Explicit local candidates

For a local development candidate, supply the independently selected full
lowercase Core commit to the CLI builder and verify the assembled app against
that same commit. Never derive the expected revision from the app under test.

```sh
python3 scripts/check-app-bundle.py dist/Bimeron.app --local-core-revision "$CORE_COMMIT"
```

The local revision check requires the extension and both manifests. During
assembly, the unsigned host uses the separate `--intermediate-cli-revision`
check before the extension is copied. That mode rejects signed verification
and Packet Tunnel bundles. Without the option,
both components must match the shared pin. An unrelated local override
uses `0.0.0-local-dev` and cannot change the compiled daemon guard. Revision equality does not prove
runtime compatibility or signature validity.

About reads the app version and build from Bundle and the embedded VPN core
version and short revision from PacketTunnelCore/manifest.json. Missing or
invalid metadata shows Unavailable. This identifies the packaged extension,
which may differ from the currently running provider.
