import LoopbackAPI
import LoopbackHealth
import SwiftUI

struct HomeView: View {
    let account: Account

    @Environment(AppModel.self) private var model
    @State private var agenda: [CalendarEntry] = []
    @State private var workouts: [Workout] = []
    @State private var sharing: Set<DataDomain> = [.training]
    @State private var report: SyncReport?
    @State private var watchStatus: String?
    @State private var problem: String?
    @State private var isBusy = false

    var body: some View {
        NavigationStack {
            List {
                if let problem {
                    Text(problem).foregroundStyle(.red)
                }
                Section("Coming up") {
                    ForEach(agenda.prefix(5), id: \.self) { entry in
                        LabeledContent(entry.title, value: entry.date.description)
                    }
                    if agenda.isEmpty { Text("Nothing planned").foregroundStyle(.secondary) }
                }
                Section("On the server") {
                    ForEach(workouts) { workout in
                        LabeledContent(
                            workout.activityType.capitalized,
                            value: workout.startDate.formatted(date: .abbreviated, time: .shortened)
                        )
                    }
                    if workouts.isEmpty { Text("No workouts yet").foregroundStyle(.secondary) }
                }
                Section("Share with your coach") {
                    ForEach(DataDomain.allCases, id: \.self) { domain in
                        Toggle(domain.rawValue.capitalized, isOn: isShared(domain))
                            .disabled(domain == .training)
                    }
                }
                Section("Sync") {
                    Button("Allow Health and sync", action: allowAndSync)
                    if let report {
                        LabeledContent("Workouts sent", value: "\(report.workoutsSent)")
                        LabeledContent("Days sent", value: "\(report.metricDaysSent)")
                        LabeledContent("New sleep samples", value: "\(report.newSleepSamples)")
                        ForEach(report.failures, id: \.part) { failure in
                            Text("\(failure.part.rawValue): \(failure.message)").foregroundStyle(.red)
                        }
                    }
                    Button("Put sessions on the watch", action: syncWatch)
                    if let watchStatus { Text(watchStatus).foregroundStyle(.secondary) }
                    #if DEBUG && targetEnvironment(simulator)
                    Button("Add sample health data") { run { try await SampleData.add() } }
                    #endif
                }
                Button("Sign out", role: .destructive) { Task { await model.signOut() } }
            }
            .disabled(isBusy)
            .navigationTitle(account.displayName)
            .refreshable { await load() }
            .task {
                sharing = await model.sync?.sharing ?? sharing
                await load()
                guard let reports = await model.sync?.reports() else { return }
                for await report in reports {
                    self.report = report
                    await load()
                }
            }
        }
    }

    private func load() async {
        guard let client = model.session.client else { return }
        do {
            agenda = try await client.calendar().filter { !$0.completed }
            workouts = try await client.workouts(limit: 5)
            problem = nil
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }

    private func isShared(_ domain: DataDomain) -> Binding<Bool> {
        Binding {
            sharing.contains(domain)
        } set: { isOn in
            if isOn { sharing.insert(domain) } else { sharing.remove(domain) }
            let choice = sharing
            run { try await model.sync?.setSharing(choice) }
        }
    }

    private func allowAndSync() {
        run {
            try await model.sync?.requestAuthorization()
            await model.sync?.sync()
        }
    }

    private func syncWatch() {
        run {
            guard let watch = model.watch else { return }
            guard await watch.requestAuthorization() else {
                watchStatus = "Not allowed to schedule workouts"
                return
            }
            let report = try await watch.sync()
            watchStatus = "\(report.added) added, \(report.changed) changed, \(report.removed) removed"
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        isBusy = true
        Task {
            defer { isBusy = false }
            do { try await work() } catch { problem = error.localizedDescription }
        }
    }
}
