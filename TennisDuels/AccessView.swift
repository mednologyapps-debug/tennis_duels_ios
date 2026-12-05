import SwiftUI

@MainActor
final class SessionModel: ObservableObject {
    @Published private(set) var profile: PlayerProfile?
    @Published private(set) var busy = false
    @Published private(set) var error: String?

    private let api = TennisAPI(baseURL: Bundle.main.object(forInfoDictionaryKey: "TennisDuelsAPIURL") as? String ?? "")
    private var token: String?

    var isConfigured: Bool { api.isConfigured }

    func login(email: String, password: String) async {
        await run {
            let newToken = try await api.login(email: email.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
            do {
                profile = try await api.profile(token: newToken)
                token = newToken
            } catch {
                try? await api.logout(token: newToken)
                throw error
            }
        }
    }

    func logout() async {
        guard let token else { return }
        await run {
            do {
                try await api.logout(token: token)
            } catch let failure as APIError where failure.status == 401 {
                // The server has already ended the session.
            }
            self.token = nil
            profile = nil
        }
    }

    private func run(_ action: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }

        do {
            try await action()
        } catch is CancellationError {
            return
        } catch let failure as APIError {
            error = failure.detail
        } catch {
            self.error = "No pudimos conectar con Tennis Duels. Inténtalo de nuevo."
        }
    }
}

@MainActor
struct AccessView: View {
    @StateObject private var session = SessionModel()
    @State private var email = ""
    @State private var password = ""

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Tennis Duels")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    VStack(alignment: .leading, spacing: 15) {
                        if let profile = session.profile {
                            Text("Mi cuenta").font(.title2.bold())
                            Text(profile.email)
                            Text(profile.hasPlayer ? "Perfil de jugador activo" : "Perfil de jugador pendiente")
                            actionButton(session.busy ? "Cerrando sesión…" : "Cerrar sesión") {
                                Task { await session.logout() }
                            }
                            .disabled(session.busy)
                        } else {
                            Text("Inicia sesión").font(.title2.bold())
                            TextField("Correo electrónico", text: $email)
                                .keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .textContentType(.username)
                                .textFieldStyle(.roundedBorder)
                                .disabled(session.busy)
                            SecureField("Contraseña", text: $password)
                                .textContentType(.password)
                                .textFieldStyle(.roundedBorder)
                                .disabled(session.busy)
                            if !session.isConfigured {
                                Text("Configura la URL de la API para conectar la app.")
                            }
                            actionButton(session.busy ? "Ingresando…" : "Iniciar sesión") {
                                let submittedPassword = password
                                password = ""
                                Task { await session.login(email: email, password: submittedPassword) }
                            }
                            .disabled(!session.isConfigured || session.busy ||
                                      email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                        }
                        if let error = session.error {
                            Text(error).foregroundStyle(.red)
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
                }
                .frame(maxWidth: 420)
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background {
            LinearGradient(
                colors: [Color(red: 0.93, green: 0.90, blue: 1), Color(red: 1, green: 0.96, blue: 0.95)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            .opacity(0.30)
            .ignoresSafeArea()
        }
    }

    private func actionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity).padding(.vertical, 5)
        }
        .buttonStyle(.borderedProminent)
    }
}
