# macOS routing editor fixtures

Use a value copy of ConfigDocument for edits. Discard it on cancel. Validate changed destinations before applying them. Preserve imported IP spelling until edited. A new LAN bypass covers RFC 1918 and IPv6 unique local addresses. Imported rows retain their relative order.

Only expose AllowedIPsMode for confirmed WireGuard and AmneziaWG profiles. An absent mode defaults to direct. Missing or empty peer prefixes require correction before connecting. Never interpret missing coverage as outside. The preview takes known scope and rule matches from the caller. It cannot establish actual network reachability.

| Mode | Inside, proxy selected | Outside, proxy selected | Outside IPv6 with IPv4-only coverage |
| --- | --- | --- | --- |
| direct | tunnel | direct | block |
| block | tunnel | block | block |
| ignore | tunnel | tunnel | tunnel |
| only | tunnel | direct | block |

The first enabled match wins, followed by Default. Explicit direct and block actions survive scope filtering except in only mode, which ignores all rows and Default without deleting them. Disabled IPv6 takes precedence. Tunnel delivery still requires a matching interface address family.

A domain covers subdomains. DNS metadata may be missing for bare IPs, encrypted DNS, and cached answers. Shared addresses and stale records can affect matches. The fixtures supply match outcomes without DNS queries.

RoutingPolicyTests and RoutingPreservationTests use synthetic documents. The benchmark times a last-row match in 100 rows without a timing threshold. Native table behavior, traffic and persistence through the application require separate acceptance.

## Editor integration

The editor supplies RoutingSection with the current document binding, the
WireGuard protocol flag, and the original Peer/AllowedIPs field. Synchronize
the Raw buffer on document changes. The editor owns final save and cancel.
RoutingSection stages row changes in a sheet and applies them only while the
document still matches the snapshot used to open the sheet.

Integrate the A11 GeoGroupPicker and the BimeronGeoData application target
dependency before adding RoutingSection. Supply the catalog and installed
group IDs by kind, and use openDatabases to present the A11 settings view.
Connection admission stays with the application and Core.
