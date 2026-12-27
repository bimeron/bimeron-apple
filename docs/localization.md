# Apple localization

App-owned UI uses the language selected in Settings. Pass the app translator to nested views that render labels, errors or accessibility text. Keep protocol names, raw configuration fields and user-supplied values intact. Use a single localization key with format arguments for sentences that include runtime data.

Run `python3 scripts/check-apple-localization.py` on macOS to validate source EN and RU tables. The check covers key parity, nonempty translations, format arguments and direct literal lookups through `t` and `translate`. Dynamic keys, system-owned controls, wording and truncation require fixture and visual checks.

Use `LocalizationTests` for known errors and formatted accessibility labels. Compare EN and RU Settings and WireGuard sheets at 855×632 and 720×600 pt in the isolated visual run. The gallery manifest maps IDs to 855×632 references. Mark native dialogs and secondary windows separately when only their host panel was captured.

The separate `renderSeven39Settings` and `renderSeven39WireGuard` tests cover EN and RU at 720×600, 855×632 and 1050×760 pt. Set `BIMERON_SEVEN39_RENDER_DIR` to a new temporary directory to save the twelve PNGs. Settings is hosted through MainWindow. WireGuard is hosted directly with a synthetic invalid AllowedIPs response. These headless captures do not exercise native sheet presentation, picker popups or the system notification UI.

Set \`BIMERON_SEVEN39_GALLERY_DIR\` to capture additional numbered EN/RU WireGuard states with \`renderSeven39WireGuardGallery\`. Files use \`a12-<number>-<language>-<state>.png\`. The real editor hosts 65 and 119. The raw editor or form component hosts 117, 118, 120–122, 124 and 129–132. The plain form for 120 also shows the closed version control for 125 and 127. The list component hosts 172. These captures do not demonstrate the native key-generation failure interaction for 128 or the open profile menu for 197.
