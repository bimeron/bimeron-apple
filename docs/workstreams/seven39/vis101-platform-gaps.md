# VIS101 platform-dependent screens

The 16 runtime-or-fixture-only rows in the 9b49548 screen matrix are eight gallery states in two languages. The mapping below distinguishes tested application actions, static app captures, and platform evidence. A translated fixture does not establish system delivery or an operating-system rendering match.

| Gallery row | Locale | Code evidence and boundary |
|---|---|---|
| 204 `code-121` | EN | The gallery puts SSH reply failure in Logs. `SSHAuthForm.send` returns deliveryFailed and clears answers, covered by `failedDeliveryAfterConsumptionClosesOnceWithEmptyFields`. No corresponding app log row was found. A synthetic Log row would invent behavior. |
| 204 `code-121` | RU | Same form outcome. The Russian gallery log sentence does not prove a localized event exists in LogView. No screenshot claimed. |
| 214 `qt/qt-fixture-075-retry` | EN | `ProfilesView` and `MenuBarContent` use `AppModel.retryNowCommand`. `vis101RetryActionConsumesOnlyTheDisplayedBackoff` invokes that command with a C05-shaped retry snapshot and verifies single dispatch. Profiles captures bracket the action. The gallery recovery window and native provider acceptance remain unverified. |
| 214 `qt/qt-fixture-075-retry` | RU | Same command and guard with Russian Profiles labels. The fixture does not claim DNS or protection or capture a separate recovery window. |
| 218 `code-712` | EN | The gallery shows a system tray tooltip. The app exposes Retry while status is unknown. `vis101StatusRefreshUsesOnlySyntheticStatus` executes `AppModel.refreshVPNStatus` and checks unknown to stopped. Captures are the Profiles equivalent. The OS tooltip is excluded. |
| 218 `code-712` | RU | Same status transition with Russian labels. App captures do not establish tooltip presentation. |
| 219 `code-713` | EN | `AppModel.refreshRecovery` submits connected via the injected `VPNNotificationAdapter`, covered by `modelRecoveryEventsRouteThroughNotificationAdapterAndRetryFailedSubmission`. The test also asserts the localized title. Notification Center delivery and appearance require system acceptance. |
| 219 `code-713` | RU | The same adapter test loads Russian resources and checks the submitted title «VPN подключён». Russian system banner rendering remains unverified. |
| 220 `code-715` | EN | The same adapter test proves reconnecting submission and retry after a refused submission. Timing and visual appearance of the system notification remain outside the fixture. |
| 220 `code-715` | RU | The application routes the same reconnecting event. Russian OS rendering and notification policy are outside the fixture. |
| 234 `tray-light-toast` | EN | The gallery shows a proxy-connected toast. The macOS notification recovery path accepts active VPN sessions, and no separate proxy notice event exists. A VPN banner would give the wrong evidence. |
| 234 `tray-light-toast` | RU | Same missing proxy-specific notice. No imitation of the localized OS toast. |
| 236 `tray-vpn-failure` | EN | The injected adapter test submits failed and routes to Logs. `notificationResponseOpensActualPageOnceAfterSheetCloses` tests the real receive and navigation handlers. The OS banner and system response remain unverified. |
| 236 `tray-vpn-failure` | RU | Same failure and routing coverage. Russian system presentation requires authorized native acceptance. |
| 239 `qt/qt-fixture-041-inline` | EN | `ProfilesView` exposes Recover VPN for the current cleanup reason. `vis101InlineRecoveryUsesConfirmationAndExactTarget` verifies cancellation and successful dispatch to the displayed target with a substituted confirmation and transport. One Profiles frame shows the inline action. No port-specific reason or native cleanup effect is claimed. |
| 239 `qt/qt-fixture-041-inline` | RU | Same guarded action and Russian inline status. The native confirmation and post-disconnect cleanup are outside this run. |

## A15 run

Set `BIMERON_VIS101_RENDER_DIR` to an existing empty temporary directory and run `swift test --jobs 1 --filter vis101`. The three tests each run in EN and RU. PNG capture uses only the test's own borderless NSWindow, which is never ordered or made key. The command assertions run independently of PNG output. Inspect the resulting ten PNGs separately and keep the screenshot evidence scoped to the in-app surface. No new capture is needed for system-owned notifications.
