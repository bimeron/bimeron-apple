# Bimeron for macOS 0.5.0 development notes

Target macOS 14 or later. Distribution channel undecided. The
[development build](PACKET_TUNNEL_GUI.md) uses a Packet Tunnel app extension
on registered Macs. Kill Switch is unavailable. System approval dialogs belong
to macOS. No public update, installer or distribution signature is approved.

| Payload | Version | License and third-party notices under Contents/Resources |
| --- | --- | --- |
| App and embedded .appex | 0.5.0 | See component notices below |
| Bundled Core CLI | 0.1.0-ba26-dev | CoreInstall |
| Packet Tunnel Core | 0.2.0-ne-dev | PacketTunnelCore |

Keep LICENSE and THIRD_PARTY_NOTICES.txt from each pinned source unchanged.
The CLI reports its own version. Product metadata identifies the containing
package. Development manifests are unauthenticated.

## Offline rehearsal

Run `python3 scripts/test-check-app-bundle.py` for synthetic package checks.
The Swift test `upgradeAndRollbackOnPrivateCopies` uses temporary directories.
Keep the original fixture untouched, open a copy, resolve the selected UUID,
validate its dynamic key locally and reject a duplicate. Compare every file,
change order and reopen. Check the exact file set and every byte, allowing
only the expected reversal in order.json. Read the selected UUID from the
fixture-only selection.txt after reopening and again after restoring the
backup to a fresh directory. Compare bytes and loaded profiles on rollback. The database sentinel tests preservation
only. A saved UUID in the fixture does not exercise GUI preference persistence.

## Gates still open

- Record the exact integrated SHA and both component revisions. Verify native
  signatures, provisioning, shared Keychain access and post-upgrade connection
  on an isolated Mac. Rehearse the previous binary with a fresh backup copy.
  Never overwrite the only library or downgrade a live store.
- Check selection, subscription refresh and database compatibility with the
  integrated stores. Confirm no Core picker, IKEv2 or Windows tools through
  menus or shortcuts. Check light-about, light-settings, light-add and
  light-connected against the light gallery.
- Once a channel is chosen, test update handoff, current and incompatible
  versions, cancellation before mutation, explicit stop consent when required,
  restart and removal. Verify refusal preserves the library and running state.
  Leave system prompts to macOS. Development checks cannot qualify a channel.

## Appearance and launch at login

Settings offers System (default), Light and Dark. The choice persists across
launches and applies to the app's windows and sheets. System follows changes
to the macOS appearance without changing the user's system preferences.

Launch at login is independent of VPN auto-connect. A missing login item
record can be registered when the user turns the switch on. Bimeron checks
the resulting SMAppService status and refreshes it when the app becomes active.
If approval is required, use Open Login Items. If registration fails, try
opening Bimeron from Applications and check Login Items in System Settings.

## About and command audit

Use About in the sidebar or Command-4. Return through Profiles or Command-1.
The product version comes from the app bundle, with the packaged product
version resource as a fallback. About reads the embedded VPN core version
and short revision from PacketTunnelCore/manifest.json. Missing or invalid
metadata displays Unavailable. Opening About does not run the CLI.

The read-only Log supports selection across entries, Command-A, Command-C
and contextual Copy. Copy uses the displayed text. Save Log still opens
the separate diagnostic export review.

About credits the geodata source, GitHub's Loyalsoldier/v2ray-rules-dat
(GPL-3.0). Settings lists installed databases and their individual release
licenses. The geodata attribution is separate from the bundled Core notices.

Run `python3 scripts/test-macos-command-exclusions.py` for a source-level
regression check of the settings, add flow, app commands and menu bar.
macOS CI runs this scan and the synthetic bundle tests before the build,
then runs the bundle checker on the assembled app. The scan catches known
command identifiers and labels. Runtime menu inspection
and the native permission and refusal cases still require an isolated build.
