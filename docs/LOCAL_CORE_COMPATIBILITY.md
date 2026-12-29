# macOS development Core compatibility

The source of truth is [CoreSource.swift](../Sources/BimeronApp/CoreSource.swift).
The host compiles the approved daemon revision into its handshake and launch guard.
The CLI, Packet Tunnel and CI read the same full commit. Fetch the reviewed tag
and its history as well as the selected commit. A shallow checkout that cannot
prove ancestry fails the source check.

The current source is the canonical `v0.6.1` release at
`45ec5fbe262c9e1edef7f260e1a48398196cbe2b`. Source verification checks the exact
tag target and ancestry before deriving a build version. Direct uses `0.6.1`.
The development app-extension recipe explicitly enables `APPLE_DEV_STOP_ACK=1`
and builds both CLI and provider as `0.6.1-dev`, preserving Core's strict
`app-extension:*-dev` guard. This suffix describes the development build mode,
not a different source commit. An already-development version is not suffixed twice.
Arbitrary version overrides and development ACK in a system extension are rejected.

Both component manifests record the complete source SHA and must match the
version derived for their build mode. The CLI reports Git build metadata. The
provider uses an isolated Git archive, so its source SHA comes from the build
recipe. The builder checks the linked bridge version, required ABI exports and
the provider executable's Go build information. Neither channel changes Core's
source, the canonical tag or the acknowledgement ownership rules.

When advancing the pin, review the new commit and tag independently, update the
three literals together and rerun both complete package recipes. A development
app extension must retain its development version and ACK checks even when the
reviewed source is an exact release tag.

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
