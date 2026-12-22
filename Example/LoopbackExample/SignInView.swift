import LoopbackAPI
import SwiftUI

struct SignInView: View {
    @Environment(AppModel.self) private var model
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var problem: String?
    @State private var isBusy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Server address", text: $server)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                    TextField("Username", text: $username)
                        .textContentType(.username)
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                } footer: {
                    if let problem {
                        Text(problem).foregroundStyle(.red)
                    } else if model.session.state == .expired {
                        Text("Your session has expired. Sign in again.")
                    }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                Button("Sign in", action: signIn)
                    .disabled(isBusy || server.isEmpty || username.isEmpty || password.isEmpty)
            }
            .navigationTitle("Loopback Example")
        }
    }

    private func signIn() {
        isBusy = true
        problem = nil
        Task {
            defer { isBusy = false }
            do {
                try await model.signIn(server: server, username: username, password: password)
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
