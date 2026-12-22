import LoopbackAPI
import LoopbackHealth
import LoopbackWorkouts
import SwiftUI

@main
struct ExampleApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            switch model.session.state {
            case .signedIn(let account): HomeView(account: account)
            case .signedOut, .expired: SignInView()
            }
        }
        .environment(model)
    }
}

/// Ties the three modules together. It is made as the app launches, also when
/// iOS launches it in the background for new Health data.
@MainActor
@Observable
final class AppModel {
    let session = LoopbackSession(store: KeychainCredentialStore())
    private(set) var sync: HealthSync?
    private(set) var watch: WatchSchedule?

    init() {
        startSyncing()
    }

    func signIn(server: String, username: String, password: String) async throws {
        try await session.signIn(server: server, username: username, password: password)
        startSyncing()
    }

    func signOut() async {
        await sync?.stop()
        await watch?.removeAll()
        (sync, watch) = (nil, nil)
        await session.signOut()
    }

    private func startSyncing() {
        guard let client = session.client, let account = session.account else { return }
        let watch = WatchSchedule(client: client, account: account.id)
        let sync = HealthSync(client: client, account: account.id, matcher: watch.matcher)
        self.watch = watch
        self.sync = sync
        Task { await sync.start() }
    }
}
