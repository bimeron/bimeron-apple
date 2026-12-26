# macOS development Core compatibility

SwiftPM builds the GUI and tools. It has no Core source dependency. The two
packaging recipes own the default pins. Neither pin certifies the development
stop acknowledgement contract.

| Component | Default source | Evidence and limits |
| --- | --- | --- |
| Editor CLI | `baf3d0e1b061b6f1210b0d9aa040c9512fe646a1` | Local validation and CLI metadata. CLI capabilities cannot establish provider readiness. |
| Packet Tunnel | `76ebf78c8c6296f5a92fa407c741a2dbadfb5a25` | Development app extension, VPN mode, open channel, no Kill Switch or IKEv2. Native cleanup and upgrade acceptance remain pending. |
| Daemon | Existing CLI pin | The standalone development launcher still requires its original revision. A local candidate has no daemon launch approval. |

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
each component must match its original pin. Revision equality does not prove
runtime compatibility or signature validity.

About reads the app version and build from Bundle and the embedded VPN core
version and short revision from PacketTunnelCore/manifest.json. Missing or
invalid metadata shows Unavailable. This identifies the packaged extension,
which may differ from the currently running provider.
