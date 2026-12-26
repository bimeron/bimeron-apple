import BimeronGeoData
import SwiftUI

/// The host supplies authorized transports, Core validators and session ownership.
@MainActor
struct GeoDatabaseServices {
    let store: GeoPairStore
    let download: (GeoDataKind) async throws -> (GeoRelease, any GeoDataTransport)
    let chooseFile: (GeoDataKind) async throws -> (GeoRelease, URL)?
    let session: () -> UUID?
    /// The owner rechecks session identity at the effect and applies this exact manifest.
    let restart: (UUID, GeoManifest) -> Void
    var downloadPair: (() async throws -> (geoip: GeoChange, geosite: GeoChange))? = nil

    func perform(_ action: GeoDatabasesView.Action, for kind: GeoDataKind) async throws -> GeoSnapshot? {
        let change: GeoChange
        switch action {
        case .cancel: return nil
        case .download:
            if let downloadPair {
                let pair = try await downloadPair()
                try Task.checkCancellation()
                return try await store.update(geoip: pair.geoip, geosite: pair.geosite)
            }
            let (release, transport) = try await download(kind)
            change = .download(release, transport)
        case .chooseFile:
            guard let (release, file) = try await chooseFile(kind) else { return nil }
            change = .local(release, file)
        case .disable: change = .disable
        case .verify: return try await store.verifyCurrent()
        }
        try Task.checkCancellation()
        return try await store.update(geoip: kind == .geoip ? change : .keep,
                                      geosite: kind == .geosite ? change : .keep)
    }

}

extension GeoDatabasesView.Action {
    @discardableResult
    func cancelOperation(_ operation: Task<Void, Never>?) -> Bool {
        guard self == .cancel else { return false }
        operation?.cancel()
        return true
    }
}

struct GeoDatabaseSettings: View {
    var services: GeoDatabaseServices?
    var localDatabase: GeoLocalDatabase? = nil
    var automaticUpdate: GeoAutomaticUpdate? = nil
    var translate: (String) -> String = { $0 }
    var showsTitle = true
    #if DEBUG
    @State private var fixture: GeoDatabaseFixture?
    #endif

    private var activeServices: GeoDatabaseServices? {
        #if DEBUG
        if let fixture { return fixture.services }
        #endif
        return services
    }

    private var offersFixture: Bool {
        #if DEBUG
        return services == nil && localDatabase == nil
            && GeoLocalDatabase.routingFixtureEnabled
        #else
        return false
        #endif
    }

    private var fixtureMode: Bool {
        #if DEBUG
        return fixture != nil
        #else
        return false
        #endif
    }
    @State private var automaticEnabled = false
    @State private var automaticStatus: String?

    private var offersAutomaticUpdate: Bool {
        automaticUpdate != nil || (!offersFixture && activeServices == nil && GeoDatabaseServices.liveProviderEnabled)
    }

    @State private var integrityMessage: String?
    @State private var resultMessage: String?
    @State private var manifest: GeoManifest?
    @State private var busy: GeoDataKind?
    @State private var operation: Task<Void, Never>?
    @State private var error: String?
    @State private var session: UUID?
    @State private var offerRestart = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GeoDatabasesView(manifest: manifest, downloading: busy, perform: perform,
                             offerRestart: $offerRestart, apply: apply, canUpdate: activeServices != nil, fixtureMode: fixtureMode, translate: translate, showsTitle: showsTitle)
            HStack {
                Button(translate("Reload manifest")) { inspectLocal(checkFiles: false) }
                Button(translate("Check local files")) { inspectLocal(checkFiles: true) }
                    .disabled(manifest?.geoip == nil && manifest?.geosite == nil)
            }
            .disabled(operation != nil || (offersFixture && !fixtureMode))
            if let resultMessage { Text(translate(resultMessage)).foregroundStyle(.secondary) }
            if let integrityMessage {
                Text(translate(integrityMessage)).foregroundStyle(.secondary)
            }
            #if DEBUG
            if offersFixture {
                if let fixture {
                    Button(translate("Import sample pair")) { importFixturePair(fixture) }
                        .disabled(operation != nil)
                    Text(translate("Test cache only. Applying to the tunnel extension is unavailable."))
                        .foregroundStyle(.secondary)
                } else {
                    Button(translate("Open GeoData fixture")) { openFixture() }
                        .disabled(operation != nil)
                }
            }
            #endif
            if offersAutomaticUpdate {
                Toggle(translate("Automatically update installed provider databases"), isOn: $automaticEnabled)
                if let automaticStatus { Text(translate(automaticStatus)).foregroundStyle(.secondary) }
            }
            if activeServices == nil && !offersFixture && GeoDatabaseServices.liveProviderEnabled {
                Button(translate("Update GeoData pair")) { updateFromProvider() }
                    .disabled(operation != nil)
            }
            if activeServices == nil {
                Text(translate("View and check local files only. Changes require a Core validator and an approved source."))
                    .foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .task(id: fixtureMode) {
            guard !offersFixture || fixtureMode else { return }
            do { try await loadLocal(checkFiles: false) }
            catch is CancellationError {}
            catch { self.error = error.localizedDescription }
        }
        .task(id: automaticEnabled) {
            guard automaticEnabled, let updater = automaticUpdate ?? GeoDatabaseServices.configuredProvider() else {
                automaticStatus = nil
                return
            }
            while !Task.isCancelled {
                if operation == nil { await runAutomaticCheck(updater) }
                do { try await Task.sleep(for: .seconds(GeoManifest.checkInterval)) }
                catch { return }
            }
        }
        .onDisappear { operation?.cancel() }
    }

    #if DEBUG
    private func openFixture() {
        do {
            fixture = try GeoDatabaseFixture()
            manifest = nil
            error = nil
            integrityMessage = nil
            resultMessage = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func importFixturePair(_ fixture: GeoDatabaseFixture) {
        guard operation == nil else { return }
        error = nil
        integrityMessage = nil
        resultMessage = nil
        operation = Task {
            defer { operation = nil }
            do {
                manifest = try await fixture.importPair().manifest
                resultMessage = "Test database pair saved."
            }
            catch is CancellationError {}
            catch { self.error = error.localizedDescription }
        }
    }
    #endif

    private func loadLocal(checkFiles: Bool) async throws {
        let database = try localDatabase ?? activeServices.map { GeoLocalDatabase(store: $0.store) }
            ?? GeoLocalDatabase.applicationSupport()
        let loaded = try await database.read()
        try Task.checkCancellation()
        manifest = loaded
        if checkFiles, let manifest {
            try await database.checkCurrentFiles(manifest)
            integrityMessage = "Local files match the manifest. Tunnel access is unverified."
        }
    }

    private func inspectLocal(checkFiles: Bool) {
        guard operation == nil else { return }
        error = nil
        integrityMessage = nil
        operation = Task {
            defer { operation = nil }
            do { try await loadLocal(checkFiles: checkFiles) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func runAutomaticCheck(_ updater: GeoAutomaticUpdate) async {
        automaticStatus = "Checking installed provider databases…"
        do {
            let result = try await updater.check(at: Date())
            guard !Task.isCancelled else { return }
            switch result {
            case .notDue: automaticStatus = "No provider databases are due for an update."
            case .upToDate: automaticStatus = "The database pair is up to date."
            case .published(let updated):
                manifest = updated
                integrityMessage = nil
                automaticStatus = "Databases updated for future connections."
            }
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            automaticStatus = "Automatic database update failed."
        }
    }

    private func updateFromProvider() {
        guard operation == nil, !offersFixture, let updater = GeoDatabaseServices.configuredProvider() else { return }
        error = nil
        resultMessage = nil
        integrityMessage = nil
        busy = .geoip
        operation = Task {
            defer { operation = nil; busy = nil }
            do {
                switch try await updater.updateNow() {
                case .published(let updated):
                    manifest = updated
                    resultMessage = translate("Database changes saved.")
                case .notDue, .upToDate:
                    resultMessage = translate("The database pair is up to date.")
                }
            } catch is CancellationError {} catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func perform(_ kind: GeoDataKind, _ action: GeoDatabasesView.Action) {
        if action.cancelOperation(operation) { return }
        guard let services = activeServices else { return }
        guard operation == nil else { return }
        error = nil
        integrityMessage = nil
        resultMessage = nil
        busy = kind
        let expected = services.session()
        operation = Task {
            defer { operation = nil; busy = nil }
            do {
                guard let result = try await services.perform(action, for: kind) else { return }
                manifest = result.manifest
                if action == .verify {
                    resultMessage = "Database check passed."
                    return
                }
                if fixtureMode { resultMessage = "Test database changes saved." }
                session = expected
                offerRestart = expected != nil && services.session() == expected
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func apply(_ choice: GeoApplyChoice) {
        let expected = session
        session = nil
        guard choice == .now, let services, let expected, let confirmed = manifest else { return }
        Task {
            do {
                guard try await services.store.read()?.id == confirmed.id,
                      choice.shouldRestart(expected: expected, current: services.session()) else { return }
                services.restart(expected, confirmed)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
