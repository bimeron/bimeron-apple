import Foundation
import Darwin

public struct CoreCLI: Sendable {
    public let executableURL: URL
    public let timeout: Duration
    public let outputLimit: Int

    private var argumentPrefix: [String] = []

    internal var observer: (@Sendable (Observation) -> Void)?

    // Observation times include synchronous collector delay; exitObserved is not the true exit time.
    internal enum Observation: Sendable, Equatable {
        case launchBegin(Duration), launchReturned(Duration)
        case poll(Duration, running: Bool, stdoutEOF: Bool, stderrEOF: Bool)
        case deadline(Duration, cancelled: Bool, timedOut: Bool)
        case exitObserved(Duration)
        case finished(Duration)
    }

    internal init(executableURL: URL, timeout: Duration, observer: @escaping @Sendable (Observation) -> Void) {
        self.init(executableURL: executableURL, timeout: timeout)
        self.observer = observer
    }

    internal init(testShellScript: URL, timeout: Duration, outputLimit: Int = 1_048_576) {
        self.init(executableURL: URL(fileURLWithPath: "/bin/sh"), timeout: timeout, outputLimit: outputLimit)
        argumentPrefix = [testShellScript.path]
    }

    public init(executableURL: URL, timeout: Duration = .seconds(10), outputLimit: Int = 1_048_576) {
        precondition(timeout > .zero && outputLimit > 0)
        self.executableURL = executableURL
        self.timeout = timeout
        self.outputLimit = outputLimit
    }

    public func version() async throws -> CLIBuildInfo {
        try await decode("version")
    }

    public func capabilities() async throws -> CLIPlatformCapabilities {
        try await decode("capabilities")
    }

    /// Reads the caller's existing file in place, preserving its relative references.
    public func validate(fileURL: URL) async throws -> CLIOutput {
        try await run(["validate", fileURL.path])
    }

    /// Lists group IDs from a caller-owned local file without starting Core services.
    public func geoDataGroups(kind: String, fileURL: URL) async throws -> Set<String> {
        struct Response: Decodable {
            let groups: [String]?
            let error: String?
        }
        let output = try await run(["geodata", "groups", kind, fileURL.path])
        guard !output.stdoutTruncated,
              let response = try? JSONDecoder().decode(Response.self, from: output.stdout),
              response.error?.isEmpty != false, let groups = response.groups else {
            throw CoreCLIError.decode(command: "geodata groups", message: "Invalid group response", output: output)
        }
        return Set(groups)
    }

    private func decode<T: Decodable>(_ command: String) async throws -> T {
        let output = try await run([command])
        do {
            guard !output.stdoutTruncated else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Output exceeded capture limit"))
            }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(T.self, from: output.stdout)
        } catch {
            throw CoreCLIError.decode(command: command, message: String(describing: error), output: output)
        }
    }

    public func wireGuard() async throws -> WireGuardCLI {
        try await WireGuardCLI { input in
            do {
                let output = try await run(["wireguard"], input: input, stdoutLimit: WireGuardCLI.responseLimit)
                guard !output.stdoutTruncated else { throw WGFailure.oversized }
                return output.stdout
            } catch CoreCLIError.cancelled {
                throw CancellationError()
            } catch is CoreCLIError {
                // Both streams may contain private keys. Never expose CLI diagnostics.
                throw WGFailure.transport
            }
        }
    }

    public func admitXrayRecord(
        _ envelope: Data, verifyExecutable: @Sendable () throws -> Void = {}
    ) async throws -> XrayAdmissionCode {
        guard envelope.count <= 65_536 else { return .sourceLimitExceeded }
        do {
            // An older binary must never receive the private record or be mistaken for a checker.
            try verifyExecutable()
            guard try await xrayAdmissionResponse(Data("{}".utf8)) == .entryInvalid else {
                throw XrayAdmissionError.unavailable
            }
            try Task.checkCancellation()
            try verifyExecutable()
            return try await xrayAdmissionResponse(envelope)
        } catch CoreCLIError.cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw XrayAdmissionError.unavailable
        }
    }

    private func xrayAdmissionResponse(_ input: Data) async throws -> XrayAdmissionCode {
        let output = try await run(["xray-admit"], input: input, stdoutLimit: 256)
        return try XrayAdmissionCode.decode(output)
    }

    private func run(_ arguments: [String], input: Data? = nil, stdoutLimit: Int? = nil) async throws -> CLIOutput {
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = executableURL
        process.arguments = argumentPrefix + arguments
        let stdin = input.map { _ in Pipe() }
        var written = 0
        if let stdin { process.standardInput = stdin }
        else { process.standardInput = FileHandle.nullDevice }
        process.standardOutput = stdout
        process.standardError = stderr
        defer {
            try? stdin?.fileHandleForReading.close()
            try? stdin?.fileHandleForWriting.close()
            try? stdout.fileHandleForReading.close()
            try? stderr.fileHandleForReading.close()
            try? stdout.fileHandleForWriting.close()
            try? stderr.fileHandleForWriting.close()
        }
        var out = CapturedStream(fd: stdout.fileHandleForReading.fileDescriptor, limit: stdoutLimit ?? outputLimit)
        var err = CapturedStream(fd: stderr.fileHandleForReading.fileDescriptor, limit: outputLimit)
        let clock = ContinuousClock()
        let observationStart = observer == nil ? nil : clock.now
        func observe(at instant: ContinuousClock.Instant? = nil, _ event: (Duration) -> Observation) {
            if let observer, let observationStart {
                observer(event(observationStart.duration(to: instant ?? clock.now)))
            }
        }
        defer { observe { .finished($0) } }
        var stoppedAt: ContinuousClock.Instant?
        var exitedAt: ContinuousClock.Instant?
        var cancelled = false
        var timedOut = false
        var readFailure: String?
        do {
            if let fd = stdin?.fileHandleForWriting.fileDescriptor {
                guard fcntl(fd, F_SETNOSIGPIPE, 1) != -1,
                      fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw POSIXError(.EIO) }
            }
            try out.makeNonblocking()
            try err.makeNonblocking()
            if Task.isCancelled { throw CancellationError() }
            observe { .launchBegin($0) }
            try process.run()
        } catch is CancellationError {
            throw CoreCLIError.cancelled(output: Self.output(out, err))
        } catch {
            throw CoreCLIError.launch(executable: executableURL, message: error.localizedDescription)
        }
        let launchedAt = clock.now
        let deadline = launchedAt.advanced(by: timeout)
        observe(at: launchedAt) { .launchReturned($0) }
        // Close parent writers so EOF is observable after the child closes its descriptors.
        try? stdout.fileHandleForWriting.close()
        try? stderr.fileHandleForWriting.close()
        try? stdin?.fileHandleForReading.close()
        if input?.isEmpty == true { try? stdin?.fileHandleForWriting.close() }
        while true {
            do {
                try out.drain()
                try err.drain()
                if stoppedAt == nil, !Task.isCancelled, let input, let stdin, written < input.count {
                    // Interleave bounded writes with both drains, even when the child stalls.
                    let count = input.withUnsafeBytes { bytes in
                        Darwin.write(stdin.fileHandleForWriting.fileDescriptor,
                                     bytes.baseAddress?.advanced(by: written), min(65536, bytes.count - written))
                    }
                    if count > 0 {
                        written += count
                        if written == input.count { try stdin.fileHandleForWriting.close() }
                    } else if count < 0 && errno != EAGAIN && errno != EINTR {
                        throw POSIXError(.EIO)
                    }
                }
            } catch { readFailure = error.localizedDescription }
            let now = clock.now
            let running = process.isRunning
            observe(at: now) { .poll($0, running: running, stdoutEOF: out.eof, stderrEOF: err.eof) }
            if stoppedAt == nil && (Task.isCancelled || now >= deadline || readFailure != nil) {
                cancelled = Task.isCancelled
                timedOut = !cancelled && now >= deadline
                observe(at: now) { .deadline($0, cancelled: cancelled, timedOut: timedOut) }
                stoppedAt = now
                if running { process.terminate() }
            }
            if let stoppedAt, now >= stoppedAt.advanced(by: .milliseconds(200)), running {
                // Process owns this PID until termination is observed; never signal a reaped PID.
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
            }
            if !running {
                if exitedAt == nil {
                    exitedAt = now
                    observe(at: now) { .exitObserved($0) }
                }
                if out.eof && err.eof { break }
                // Descendants may inherit pipes; never wait indefinitely for their EOF.
                if let exitedAt, now >= exitedAt.advanced(by: .milliseconds(200)) { break }
            }
            if let stoppedAt, now >= stoppedAt.advanced(by: .seconds(1)) { break }
            // Cancellation is recorded above; a cancelled sleep must not become a busy loop.
            await Task.detached { try? await Task.sleep(for: .milliseconds(5)) }.value
        }
        let output = Self.output(out, err)
        if cancelled { throw CoreCLIError.cancelled(output: output) }
        if timedOut { throw CoreCLIError.timedOut(output: output) }
        if let readFailure { throw CoreCLIError.read(message: readFailure, output: output) }
        guard process.terminationStatus == 0 else {
            throw CoreCLIError.exit(status: process.terminationStatus, output: output)
        }
        if let input, written != input.count { throw CoreCLIError.read(message: "Incomplete input", output: output) }
        return output
    }

    private static func output(_ out: CapturedStream, _ err: CapturedStream) -> CLIOutput {
        CLIOutput(stdout: out.data, stderr: err.data, stdoutTruncated: out.truncated, stderrTruncated: err.truncated)
    }
}

