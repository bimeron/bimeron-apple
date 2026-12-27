# Isolated SSH authentication preparation

`BimeronSSHAuth` is a Foundation-only value module. It has no diagnostics,
transport, settings, model, application, or daemon dependency. The package registers independent library and test targets; the application imports the module for preflight and presentation.

The contract was checked against Bimeron Core commit
`7cc55f07ce2c48be4071b155c3dd58cf925a88ae`, `internal/control/server.go` and
`docs/SSH.MD`. Protocol v1 provides `auth_pending` and `auth_reply`, with
`key_passphrase`, `password`, and `keyboard_interactive` challenges. IDs are
32 lowercase hexadecimal characters and usable once. There are 1–8 prompts,
each at most 256 UTF-8 bytes, with exactly one echo flag and answer per prompt.
Answers are limited to 1024 UTF-8 bytes each; the full request including its
newline is limited to 16 KiB.

## Runtime gate

Runtime sending is **disabled unconditionally**. The pinned Core rejects
instance/session fields on `auth_reply`, so it cannot bind a reply to the
required daemon instance and session. `requireRuntimeSending()` always throws.
There is no capability override, transport, RPC encoder, or sendable reply
type. Validation success grants no permission to send. Parent integration
must keep interactive submission disabled until a separately reviewed Core
contract supports both guards. The module does not poll or perform network I/O.

## State and caller responsibilities

Create one `SSHAuthState` per local connection attempt UUID, Core instance,
and active session. Do not recreate it on every poll or after local cancellation
for the same attempt. Feed only strictly decoded, authenticated, correlated
control responses to `observe`. The control adapter owns raw JSON validation
(including rejecting invalid UTF-8 before a decoder can replace it), duplicate
fields, response limits, request correlation, and daemon authorization. Swift
strings already contain valid Unicode. On malformed responses or transport
failure, cancel the state and dismiss the UI. A response error, including
`unknown_command`, must never be presented as a valid challenge.

Pass the current local scope separately from the response instance/session.
Changed or absent sessions, changed instances/attempts, and unsupported versions
invalidate the state permanently. A new attempt needs a new state. An absent
challenge retires its ID; replaced, changed, or expired IDs cannot be revived
by repeated polls in that state. There is no attempt to enforce Core's global
one-use guarantee locally across distinct attempts; Core remains authoritative.

Core's two-minute timer starts when Core creates its pending challenge. There
is no expiry timestamp on the wire. The local deadline starts at first
observation and never moves on duplicate polls, so it is only a UI ceiling:
Core may already have expired the challenge. Call `expire(now:)` from the UI
timer even without polls, and before displaying retained state. Supply a
nondecreasing local time source; explicit `Date` arguments make tests deterministic.
Local cancel clears prompts and prevents further observations; there is no
`auth_cancel` command. Session stop belongs to the session owner outside this
module and cancels Core's pending challenge.

`validateAnswers` requires the displayed challenge ID and current scope. It
checks count, UTF-8 byte limits, and a conservative JSON-escaped v1 envelope
size without constructing an RPC or retaining answers. Its conservative count
may reject inputs that a less escaping encoder could fit. It does not consume
the challenge or prove that Core still accepts it. A future guarded transport
would need to account for all additional envelope fields before sending.

Prompts originate from the remote SSH server. Render them as untrusted plain
text; obey each echo flag and distinguish key passphrases from account passwords.
Challenge/state descriptions redact IDs and prompt contents. Do not persist,
log, export, put in settings, or pass answers to diagnostics. UI code must clear
its own transient answer fields on dismissal/replacement/invalidation. Swift
strings do not guarantee secure memory zeroization. The event adapter remains outside this module.

## macOS A05 presentation

After each observation, call `requestForPresentation(guiAvailable:now:)` with
the actual availability of a window able to show the sheet. Treat
`presentationUnavailable` as a refusal and stop the owning attempt. Present
`SSHAuthRequestView` with `sheet(item:)`. Clear the sheet item on invalidation.
On cancellation, stop only if `cancelIfPending` returns true. This prevents
a delayed disappearance from stopping a replacement request.

On submit, the owner must check transport support, then call `consume` with
the live scope and time before dispatch. Invalid input can be corrected.
A consumed request cannot be retried after delivery failure. Report that
failure separately from a later server rejection or connection success.
The isolated sheet does not install a transport or attach itself to a window.

## File preflight and host verification

`SSHFilePreflight.validate` requires an explicit absolute `known_hosts` path
and optionally an absolute identity path. Each must identify a regular readable
file; relative paths, `~`, directories, missing files, and NUL paths are rejected.
No key contents are loaded or copied. This checks the GUI process's access at
that moment only: it does not prove daemon access, future access, valid file
contents, or host trust. Core opens/parses the files under its own account.

Core owns `known_hosts` parsing and actual remote host-key verification.
Host verification cannot happen before the SSH server handshake supplies its
key. Preflight therefore cannot verify a remote host. There is no autoaccept,
SSH subprocess, live network check, or trust bypass. Establish fingerprints
through a trusted channel before updating `known_hosts`.

## Verification

Tests cover supported kinds, malformed IDs and arrays, prompt/answer UTF-8
boundaries, escaped request limits, scope invalidation, repeated poll deadlines,
absence/replacement/cancel retirement, redacted descriptions, file errors, and
the unconditional runtime gate. They require no SSH server. The library and test targets are registered in `Package.swift`. The existing
macOS CI runs the package tests and release build; native presentation and transport still require integration checks.

## C02 provider fixtures

The macOS mailbox at Core revision `b85c259` is separate from control v1.
Feed a correlated snapshot to `observeProvider` with its exact instance,
session, attempt UUID, 32-character lowercase hex ID and one SSH question
or redirect pair. A nil prompt retires the displayed item. Polls must be
serialized. Anchor RemainingMS to the start of the poll and cap it at 120 s.
Repeated snapshots can shorten the deadline. The mailbox currently caps
waiting at 30 s and the SSConf HTTP client has a 15 s total budget. Earlier
parent cancellation wins. The connection owner must dismiss on loss of
scope, window or pending item, including while a retry is running.

For SSConf, show the two HTTPS origins as plain text in a separate sheet.
Key the sheet by scope and prompt ID. Each approval returns only the exact
pair displayed for that hop. Refusal ends the attempt. A retry requires a
new scope. Noncanonical origins, including percent-encoded zone IDs, fail
closed. No resolver, dynamic link or profile is modified by the sheet.

The internal delivery callback is exercised only with fixture answers.
A false result is a delivery failure, while true only acknowledges receipt.
A subsequent SSH rejection or successful connection must come from Core.
No production channel is installed. Before enabling one, verify live GUI
ownership, exact serialized size including the provider envelope (16 KiB),
deadline and cancellation handling, and refusal delivery on window loss.

## macOS startup ownership

The GUI prepares a local lifetime before calling `startTunnel`. The lifetime
ties the saved configuration to the exact NE session. Only an independently
authenticated peer can provide the Core instance, session and attempt scope.
A pending snapshot cannot enroll that peer. The controller polls only while
connecting and checks the same proof at both ends of each exchange.

Startup completion, a replaced configuration or session, a lost or changed
peer, and startup abort retire the lifetime. Late replies cannot reopen it.
A revoked peer cannot receive cancellation from the GUI. The provider and
Core must also revoke their own wait on peer loss or startup termination.

The runtime gate remains off. The existing NE application-message callback
does not by itself prove the sender or authenticated pre-connection delivery.

The OFF39 Apple tests use in-memory exchanges and the shared JSON snapshots
under `fixtures/provider-prompt-wire`. They cover a verified startup receiving
an SSH or SSConf prompt, then losing the peer during a subsequent poll.
The GUI closes the presentation and stops polling. Core's verified ingress
also requires the original handle so that a late callback cannot target a
replacement startup. No native Network Extension session is needed for these
checks.
