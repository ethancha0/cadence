import SwiftUI

/// Signs in to Cadence, or out. An ordinary window, since nothing in the island can be typed into.
struct SignInView: View {
    static let windowID = "cadence"
    let account: CadenceAccount

    @State private var email = ""
    @State private var password = ""
    @State private var problem: String?
    @State private var isBusy = false
    @FocusState private var focus: Field?
    private enum Field { case email, password }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let email = account.email { signedIn(email) } else { form }
        }
        .padding(24)
        .frame(width: 360, alignment: .leading)
    }

    private func signedIn(_ email: String) -> some View {
        Group {
            Text("Signed in to Cadence").font(.headline)
            Text("Your calendar shows beside the notch as \(email). Camera and presence data never leave this Mac.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Sign out") { account.signOut() }
        }
    }

    private var form: some View {
        Group {
            Text("Sign in to Cadence").font(.headline)
            Text("Use the same email and password as the website. Your password isn’t saved.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                TextField("Email", text: $email).textContentType(.username).focused($focus, equals: .email)
                SecureField("Password", text: $password).textContentType(.password).focused($focus, equals: .password)
            }
            .textFieldStyle(.roundedBorder)
            .onSubmit(signIn)
            .disabled(isBusy)
            if let problem {
                Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Button(isBusy ? "Signing in…" : "Sign in", action: signIn)
                .keyboardShortcut(.defaultAction)
                .disabled(isBusy || email.isEmpty || password.isEmpty)
        }
        .onAppear { focus = .email }
    }

    private func signIn() {
        guard !isBusy, !email.isEmpty, !password.isEmpty else { return }
        isBusy = true
        problem = nil
        Task {
            do throws(CadenceAccount.Problem) {
                try await account.signIn(email: email.trimmingCharacters(in: .whitespaces), password: password)
                password = ""
            } catch {
                problem = error.message
            }
            isBusy = false
        }
    }
}
