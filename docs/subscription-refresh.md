# macOS HTTPS subscription refresh

Call SubscriptionDownload.fetch after the user confirms the source. Automatic refresh uses the previously confirmed URL and omits the approval closure. A changed host or effective port then returns manualReview. Display only the two supplied origins. Dismiss any open prompt on cancellation. Keep the task in the application owner so closing the window cannot orphan an approval.

The ephemeral session uses system trust, no credential storage, cookies or cache, five redirects, a 4 MiB streamed limit and a 20 second deadline including redirect consent. Progress reports nil for an unknown total. Never log the request URL or underlying transport error.

Persist SubscriptionSchedule alongside the source. Check isDue on wake and on timer delivery, allowing one in-flight request per source. Re-arm from nextAttempt after completion. Changing the interval alone schedules a future attempt. Manual review survives interval changes until a successful manual refresh. A local clone receives only the content and local selection.

Capture SubscriptionRefresh.Version before downloading. Rotate the revision on every edit including selection, URL and interval changes. Supply full inspected entry identities including original remarks in source order, with nil for rejected slots. An ambiguous match clears selection. An entirely rejected response fails before writing.

Inside the library actor, look up the current version by ID and call commit without suspension. The write closure must atomically replace a single record containing content, selection and new version. Publish only after success. Never reconnect or change the running tunnel from this path.

SubscriptionTests uses an isolated URLProtocol and temporary files. The 5 and 40 entry timings measure synthetic JSON decoding and model row preparation separately. Core inspection and visible list latency require integrated acceptance.

The application starts the scheduler through AppModel.beginObserving. It checks every 30 seconds and on wake while the app is running, including when its last window is closed. Source updates and schedule changes use the same LocalXrayStore instance as local Xray sources. The menu opens a subscription by its catalogue ID. Editing and saving a URL pauses automatic refresh until a successful manual refresh. The editor reloads the committed snapshot after a background refresh and preserves a URL that the user is editing.

SubscriptionControllerTests injects a fixture downloader to cover background refresh without a window, invalid payload backoff, selection transfer and cancellation between download and commit.

Stopping the application cancels active transfers synchronously and leaves the persisted schedule intact. The next launch can retry a due source without relying on a write during termination. Removing a source cancels its transfer and checks the snapshot revision before deleting the record.
