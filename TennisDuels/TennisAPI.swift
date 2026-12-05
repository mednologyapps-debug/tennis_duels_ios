import Foundation

struct PlayerProfile: Decodable {
    let email: String
    let player: Player?
}

struct Choice: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String
}

struct Player: Decodable, Identifiable {
    struct Level: Decodable {
        let id: Int
        let name: String
        let minScore: Int
        let maxScore: Int?
    }

    let id: Int
    let name: String
    let lastname: String
    let gender: String?
    let countryIsoCode: String?
    let playerCode: String?
    let score: Int
    let level: Level?
    let playingStyle: Choice?
    let ranking: Int?
    let isCurrentPlayer: Bool?
    let createdAt: String?

    var fullName: String { "\(name) \(lastname)" }
    var shortName: String { lastname.first.map { "\(name) \($0)." } ?? name }
    var levelNumber: Int { Int(level?.name.split(whereSeparator: { !$0.isNumber }).first ?? "") ?? level?.id ?? 0 }
    var avatar: String { gender == "female" ? "avatar_female" : "avatar_male" }
    var figure: String { gender == "female" ? "female" : "male" }
    var flag: String {
        let code = countryIsoCode?.uppercased().unicodeScalars.map(\.value) ?? []
        guard code.count == 2, code.allSatisfy({ (65...90).contains($0) }) else { return "🌐" }
        return code.compactMap { UnicodeScalar(127397 + $0) }.map(String.init).joined()
    }
    var country: String {
        guard let countryIsoCode else { return "—" }
        return Locale(identifier: "es").localizedString(forRegionCode: countryIsoCode) ?? countryIsoCode
    }
}

struct Ranking: Decodable {
    struct Position: Decodable { let ranking: Int }
    let player: Position
    let leaderboard: [Player]
}

struct DuelSummary: Decodable {
    struct Stats: Decodable {
        let completed: Int
        let won: Int
        let winRate: Double?
        let pointsWon: Int
    }
    let actionRequired: Int
    let stats: Stats
}

struct Duel: Decodable, Identifiable {
    let id: Int
    let direction: String
    let statusLabel: String
    let challenger: Player?
    let challenged: Player?
    let venue: Choice?
    let modality: Choice?
    var opponent: Player? { direction == "received" ? challenger : challenged }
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

    private struct Styles: Decodable { let playingStyles: [Choice] }
    private struct Duels: Decodable { let duels: [Duel] }

    func register(email: String, password: String, confirmation: String) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: [
            "email": email, "password": password, "password_confirmation": confirmation,
            "device_name": "Tennis Duels iOS"
        ])
        let data = try await request("register", method: "POST", body: body)
        return try JSONDecoder().decode(LoginResponse.self, from: data).token
    }

    func profile(token: String) async throws -> PlayerProfile {
        try decode(PlayerProfile.self, await request("profile", token: token))
    }

    func styles(token: String) async throws -> [Choice] {
        try decode(Styles.self, await request("playing-styles", token: token)).playingStyles
    }

    func completeProfile(token: String, name: String, lastname: String, gender: String, phone: String, country: String, style: Int) async throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "name": name, "lastname": lastname, "gender": gender, "phone": phone.trimmingCharacters(in: .whitespacesAndNewlines),
            "country_iso_code": country, "playing_style_id": style
        ])
        do {
            _ = try await request("player", method: "POST", token: token, body: data)
        } catch let error as APIError where error.status == 409 {
            // The caller reloads the existing player profile.
        }
    }

    func ranking(token: String) async throws -> Ranking {
        try decode(Ranking.self, await request("ranking", token: token))
    }

    func summary(token: String) async throws -> DuelSummary {
        try decode(DuelSummary.self, await request("duels/summary", token: token))
    }

    func duels(token: String) async throws -> [Duel] {
        try decode(Duels.self, await request("duels", token: token)).duels
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: data)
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
