import Foundation

struct PlayerProfile: Decodable {
    let id: Int?
    let email: String
    var player: Player?
    var energy: EnergyBalance?
}

struct EnergyBalance: Decodable, Equatable {
    let date: String
    let max: Int
    let bonus: Int?
    var capacityLabel: String { (bonus ?? 0) > 0 ? "\(max - (bonus ?? 0)) +\(bonus ?? 0)" : String(max) }
    let available: Int
    let pending: Int
    let reserved: Int
    let consumed: Int
    let timezone: String
    let resetsAt: String

    static func day(for date: Date, timezone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timezone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

struct DuelEnergy: Decodable, Equatable {
    let cost: Int
    let date: String
    let canAfford: Bool
    let reason: String?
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
    let uuid: String?
    let userId: Int?
    let name: String
    let lastname: String
    let gender: String?
    let countryIsoCode: String?
    let playerCode: String?
    var score: Int
    var level: Level?
    var friendship: Friendship?
    var friendsCount: Int?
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

private struct PublicPlayerResponse: Decodable {
    let player: Player
    private enum CodingKeys: String, CodingKey { case player, friendship, friendsCount }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var result = try container.decodeIfPresent(Player.self, forKey: .player) ?? Player(from: decoder)
        result.friendship = try container.decodeIfPresent(Friendship.self, forKey: .friendship) ?? result.friendship
        result.friendsCount = try container.decodeIfPresent(Int.self, forKey: .friendsCount) ?? result.friendsCount
        player = result
    }
}
struct Friendship: Decodable, Equatable {
    let status: String
    let friendshipId: Int?
}
struct MissionData: Decodable, Identifiable {
    struct Icon: Decodable { let key: String; let svg: String }
    let id: Int
    let code: String
    let frequency: String
    let rule: String
    let icon: Icon
    let title: String
    let description: String
    let progress: Int
    let target: Int
    let rewardPoints: Int
    let rewardEnergy: Int
    let status: String
    let periodEnd: String?
}
struct Missions: Decodable {
    struct Resets: Decodable { let dailyAt: String; let weeklyAt: String }
    var daily: [MissionData]
    var weekly: [MissionData]
    var milestones: [MissionData]
    var claimableCount: Int
    let resets: Resets
    var all: [MissionData] { daily + weekly + milestones }
    mutating func apply(_ mission: MissionData) {
        daily = daily.map { $0.id == mission.id ? mission : $0 }
        weekly = weekly.map { $0.id == mission.id ? mission : $0 }
        milestones = milestones.map { $0.id == mission.id ? mission : $0 }
        claimableCount = all.filter { $0.status == "claimable" }.count
    }
}
struct MissionClaim: Decodable {
    struct RewardPlayer: Decodable { let score: Int; let level: Player.Level? }
    let mission: MissionData
    let player: RewardPlayer
    let energy: EnergyBalance
}
struct FriendEntry: Decodable, Identifiable {
    let friendshipId: Int
    let player: Player
    var id: Int { friendshipId }
}
struct FriendRequest: Decodable, Identifiable {
    let id: Int
    let player: Player
}
struct BlockEntry: Decodable { let player: Player }
struct FriendsSummary: Decodable { let pendingReceived: Int; let friendsCount: Int }
struct FriendsData {
    let friends: [FriendEntry]
    let received: [FriendRequest]
    let sent: [FriendRequest]
    let blocks: [BlockEntry]
    let summary: FriendsSummary
}
enum FriendshipAction: Equatable {
    case add, accept, reject, cancel, remove, block, unblock
}
struct CommunityNotice: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let mission: Bool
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

struct DuelGame: Codable, Hashable {
    let challengerScore: Int
    let challengedScore: Int

    var valid: Bool {
        let high = max(challengerScore, challengedScore)
        let margin = abs(challengerScore - challengedScore)
        return min(challengerScore, challengedScore) >= 0 && high <= 99 &&
            high >= 11 && margin >= 2 && (high == 11 || margin == 2)
    }
}

struct DuelCatalog: Decodable {
    struct Rules: Decodable {
        struct Energy: Decodable {
            let dailyMax: Int
            let timezone: String
        }
        let minWagerCap: Int
        let minWager: Int?
        let energy: Energy?
    }
    let modalities: [DuelModality]
    let venues: [DuelVenue]
    let matchTypes: [DuelType]
    let rules: Rules
}

struct DuelModality: Decodable, Identifiable {
    let id: Int
    let name: String
    let setsToWin: Int?
}

struct DuelVenue: Decodable, Identifiable {
    let id: Int
    let name: String
    let address: String?
    let city: String?

    var location: String {
        [address, city].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

struct DuelType: Decodable, Identifiable {
    let id: Int
    let name: String
    let affectsScore: Bool?
    let code: String?
    let energyCost: Int?
}

enum DuelAction: String {
    case accept, reject, cancel, confirm
}

struct Duel: Decodable, Identifiable {
    struct Actions: Decodable {
        let accept: Bool?
        let reject: Bool?
        let cancel: Bool?
        let report: Bool?
        let confirm: Bool?
        let editReport: Bool?
    }

    let id: Int
    let direction: String
    let statusLabel: String
    let challenger: Player?
    let challenged: Player?
    let venue: DuelVenue?
    let modality: DuelModality?
    let matchType: DuelType?
    let actions: Actions?
    let scheduledAt: String?
    let energyDate: String?
    let reportDeadlineAt: String?
    let energy: DuelEnergy?
    let completedAt: String?
    let updatedAt: String?
    let createdAt: String?
    let wageredScore: Int?
    let games: [DuelGame]?
    let winnerId: Int?
    let pointsWon: Int?
    let pointsLost: Int?

    var opponent: Player? { received ? challenger : challenged }
    var received: Bool { direction == "received" }
    var done: Bool { ["completed", "rejected", "cancelled", "expired"].contains(statusLabel) }
    var pending: Bool { !done && (actions?.accept == true || actions?.report == true || actions?.confirm == true) }
    var ranked: Bool { matchType?.affectsScore == true }

    var statusText: String {
        switch statusLabel {
        case "pending": return "Pendiente"
        case "accepted": return actions?.report == true ? "Por registrar" : "Programado"
        case "reported": return "Por confirmar"
        case "disputed": return "En disputa"
        case "completed": return "Finalizado"
        case "rejected": return "Rechazado"
        case "cancelled": return "Cancelado"
        case "expired": return "Vencido"
        default: return "Reto"
        }
    }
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
    private struct ServerFailure: Decodable {
        let message: String?
        let errors: [String: [String]]?
    }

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

    func energy(token: String, date: String? = nil) async throws -> EnergyBalance {
        let query = date.map { [URLQueryItem(name: "date", value: $0)] } ?? []
        return try decode(EnergyBalance.self, await request("energy", token: token, query: query))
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

    func duelAction(_ action: DuelAction, id: Int, token: String) async throws {
        _ = try await request("duels/\(id)/\(action.rawValue)", method: "PATCH", token: token)
    }

    func report(_ games: [DuelGame], id: Int, token: String) async throws {
        let data = try JSONSerialization.data(withJSONObject: ["games": games.map {
            ["challenger_score": $0.challengerScore, "challenged_score": $0.challengedScore]
        }])
        _ = try await request("duels/\(id)/result", method: "POST", token: token, body: data)
    }

    func rival(uuid: String, token: String) async throws -> Player {
        try decode(PublicPlayerResponse.self, await request("players/\(uuid)", token: token)).player
    }

    func missions(token: String) async throws -> Missions {
        try decode(Missions.self, await request("missions", token: token))
    }

    func claimMission(id: Int, token: String) async throws -> MissionClaim {
        try decode(MissionClaim.self, await request("missions/\(id)/claim", method: "POST", token: token))
    }

    func friendsSummary(token: String) async throws -> FriendsSummary {
        try decode(FriendsSummary.self, await request("friends/summary", token: token))
    }

    func friends(token: String) async throws -> FriendsData {
        struct Friends: Decodable { let friends: [FriendEntry] }
        struct Requests: Decodable { let requests: [FriendRequest] }
        struct Blocks: Decodable { let blocks: [BlockEntry] }
        async let entries = request("friends", token: token)
        async let received = request("friends/requests", token: token, query: [URLQueryItem(name: "type", value: "received")])
        async let sent = request("friends/requests", token: token, query: [URLQueryItem(name: "type", value: "sent")])
        async let blocked = request("blocks", token: token)
        async let counts = friendsSummary(token: token)
        return try await FriendsData(friends: decode(Friends.self, entries).friends,
                                     received: decode(Requests.self, received).requests,
                                     sent: decode(Requests.self, sent).requests,
                                     blocks: decode(Blocks.self, blocked).blocks, summary: counts)
    }

    func searchPlayers(query: String, token: String) async throws -> [Player] {
        struct Response: Decodable { let players: [PublicPlayerResponse]?; let results: [PublicPlayerResponse]?; let data: [PublicPlayerResponse]? }
        let payload = try await request("players/search", token: token, query: [URLQueryItem(name: "q", value: query)])
        if let direct = try? decode([PublicPlayerResponse].self, payload) { return direct.map(\.player) }
        let result = try decode(Response.self, payload)
        guard let players = result.players ?? result.results ?? result.data else {
            throw APIError(detail: "La búsqueda devolvió una respuesta inválida.")
        }
        return players.map(\.player)
    }

    func friendship(_ action: FriendshipAction, userId: Int?, requestId: Int?, token: String) async throws {
        switch action {
        case .add, .block:
            guard let userId else { throw APIError(detail: "Jugador no disponible.") }
            let data = try JSONSerialization.data(withJSONObject: ["user_id": userId])
            _ = try await request(action == .add ? "friends/requests" : "blocks", method: "POST", token: token, body: data)
        case .accept, .reject, .cancel:
            guard let requestId else { throw APIError(detail: "Solicitud no disponible.") }
            let suffix = action == .accept ? "accept" : action == .reject ? "reject" : "cancel"
            _ = try await request("friends/requests/\(requestId)/\(suffix)", method: "PATCH", token: token)
        case .remove, .unblock:
            guard let userId else { throw APIError(detail: "Jugador no disponible.") }
            _ = try await request("\(action == .remove ? "friends" : "blocks")/\(userId)", method: "DELETE", token: token)
        }
    }

    func catalog(token: String) async throws -> DuelCatalog {
        try decode(DuelCatalog.self, await request("duels/catalog", token: token))
    }

    func createDuel(rivalId: Int, mode: Int, venue: Int, type: Int, date: Date, wager: Int, token: String) async throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "challenged_id": rivalId, "duel_modality_id": mode, "venue_id": venue,
            "match_type_id": type, "scheduled_at": ISO8601DateFormatter().string(from: date),
            "wagered_score": wager
        ])
        _ = try await request("duels", method: "POST", token: token, body: data)
    }

    func watchDuelChanges(url: URL, userID: Int, token: String, onChange: (String, String?) async -> Void) async throws {
        let socket = URLSession.shared.webSocketTask(with: url)
        let channel = "private-App.Models.User.\(userID)"
        socket.resume()
        defer { socket.cancel(with: .goingAway, reason: nil) }
        try await withTaskCancellationHandler {
            while !Task.isCancelled {
                let message = try await socket.receive()
                let payload: Data
                switch message {
                case .data(let data): payload = data
                case .string(let value): payload = Data(value.utf8)
                @unknown default: continue
                }
                guard let event = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else { continue }
                switch event["event"] as? String {
                case "pusher:connection_established":
                    let data = Data((event["data"] as? String ?? "").utf8)
                    struct Connection: Decodable { let socket_id: String }
                    let socketID = try JSONDecoder().decode(Connection.self, from: data).socket_id
                    let body = try JSONSerialization.data(withJSONObject: ["socket_id": socketID, "channel_name": channel])
                    struct Authorization: Decodable { let auth: String }
                    let response = try await request("broadcasting/auth", method: "POST", token: token, body: body)
                    let auth = try JSONDecoder().decode(Authorization.self, from: response).auth
                    try await send("pusher:subscribe", data: ["channel": channel, "auth": auth], socket: socket)
                    try await send("pusher:subscribe", data: ["channel": "ranking"], socket: socket)
                case "pusher:ping":
                    try await send("pusher:pong", data: [:], socket: socket)
                case "duel.changed", "mission.completed", "friendship.changed", "pusher_internal:subscription_succeeded":
                    if event["channel"] as? String == channel {
                        let raw = event["data"] as? String ?? ""
                        let details = (event["data"] as? [String: Any]) ?? ((try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any])
                        let name = event["event"] as? String ?? ""
                        await onChange(name, details?[name == "mission.completed" ? "title" : "type"] as? String)
                    }
                case "ranking.changed":
                    if event["channel"] as? String == "ranking" {
                        let raw = event["data"] as? String ?? ""
                        let details = (event["data"] as? [String: Any]) ?? ((try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any])
                        let includesMe = (details?["user_ids"] as? [Int])?.contains(userID) == true
                        await onChange("ranking.changed", includesMe ? "self" : nil)
                    }
                case "pusher:error":
                    throw APIError(detail: "No se pudo conectar al canal de retos.")
                default: break
                }
            }
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }

    private func send(_ event: String, data: [String: String], socket: URLSessionWebSocketTask) async throws {
        let payload = try JSONSerialization.data(withJSONObject: ["event": event, "data": data])
        try await socket.send(.string(String(decoding: payload, as: UTF8.self)))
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
        body: Data? = nil,
        query: [URLQueryItem] = []
    ) async throws -> Data {
        guard let baseURL else { throw APIError(detail: "Configura la URL de la API para continuar.") }
        var endpoint = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { endpoint?.queryItems = query }
        guard let url = endpoint?.url else { throw APIError(detail: "La dirección de la API no es válida.") }
        var request = URLRequest(url: url, timeoutInterval: 20)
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
        case 403, 409, 422:
            let failure = try? JSONDecoder().decode(ServerFailure.self, from: data)
            let firstError = failure?.errors?.values.compactMap(\.first).first
            let detail = failure?.errors?["energy"]?.first ?? failure?.errors?["wagered_score"]?.first ??
                firstError ?? failure?.message ?? "Revisa los datos ingresados."
            throw APIError(detail: detail, status: status)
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
