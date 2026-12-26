# macOS VPN diagnostics (A14)

Present VPNDiagnosticsView from ProfilesView with an A13 statistics view. Bind a new VPNDiagnostics to each verified session. The window polls while visible. Dismissing it never sends stop. Reopening reads Core before enabling commands.

The CoreConnection adapter must enforce one job per session, map diagnostic_ping separately from ICMP and request the five-minute duration in Core. A snapshot represents the latest job including terminal results. Throw for missing telemetry or a different session. Return a complete display-safe report matching the supplied stamp, assembling pages in the adapter if needed. The view retries one inconsistent read and retains the previous verified text on failure. Completion alone is never a DNS verdict. No Windows success threshold is applied.

VPNRecovery.current must prove ownership and an exclusive permitted operation on the current attempt. The development provider must revalidate both identifiers atomically for cleanup_only. Only an authoritative cleared result for that target verifies the effect. Never infer cleanup from a missing provider.

## Isolated verification

Run VPNDiagnosticsTests with fixture closures. The stale cursor test budgets exactly two report reads for one mismatch. No live VPN, clipboard, settings, credentials or profile access is required. Native integration, the Mac verdict contract and post-disconnect provider availability remain pending.

## C05 production capability

Profiles opens a light sheet that reads the version 1 Core snapshot when it appears and on refresh. The report shows a connected VPN observation and the dropped event count. C05 currently exposes snapshots only. The diagnostic job controls and recovery confirmation are covered with fixtures. The production recovery entry depends on the integrated A01/A12 ownership and cleanup APIs. When combining with A13 (9ae8f99), delegate CoreConnection.diagnosticsSnapshot() to PacketTunnelController.statisticsSnapshot() and preserve the A01 transport and identity guards. Pass CoreConnection.statisticsDetails as the details argument to StatisticsView. Include showDiagnostics in the A02 presentingSheet guard and disable the entry button while that guard is active.

## Provider job integration

Use `try await VPNDiagnosticsOfflineWire.providerSession(enableOfflineFixtureJobs: true, exchange: sendFixtureProviderMessage)` for the isolated C05 provider fixture. Pass the result through `ProfilesView.diagnosticsSession`. The exchange must be scoped to that fixture provider. The default call returns nil without sending any requests and leaves Profiles on the production snapshot path.

The fixture wire supports Quick check with partial HTTPS, DNS and ICMP observations. DNS address means an address was returned. It establishes neither IPv4 nor the route DNS used. Protection remains unknown without independent evidence. The production integration requires a published capability and a verified native probe path before adding any job adapter. Retry Now requires its own live capability and current backoff binding.

To verify the GUI decoder, run `diagnosticsReplayRawC05ProviderExchange` with `BIMERON_C05_DIAGNOSTICS_EXPORT_DIR` pointing to the unchanged C05 harness artifacts.

### Real provider job transport

`VPNDiagnosticsProviderTransport.exchange` is the integration point for a real connection. In PacketTunnelController, capture the acknowledged TunnelIdentity, the NETunnelProviderSession, and the connection generation. Pass the existing `send(_:to:until:)` as the send closure. The ownership closure must require that the generation and session are still current and that `isConnected(to:)` confirms the same acknowledged tunnel. The current-capability closure must read evidence for that same binding and return nil when it expires or the binding changes. The transport checks both closures before sending and after receiving a job reply.

Leave `enableProviderJobs` false in shipping builds. For the gated C05 local route, keep the 32-byte owner enrolled during trusted startup in memory only. Use `discover(startupOwner:ownsConnection:sendProviderMessage:)` on the acknowledged connection. It checks the owner-bound snapshot for `local_diagnostics: true` and a consistent VPN binding. Build requests with `Capability.request`. Start includes `mode: "local"`, while result and cancel include the returned job ID. Each request carries the same `diagnostics_owner` and binding. Keep owner values out of logs and reports.

The job exchange rejects offline mode, ordinary snapshots, and Retry Now. Those existing routes remain independent. Native startup ownership and revocation on Stop still require acceptance before enabling the local path. Local observations establish VPN state only. Live HTTPS, DNS and ICMP probes remain unavailable.

## SEVEN39 isolated Quick check and Ping

The combined fixture injects the offline Quick check session and an independently authorized ICMP wire through Profiles. Quick check sends fixture JSON, keeps DNS no-data and ICMP unavailable after cancellation, and retains the verified partial report if the binding changes. The statistics fixture presents a synthetic 41 ms reading in English and Russian. A Start reply that reuses the already observed job ID cannot publish that measurement or cancel the existing job.

Run `renderA14OfflineQuickCheckAndMeasuredPing` and `providerLatencyDoesNotPublishReusedCompletedJob` in the shared SwiftPM slot. Set `BIMERON_A14_RENDER_DIR` to an isolated output directory for the light PNGs. The fixtures need no Core process, network, NetworkExtension, or credentials. The C05 v1 offline and owner-bound schemas are used as fixture contracts. Shipping activation still requires a provider capability and native verification of the on-path ICMP transport.

## OFF39 refusal and retry

The last verified report remains available while a replacement job has no verified result. An accepted Start does not establish a new report. The next valid report for its binding replaces the old text.

Run `offlineWireKeepsPreviousReportUntilNewResultIsVerified`, `providerDiagnosticsRunsOwnedLocalSessionAndRejectsLateCommands`, and `providerLatencyManualRetryUsesFreshJobAfterRefusal` in the shared slot. These fixtures cover result refusal after Start, an owner-authorized retry, replacement of the startup session object, and an ICMP retry after a refused Start. They use C05 JSON replies and count each synthetic exchange. A missing proof sends no job requests. No live probes or provider capabilities are enabled by this work.
