# A11 · GeoData pair publication on macOS

## Tracking issue

A tunnel must never combine two different updates. An interrupted or rejected update must preserve the previous selection, and a user who defers restart must keep the running session. This branch covers the isolated fixture implementation.

## Integration contract

- Use a private cache directory. An exclusive directory lock serializes updates across store instances. Supply the Core file and pair validators and an independently trusted release allowlist by kind. The default allowlist is empty.
- Download only on explicit action. The database view checks the 24-hour reminder hourly while presented. Custom and disabled entries are excluded. There is no background network task.
- Update both slots in one call. Each file streams through a 64 KiB buffer with a 64 MiB limit. Only current.json commits the pair. Failure can leave unreferenced immutable files. Retain them until all extension pins are released.
- Call prepareDescriptor with the session UUID, active-rule status, profile bytes and the Core and receiver checks. An access error or cancellation releases the attempted pin. C04 requires both databases for an active GeoData rule. Encode the resulting descriptor as the NSData option geodata_descriptor. Release the session pin when the session ends. The extension resolves the descriptor against its cache without reading current.json.
- Bind GeoGroupPicker to the draft selection. Supply a catalog with unique IDs, plus the installed IDs from Core. Apply OR within each selection. On update default to Later. For Now Settings passes the captured UUID and confirmed manifest to the restart owner. The owner checks the UUID at the point of restart and applies the supplied manifest.
- Settings opens the database view and accepts fixture or host services. Production actions require an authorized source, Core validators and a session owner. Routing and tunnel wiring use the contracts above. The existing extension entitlements require a device check for cross-process cache access.

## Fixture verification

Use an isolated Swift package with the GeoData source and test targets and a separate target for the two views depending on BimeronGeoData. Run `swift test -j 2`. For the maximum-size case run `GEODATA_BENCHMARK=1 swift test -j 2 --filter maximumPair` separately.

One macOS arm64 debug run took 0.573 s for two 64 MiB local imports. Process peak RSS was 11,911,168 bytes (getrusage). Both inputs used the same sparse zero fixture. The measurement includes hashing and publication but excludes fixture creation, real Core validation, network and tunnel memory.

## Catalog availability

Routing accepts catalog and installed-ID closures. The editor uses the bundled offline Core CLI to enumerate both files from private copies of the verified bytes. The GUI publishes installed IDs only if the manifest and both digests still match after the command. If the bundle lacks this command or the pair fails verification, the picker shows drafting suggestions with unverified availability.

Installed groups are tied to the manifest. While Routing is visible, the editor checks manifest metadata once per second and reloads the catalog only when the manifest changes. Returning to Routing starts a fresh check. Opening or confirming the group picker rechecks the manifest before using the displayed availability. Hashing and CLI calls run off the main actor. IDs are matched case-insensitively while existing saved spelling is retained. Extension access remains a separate check.

## Database actions in the fixture

In a debug build with `BIMERON_GEODATA_FIXTURE=1`, open Settings → Installed databases or Routing → Manage databases, then choose Open GeoData fixture. This entry waits for the explicit choice and does not read the normal cache. The temporary cache supports sample pair import, simulated download, file verification and disabling each kind. Each action goes through the same service handler and pair publication used by the database view. The fixture has no tunnel session and reports that applying to the extension is unavailable.

The normal database window can reload metadata and check the local hashes. Its write actions require an injected Core validator and an approved source. Working download, Core semantic validation, extension access and application to a live session remain outside the fixture checks.

## Release source and Core validation

The release provider accepts an injected one-hop HTTP client. It pins a single tag for both files and requires one exact encoded asset URL and one exact checksum URL per kind. It skips a tag that sorts equal to or below the known tag using numeric comparison. Discovery and streaming share a 120-second deadline, with a 30-second limit per HTTP hop or body read. Redirects are capped at five per request and limited to approved HTTPS hosts. The fixture service receives this provider and pinned release as dependencies. Both downloads enter one GeoPairStore transaction. The bundled validator uses the offline `geodata groups` command for semantic checks before the manifest is published.

A URLSession adapter exposes one hop at a time and enforces the declared and streamed byte limits. The ordinary GUI entry is behind the disabled live provider flag. The Apple Core pin must expose the offline command and return nonempty groups for both kinds before the provider can publish a pair. Fixture tests inject HTTP responses and validators. To check the synthetic ZZ/TEST pair against the final offline CLI, run the opt-in test with `BIMERON_A11_GEO_CLI` set to the absolute path of that build and filter `syntheticGeoPairPublishesThroughFinalCoreCLI`. A rejected file or unsupported CLI leaves the prior manifest in place. Tunnel access and application remain separate from publication.

## Automatic provider updates

The database window has a session-only opt-in for automatic checks. It is off when the window opens. When enabled with an injected provider, the window checks immediately and then hourly while it is open. An installed provider file becomes due 24 hours after verification. One release supplies all changed provider slots. A slot already at that version or newer stays unchanged, so an older slot can catch up independently. Automatic checks preserve local and disabled slots. A manual update can fill disabled slots and preserves local files.

Manual and automatic updates share an in-process gate spanning discovery, download and publication. They capture the complete manifest before discovery, skip equal or older versions per slot, verify release checksums and run the same CLI validator. Publication compares the expected manifest under the writer lock and uses an atomic replacement. An intervening edit or cancellation preserves the latest published manifest. A successful update is available for future connections. The automatic path does not request a restart.

The ordinary provider remains disabled by `liveProviderEnabled`. Tests use injected HTTP and private temporary directories. The current Apple pin and access by the tunnel extension still require verification before enabling the ordinary path.

## Preparing the connection descriptor

`GeoPairStore.prepareDescriptor` emits the Core wire value only for active GeoData rules and a complete pinned pair. The injected validation callback receives the exact profile and both verified database buffers. A separate receiver callback must confirm access to that pinned version. The option uses the manifest UUID, both lowercase file digests and the profile digest. Failed validation, denied receiver access or cancellation releases only a pin created by that attempt. Each pin has its own generation, so releasing and repinning the same manifest invalidates any earlier proof. Concurrent attempts for the same session fail as busy.

The offline receiver fixture opens the two files named by the descriptor after the current manifest changes. It checks the exact profile and the pinned bytes without consulting current.json. The production tunnel owner still needs a verified receiver-access implementation before attaching this option to a launch. Until then, the Packet Tunnel path rejects active GeoData rules before stopping an existing session or reaching Network Extension. An active rule with more than one matcher is also rejected before a switch. The extension stays responsible for validating the same buffers before creation. No tunnel is started by this preparation code.
