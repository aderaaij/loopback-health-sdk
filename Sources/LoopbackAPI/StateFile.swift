import Foundation

/// A small file with what a part of the SDK has to remember for one account:
/// ids and dates, no health data. Left out of backups, because a new phone
/// has to start over.
package struct StateFile<State: Codable & Sendable>: Sendable {
    let url: URL

    package init(name: String, account: UUID, directory: URL? = nil) {
        #if canImport(Darwin)
        let support = URL.applicationSupportDirectory
        #else
        let support = FileManager.default.temporaryDirectory
        #endif
        let folder = directory ?? support.appending(path: "LoopbackHealthSDK")
        url = folder.appending(path: "\(name)-\(account.uuidString.lowercased()).json")
    }

    package func load() -> State? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(State.self, from: data)
    }

    package func save(_ state: State) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(state)
        #if os(iOS) || os(watchOS)
        // Syncing happens in the background, with the phone locked.
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
        #if canImport(Darwin)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var file = url
        try? file.setResourceValues(values)
        #endif
    }

    package func delete() {
        try? FileManager.default.removeItem(at: url)
    }
}
