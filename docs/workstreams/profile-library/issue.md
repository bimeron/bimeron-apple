# macOS profile library recovery

[Issue 88](https://github.com/bimeron/bimeron-apple/issues/88) covers import and recovery for A03.

A saved order can contain UUIDs that are temporarily absent from the visible list.
Keep those entries when adding or moving a profile. This allows a repaired document
or an undone deletion to return to its saved position. A missing order file uses
the existing alphabetical fallback. Permanently deleted UUIDs may remain in the
order file because the library cannot tell when undo history ends.

Use temporary directories for recovery tests. Reopen the library after each
failure and compare ordered UUIDs and file bytes. Test invalid UTF-8, a key
over 65,536 bytes and a key that fits alone but exceeds the document limit
after expansion. Keep the external source and key unchanged.

For a small regression benchmark, time the parameterized
`addingPreservesUnavailableProfilePosition` test with a warm build. It creates
two profiles, moves one, hides it, adds a third, restores the first and reloads.
Compare the same fixture and concurrency on the same host. The measurement
includes filesystem synchronization and is unsuitable for a fixed CI threshold.

Pass `orderWarning` to quick creation and import. A warning means the profile
already exists. Reload instead of retrying creation. A malformed or unreadable
order file remains untouched until repaired. Moves propagate the error.

Pass the displayed document’s UTF-8 bytes as `expectedOriginal` on deletion
and redo. The library compares the original, moves it exclusively to a fresh
UUID.conf, then checks the identity, bytes and vacancy of the old path before
unlinking. On conflict, the library attempts rollback without overwriting an existing entry.
Reload the list and show the saved copy UUID when
`ProfileDeletionError.conflict(savedCopy:)` supplies one. Do not register undo on failure.
The order file stays unchanged, so a recovered copy follows the ordered rows.

A copy UUID is reported only when a final check confirms the same device
and inode at the recovery path. A nil UUID means no separate copy was
confirmed. It does not prove that the original was restored. Reload the
directory even when a conflict has no UUID.

## Concurrent writers

This protects against accidental edits. A crash after the move may leave a
visible UUID.conf. A hidden operation directory would require a separate
recovery protocol to avoid retaining inaccessible credentials after a crash.
It would still be writable by a process with the same permissions.

Darwin unlink and unlinkat do not compare a caller-supplied inode. A process
with the same rights can replace the recovery path between the final lstat
and unlink, or between the rollback identity check and exclusive rename.
The original path may also be recreated after the vacancy check. Undo uses
exclusive creation and cannot overwrite a new entry at that path. An open
writer can change bytes after the final content comparison without changing
the inode. After unlink, writes to that descriptor do not restore the name.
External changes after the last copy check or between reading and writing
order.json are outside the actor's serialization.

## Offline import checks

The add dialog checks the UTF-8 byte limit for pasted WireGuard and AmneziaWG
documents before submitting them. Core remains responsible for interpreting
their contents. File selection and subscription download have separate limits
checked by their respective readers and stores.

Use the synthetic URI and .conf coverage in CoreProfileCompatibilityTests,
the temporary companion workflow in WireGuardWorkflowTests, the local JSONC
review in LocalXrayViewFlowTests, and the injected downloader in
SubscriptionControllerTests. These cover storage and reopening without a
live network or a tunnel. The draft regression
`wireGuardTextHonorsManagedSourceByteLimit` covers the accepted and rejected
sides of the UTF-8 boundary without a Core process.

The format regressions include an IPv6 Shadowsocks URI with escaped plugin
options, a CRLF and BOM .conf whose conflicting second source is rejected,
WG and AWG companion text with reserved addresses, and JSONC with comment
markers beside a URL. An injected subscription response also covers invalid
UTF-8, broken JSON, an empty array, and a response over 4 MiB. Fresh store
instances verify the saved state after edits and rejected inputs.

For large imports, `xrayLargeJSONCImportsReopensAndChecksEnvelopeLimits`
measures inspection, selection and save, and rejection and reopen in a
temporary directory. The source is exactly 4 MiB and contains 64 records.
A 65,537-byte envelope is unavailable while 65,536-byte envelopes remain
selectable. Replacing the external source with a 4 MiB + 1 version does not
change the saved snapshot. Timings are observations and carry no CI threshold.
