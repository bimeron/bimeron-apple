# SEVEN39 visual evidence audit

Baseline Apple revision `bb571bbc64ab7f38384489423d7b561dfd81a05c`. The inputs are the 239-state RU/EN HTML reference manifest, the SIGN39 SwiftPM render manifest, the UI15 WindowServer manifests, and the final UI39 WindowServer manifest. Use `visual_coverage.py --help` for the local paths to pass. Supply each UI15 manifest as a separate `--ui15` argument, in capture order. The output is a new TSV with 478 unique state and language pairs. The script checks that the reference and mapped evidence files exist.

| Highest available evidence | EN | RU |
| --- | ---: | ---: |
| Baseline WindowServer, isolated UI39 | 0 | 5 |
| Related SIGN39 hosted fixture | 142 | 31 |
| Historical WindowServer, isolated UI15 | 9 | 18 |
| No mapped evidence | 88 | 185 |

A hosted row indicates a relevant component or state with a known language, even when the frame omits native chrome, a popup, or the real transition. Historical frames retain their capture provenance in the original UI15 index. Unassigned images and historical manifest entries without a reference link do not establish coverage. Availability in this matrix does not indicate visual acceptance or prove that a live capability exists.

## Reviewed pairs

- 46–50 RU. UI39 shows the short and mixed source states within the approved profile shell, including the saved choice after Back. The HTML reference draws a VPN mode on nested entries. UI39 displays the verified protocol and leaves Connect unavailable for sources. The mixed minimum-size frame is a second size for state 50, not a separate state.
- 201 EN. The hosted Log contains the expected controls and populated log. Rendered times and source labels reflect the synthetic input. The reference endpoint is illustrative and does not justify adding one to the product log.
- 203 EN/RU. The native RU window and hosted EN frame used a generic geodata label. The corrected label explicitly names the country and site databases, as the references do. Build metadata and the separate installed-component information are retained. The next scoped run should render 203 in both languages and check the attribution at 855×632 and 720×600 pt.
- 192–200 and WireGuard. The existing A12 render variants cover only their injected states. A12's language routing change requires fresh evidence for WireGuard error and accessibility labels. Menu tracking, system prompts, notifications, and interactions that require a live capability are outside this isolated pass.

## Checks

The coverage generator was checked on all 478 references. Spot checks exercise the mapping of UI39 states 46–50, the About and Settings pairs, and the unproven native menu at state 21. Swift syntax, both localization files and Git whitespace checks passed. The new About localization assertion and hosted RU/EN renders require the shared isolated SwiftPM slot.
