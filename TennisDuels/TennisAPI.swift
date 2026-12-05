import Foundation

struct PlayerProfile: Decodable {
    let email: String
    private let player: Player?

    var hasPlayer: Bool { player != nil }

    private struct Player: Decodable {}
}

struct APIError: LocalizedError {
    let detail: String
    var status: Int? = nil

    var errorDescription: String? { detail }
}

struct TennisAPI {
    private struct LoginPayload: Encodable {
        let email: String
        let password: String
        let device_name = "Tennis Duels iOS"
    }

    private struct LoginResponse: Decodable { let token: String }

    private let baseURL: URL?
    var isConfigured: Bool { baseURL != nil }

    init(baseURL: String) {
        let value = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))
        if let value, value.scheme?.lowercased() == "https",
           let host = value.host, !host.isEmpty,
           value.user == nil, value.password == nil, value.query == nil, value.fragment == nil,
           value.path.split(separator: "/").last == "api" {
            self.baseURL = value.url
        } else {
            self.baseURL = nil
        }
    }

    func login(email: String, password: String) async throws -> String {
        let body = try JSONEncoder().encode(LoginPayload(email: email, password: password))
        let data = try await request("login", method: "POST", body: body)
        return try JSONDecoder().decode(LoginResponse.self, from: data).token
    }

    func profile(token: String) async throws -> PlayerProfile {
        let data = try await request("profile", token: token)
        return try JSONDecoder().decode(PlayerProfile.self, from: data)
    }

    func logout(token: String) async throws {
        _ = try await request("logout", method: "POST", token: token)
    }

    private func request(
        _ path: String,
        method: String = "GET",
        token: String? = nil,
        body: Data? = nil
    ) async throws -> Data {
        guard let baseURL else { throw APIError(detail: "Configura la URL de la API para continuar.") }
        var request = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }

        let (data, response) = try await URLSession.shared.data(for: request, delegate: RejectRedirects())
        guard let status = (response as? HTTPURLResponse)?.statusCode else {
            throw APIError(detail: "La API devolvió una respuesta inválida.")
        }
        switch status {
        case 200..<300: return data
        case 401:
            let detail = token == nil ? "Revisa tu correo y contraseña." : "Tu sesión expiró."
            throw APIError(detail: detail, status: status)
        case 422: throw APIError(detail: "Revisa los datos ingresados.", status: status)
        case 429: throw APIError(detail: "Demasiados intentos. Prueba en un minuto.", status: status)
        default: throw APIError(detail: "El servidor no pudo completar la solicitud.", status: status)
        }
    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
