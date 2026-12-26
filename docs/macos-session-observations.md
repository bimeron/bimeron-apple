# macOS session observations and reviewed exports

Feed SessionObservations from one owner using a single monotonic origin. Supply the confirmed attempt and session identity, or nil on loss of confirmation. Missing counters break the rate baseline. A zero delta is valid. History retains 60 samples and the freshness interval is ten seconds.

Supply an endpoint only when the provider supports measuring the active destination. Dispatch each returned request once and return the same request with the result. Regular observations drive the 30-second schedule and five-second timeout. A manual refresh cannot overlap pending work. Both surfaces should read the same state.

The event log uses the captured event list and time zone. Structured entries use enumerated fields. Unstructured entries retain time and source with a placeholder until the reviewer opts into raw text. Diagnostics additionally include application, OS and lifecycle metadata. Saving writes the reviewed UTF-8 bytes atomically. Cancellation leaves the preview open.

The fixture benchmark in DiagnosticTests measures safe rendering at the 5,000-entry limit without a timing threshold. Native panel interaction and provider traffic require separate acceptance.

The macOS GUI requests the C05 v1 snapshot while Network Extension reports a connected tunnel. It checks the provider instance, attempt and active session before publishing counters. A missing reply or mismatched identity invalidates the current sample. The current Apple provider lacks the bound probe transport, so ICMP is unavailable. The scheduler is tested with synthetic observations.

The journal retains previous entries in memory by default. Turning off retention clears the journal at the next connection attempt. Manual clear drops both GUI and received Core entries while preserving the Core event cursor and any open export preview.
