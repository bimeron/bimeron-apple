# macOS network draft (A09)

Bind NetworkSettingsForm to a temporary NetworkDraft and pass the editor's
translation function. For WireGuard, initialize with WGDocument.fields.
Apply only wireGuardEdits through WireGuardCLI and validate the resulting
WGDocument against backend capabilities. Save the profile and accepted
WireGuard text together. Cancel discards the draft. The interface label is
independent of the observed utun name. Listen describes the local listener only.

Check launchBlocker before starting and keep Core validation authoritative.
Supply the peer's AllowedIPs predicate for WireGuard. The provider must also
check resolved probe destinations before sending traffic. A failed check is
diagnostic only. Only a direct HTTP 204 indicates reachability.

C05 exposes no HTTPS probe contract. The form hides probe editing. Probe
mode and ordered URLs round-trip through the draft Output, with no profile
keys. DoH launch support defaults to false. Ordinary DNS stays visible and
validated when DoH is selected because Core validates both fields.

NetworkDraftTests uses in-memory fixtures. The benchmark reports elapsed
time for 100 validations and exports with four DoH endpoints, four bootstrap
addresses each and eight probes. It has no hardware-dependent threshold.

Pending integration and native acceptance include editor
binding, provider capability checks, actual MTU and IPv6, bootstrap resolution,
tunnel DNS, redirect handling, timeouts, route scope and restoration after Stop.
