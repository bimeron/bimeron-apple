# macOS WireGuard document editing (A08)

The desktop CLI owns syntax, key operations, validation, version inference and
AllowedIPs coverage. Provide WireGuardCLI with one asynchronous exchange per
request using the desktop executable's `wireguard` command, JSON on stdin and
stdout. Never log the payloads or put keys, links or document text in argv.
Decode backend capabilities separately using JSONDecoder.convertFromSnakeCase.
The embedded backend advertises document API zero. It still accepts explicit
WireGuard fields for supported protocols and versions.

For a file pair, resolve the input reference relative to its wrapper. The
library publishes a private copy of the source as an immutable sibling and
commits the materialized wrapper atomically. The wrapper refers to that copy
through a comment and supplies explicit AccessKey fields to the packet
backend. Routing stays on the wrapper. The original user files are read
only. Old companions remain available to undo snapshots and recovery copies.

Raw and Apply submit pending form changes together. Core returns the new
source and inspection in one response. Rejected requests leave pending edits
available. Invalid inspections never reach the host callback. The version
picker controls visible options. Core infers the minimum version from populated
fields, so choosing a version alone adds no synthetic settings. The 3.1 form
also covers 3.0 options.

## Verification boundary

WireGuardDocumentTests uses an in-memory exchange. The fixtures check the
Swift contract independently of the Core tests in 8edf19b. They do not prove
a working subprocess, persistence, native UI or tunnel. The subprocess and persistence fixtures exercise the runner and atomic
wrapper publication separately. Native acceptance must
exercise each version, DNS, handshakes, traffic, network changes and Stop.

A local optimized Swift smoke benchmark took 30.6 ms for 100 sequential
inspect calls on a 65,000-byte comment fixture with a fixed, minimal JSON
reply. This measures adapter overhead only, excluding process startup and Core.
