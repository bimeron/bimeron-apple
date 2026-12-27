import BimeronCoreCLI
import BimeronModel
import CryptoKit
import Darwin
import Foundation

enum LocalXrayAdmission {
    struct Rejection: Error {
        let code: XrayAdmissionCode
    }

    static func checkBundled(_ snapshot: LocalXrayStore.Snapshot, in store: LocalXrayStore, bundle: Bundle = .main) async throws {
        if bundle.object(forInfoDictionaryKey: "RLUseSignedCore") as? Bool == true {
            try await checkDistribution(snapshot, in: store, app: bundle.bundleURL)
            return
        }
        let manifest = try BundledCoreManifest.load(bundle: bundle)
        guard let executable = bundle.url(forAuxiliaryExecutable: "bimeron-core") else {
            throw XrayAdmissionError.unavailable
        }
        try await check(snapshot, in: store, executable: executable, expectedDigest: manifest.sha256,
                        admit: admitOffline, fixtureIPC: { _ in })
    }

    // The sandbox permits launching the embedded helper, not a copy in writable storage.
    private static func checkDistribution(_ snapshot: LocalXrayStore.Snapshot, in store: LocalXrayStore, app: URL) async throws {
        let executable = app.appending(path: "Contents/MacOS/bimeron-core")
        let identity = try executableIdentity(executable)
        try DistributionCore.validate(in: app)
        try await admitSelection(snapshot, in: store, executable: executable, identity: identity,
                                 admit: admitOffline, fixtureIPC: { _ in })
    }

    static func admitOffline(
        _ url: URL, _ envelope: Data, _ verifyExecutable: @Sendable () throws -> Void
    ) async throws -> XrayAdmissionCode {
        try await CoreCLI(executableURL: url).admitXrayRecord(envelope, verifyExecutable: verifyExecutable)
    }

    // Only the offline command is wired in the app. A fixture can observe the hypothetical IPC boundary.
    static func check(
        _ snapshot: LocalXrayStore.Snapshot,
        in store: LocalXrayStore,
        executable: URL,
        expectedDigest: String,
        stagingParent: URL = FileManager.default.temporaryDirectory,
        admit: @Sendable (URL, Data, @Sendable () throws -> Void) async throws -> XrayAdmissionCode,
        fixtureIPC: @Sendable (Data) throws -> Void
    ) async throws {
        let directory = stagingParent.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let staged = directory.appending(path: "bimeron-core")
        let attributes = try FileManager.default.attributesOfItem(atPath: executable.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw XrayAdmissionError.unavailable
        }
        try FileManager.default.copyItem(at: executable, to: staged)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: staged.path)
        let identity = try executableIdentity(staged)
        guard identity.digest == expectedDigest else { throw XrayAdmissionError.unavailable }
        try await admitSelection(snapshot, in: store, executable: staged, identity: identity,
                                 admit: admit, fixtureIPC: fixtureIPC)
    }

    private static func admitSelection(
        _ snapshot: LocalXrayStore.Snapshot, in store: LocalXrayStore,
        executable: URL, identity: ExecutableIdentity,
        admit: @Sendable (URL, Data, @Sendable () throws -> Void) async throws -> XrayAdmissionCode,
        fixtureIPC: @Sendable (Data) throws -> Void
    ) async throws {
        let verify: @Sendable () throws -> Void = {
            guard try executableIdentity(executable) == identity else { throw XrayAdmissionError.unavailable }
        }
        try verify()
        try await store.handOffVerifiedSelection(in: snapshot, validate: { envelope in
            let code = try await admit(executable, envelope, verify)
            guard code == .ok else { throw Rejection(code: code) }
            try Task.checkCancellation()
            try verify()
        }, handOff: fixtureIPC)
    }

    private struct ExecutableIdentity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let digest: String
    }

    private static func executableIdentity(_ executable: URL) throws -> ExecutableIdentity {
        let descriptor = executable.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW) } ?? -1
        }
        guard descriptor >= 0 else { throw XrayAdmissionError.unavailable }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var state = stat()
        guard fstat(descriptor, &state) == 0, state.st_mode & S_IFMT == S_IFREG else {
            throw XrayAdmissionError.unavailable
        }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 128 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        var pathState = stat()
        let status = executable.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return lstat(path, &pathState)
        }
        guard status == 0, pathState.st_mode & S_IFMT == S_IFREG,
              pathState.st_dev == state.st_dev, pathState.st_ino == state.st_ino else {
            throw XrayAdmissionError.unavailable
        }
        return ExecutableIdentity(device: state.st_dev, inode: state.st_ino, digest: digest)
    }
}
