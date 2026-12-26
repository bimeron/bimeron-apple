# macOS profile editor

Forms edit one ConfigDocument. Raw holds a temporary buffer so incomplete input
remains editable. Returning to a form parses the buffer first. Conflicting
sources and changed generated links stay in Raw. Saving there validates the
edited bytes. Only the explicit restore command replaces a changed generated
link with the cached parameters. Reconnect to apply saved changes to a running
profile.

The 14 creation variants retain their existing formats. Imported Hysteria2,
TUIC, AnyTLS and VMess parameter blocks use the explicit Core fields. Naive
HTTP/3 uses Type = naive and Network = quic. See bimeron-core 559d4625,
internal/config/explicit_access.go. A selected older Core may reject these
forms. Keep the original text when validation fails.

Run the ProtocolDraftMatrixTests fixture suite to check BOM, CRLF, LF,
unknown fields, URI aliases, protocol changes and reopening. The switching
test exercises 182 round trips across distinct variants. Compare its elapsed
time on the same host and build configuration. These checks do not execute
Desktop or establish a network connection.
