import Foundation

public enum XrayAdmissionError: Error, Equatable {
    case unavailable
}

public enum XrayAdmissionCode: String, Decodable, Sendable {
    case ok
    case entryInvalid = "entry_invalid"
    case duplicateKey = "duplicate_key"
    case unsupportedRecordVersion = "unsupported_xray_record_version"
    case unsupportedFeature = "unsupported_xray_feature"
    case unresolvedOutboundTag = "unresolved_outbound_tag"
    case sourceLimitExceeded = "source_limit_exceeded"
    case sourceReadFailed = "source_read_failed"
    case invalidArguments = "invalid_arguments"

    static func decode(_ output: CLIOutput) throws -> Self {
        struct Response: Decodable {
            let version: Int
            let code: XrayAdmissionCode
        }
        let bytes = output.stdout
        guard !output.stdoutTruncated, !output.stderrTruncated, output.stderr.isEmpty,
              bytes.last == 10, !bytes.dropLast().contains(10),
              let fields = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              Set(fields.keys) == ["version", "code"],
              let response = try? JSONDecoder().decode(Response.self, from: bytes), response.version == 1
        else { throw XrayAdmissionError.unavailable }
        return response.code
    }
}
