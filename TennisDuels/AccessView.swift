import Combine
import CoreText
import SwiftUI
import UIKit
import WebKit
import UserNotifications

@MainActor
final class SessionModel: ObservableObject {
    @Published private(set) var profile: PlayerProfile?
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var styles: [Choice] = []
    @Published private(set) var ranking: Ranking?
    @Published private(set) var summary: DuelSummary?
    @Published private(set) var duels: [Duel] = []
    @Published private(set) var missions: Missions?
    @Published private(set) var friends: FriendsData?
    @Published private(set) var missionError: String?
    @Published private(set) var friendsError: String?
    @Published private(set) var communityRevision = 0
    @Published private(set) var communityNotice: CommunityNotice?
    @Published private(set) var rewardNotices: [DuelNotice] = []
    private var revision = 0
    private var communityLoading = false

    private let api = TennisAPI(baseURL: Bundle.main.object(forInfoDictionaryKey: "TennisDuelsAPIURL") as? String ?? "")
    private var token: String?
    var isConfigured: Bool { api.isConfigured }

    func enter(email: String, password: String, confirmation: String?) async {
        await run {
            let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
            let newToken: String
            if let confirmation {
                newToken = try await api.register(email: address, password: password, confirmation: confirmation)
            } else {
                newToken = try await api.login(email: address, password: password)
            }
            do {
                profile = try await api.profile(token: newToken)
                token = newToken
            } catch {
                Task { try? await api.logout(token: newToken) }
                throw error
            }
        }
        await refresh(reuseProfile: true)
    }

    func complete(name: String, lastname: String, gender: String, phone: String, country: String, style: Int) async {
        guard let token else { return }
        await run {
            try await api.completeProfile(token: token, name: name, lastname: lastname, gender: gender, phone: phone, country: country, style: style)
            profile = try await api.profile(token: token)
        }
        await refresh(reuseProfile: true)
    }

    func refresh(reuseProfile: Bool = false) async {
        guard let token, !busy else { return }
        await run {
            if profile?.player != nil {
                async let latestDuels = api.duels(token: token)
                async let board = api.ranking(token: token)
                async let stats = api.summary(token: token)
                async let account = updatedProfile(token: token, reuse: reuseProfile)
                ranking = try await board
                duels = try await latestDuels
                summary = try await stats
                let refreshed = try await account
                if let refreshed { profile = refreshed }
                await loadCommunity(token: token)
            } else {
                styles = try await api.styles(token: token)
            }
        }
    }

    func duelAction(_ action: DuelAction, on duel: Duel) async -> Bool {
        guard let token, !busy else { return false }
        await run { try await api.duelAction(action, id: duel.id, token: token) }
        guard error == nil else { return false }
        await refresh()
        return true
    }

    func report(_ games: [DuelGame], on duel: Duel) async -> Bool {
        guard let token, !busy else { return false }
        await run { try await api.report(games, id: duel.id, token: token) }
        guard error == nil else { return false }
        await refresh()
        return true
    }

    func challengeOptions(for player: Player) async throws -> (rival: Player, catalog: DuelCatalog) {
        guard let token, let uuid = player.uuid else { throw APIError(detail: "Rival no disponible.") }
        async let rival = api.rival(uuid: uuid, token: token)
        async let catalog = api.catalog(token: token)
        return try await (rival, catalog)
    }

    func challenge(rivalId: Int, mode: Int, venue: Int, type: Int, date: Date, wager: Int) async -> Bool {
        guard let token, !busy else { return false }
        await run {
            try await api.createDuel(rivalId: rivalId, mode: mode, venue: venue, type: type, date: date, wager: wager, token: token)
        }
        guard error == nil else { return false }
        await refresh()
        return true
    }

    func energy(for day: String) async throws -> EnergyBalance {
        guard let token else { throw APIError(detail: "Tu sesión expiró.") }
        return try await api.energy(token: token, date: day)
    }

    private func updatedProfile(token: String, reuse: Bool) async throws -> PlayerProfile? {
        if reuse { return nil }
        return try await api.profile(token: token)
    }

    func refreshEnergy() async {
        guard let token, profile?.player != nil else { return }
        await run { profile?.energy = try await api.energy(token: token) }
    }

    private func message(_ error: Error) -> String {
        (error as? APIError)?.detail ?? "No pudimos conectar con Rivalia. Inténtalo de nuevo."
    }

    private func loadCommunity(token active: String, notify: Bool = true) async {
        let generation = revision
        async let missionResult = api.missions(token: active)
        async let friendResult = api.friends(token: active)
        async let balance = api.energy(token: active)
        do {
            let updated = try await missionResult
            if token == active && revision == generation && !Task.isCancelled {
                if notify, let previous = missions {
                    let previousClaims = Set(previous.all.filter { $0.status == "claimed" }.map(\.id))
                    for mission in updated.all where mission.status == "claimed" && !previousClaims.contains(mission.id) {
                        if let notice = DuelNotice.missionReward(mission) { rewardNotices.append(notice) }
                    }
                    let claimable = Set(previous.all.filter { $0.status == "claimable" }.map(\.id))
                    if let new = updated.all.first(where: { $0.status == "claimable" && !claimable.contains($0.id) }) {
                        communityNotice = CommunityNotice(text: "¡Misión completada! \(new.title)", mission: true)
                    }
                }
                missions = updated
                missionError = nil
            }
        } catch {
            if token == active && revision == generation && !Task.isCancelled { missionError = message(error) }
        }
        do {
            let updated = try await friendResult
            if token == active && revision == generation && !Task.isCancelled {
                if notify, let old = friends, communityNotice == nil {
                    let previousRequests = Set(old.received.map(\.id))
                    let previousFriends = Set(old.friends.map(\.id))
                    if updated.received.contains(where: { !previousRequests.contains($0.id) }) {
                        communityNotice = CommunityNotice(text: "Tienes una nueva solicitud de amistad.", mission: false)
                    } else if updated.friends.contains(where: { !previousFriends.contains($0.id) }) {
                        communityNotice = CommunityNotice(text: "¡Tienes un nuevo amigo!", mission: false)
                    }
                }
                friends = updated
                friendsError = nil
                communityRevision += 1
            }
        } catch {
            if token == active && revision == generation && !Task.isCancelled { friendsError = message(error) }
        }
        if let energy = try? await balance, token == active, revision == generation && !Task.isCancelled {
            profile?.energy = energy
        }
    }

    func claim(_ mission: MissionData) async {
        guard let active = token, !busy, mission.status == "claimable" else { return }
        await run {
            do {
                let response = try await api.claimMission(id: mission.id, token: active)
                missions?.apply(response.mission)
                profile?.player?.score = response.player.score
                profile?.player?.level = response.player.level
                profile?.energy = response.energy
                if let notice = DuelNotice.missionReward(response.mission) { rewardNotices.append(notice) }
                communityNotice = nil
            } catch {
                await loadCommunity(token: active)
                throw error
            }
            if let board = try? await api.ranking(token: active) { ranking = board }
            await loadCommunity(token: active)
        }
    }

    func findPlayers(_ query: String) async throws -> [Player] {
        guard let token else { throw APIError(detail: "Tu sesión expiró.") }
        return try await api.searchPlayers(query: query, token: token)
    }

    func friendProfile(_ player: Player) async throws -> Player {
        guard let token, let uuid = player.uuid else { throw APIError(detail: "Jugador no disponible.") }
        return try await api.rival(uuid: uuid, token: token)
    }

    func changeFriendship(_ action: FriendshipAction, player: Player, id: Int? = nil) async -> Bool {
        guard let active = token, !busy else { return false }
        var succeeded = false
        await run {
            do {
                try await api.friendship(action, userId: player.userId, requestId: id ?? player.friendship?.friendshipId, token: active)
                succeeded = true
                communityRevision += 1
            } catch {
                communityRevision += 1
                await loadCommunity(token: active)
                throw error
            }
            await loadCommunity(token: active)
        }
        return succeeded
    }

    func dismissCommunityNotice() { communityNotice = nil }

    func takeRewardNotices() -> [DuelNotice] {
        let pending = rewardNotices
        rewardNotices = []
        return pending
    }

    private func communityEvent(_ event: String, type: String?) async {
        if event == "ranking.changed" {
            guard let active = token, !busy else { return }
            let generation = revision
            if let board = try? await api.ranking(token: active), token == active, generation == revision { ranking = board }
            if type == "self", let account = try? await api.profile(token: active), token == active, generation == revision { profile = account }
            return
        }
        if event == "mission.completed", let title = type {
            communityNotice = CommunityNotice(text: "¡Misión completada! \(title)", mission: true)
        }
        if event == "friendship.changed", type == "requested" || type == "accepted" {
            communityNotice = CommunityNotice(text: type == "requested" ? "Tienes una nueva solicitud de amistad." : "¡Una solicitud de amistad fue aceptada!", mission: false)
        }
        await checkForDuelNotices()
    }

    func observeDuelChanges() async {
        guard let active = token, let userID = profile?.id,
              let raw = Bundle.main.object(forInfoDictionaryKey: "TennisDuelsReverbURL") as? String,
              let url = URL(string: raw), url.scheme == "wss", url.host != nil,
              url.user == nil, url.password == nil else { return }
        while token == active && !Task.isCancelled {
            do {
                try await api.watchDuelChanges(url: url, userID: userID, token: active) { event, type in
                    await self.communityEvent(event, type: type)
                }
            } catch {
                // Foreground polling continues while the connection is unavailable.
            }
            do { try await Task.sleep(nanoseconds: 10_000_000_000) }
            catch { return }
        }
    }

    func checkForDuelNotices() async {
        guard let active = token, profile?.player != nil, !busy, !communityLoading else { return }
        communityLoading = true
        defer { communityLoading = false }
        let generation = revision
        let reference = duels.map(DuelNotice.fingerprint)
        async let latestProfile = api.profile(token: active)
        async let latestDuels = api.duels(token: active)
        async let latestRanking = api.ranking(token: active)
        if let updated = try? await latestDuels, let account = try? await latestProfile,
           token == active, generation == revision, !Task.isCancelled {
            duels = updated
            profile = account
            if updated.map(DuelNotice.fingerprint) != reference,
               let stats = try? await api.summary(token: active), token == active, generation == revision, !Task.isCancelled {
                summary = stats
            }
        }
        if let board = try? await latestRanking, token == active, generation == revision, !Task.isCancelled { ranking = board }
        if token == active, generation == revision, !busy, !Task.isCancelled {
            await loadCommunity(token: active, notify: true)
        }
    }

    func logout() async {
        guard let token else { return }
        await run {
            do { try await api.logout(token: token) }
            catch let failure as APIError where failure.status == 401 {}
            clearSession()
        }
    }

    private func clearSession() {
        token = nil
        profile = nil
        ranking = nil
        summary = nil
        styles = []
        duels = []
        missions = nil
        friends = nil
        missionError = nil
        friendsError = nil
        communityNotice = nil
        rewardNotices = []
    }

    private func run(_ action: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        revision += 1
        error = nil
        defer { busy = false }
        do {
            try await action()
        } catch is CancellationError {
            return
        } catch let failure as APIError {
            if failure.status == 401, token != nil { clearSession() }
            error = failure.detail
        } catch {
            self.error = "No pudimos conectar con Rivalia. Inténtalo de nuevo."
        }
    }
}

private func backLink(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Label(title, systemImage: "chevron.left")
            .font(nunito(13, "Black")).foregroundStyle(purple)
            .padding(.horizontal, 12).frame(minHeight: 44)
            .background(.white.opacity(0.85), in: Capsule())
    }.buttonStyle(.plain)
}

private let ink = Color(red: 30/255, green: 27/255, blue: 75/255)
private let slate = Color(red: 100/255, green: 116/255, blue: 139/255)
private let purple = Color(red: 124/255, green: 58/255, blue: 237/255)
private let violet = Color(red: 139/255, green: 92/255, blue: 246/255)
private let rose = Color(red: 244/255, green: 63/255, blue: 94/255)
private let gold = Color(red: 245/255, green: 158/255, blue: 11/255)
private let mint = Color(red: 16/255, green: 185/255, blue: 129/255)
private let blue = Color(red: 59/255, green: 130/255, blue: 246/255)
private let lilac = Color(red: 237/255, green: 228/255, blue: 1)
private let pink = Color(red: 252/255, green: 228/255, blue: 236/255)
private let peach = Color(red: 1, green: 232/255, blue: 214/255)
private let glass = Color.white.opacity(0.76)
private let brandGradient = LinearGradient(colors: [purple, violet], startPoint: .topLeading, endPoint: .bottomTrailing)
private let heroGradient = LinearGradient(colors: [lilac, pink.opacity(0.52), peach], startPoint: .topLeading, endPoint: .bottomTrailing)

private enum Artwork {
    static let fonts: [String: String] = {
        var names: [String: String] = [:]
        for weight in ["Regular", "Bold", "Black"] {
            if let url = Bundle.main.url(forResource: "Nunito-\(weight)", withExtension: "ttf", subdirectory: "Design"),
               let provider = CGDataProvider(url: url as CFURL), let font = CGFont(provider) {
                CTFontManagerRegisterGraphicsFont(font, nil)
                if let name = font.postScriptName { names[weight] = name as String }
            }
        }
        return names
    }()

    static func image(_ name: String, fileType: String) -> UIImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: fileType, subdirectory: "Design") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }
}

private func nunito(_ size: CGFloat, _ weight: String = "Bold", relativeTo style: Font.TextStyle = .body) -> Font {
    Artwork.fonts[weight].map { .custom($0, size: size, relativeTo: style) } ?? .system(size: size, weight: weight == "Black" ? .black : .semibold, design: .rounded)
}

private struct Glyph: View {
    let name: String
    var size: CGFloat = 20
    var color: Color = purple
    init(_ name: String, _ size: CGFloat = 20, _ color: Color = purple) {
        self.name = name
        self.size = size
        self.color = color
    }
    var body: some View {
        Group {
            if let image = Artwork.image("icon_\(name)", fileType: "png") {
                Image(uiImage: image).renderingMode(.template).resizable().scaledToFit().foregroundStyle(color)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct Art: View {
    let name: String
    init(_ name: String) { self.name = name }
    var body: some View {
        if let image = Artwork.image(name, fileType: "webp") {
            Image(uiImage: image).resizable().scaledToFit().accessibilityHidden(true)
        }
    }
}

private struct Backdrop: View {
    var body: some View {
        ZStack {
            Color(red: 0.96, green: 0.94, blue: 1)
            RadialGradient(colors: [lilac, .clear], center: .topLeading, startRadius: 0, endRadius: 395)
            RadialGradient(colors: [pink.opacity(0.78), .clear], center: .topTrailing, startRadius: 0, endRadius: 520)
            RadialGradient(colors: [peach, .clear], center: .bottom, startRadius: 0, endRadius: 380)
        }
        .ignoresSafeArea()
    }
}

private struct Logo: View {
    var body: some View {
        if let logo = Artwork.image("rivalia_lockup", fileType: "png") {
            Image(uiImage: logo)
                .resizable()
                .scaledToFit()
                .frame(width: 156, height: 36)
                .accessibilityLabel("Rivalia")
        } else {
            Text("Rivalia").font(nunito(20, "Black")).foregroundStyle(ink)
        }
    }
}

private struct Card<Content: View>: View {
    var gradient = false
    var radius: CGFloat = 24
    @ViewBuilder var content: Content

    var body: some View {
        content
            .background {
                if gradient { heroGradient } else { glass }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(.white.opacity(0.85), lineWidth: 1).allowsHitTesting(false) }
            .shadow(color: Color(red: 0.30, green: 0.11, blue: 0.58).opacity(0.10), radius: 14, x: 0, y: 8)
    }
}

private struct PrimaryButton: View {
    let label: String
    var enabled = true
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label).font(nunito(16, "Black")).foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(LinearGradient(colors: [purple, violet].map { $0.opacity(enabled ? 1 : 0.52) },
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 16))
                .shadow(color: purple.opacity(enabled ? 0.28 : 0), radius: 8, x: 0, y: 7)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

private struct FormField<Content: View>: View {
    let label: String
    let icon: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).font(nunito(14))
            HStack(spacing: 12) {
                if icon == "phone" {
                    Image(systemName: "phone").font(.system(size: 16)).foregroundStyle(slate.opacity(0.72)).accessibilityHidden(true)
                } else {
                    Glyph(icon, 18, slate.opacity(0.72))
                }
                content.font(nunito(16, "Regular")).foregroundStyle(ink)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 50)
            .background(.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.09), radius: 2, x: 0, y: 2)
        }
    }
}

@MainActor
struct AccessView: View {
    @StateObject private var session = SessionModel()
    @State private var registering = false
    @State private var email = ""
    @State private var password = ""
    @State private var confirmation = ""
    @State private var inputError: String?

    var body: some View {
        ZStack {
            Backdrop()
            if let player = session.profile?.player {
                Dashboard(player: player, session: session)
            } else if session.profile != nil {
                CompletePlayer(session: session)
            } else {
                entry
            }
        }
        .foregroundStyle(ink)
        .preferredColorScheme(.light)
    }

    private func submit() {
        guard !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !password.isEmpty else {
            inputError = "Ingresa tu correo y contraseña."
            return
        }
        guard !registering || confirmation == password else {
            inputError = "Las contraseñas no coinciden."
            return
        }
        inputError = nil
        Task { await session.enter(email: email, password: password, confirmation: registering ? confirmation : nil) }
    }

    private var entry: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 24) {
                    VStack(spacing: 16) {
                        Logo()
                        VStack(spacing: 4) {
                            Text(registering ? "Crea tu cuenta" : "¡Bienvenido de vuelta!")
                                .font(nunito(24, "Black", relativeTo: .title2)).accessibilityAddTraits(.isHeader)
                            Text(registering ? "Paso 1 de 2 · Datos de acceso" : "Inicia sesión para seguir compitiendo")
                                .font(nunito(14)).foregroundStyle(slate)
                        }
                        .multilineTextAlignment(.center)
                    }
                    .padding(.bottom, 8)
                    Card {
                        VStack(spacing: 16) {
                            if registering { StepBars(step: 1) }
                            FormField(label: "Correo electrónico", icon: "mail") {
                                TextField("tu@email.com", text: $email)
                                    .keyboardType(.emailAddress).textInputAutocapitalization(.never)
                                    .textContentType(.username).autocorrectionDisabled()
                                    .accessibilityLabel("Correo electrónico")
                            }
                            FormField(label: "Contraseña", icon: "lock") {
                                SecureField("••••••••", text: $password)
                                    .textContentType(registering ? .newPassword : .password)
                                    .accessibilityLabel("Contraseña")
                            }
                            if registering {
                                FormField(label: "Confirmar contraseña", icon: "lock") {
                                    SecureField("••••••••", text: $confirmation).textContentType(.newPassword)
                                        .accessibilityLabel("Confirmar contraseña")
                                }
                            }
                            if !session.isConfigured {
                                Text("Configura la URL de la API para conectar la app.").font(nunito(13)).foregroundStyle(slate)
                            }
                            if let error = inputError ?? session.error {
                                Text(error).font(nunito(13)).foregroundStyle(rose)
                            }
                            PrimaryButton(
                                label: session.busy ? "Cargando…" : registering ? "Continuar" : "Iniciar sesión",
                                enabled: session.isConfigured && !session.busy,
                                action: submit
                            )
                        }
                        .padding(24)
                        .frame(maxWidth: .infinity)
                    }
                    HStack(spacing: 4) {
                        Text(registering ? "¿Ya tienes cuenta?" : "¿No tienes cuenta?").foregroundStyle(slate)
                        Button(registering ? "Inicia sesión" : "Regístrate") {
                            registering.toggle()
                            confirmation = ""
                            inputError = nil
                        }
                        .foregroundStyle(purple)
                        .disabled(session.busy)
                    }
                    .font(nunito(14))
                }
                .frame(maxWidth: 448)
                .padding(.horizontal, 16)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onChange(of: session.profile?.email) { address in
            if address != nil { password = ""; confirmation = "" }
        }
    }
}

@MainActor
private struct CompletePlayer: View {
    @ObservedObject var session: SessionModel
    @State private var name = ""
    @State private var last = ""
    @State private var phone = ""
    @State private var gender = ""
    @State private var country = "PE"
    @State private var style = 0
    @State private var selection: Selection?
    @State private var countrySearch = ""
    private enum Selection: Hashable { case country, style }
    private struct RegionOption: Identifiable {
        let id: String
        let title: String
    }
    private let regions = Locale.Region.isoRegions.compactMap { region -> RegionOption? in
        guard region.identifier.utf8.count == 2,
              region.identifier.utf8.allSatisfy({ (65...90).contains($0) }),
              let name = Locale(identifier: "es").localizedString(forRegionCode: region.identifier) else { return nil }
        return RegionOption(id: region.identifier, title: name)
    }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

    var body: some View {
        Group {
            if let selection {
                options(selection)
            } else {
                profileForm
            }
        }
    }

    private var profileForm: some View {
        ScrollView {
            VStack(spacing: 23) {
                Logo()
                VStack(spacing: 4) {
                    Text("Completa tu perfil").font(nunito(24, "Black"))
                    Text("Paso 2 de 2 · Cuéntanos sobre ti").font(nunito(14)).foregroundStyle(slate)
                }
                Card {
                    VStack(spacing: 15) {
                        StepBars(step: 2)
                        FormField(label: "Nombre", icon: "user") {
                            TextField("Ej. Carlos", text: $name).textContentType(.givenName)
                        }
                        FormField(label: "Apellidos", icon: "user") {
                            TextField("Ej. Pérez Gómez", text: $last).textContentType(.familyName)
                        }
                        HStack(spacing: 12) {
                            genderButton("Masculino", id: "male")
                            genderButton("Femenino", id: "female")
                        }
                        FormField(label: "Teléfono", icon: "phone") {
                            TextField("Ej. +51 987 654 321", text: $phone)
                                .keyboardType(.phonePad).textContentType(.telephoneNumber)
                        }
                        profileSelector("País", value: regions.first { $0.id == country }?.title ?? "Selecciona un país",
                                        icon: "mapPin", selected: true) {
                            countrySearch = ""
                            selection = .country
                        }
                        profileSelector("Estilo de juego", value: session.styles.first { $0.id == style }?.name ?? "Selecciona tu estilo",
                                        icon: "award", selected: session.styles.contains { $0.id == style }) {
                            selection = .style
                        }
                        if let error = session.error {
                            Text(error).foregroundStyle(rose)
                            Button("Reintentar") { Task { await session.refresh() } }.foregroundStyle(purple)
                        }
                        PrimaryButton(label: session.busy ? "Guardando…" : "Finalizar registro",
                                      enabled: !session.busy && !name.trimmingCharacters(in: .whitespaces).isEmpty &&
                                      !last.trimmingCharacters(in: .whitespaces).isEmpty && !phone.trimmingCharacters(in: .whitespaces).isEmpty && !gender.isEmpty && session.styles.contains { $0.id == style }) {
                            Task {
                                await session.complete(name: name.trimmingCharacters(in: .whitespaces),
                                                       lastname: last.trimmingCharacters(in: .whitespaces),
                                                       gender: gender, phone: phone, country: country, style: style)
                            }
                        }
                    }
                    .font(nunito(14))
                    .padding(24)
                    .frame(maxWidth: .infinity)
                }
                Button("Cerrar sesión") { Task { await session.logout() } }.foregroundStyle(purple).disabled(session.busy)
            }
            .frame(maxWidth: 448)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
    }

    private func profileSelector(_ title: String, value: String, icon: String, selected: Bool,
                                 action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(nunito(14))
            Button(action: action) {
                HStack(spacing: 10) {
                    Glyph(icon, 17)
                    Text(value).font(nunito(15)).foregroundStyle(selected ? ink : slate)
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(slate)
                }.padding(.horizontal, 14).frame(minHeight: 50)
                    .background(.white, in: RoundedRectangle(cornerRadius: 14))
                    .shadow(color: .black.opacity(0.08), radius: 2, y: 2)
            }.buttonStyle(.plain).accessibilityLabel(title).accessibilityValue(value)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func options(_ field: Selection) -> some View {
        let query = countrySearch.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 12) {
            backLink("Volver al registro") { selection = nil }
            Text(field == .country ? "Selecciona tu país" : "Estilo de juego")
                .font(nunito(24, "Black")).accessibilityAddTraits(.isHeader)
            if field == .country {
                TextField("Buscar país", text: $countrySearch)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(nunito(15)).padding(13).background(.white, in: RoundedRectangle(cornerRadius: 12))
            } else {
                Text("Elige el estilo que mejor describe tu juego.").font(nunito(14)).foregroundStyle(slate)
            }
            ScrollView {
                LazyVStack(spacing: 8) {
                    if field == .country {
                        let matches = regions.filter { query.isEmpty || $0.title.localizedStandardContains(query) || $0.id.caseInsensitiveCompare(query) == .orderedSame }
                        ForEach(matches) { region in
                            option(region.title, detail: region.id, selected: country == region.id) {
                                country = region.id
                                selection = nil
                            }
                        }
                        if matches.isEmpty { Text("No se encontraron países.").font(nunito(14)).foregroundStyle(slate) }
                    } else {
                        ForEach(session.styles) { item in
                            option(item.name, detail: styleDetail(item.name), selected: style == item.id) {
                                style = item.id
                                selection = nil
                            }
                        }
                        if session.styles.isEmpty {
                            Text(session.busy ? "Cargando estilos…" : "No se pudieron cargar los estilos.")
                                .font(nunito(14)).foregroundStyle(slate)
                            if !session.busy {
                                Button("Reintentar") { Task { await session.refresh() } }.foregroundStyle(purple)
                            }
                        }
                    }
                }.padding(.bottom, 10)
            }.scrollDismissesKeyboard(.interactively)
        }.padding(18).frame(maxWidth: 448, alignment: .leading)
    }

    private func option(_ title: String, detail: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(nunito(15, "Black")).foregroundStyle(ink)
                    if !detail.isEmpty { Text(detail).font(nunito(12)).foregroundStyle(slate) }
                }
                Spacer()
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(purple) }
            }.padding(12).frame(minHeight: 47)
                .background(selected ? purple.opacity(0.09) : .white, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func styleDetail(_ name: String) -> String {
        switch name.lowercased() {
        case "ofensivo": return "Tomas la iniciativa y buscas cerrar el punto."
        case "defensivo": return "Priorizas el control y mantienes la pelota en juego."
        case "todocancha": return "Alternas ataque y defensa según el punto."
        case "contraatacante": return "Aprovechas el ataque del rival para responder."
        default: return ""
        }
    }

    private func genderButton(_ label: String, id: String) -> some View {
        Button {
            gender = id
        } label: {
            VStack(spacing: 6) {
                Avatar(name: "avatar_\(id)", size: 57)
                Text(label).font(nunito(13))
            }
            .frame(maxWidth: .infinity)
            .padding(8)
            .background(purple.opacity(gender == id ? 0.17 : 0.05), in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(gender == id ? .isSelected : [])
    }
}

private struct StepBars: View {
    let step: Int
    var body: some View {
        HStack(spacing: 5) {
            ForEach(1...2, id: \.self) { index in
                Capsule().fill(index <= step ? purple : purple.opacity(0.13)).frame(height: 5)
            }
        }
        .accessibilityLabel("Paso \(step) de 2")
    }
}

private struct Avatar: View {
    let name: String
    let size: CGFloat
    var body: some View {
        Art(name).frame(width: size, height: size)
            .background(.white, in: Circle())
            .clipShape(Circle())
    }
}

private enum DashboardTab: String, CaseIterable {
    case home = "Inicio", ranking = "Ranking", challenge = "Desafiar", duels = "Retos", tournaments = "Torneos"
    var icon: String {
        switch self {
        case .home: return "home"
        case .ranking: return "podium"
        case .challenge: return "paddle"
        case .duels: return "swords"
        case .tournaments: return "trophy"
        }
    }
}

@MainActor
private struct Dashboard: View {
    let player: Player
    @ObservedObject var session: SessionModel
    @State private var tab: DashboardTab = .home
    @State private var rival: Player?
    @State private var duelTab: DuelGroup?
    @State private var reporting: Duel?
    @State private var challengeMode = false
    @State private var missionRanked: Bool?
    @State private var sentDate: Date?
    @State private var decision: DuelDecision?
    @State private var progressionPage: ProgressionPage?
    @State private var notices: [DuelNotice] = []
    @State private var fingerprints: [Int: String]?
    @State private var returningToFriends = false
    @Environment(\.scenePhase) private var scenePhase

    private var noticeSnapshot: [String] {
        ["ready:\(session.ranking != nil)"] + session.duels.map { "\($0.id)|\(DuelNotice.fingerprint($0))" }
    }

    private var showingDetail: Bool { rival != nil || reporting != nil || progressionPage != nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let notice = session.communityNotice {
                HStack(spacing: 8) {
                    Text(notice.text).font(nunito(12, "Black")).foregroundStyle(ink)
                    Spacer()
                    Button(notice.mission ? "Reclamar" : "Ver") {
                        showTab(.home)
                        progressionPage = notice.mission ? .missions : .friends
                        session.dismissCommunityNotice()
                    }.font(nunito(12, "Black")).foregroundStyle(purple)
                    Button { session.dismissCommunityNotice() } label: {
                        Image(systemName: "xmark").foregroundStyle(slate).frame(width: 32, height: 32)
                    }.accessibilityLabel("Cerrar aviso")
                }.padding(12).background(glass)
            }
            ZStack {
                ScrollView {
                    page {
                        if let error = session.error, !showingDetail {
                            HStack {
                                Text(error).font(nunito(13)).foregroundStyle(rose)
                                Button("Reintentar") { Task { await session.refresh() } }.foregroundStyle(purple)
                            }
                        }
                        if session.busy && session.ranking == nil {
                            ProgressView().tint(purple).frame(maxWidth: .infinity).padding()
                        }
                        switch tab {
                        case .home: home
                        case .ranking, .challenge: ranking
                        default: duels
                        }
                    }
                }
                .refreshable { await session.refresh() }
                .id(tab)
                .opacity(showingDetail ? 0 : 1)
                .allowsHitTesting(!showingDetail)
                .accessibilityHidden(showingDetail)

                if let activePage = progressionPage {
                    ScrollView {
                        page {
                            backLink(activePage == .notices ? "Volver" : "Volver a Inicio") { self.progressionPage = nil }
                            switch activePage {
                            case .energy: EnergyDetails(session: session)
                            case .missions:
                                MissionCatalog(session: session, openActivity: openMissionActivity)
                            case .friends:
                                FriendsCatalog(session: session) { player in
                                    returningToFriends = true
                                    rival = player
                                    progressionPage = nil
                                }
                            case .notices:
                                NotificationInbox(notices: notices, simulate: addDemoNotice, open: openNotice) {
                                    for index in notices.indices { notices[index].read = true }
                                }
                            }
                        }
                    }
                    .refreshable {
                        if activePage == .energy { await session.refreshEnergy() }
                        else { await session.refresh() }
                    }
                    .id(activePage)
                } else if let duel = reporting {
                    ScrollView {
                        page {
                            backLink("Volver a Retos") { reporting = nil }
                                .disabled(session.busy)
                            ResultEditor(duel: duel, session: session, done: { reporting = nil })
                        }
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .id("result-\(duel.id)")
                } else if let selected = rival {
                    ScrollView {
                        page {
                            if let sentDate {
                                challengeSent(selected, date: sentDate)
                            } else if challengeMode {
                                backLink("Volver al perfil") { challengeMode = false }.disabled(session.busy)
                                ChallengePanel(player: player, rival: selected, session: session, preferredRanked: missionRanked) { date in
                                    sentDate = date
                                }
                            } else {
                                let backTitle = returningToFriends ? "Volver a Amigos" : tab == .duels ? "Volver a Retos" : "Volver a Rivales"
                                if selected.id != player.id {
                                    RivalSocialPanel(session: session, selected: selected, backTitle: backTitle, back: {
                                        rival = nil
                                        if returningToFriends { progressionPage = .friends; returningToFriends = false }
                                    }, challenge: { challengeMode = true }) {
                                        hero(selected, rank: selected.ranking)
                                        playerDetails(selected)
                                    }
                                } else {
                                    backLink(backTitle) {
                                        rival = nil
                                        if returningToFriends { progressionPage = .friends; returningToFriends = false }
                                    }
                                    hero(selected, rank: selected.ranking)
                                    playerDetails(selected)
                                }
                            }
                        }
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .id(sentDate != nil ? "sent-\(selected.id)" :
                        challengeMode ? "challenge-\(selected.id)" : "rival-\(selected.id)")
                }
            }
            navigation
        }
        .onAppear { observeDuels(); observeRewards() }
        .onChange(of: noticeSnapshot) { _ in observeDuels() }
        .onChange(of: session.rewardNotices.map(\.id)) { _ in observeRewards() }
        .onReceive(NotificationCenter.default.publisher(for: .tennisDuelsNoticeOpened)) { notification in
            if let id = notification.object as? String, let item = notices.first(where: { $0.id == id }) {
                openNotice(item)
            } else {
                progressionPage = .notices
            }
        }
        .task(id: scenePhase) {
            if scenePhase == .active { await session.observeDuelChanges() }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await session.checkForDuelNotices()
                do { try await Task.sleep(nanoseconds: 25_000_000_000) }
                catch { return }
            }
        }
        .alert(item: $decision) { item in
            Alert(title: Text(item.action == .cancel ? "¿Cancelar este reto?" : "¿Rechazar este reto?"),
                  primaryButton: .destructive(Text(item.action == .cancel ? "Cancelar reto" : "Rechazar")) {
                      Task { _ = await session.duelAction(item.action, on: item.duel) }
                  }, secondaryButton: .cancel(Text("Volver")))
        }
    }

    private func observeDuels() {
        guard session.ranking != nil else { return }
        var previous = fingerprints ?? [:]
        let ready = fingerprints != nil
        for duel in session.duels {
            let current = DuelNotice.fingerprint(duel)
            let old = previous.updateValue(current, forKey: duel.id)
            if ready, old != current, let notice = DuelNotice.incoming(duel, previous: old) {
                addNotice(notice)
            }
        }
        fingerprints = previous
    }

    private func observeRewards() {
        for notice in session.takeRewardNotices() { addNotice(notice) }
    }

    private func addNotice(_ notice: DuelNotice) {
        guard !notices.contains(where: { $0.id == notice.id }) else { return }
        notices.insert(notice, at: 0)
        if notices.count > 100 { notices.removeLast() }
        Task { await notice.deliverLocal() }
    }

    private func addDemoNotice(_ title: String, _ message: String) {
        addNotice(DuelNotice(id: UUID().uuidString, title: "Prueba · " + title, message: message, duelId: nil))
    }

    private func openNotice(_ notice: DuelNotice) {
        if let index = notices.firstIndex(where: { $0.id == notice.id }) { notices[index].read = true }
        if notice.isMissionReward {
            showTab(.home)
            progressionPage = .missions
            return
        }
        guard let id = notice.duelId, let duel = session.duels.first(where: { $0.id == id }) else {
            progressionPage = .notices
            return
        }
        showTab(.duels)
        duelTab = duel.pending ? .pending : duel.done ? .history : .active
    }

    private func openMissionActivity(_ mission: MissionData) {
        if mission.code == "D08" || mission.rule.hasPrefix("friend") {
            showTab(.home)
            progressionPage = .friends
        } else if mission.code == "H02" || mission.code == "H01" {
            showTab(.home)
        } else if mission.code == "D09" {
            showTab(.duels)
            duelTab = .active
        } else {
            showTab(.ranking)
            if mission.code == "D01" || mission.code == "D10" { missionRanked = true }
            if mission.code == "D02" { missionRanked = false }
        }
    }

    private func showTab(_ route: DashboardTab) {
        missionRanked = nil
        returningToFriends = false
        rival = nil
        reporting = nil
        challengeMode = false
        sentDate = nil
        progressionPage = nil
        tab = route
    }

    private func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 20, content: content)
            .frame(maxWidth: 620)
            .padding(16).padding(.bottom, 12)
            .frame(maxWidth: .infinity)
    }

    private func challengeSent(_ selected: Player, date: Date) -> some View {
        Card {
            VStack(spacing: 14) {
                Image(systemName: "checkmark").font(.system(size: 26, weight: .bold)).foregroundStyle(mint)
                    .frame(width: 60, height: 60).background(mint.opacity(0.13), in: Circle())
                    .accessibilityHidden(true)
                Text("¡Reto enviado!").font(nunito(24, "Black")).accessibilityAddTraits(.isHeader)
                Text("\(selected.name) ya puede ver tu desafío en Mis retos y aceptarlo o rechazarlo.")
                    .font(nunito(14)).foregroundStyle(slate).multilineTextAlignment(.center)
                Label(date.formatted(date: .abbreviated, time: .shortened), systemImage: "clock")
                    .font(nunito(12, "Black")).foregroundStyle(purple)
                PrimaryButton(label: "Ver mis retos") {
                    showTab(.duels)
                    duelTab = .active
                }
                backLink("Volver al perfil") {
                    sentDate = nil
                    challengeMode = false
                }
            }.padding(22).frame(maxWidth: .infinity)
        }
    }

    private func playerDetails(_ selected: Player) -> some View {
        let difference = selected.score - player.score
        return Card {
            VStack(alignment: .leading, spacing: 0) {
                Text("FICHA DEL JUGADOR").font(nunito(14, "Black")).padding(.bottom, 4)
                playerDetail("trophy", "Rank points", selected.score.formatted(), gold)
                playerDetail("tag", "Código", selected.playerCode ?? "—", purple)
                playerDetail("calendar", "Miembro desde", membershipDate(selected.createdAt), mint,
                             divider: selected.id != player.id)
                if selected.id != player.id {
                    playerDetail("chart", "Diferencia contigo", "\(difference > 0 ? "+" : "")\(difference) pts", blue,
                                 valueColor: difference > 0 ? rose : mint, divider: false)
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func playerDetail(_ icon: String, _ title: String, _ value: String, _ color: Color,
                              valueColor: Color = ink, divider: Bool = true) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Group {
                    if icon == "tag" { Text("#").font(nunito(18, "Black")).foregroundStyle(color) }
                    else { Glyph(icon, 17, color) }
                }
                .frame(width: 34, height: 34)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                Text(title).font(nunito(13))
                Spacer(minLength: 6)
                Text(value).font(nunito(13, "Black")).foregroundStyle(valueColor)
                    .multilineTextAlignment(.trailing)
            }.padding(.vertical, 10)
            if divider { Divider().overlay(purple.opacity(0.07)) }
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            ZStack {
                Logo()
                HStack {
                    Menu {
                        Text(session.profile?.email ?? "")
                        Button("Cerrar sesión", role: .destructive) { Task { await session.logout() } }
                    } label: {
                        Avatar(name: player.avatar, size: 44)
                            .overlay(alignment: .bottomTrailing) { Circle().fill(mint).overlay { Circle().strokeBorder(.white, lineWidth: 2) }.frame(width: 12, height: 12) }
                    }
                    .accessibilityLabel("Mi cuenta")
                    Spacer()
                    Button { progressionPage = .notices } label: {
                        Glyph("bell", 21, ink)
                            .frame(width: 40, height: 40)
                            .background(glass, in: Circle())
                            .shadow(color: .black.opacity(0.12), radius: 3, x: 0, y: 2)
                            .overlay(alignment: .topTrailing) { notificationBadge.offset(x: 6, y: -5) }
                    }
                    .accessibilityLabel("Notificaciones")
                    .buttonStyle(.plain)
                }
            }
            if tab != .duels && !showingDetail {
                HStack(spacing: 4) {
                    segment("YO", icon: "user", route: .home)
                    segment("RIVALES", icon: "users", route: .ranking)
                }
                .padding(4)
                .background(glass.opacity(0.46), in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .frame(maxWidth: 620)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(glass.opacity(0.45))
    }

    private func segment(_ title: String, icon: String, route: DashboardTab) -> some View {
        let active = tab == route || (tab == .challenge && route == .ranking)
        return Button { tab = route } label: {
            HStack(spacing: 8) {
                Glyph(icon, 17, active ? purple : slate)
                Text(title).font(nunito(14, "Black")).tracking(0.35).lineLimit(1)
            }
            .foregroundStyle(active ? purple : slate)
            .frame(maxWidth: .infinity, minHeight: 36)
            .background(active ? .white : .clear, in: RoundedRectangle(cornerRadius: 12))
            .shadow(color: active ? .black.opacity(0.12) : .clear, radius: 2, x: 0, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var navigation: some View {
        HStack(spacing: 0) {
            ForEach(DashboardTab.allCases, id: \.self) { item in
                let active = (challengeMode ? DashboardTab.challenge : tab) == item
                let color = item == .tournaments ? slate.opacity(0.50) : active || item == .challenge ? purple : slate
                Button { showTab(item) } label: {
                    VStack(spacing: 4) {
                        if item == .challenge {
                            Glyph(item.icon, 26, .white).frame(width: 48, height: 48)
                                .background(brandGradient, in: Circle()).overlay { Circle().strokeBorder(.white, lineWidth: 4) }
                                .shadow(color: purple.opacity(0.4), radius: 8, x: 0, y: 5)
                        } else {
                            Glyph(item.icon, 23, color).frame(width: 46, height: 33)
                                .background(active ? purple.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 12))
                                .overlay(alignment: .topTrailing) { if item == .duels { countBadge.offset(x: 4, y: -3) } }
                        }
                        Text(item.rawValue).font(nunito(11, item == .challenge ? "Black" : "Bold"))
                            .lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(color)
                    }
                    .frame(maxWidth: .infinity, minHeight: 68, alignment: .bottom)
                    .padding(.bottom, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(item == .tournaments)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        .background(glass.ignoresSafeArea(edges: .bottom))
    }

    @ViewBuilder private var notificationBadge: some View {
        let unread = notices.filter { !$0.read }.count
        if unread > 0 {
            Text(unread > 99 ? "99+" : String(unread)).font(nunito(10, "Black")).foregroundStyle(.white)
                .padding(5).background(rose, in: Capsule())
        }
    }

    @ViewBuilder private var countBadge: some View {
        if let count = session.summary?.actionRequired, count > 0 {
            Text(count > 99 ? "99+" : String(count))
                .font(nunito(10, "Black")).foregroundStyle(.white).padding(.horizontal, 5).frame(minHeight: 20)
                .background(rose, in: Capsule()).overlay { Capsule().strokeBorder(.white, lineWidth: 1.5) }
        }
    }

    private var home: some View {
        VStack(spacing: 20) {
            VStack(spacing: -35) {
                hero(player, rank: session.ranking?.player.ranking)
                Card {
                    HStack(spacing: 0) {
                        metric("PUNTOS RANK", String(player.score), "trophy", gold)
                        Rectangle().fill(purple.opacity(0.10)).frame(width: 1, height: 77)
                        Button { progressionPage = .energy } label: {
                            metric("ENERGÍA", (session.profile?.energy).map { "\($0.available)/\($0.max)" } ?? "—", "bolt", blue)
                        }.buttonStyle(.plain).accessibilityLabel("Ver energía")
                        Rectangle().fill(purple.opacity(0.10)).frame(width: 1, height: 77)
                        Button { missionRanked = nil; progressionPage = .missions } label: {
                            metric("MISIONES", session.missions.map { String($0.daily.count) } ?? "—", "calendarCheck", mint)
                                .overlay(alignment: .topTrailing) {
                                    if let count = session.missions?.claimableCount, count > 0 {
                                        Text(String(count)).font(nunito(10, "Black")).foregroundStyle(.white)
                                            .padding(5).background(rose, in: Circle())
                                    }
                                }
                        }.buttonStyle(.plain).accessibilityLabel("Ver misiones")
                    }
                    .padding(12)
                }
                .padding(.horizontal, 8)
            }
            Button {
                progressionPage = .friends
            } label: {
                Card {
                    HStack(spacing: 10) {
                        Glyph("users", 24, purple)
                        Text("Amigos").font(nunito(16, "Black")).foregroundStyle(ink)
                        Spacer()
                        if let count = session.friends?.summary.pendingReceived, count > 0 {
                            Text(String(count)).font(nunito(12, "Black")).foregroundStyle(.white)
                                .padding(7).background(rose, in: Circle())
                        }
                        Image(systemName: "chevron.right").foregroundStyle(purple)
                    }.padding(14)
                }
            }.buttonStyle(.plain)
            activity
        }
    }

    private func hero(_ player: Player, rank: Int?) -> some View {
        Card(gradient: true, radius: 32) {
            GeometryReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    Path { path in
                        let top = proxy.size.height * 0.52
                        let width = proxy.size.width
                        path.move(to: CGPoint(x: width * 0.32, y: proxy.size.height))
                        path.addLine(to: CGPoint(x: width * 0.60, y: top))
                        path.addLine(to: CGPoint(x: width, y: top))
                        path.move(to: CGPoint(x: width * 0.46, y: (top + proxy.size.height) / 2))
                        path.addLine(to: CGPoint(x: width, y: (top + proxy.size.height) / 2))
                    }
                    .stroke(.white.opacity(0.58), lineWidth: 2)
                    Art(player.figure).frame(width: proxy.size.width * 0.49, height: proxy.size.height * 0.88, alignment: .bottom)
                        .offset(x: 4, y: 12)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(player.name)\n\(player.lastname)").font(nunito(27, "Black")).tracking(-0.5)
                            .lineLimit(3).minimumScaleFactor(0.78)
                        if let style = player.playingStyle {
                            HStack(spacing: 6) { Glyph("award", 16); Text(style.name).font(nunito(14, "Black")) }
                                .foregroundStyle(purple)
                        }
                        if let code = player.playerCode {
                            Text(code).font(nunito(12, "Black")).foregroundStyle(purple)
                                .padding(.horizontal, 12).padding(.vertical, 5).background(purple.opacity(0.13), in: Capsule())
                        }
                        Spacer(minLength: 12)
                        ZStack {
                            Art("shield").frame(width: 94, height: 94)
                                .shadow(color: purple.opacity(0.24), radius: 10, x: 0, y: 9)
                            VStack(spacing: -3) {
                                Text("LV").font(nunito(10, "Black")).tracking(2)
                                Text(String(player.levelNumber)).font(nunito(31, "Black"))
                            }
                            .foregroundStyle(.white).offset(y: -7)
                        }
                        .frame(maxWidth: .infinity)
                        if let level = player.level, let maxScore = level.maxScore {
                            let isMax = maxScore > 0 && player.score > maxScore
                            Text(isMax ? "¡Nivel máximo!" : "Siguiente nivel: \(player.levelNumber + 1)")
                                .font(nunito(12)).foregroundStyle(slate)
                            ProgressView(value: min(1, max(0, Double(player.score - level.minScore) / Double(max(1, maxScore - level.minScore)))))
                                .tint(purple)
                            Text(isMax ? String(player.score) : "\(player.score) / \(maxScore + 1)")
                                .font(nunito(16, "Black")).foregroundStyle(purple)
                        }
                    }
                    .frame(width: proxy.size.width * 0.52, alignment: .leading)
                    .padding(.leading, 20).padding(.top, 20).padding(.bottom, 55)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    HStack(spacing: 8) {
                        CountryFlag(player: player, width: 21)
                        VStack(alignment: .leading, spacing: 0) {
                            if let rank { Text("#\(rank)").foregroundStyle(purple).font(nunito(15, "Black")) }
                            Text(player.country).font(nunito(11, "Black")).lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.white.opacity(0.93), in: RoundedRectangle(cornerRadius: 16))
                    .shadow(color: .black.opacity(0.09), radius: 2, x: 0, y: 2)
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }
            .frame(height: 392)
        }
    }

    private func metric(_ label: String, _ value: String, _ icon: String, _ color: Color) -> some View {
        VStack(spacing: 6) {
            Glyph(icon, 20, color).frame(width: 36, height: 36)
                .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
            Text(label).font(nunito(10, "Black")).foregroundStyle(slate).lineLimit(1).minimumScaleFactor(0.65)
            Text(value).font(nunito(15, "Black"))
        }
        .frame(maxWidth: .infinity)
    }

    private var activity: some View {
        let stats = session.summary?.stats
        return Card {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Glyph("activity", 18)
                    Text("ACTIVIDAD TOTAL").font(nunito(14, "Black"))
                    Spacer(minLength: 8)
                    Button("Ver ranking ›") { tab = .ranking }.font(nunito(12, "Black")).foregroundStyle(purple)
                }.padding(.bottom, 8)
                activityRow("Partidos ganados", stats.map { String($0.won) }, "trophy", mint)
                activityRow("Retos completados", stats.map { String($0.completed) }, "target", blue)
                activityRow("Tasa de victoria", stats?.winRate.map { $0.formatted() + "%" }, "percent", rose)
                activityRow("Puntos ganados en retos", stats.map { String($0.pointsWon) }, "star", gold)
                activityRow("Posición nacional", session.ranking.map { "#\($0.player.ranking)" }, "medal", purple)
                activityRow("Miembro desde", memberSince, "calendar", mint, last: true)
            }.padding(20)
        }
    }

    private var memberSince: String? {
        guard let raw = player.createdAt else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = parser.date(from: raw) ?? ISO8601DateFormatter().date(from: raw) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "es_PE")
        formatter.dateStyle = .medium
        return formatter.string(from: date)
    }

    private func activityRow(_ label: String, _ value: String?, _ icon: String, _ color: Color, last: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Glyph(icon, 19, color).frame(width: 36, height: 36)
                    .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                Text(label).font(nunito(14)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Text(value ?? "—").font(nunito(14, "Black")).foregroundStyle(last ? ink : color)
            }
            .padding(.vertical, 11)
            if !last { Divider().overlay(purple.opacity(0.10)) }
        }
    }

    private var ranking: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Ranking nacional").font(nunito(24, "Black", relativeTo: .title2))
                Text("Elige a un rival del ranking para ver su perfil y retarlo 1 vs 1.").font(nunito(14)).foregroundStyle(slate)
            }
            if let board = session.ranking {
                position(board)
                if !board.leaderboard.isEmpty {
                    Card(gradient: true) {
                        HStack(alignment: .top, spacing: 6) {
                            ForEach([2, 1, 3], id: \.self) { place in
                                if let entry = board.leaderboard.first(where: { $0.ranking == place }) {
                                    podium(entry, place: place)
                                } else {
                                    Color.clear.frame(maxWidth: .infinity)
                                }
                            }
                        }
                        .padding(12).padding(.bottom, 8)
                    }
                }
                if board.leaderboard.count > 3 {
                    Card {
                        VStack(spacing: 0) {
                            ForEach(board.leaderboard.indices.dropFirst(3), id: \.self) { index in
                                let entry = board.leaderboard[index]
                                let previous = board.leaderboard[index - 1]
                                if let rank = entry.ranking, let prior = previous.ranking, rank - prior > 1 {
                                    Text("···").font(nunito(16, "Black")).foregroundStyle(slate)
                                        .frame(maxWidth: .infinity).padding(.vertical, 4)
                                }
                                Button { rival = entry } label: { rankingRow(entry) }.buttonStyle(.plain)
                                if entry.id != board.leaderboard.last?.id { Divider().overlay(purple.opacity(0.10)) }
                            }
                        }
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func position(_ board: Ranking) -> some View {
        let gap = board.leaderboard.first.map { max(0, $0.score - player.score) }
        return Card {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Avatar(name: player.avatar, size: 58)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("TU POSICIÓN").font(nunito(11, "Black")).foregroundStyle(slate)
                        Text(player.fullName).font(nunito(16, "Black")).lineLimit(1).minimumScaleFactor(0.74)
                        Text("Nivel \(player.levelNumber)").font(nunito(12)).foregroundStyle(purple)
                    }
                    Spacer(minLength: 4)
                    Text("#\(board.player.ranking)").font(nunito(29, "Black")).foregroundStyle(purple)
                }.padding(14).background(heroGradient)
                HStack(spacing: 0) {
                    positionStat("PUNTOS", String(player.score))
                    Rectangle().fill(purple.opacity(0.10)).frame(width: 1, height: 65)
                    positionStat("AL #1", gap.map { $0 == 0 ? "¡Eres el líder!" : "\($0) pts" } ?? "—")
                }
            }
        }
    }

    private func positionStat(_ title: String, _ value: String) -> some View {
        VStack(spacing: 3) {
            Text(title).font(nunito(11, "Black")).foregroundStyle(slate)
            Text(value).font(nunito(16, "Black")).lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity, minHeight: 61)
    }

    private func podium(_ entry: Player, place: Int) -> some View {
        let medal = place == 1 ? "medal_gold" : place == 2 ? "medal_silver" : "medal_bronze"
        let tone = place == 1 ? gold : place == 2 ? slate : Color.orange
        return Button { rival = entry } label: {
            VStack(spacing: 7) {
                Avatar(name: entry.avatar, size: place == 1 ? 62 : 55)
                    .overlay { Circle().strokeBorder(tone.opacity(0.45), lineWidth: 3) }
                    .overlay(alignment: .bottomTrailing) { CountryFlag(player: entry, width: 17).padding(3).background(.white, in: Circle()) }
                HStack(spacing: 3) {
                    Text(entry.shortName).font(nunito(12, "Black")).lineLimit(1).minimumScaleFactor(0.72)
                    if entry.id == player.id { selfBadge }
                }.padding(.horizontal, 3)
                HStack(spacing: 4) {
                    Glyph("star", 15, gold)
                    Text(String(entry.score)).font(nunito(14, "Black"))
                }
            }
            .padding(.top, 30).padding(.bottom, 14)
            .frame(maxWidth: .infinity)
            .background(LinearGradient(colors: [tone.opacity(0.12), glass], startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: 21))
            .overlay { RoundedRectangle(cornerRadius: 21).strokeBorder(entry.isCurrentPlayer == true ? purple.opacity(0.60) : .white, lineWidth: 1.5) }
            .overlay(alignment: .top) { Art(medal).frame(width: 48, height: 48).offset(y: -24) }
            .padding(.top, place == 1 ? 24 : place == 2 ? 39 : 52)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Puesto \(place), \(entry.fullName), \(entry.score) puntos")
    }

    private func rankingRow(_ entry: Player) -> some View {
        HStack(spacing: 10) {
            Text(entry.ranking.map(String.init) ?? "—").font(nunito(14, "Black")).foregroundStyle(slate)
                .frame(width: 32, height: 32).background(purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            Avatar(name: entry.avatar, size: 46)
                .overlay(alignment: .bottomTrailing) { CountryFlag(player: entry, width: 14) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(entry.fullName).font(nunito(14, "Black")).lineLimit(1)
                    if entry.id == player.id { selfBadge }
                }
                if let style = entry.playingStyle { Text(style.name).font(nunito(12)).foregroundStyle(slate).lineLimit(1) }
            }
            Spacer(minLength: 4)
            Text(String(entry.score)).font(nunito(14, "Black")).foregroundStyle(purple)
            Text("pts").font(nunito(10)).foregroundStyle(slate)
        }
        .padding(13)
        .contentShape(Rectangle())
    }

    private var selfBadge: some View {
        Text("Tú").font(nunito(9, "Black")).foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 2).background(purple, in: Capsule())
    }

    private var duels: some View {
        let active = duelTab ?? (session.duels.contains(where: \.pending) ? .pending : .active)
        let visible = session.duels.filter { active.matches($0) }
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Mis retos").font(nunito(24, "Black"))
                Text("Acepta desafíos, registra resultados y confirma los marcadores de tus rivales.")
                    .font(nunito(14)).foregroundStyle(slate)
            }
            HStack(spacing: 4) {
                ForEach(DuelGroup.allCases, id: \.self) { group in
                    let count = session.duels.filter { group.matches($0) }.count
                    Button { duelTab = group } label: {
                        HStack(spacing: 4) {
                            Text(group.rawValue).font(nunito(13, "Black")).lineLimit(1)
                            if count > 0 && group != .history {
                                Text(String(count)).font(nunito(10, "Black"))
                                    .foregroundStyle(group == .pending ? .white : purple)
                                    .padding(.horizontal, 5).frame(minHeight: 18)
                                    .background(group == .pending ? rose : purple.opacity(0.10), in: Capsule())
                            }
                        }
                        .foregroundStyle(active == group ? purple : slate)
                        .frame(maxWidth: .infinity, minHeight: 39)
                        .background(active == group ? .white : .clear, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active == group ? .isSelected : [])
                }
            }.padding(4).background(glass.opacity(0.65), in: RoundedRectangle(cornerRadius: 16))
            if visible.isEmpty && !session.busy && session.error == nil {
                Card {
                    VStack(spacing: 8) {
                        Glyph("swords", 25)
                        Text(active.title).font(nunito(16, "Black"))
                        Text(active.detail).font(nunito(13)).foregroundStyle(slate).multilineTextAlignment(.center)
                    }.padding(26).frame(maxWidth: .infinity)
                }
            }
            ForEach(visible) { duel in
                DuelTile(duel: duel, userId: session.profile?.id, busy: session.busy,
                         open: { rival = duel.opponent }, report: { reporting = duel },
                         act: { action in
                             if action == .reject || action == .cancel {
                                 decision = DuelDecision(duel: duel, action: action)
                             } else {
                                 Task { _ = await session.duelAction(action, on: duel) }
                             }
                         })
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CountryFlag: View {
    let player: Player
    var width: CGFloat
    var body: some View {
        Group {
            if player.countryIsoCode?.uppercased() == "PE" {
                HStack(spacing: 0) {
                    Color(red: 0.80, green: 0.08, blue: 0.16)
                    Color.white
                    Color(red: 0.80, green: 0.08, blue: 0.16)
                }
                .frame(width: width, height: width * 0.67)
                .clipShape(RoundedRectangle(cornerRadius: 2))
                .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(.black.opacity(0.09), lineWidth: 1) }
            } else {
                if player.countryIsoCode?.uppercased() == "BR" {
                    Canvas { context, size in
                        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0, green: 0.58, blue: 0.23)))
                        var diamond = Path()
                        diamond.move(to: CGPoint(x: size.width * 0.10, y: size.height * 0.50))
                        diamond.addLine(to: CGPoint(x: size.width * 0.50, y: size.height * 0.10))
                        diamond.addLine(to: CGPoint(x: size.width * 0.90, y: size.height * 0.50))
                        diamond.addLine(to: CGPoint(x: size.width * 0.50, y: size.height * 0.90))
                        diamond.closeSubpath()
                        context.fill(diamond, with: .color(Color(red: 1, green: 0.87, blue: 0)))
                        let dot = size.height * 0.46
                        let circle = Path(ellipseIn: CGRect(x: (size.width - dot) / 2, y: (size.height - dot) / 2,
                                                           width: dot, height: dot))
                        context.fill(circle, with: .color(Color(red: 0.09, green: 0.19, blue: 0.51)))
                        var stripe = Path()
                        stripe.move(to: CGPoint(x: size.width * 0.36, y: size.height * 0.44))
                        stripe.addQuadCurve(to: CGPoint(x: size.width * 0.64, y: size.height * 0.57),
                                            control: CGPoint(x: size.width * 0.53, y: size.height * 0.44))
                        var globe = context
                        globe.clip(to: circle)
                        globe.stroke(stripe, with: .color(.white), lineWidth: max(1, size.height * 0.06))
                    }
                    .frame(width: width, height: width * 0.67)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                } else if let code = player.countryIsoCode?.uppercased(), Locale.Region.isoRegions.contains(where: { $0.identifier == code }) {
                    Text(code).font(nunito(max(8, width * 0.55), "Black")).foregroundStyle(slate).lineLimit(1)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct DuelDecision: Identifiable {
    let duel: Duel
    let action: DuelAction
    var id: Int { duel.id }
}

private enum DuelGroup: String, CaseIterable {
    case pending = "Pendientes", active = "En curso", history = "Historial"
    func matches(_ duel: Duel) -> Bool {
        switch self {
        case .pending: return duel.pending
        case .active: return !duel.pending && !duel.done
        case .history: return duel.done
        }
    }
    var title: String {
        switch self {
        case .pending: return "Estás al día"
        case .active: return "Nada en curso"
        case .history: return "Sin historial todavía"
        }
    }
    var detail: String {
        switch self {
        case .pending: return "Aquí aparecerán los retos y resultados que requieren tu atención."
        case .active: return "Los retos enviados y los partidos programados aparecerán aquí."
        case .history: return "Cuando termines tu primer reto verás aquí el marcador y los puntos."
        }
    }
}

private func membershipDate(_ raw: String?) -> String {
    guard let raw else { return "—" }
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard let date = parser.date(from: raw) ?? ISO8601DateFormatter().date(from: raw) else { return "—" }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "es_PE")
    formatter.dateStyle = .long
    return formatter.string(from: date)
}

private func duelDate(_ value: String?, relative: Bool = false) -> String {
    guard let value else { return "—" }
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard let date = parser.date(from: value) ?? ISO8601DateFormatter().date(from: value) else { return "—" }
    if relative {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "es_PE")
        f.unitsStyle = .abbreviated
        return f.localizedString(for: date, relativeTo: Date())
    }
    let f = DateFormatter()
    f.locale = Locale(identifier: "es_PE")
    f.setLocalizedDateFormatFromTemplate("EEE d MMM")
    let day = f.string(from: date)
    f.setLocalizedDateFormatFromTemplate("h:mm a")
    return "\(day) · \(f.string(from: date))"
}

private struct DuelTile: View {
    let duel: Duel
    let userId: Int?
    let busy: Bool
    let open: () -> Void
    let report: () -> Void
    let act: (DuelAction) -> Void

    private var tone: Color {
        switch duel.statusLabel {
        case "completed": return mint
        case "rejected", "disputed": return rose
        case "cancelled": return slate
        case "pending", "reported": return gold
        default: return duel.pending ? purple : blue
        }
    }

    var body: some View {
        Card(radius: 24) {
            VStack(spacing: 0) {
                header
                if duel.statusLabel == "completed", let winner = duel.winnerId, let userId {
                    let won = winner == userId
                    HStack {
                        Text(won ? "Ganaste" : "Perdiste").font(nunito(14, "Black"))
                        Spacer()
                        Text(duel.ranked ? (won ? "+\(duel.pointsWon ?? 0) pts" : "−\(duel.pointsLost ?? 0) pts") : "Sin puntos")
                            .font(nunito(13, "Black"))
                    }.padding(14).foregroundStyle(won ? mint : rose).background((won ? mint : rose).opacity(0.08))
                }
                if duel.statusLabel == "expired" {
                    Text(duel.ranked ? "No se registró un resultado. Ambos perdieron los puntos apostados." :
                        "No se registró un resultado. El duelo no cuenta como jugado.")
                        .font(nunito(13)).foregroundStyle(rose)
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                }
                if let games = duel.games, !games.isEmpty {
                    VStack(spacing: 5) {
                        Text("MARCADOR").font(nunito(10, "Black")).foregroundStyle(slate)
                        HStack(spacing: 6) {
                            ForEach(games.indices, id: \.self) { index in
                                let game = games[index]
                                Text(duel.received ? "\(game.challengedScore)–\(game.challengerScore)" : "\(game.challengerScore)–\(game.challengedScore)")
                                    .font(nunito(13, "Black")).frame(maxWidth: .infinity).padding(.vertical, 6)
                                    .background(lilac.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }.padding(.horizontal, 16).padding(.top, 12)
                }
                details
                footer
            }
        }
        .overlay {
            if duel.pending { RoundedRectangle(cornerRadius: 24).strokeBorder(purple.opacity(0.37), lineWidth: 1.6).allowsHitTesting(false) }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button(action: open) {
                Avatar(name: duel.opponent?.avatar ?? "avatar_male", size: 48)
            }.buttonStyle(.plain).disabled(duel.opponent == nil)
            VStack(alignment: .leading, spacing: 3) {
                Text(duel.received ? "TE RETÓ" : "RETASTE A").font(nunito(10, "Black")).foregroundStyle(slate)
                Button(action: open) {
                    Text(duel.opponent?.fullName ?? "Jugador no disponible").font(nunito(15, "Black"))
                        .foregroundStyle(ink).lineLimit(1)
                }.buttonStyle(.plain).disabled(duel.opponent == nil)
                if let player = duel.opponent {
                    HStack(spacing: 3) {
                        CountryFlag(player: player, width: 13)
                        Text("LV \(player.levelNumber) · \(player.score) pts").font(nunito(11)).foregroundStyle(purple)
                    }
                }
            }
            Spacer(minLength: 2)
            VStack(alignment: .trailing, spacing: 4) {
                Text(duel.statusText).font(nunito(10, "Black")).lineLimit(1)
                    .foregroundStyle(tone).padding(.horizontal, 8).padding(.vertical, 5)
                    .background(tone.opacity(0.12), in: Capsule())
                Text(duelDate(duel.updatedAt ?? duel.createdAt, relative: true)).font(nunito(9)).foregroundStyle(slate)
            }
        }.padding(15).background { if duel.pending { heroGradient } }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            detail("clock", "FECHA Y HORA", duelDate(duel.scheduledAt))
            if duel.statusLabel == "accepted", let deadline = duel.reportDeadlineAt {
                detail("clock", "PLAZO PARA REGISTRAR", duelDate(deadline))
            }
            HStack(alignment: .top, spacing: 10) {
                detail("coins", "APUESTA", duel.ranked ? "\(duel.wageredScore ?? 0) pts" : "Sin puntos")
                detail("trophy", "MODALIDAD", duel.modality?.name ?? "—")
            }
            detail("chart", "TIPO", duel.matchType?.name ?? "—")
            if let cost = duel.matchType?.energyCost {
                detail("bolt", "ENERGÍA", "\(cost)", subtitle: duel.energyDate)
            }
            if duel.games?.isEmpty != false {
                detail("mapPin", "LUGAR", duel.venue?.name ?? "—", subtitle: duel.venue?.location)
            }
        }.padding(15)
    }

    private func detail(_ icon: String, _ label: String, _ value: String, subtitle: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Glyph(icon, 17).frame(width: 33, height: 33)
                .background(purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(nunito(10, "Black")).foregroundStyle(slate)
                Text(value).font(nunito(13, "Black"))
                if let subtitle, !subtitle.isEmpty { Text(subtitle).font(nunito(11)).foregroundStyle(slate) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var footer: some View {
        if !duel.done, let actions = duel.actions {
            if actions.accept == true {
                footerRow {
                    if actions.reject == true { secondary("Rechazar") { act(.reject) } }
                    button("Aceptar reto", enabled: duel.energy?.canAfford != false) { act(.accept) }
                }
                if duel.energy?.canAfford == false {
                    Text(duel.energy?.reason ?? "No tienes energía suficiente para ese día.")
                        .font(nunito(12)).foregroundStyle(rose).padding(.horizontal, 12).padding(.bottom, 12)
                }
            } else if actions.report == true {
                footerRow {
                    note("¿Ya jugaron? Registra cómo terminó.", icon: "paddle")
                    button("Registrar resultado", icon: "pencil", report)
                }
            } else if actions.confirm == true {
                footerRow {
                    secondary("No es correcto", report)
                    button("Confirmar") { act(.confirm) }
                }
            } else if actions.editReport == true {
                footerRow {
                    note("Esperando confirmación del rival")
                    secondary("Editar", report)
                }
            } else if actions.cancel != true && duel.statusLabel == "accepted" {
                footerRow { note("Podrás registrar el resultado después de jugar.", icon: "calendarCheck") }
            }
            if actions.cancel == true {
                footerRow {
                    note(duel.statusLabel == "accepted" ? "Duelo programado" : "Esperando respuesta del rival")
                    secondary(duel.statusLabel == "accepted" ? "Cancelar duelo" : "Cancelar reto") { act(.cancel) }
                }
            }
        }
    }

    private func footerRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) {
            Divider().overlay(purple.opacity(0.08))
            HStack(spacing: 8, content: content).padding(12)
        }
    }

    private func note(_ title: String, icon: String = "clock") -> some View {
        HStack(spacing: 4) {
            Glyph(icon, 13)
            Text(title).font(nunito(11)).foregroundStyle(purple)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func secondary(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(nunito(12, "Black")).foregroundStyle(purple)
                .multilineTextAlignment(.center).padding(.horizontal, 9).frame(minHeight: 40)
                .background(.white, in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain).disabled(busy)
    }

    private func button(_ title: String, icon: String? = nil, enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Glyph(icon, 14, .white) }
                Text(title).font(nunito(12, "Black")).foregroundStyle(.white)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 11).frame(minHeight: 40)
            .background(brandGradient, in: RoundedRectangle(cornerRadius: 11))
            .opacity(enabled ? 1 : 0.45)
        }.buttonStyle(.plain).disabled(busy || !enabled)
    }
}

@MainActor
private struct ResultEditor: View {
    let duel: Duel
    @ObservedObject var session: SessionModel
    let done: () -> Void
    @State private var mine = Array(repeating: "", count: 5)
    @State private var theirs = Array(repeating: "", count: 5)

    private var needed: Int { min(3, max(1, duel.modality?.setsToWin ?? 2)) }

    private var validated: [DuelGame]? {
        var wins = (mine: 0, theirs: 0)
        var games: [DuelGame] = []
        for index in 0..<(needed * 2 - 1) {
            guard let a = Int(mine[index]), let b = Int(theirs[index]) else { return nil }
            let game = DuelGame(challengerScore: duel.received ? b : a, challengedScore: duel.received ? a : b)
            guard game.valid else { return nil }
            games.append(game)
            if a > b { wins.mine += 1 } else { wins.theirs += 1 }
            if wins.mine == needed || wins.theirs == needed { return games }
        }
        return nil
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 16) {
                Text("Registrar resultado").font(nunito(22, "Black")).accessibilityAddTraits(.isHeader)
                Text("Completa los sets jugados. Cada set se gana a 11 con dos puntos de diferencia.")
                    .font(nunito(13)).foregroundStyle(slate)
                HStack {
                    Text("Set").frame(width: 36, alignment: .leading)
                    Text("Tú").frame(maxWidth: .infinity)
                    Text(duel.opponent?.name ?? "Rival").frame(maxWidth: .infinity)
                }.font(nunito(13, "Black"))
                ForEach(0..<(needed * 2 - 1), id: \.self) { index in
                    HStack {
                        Text(String(index + 1)).font(nunito(14, "Black")).frame(width: 36, alignment: .leading)
                        scoreField("Tus puntos en set \(index + 1)", $mine[index])
                        scoreField("Puntos del rival en set \(index + 1)", $theirs[index])
                    }
                }
                if let error = session.error { Text(error).font(nunito(13)).foregroundStyle(rose) }
                PrimaryButton(label: session.busy ? "Guardando…" : "Enviar resultado",
                              enabled: validated != nil && !session.busy) {
                    guard let games = validated else { return }
                    Task { if await session.report(games, on: duel) { done() } }
                }
            }.padding(22)
        }
        .onAppear {
            if duel.actions?.editReport == true || duel.actions?.confirm == true {
                for (index, row) in (duel.games ?? []).prefix(5).enumerated() {
                    mine[index] = String(duel.received ? row.challengedScore : row.challengerScore)
                    theirs[index] = String(duel.received ? row.challengerScore : row.challengedScore)
                }
            }
        }
    }

    private func scoreField(_ label: String, _ value: Binding<String>) -> some View {
        TextField("—", text: value).keyboardType(.numberPad).multilineTextAlignment(.center)
            .font(nunito(16, "Black")).padding(.vertical, 9)
            .background(.white.opacity(0.90), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityLabel(label)
    }
}

@MainActor
private struct ChallengePanel: View {
    private enum Field { case mode, venue }
    let player: Player
    let rival: Player
    @ObservedObject var session: SessionModel
    let preferredRanked: Bool?
    var done: (Date) -> Void
    @State private var catalog: DuelCatalog?
    @State private var rivalId: Int?
    @State private var mode = 0
    @State private var type = 0
    @State private var venue = 0
    @State private var wager = ""
    @State private var quote: EnergyBalance?
    @State private var energyError: String?
    @State private var checkingEnergy = false
    @State private var retryEnergy = 0
    @Environment(\.scenePhase) private var scenePhase

    private var energyZone: TimeZone? {
        (catalog?.rules.energy?.timezone ?? session.profile?.energy?.timezone).flatMap(TimeZone.init(identifier:))
    }

    private var selectedDay: String? {
        energyZone.map { EnergyBalance.day(for: date, timezone: $0) }
    }

    private struct EnergyRequest: Equatable {
        let day: String?
        let phase: ScenePhase
        let duels: [String]
        let profileEnergy: EnergyBalance?
        let retry: Int
    }

    private var energyRequest: EnergyRequest {
        EnergyRequest(day: selectedDay, phase: scenePhase, duels: session.duels.map(DuelNotice.fingerprint),
                      profileEnergy: session.profile?.energy, retry: retryEnergy)
    }
    @State private var date = Date().addingTimeInterval(3600)
    @State private var failure: String?
    @State private var reload = 0
    @State private var expanded: Field?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Retar 1 vs 1").font(nunito(24, "Black")).accessibilityAddTraits(.isHeader)
                Text("Configura los detalles del partido y envía tu desafío.").font(nunito(14)).foregroundStyle(slate)
            }
            matchup
            if let catalog {
                let selectedType = catalog.matchTypes.first { $0.id == type }
                let ranked = selectedType?.affectsScore == true
                let cap = max(catalog.rules.minWagerCap, min(player.score, rival.score))
                let score = ranked ? Int(wager) : 0
                if ranked, let score, score > 0 {
                    Card {
                        HStack {
                            points("SI GANAS", "+\(score) pts", mint)
                            Rectangle().fill(purple.opacity(0.10)).frame(width: 1, height: 36)
                            points("SI PIERDES", "−\(score) pts", rose)
                        }.padding(12)
                    }
                } else if selectedType != nil && !ranked {
                    Card {
                        HStack(spacing: 9) {
                            Image(systemName: "hand.raised").foregroundStyle(purple).accessibilityHidden(true)
                            Text("El resultado se registra sin mover puntos.")
                                .font(nunito(13)).foregroundStyle(slate)
                        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                challengeForm(catalog, selectedType: selectedType, ranked: ranked, cap: cap, score: score)
            } else if let failure {
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(failure).foregroundStyle(rose)
                        Button("Reintentar") { reload += 1 }
                    }.font(nunito(14)).padding(16).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ProgressView("Cargando opciones…").tint(purple).frame(maxWidth: .infinity).padding()
            }
        }
        .task(id: reload) {
            failure = nil
            do {
                let options = try await session.challengeOptions(for: rival)
                rivalId = options.rival.userId
                if type == 0, let preferredRanked {
                    type = options.catalog.matchTypes.first { $0.code == (preferredRanked ? "ranked" : "friendly") }?.id ?? 0
                }
                if wager.isEmpty, let minimum = options.catalog.rules.minWager { wager = String(minimum) }
                catalog = options.catalog
            } catch is CancellationError {
                return
            } catch {
                failure = "No se pudo cargar la información del reto."
            }
        }
        .task(id: energyRequest) {
            guard scenePhase == .active, let day = selectedDay else { return }
            checkingEnergy = true
            energyError = nil
            quote = nil
            do {
                let value = try await session.energy(for: day)
                guard !Task.isCancelled else { return }
                quote = value
            } catch {
                guard !Task.isCancelled else { return }
                energyError = (error as? APIError)?.detail ?? "No se pudo consultar la energía para ese día."
            }
            if !Task.isCancelled { checkingEnergy = false }
        }
    }

    private var matchup: some View {
        Card(gradient: true, radius: 26) {
            HStack(alignment: .top, spacing: 8) {
                challenger(player, label: "TÚ")
                Text("VS").font(nunito(14, "Black")).foregroundStyle(purple)
                    .frame(width: 42, height: 42).background(.white, in: Circle())
                    .overlay { Circle().strokeBorder(purple.opacity(0.12), lineWidth: 2) }
                    .padding(.top, 40)
                challenger(rival, label: "RIVAL")
            }.padding(16)
        }
    }

    private func challenger(_ contestant: Player, label: String) -> some View {
        VStack(spacing: 5) {
            Text(label).font(nunito(10, "Black")).tracking(1).foregroundStyle(slate)
            Avatar(name: contestant.avatar, size: 63)
                .overlay(alignment: .bottom) {
                    Text("LV \(contestant.levelNumber)").font(nunito(9, "Black")).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(purple, in: Capsule())
                }.padding(.bottom, 3)
            Text(contestant.fullName).font(nunito(13, "Black")).lineLimit(2).multilineTextAlignment(.center)
            if let style = contestant.playingStyle { Text(style.name).font(nunito(11)).foregroundStyle(purple) }
            HStack(spacing: 4) {
                CountryFlag(player: contestant, width: 13)
                Text("\(contestant.score) pts").font(nunito(11)).foregroundStyle(slate)
            }
        }.frame(maxWidth: .infinity)
    }

    private func points(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(spacing: 3) {
            Text(title).font(nunito(10, "Black")).foregroundStyle(slate)
            Text(value).font(nunito(16, "Black")).foregroundStyle(color)
        }.frame(maxWidth: .infinity)
    }

    private func challengeForm(_ catalog: DuelCatalog, selectedType: DuelType?, ranked: Bool,
                               cap: Int, score: Int?) -> some View {
        let minimum = catalog.rules.minWager
        let validWager = !ranked || (minimum.map { (score ?? -1) >= $0 } == true && (score ?? -1) <= cap)
        let available = !checkingEnergy && quote?.date == selectedDay ? quote?.available : nil
        let affordable = selectedType?.energyCost.map { $0 <= (available ?? -1) } ?? false
        return Card {
            VStack(alignment: .leading, spacing: 13) {
                section("1", "TIPO DE PARTIDA")
                ForEach(catalog.matchTypes) { option in
                    let selected = type == option.id
                    Button { type = option.id } label: {
                        HStack(spacing: 10) {
                            Group {
                                if option.affectsScore == true { Glyph("chart", 18) }
                                else { Image(systemName: "hand.raised").foregroundStyle(purple).accessibilityHidden(true) }
                            }.frame(width: 36, height: 36).background(purple.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                            VStack(alignment: .leading) {
                                Text(option.name).font(nunito(14, "Black")).foregroundStyle(ink)
                                if let cost = option.energyCost {
                                    Text(cost == 0 ? "Sin costo de energía" : "Costo de energía: \(cost)")
                                        .font(nunito(11)).foregroundStyle(slate)
                                }
                            }
                            Spacer()
                            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(selected ? purple : slate.opacity(0.40)).accessibilityHidden(true)
                        }.padding(9).frame(minHeight: 52)
                            .background(selected ? purple.opacity(0.08) : .white, in: RoundedRectangle(cornerRadius: 13))
                            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(selected ? purple : slate.opacity(0.10)) }
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
                section("2", "DETALLES").padding(.top, 5)
                selector("Modalidad", icon: "trophy", field: .mode, selection: $mode,
                         options: catalog.modalities.map { ($0.id, $0.name) })
                selector("Ubicación / Club", icon: "mapPin", field: .venue, selection: $venue,
                         options: catalog.venues.map { ($0.id, $0.name) })
                if let address = catalog.venues.first(where: { $0.id == venue })?.location, !address.isEmpty {
                    Text(address).font(nunito(11)).foregroundStyle(slate)
                }
                VStack(alignment: .leading, spacing: 6) {
                    fieldLabel("Fecha y hora", icon: "clock")
                    DatePicker("Fecha y hora", selection: $date, in: Date()...)
                        .environment(\.timeZone, energyZone ?? .current)
                        .labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8).background(.white, in: RoundedRectangle(cornerRadius: 12))
                }
                if ranked {
                    FormField(label: "Apuesta (pts)", icon: "coins") {
                        TextField("0", text: $wager).keyboardType(.numberPad)
                    }
                    if let minimum {
                        Text("Apuesta de \(minimum) a \(cap) pts.").font(nunito(11)).foregroundStyle(slate)
                    }
                }
                if let zone = energyZone {
                    if let available, let quote {
                        Text("Energía para \(quote.date): \(available)/\(quote.max) · \(zone.identifier)")
                            .font(nunito(13, "Black")).foregroundStyle(blue)
                        if let cost = selectedType?.energyCost, cost > available {
                            Text("Energía insuficiente para ese día. Necesitas \(cost).")
                                .font(nunito(12)).foregroundStyle(rose)
                        }
                    } else if let energyError {
                        Text(energyError).font(nunito(12)).foregroundStyle(rose)
                        Button("Reintentar consulta de energía") { retryEnergy += 1 }
                    } else {
                        ProgressView("Consultando energía…").tint(purple)
                    }
                } else {
                    Text("El servidor aún no proporciona la configuración de energía.")
                        .font(nunito(12)).foregroundStyle(rose)
                }
                if let error = session.error { Text(error).font(nunito(13)).foregroundStyle(rose) }
                PrimaryButton(label: session.busy ? "Enviando…" : "Enviar reto",
                              enabled: !session.busy && mode > 0 && venue > 0 && type > 0 &&
                              rivalId != nil && date > Date() && validWager && affordable) {
                    guard let rivalId, let score else { return }
                    Task {
                        if await session.challenge(rivalId: rivalId, mode: mode, venue: venue,
                                                   type: type, date: date, wager: score) { done(date) }
                        else { retryEnergy += 1 }
                    }
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func section(_ number: String, _ title: String) -> some View {
        HStack(spacing: 8) {
            Text(number).font(nunito(11, "Black")).foregroundStyle(purple)
                .frame(width: 24, height: 24).background(purple.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
            Text(title).font(nunito(13, "Black")).tracking(0.4)
        }.accessibilityAddTraits(.isHeader)
    }

    private func fieldLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: 7) { Glyph(icon, 16); Text(title).font(nunito(13, "Black")) }
    }

    private func selector(_ title: String, icon: String, field: Field, selection: Binding<Int>,
                          options: [(Int, String)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            fieldLabel(title, icon: icon)
            Button { expanded = expanded == field ? nil : field } label: {
                HStack {
                    Text(options.first { $0.0 == selection.wrappedValue }?.1 ?? "Selecciona")
                        .font(nunito(14)).foregroundStyle(ink)
                    Spacer()
                    Image(systemName: expanded == field ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(slate)
                }.padding(.horizontal, 12).frame(minHeight: 46)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
            }.buttonStyle(.plain).accessibilityLabel(title)
                .accessibilityValue(options.first { $0.0 == selection.wrappedValue }?.1 ?? "Sin seleccionar")
            if expanded == field {
                ForEach(options.indices, id: \.self) { index in
                    let option = options[index]
                    Button {
                        selection.wrappedValue = option.0
                        expanded = nil
                    } label: {
                        HStack {
                            Text(option.1).font(nunito(13)).foregroundStyle(ink)
                            Spacer()
                            if selection.wrappedValue == option.0 { Image(systemName: "checkmark").foregroundStyle(purple) }
                        }.padding(.horizontal, 12).frame(minHeight: 44)
                            .background(purple.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}

private enum ProgressionPage: Hashable { case energy, missions, notices, friends }

@MainActor
private struct EnergyDetails: View {
    @ObservedObject var session: SessionModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Energía diaria").font(nunito(24, "Black")).accessibilityAddTraits(.isHeader)
            if let energy = session.profile?.energy {
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("\(energy.available)/\(energy.max) disponibles")
                            .font(nunito(20, "Black")).foregroundStyle(blue)
                        Text("Pendiente: \(energy.pending) · Reservada: \(energy.reserved) · Consumida: \(energy.consumed)")
                            .font(nunito(14)).foregroundStyle(slate)
                        Text("Se renueva a medianoche (Lima).")
                            .font(nunito(13)).foregroundStyle(slate)
                    }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text("No se pudo consultar la energía.").font(nunito(14)).foregroundStyle(slate)
            }
            if let error = session.error { Text(error).font(nunito(13)).foregroundStyle(rose) }
            Button {
                Task { await session.refreshEnergy() }
            } label: {
                Label("Actualizar energía", systemImage: "arrow.clockwise")
                    .font(nunito(13, "Black"))
                    .foregroundStyle(purple)
                    .padding(.horizontal, 14).frame(minHeight: 44)
                    .background(purple.opacity(0.09), in: Capsule())
            }.buttonStyle(.plain).disabled(session.busy)
            Text("Consulta tu saldo actual. La energía se repone automáticamente.")
                .font(nunito(12)).foregroundStyle(slate)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
private struct MissionCatalog: View {
    @ObservedObject var session: SessionModel
    let openActivity: (MissionData) -> Void
    @State private var board = 0
    private let labels = ["Diarias", "Semanales", "Hitos"]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Misiones").font(nunito(26, "Black")).accessibilityAddTraits(.isHeader)
            HStack(spacing: 4) {
                ForEach(labels.indices, id: \.self) { index in
                    Button { board = index } label: {
                        Text(labels[index]).font(nunito(13, "Black"))
                            .foregroundStyle(board == index ? purple : slate)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(board == index ? .white : .clear, in: RoundedRectangle(cornerRadius: 12))
                    }.buttonStyle(.plain)
                }
            }.padding(4).background(glass, in: RoundedRectangle(cornerRadius: 16))
            if let missions = session.missions {
                let current = board == 0 ? missions.daily : board == 1 ? missions.weekly : missions.milestones
                let end = board == 0 ? missions.resets.dailyAt : missions.resets.weeklyAt
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    Card {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(current.filter { ["claimable", "claimed"].contains($0.status) }.count) de \(current.count) completadas")
                                .font(nunito(17, "Black")).foregroundStyle(purple)
                            Text(board == 2 ? "Hitos de una sola vez" : countdown(end, now: context.date))
                                .font(nunito(12)).foregroundStyle(slate)
                        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if current.isEmpty { Text("No hay misiones disponibles en este periodo.").font(nunito(14)).foregroundStyle(slate) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12, alignment: .top)], spacing: 12) {
                    ForEach(current) { mission in missionCard(mission) }
                }
            } else if session.missionError == nil {
                ProgressView().tint(purple).frame(maxWidth: .infinity)
            }
            if let failure = session.missionError ?? session.error {
                Text(failure).font(nunito(13)).foregroundStyle(rose)
                Button("Reintentar") { Task { await session.refresh() } }.foregroundStyle(purple)
            }
        }
        .onAppear {
            if let data = session.missions, !data.daily.contains(where: { $0.status == "claimable" }) {
                if data.weekly.contains(where: { $0.status == "claimable" }) { board = 1 }
                else if data.milestones.contains(where: { $0.status == "claimable" }) { board = 2 }
            }
        }
    }

    private func countdown(_ value: String, now: Date) -> String {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let end = format.date(from: value) ?? ISO8601DateFormatter().date(from: value) else { return "Horario de Lima" }
        let minutes = max(0, Int(end.timeIntervalSince(now)) / 60)
        return minutes > 0 ? "Se renuevan en \(minutes / 60) h \(minutes % 60) min" : "Renovación del periodo"
    }

    private func missionCard(_ mission: MissionData) -> some View {
        let complete = mission.status == "claimable" || mission.status == "claimed"
        let claimable = mission.status == "claimable"
        let ratio = mission.target > 0 ? min(1, max(0, Double(mission.progress) / Double(mission.target))) : 0
        let label = mission.status == "claimed" ? "✓ Reclamado" : mission.status == "expired" ? "Vencido" : "Reclamar"
        return Card(radius: 20) {
            VStack(alignment: .leading, spacing: 9) {
                VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 4) {
                    Text("+\(mission.rewardPoints) pts").font(nunito(11, "Black")).foregroundStyle(purple)
                        .padding(6).background(purple.opacity(0.08), in: Capsule())
                    if mission.rewardEnergy > 0 {
                        Text("⚡ +\(mission.rewardEnergy)").font(nunito(11, "Black")).foregroundStyle(blue)
                            .padding(6).background(blue.opacity(0.08), in: Capsule())
                    }
                }
                Group {
                    if mission.icon.svg.isEmpty { Image(systemName: "star").font(.system(size: 42)).foregroundStyle(complete ? mint : slate) }
                    else { MissionSVG(svg: mission.icon.svg, color: complete ? "#10B981" : "#64748B").frame(width: 62, height: 62) }
                }.frame(maxWidth: .infinity).frame(height: 76).accessibilityHidden(true)
                Text(mission.title).font(nunito(15, "Black")).fixedSize(horizontal: false, vertical: true)
                Text(mission.description).font(nunito(12)).foregroundStyle(slate).fixedSize(horizontal: false, vertical: true)
                ProgressView(value: ratio).tint(complete ? mint : purple)
                Text("\(mission.progress)/\(mission.target)").font(nunito(11, "Black")).foregroundStyle(slate)
                }.contentShape(Rectangle()).onTapGesture {
                    if mission.status == "in_progress", mission.code != "H01" { openActivity(mission) }
                }
                if mission.status == "in_progress", mission.code != "H01" {
                    Button("Ir a la actividad") { openActivity(mission) }
                        .font(nunito(12, "Black")).foregroundStyle(purple)
                }
                Button { Task { await session.claim(mission) } } label: {
                    Text(label).font(nunito(13, "Black")).frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(claimable ? .white : slate)
                        .background(claimable ? mint : slate.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain).disabled(!claimable || session.busy)
            }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct MissionSVG: UIViewRepresentable {
    let svg: String
    let color: String
    final class Coordinator: NSObject, WKNavigationDelegate {
        var html = ""
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(navigationAction.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        let html = """
        <html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <style>html,body{margin:0;background:transparent;color:\(color);width:100%;height:100%}svg{display:block;width:100%;height:100%;color:\(color)}</style></head><body>\(svg)</body></html>
        """
        if context.coordinator.html != html {
            context.coordinator.html = html
            view.loadHTMLString(html, baseURL: nil)
        }
    }
}

@MainActor
private struct FriendsCatalog: View {
    @ObservedObject var session: SessionModel
    let open: (Player) -> Void
    private enum Management: String, CaseIterable {
        case received = "Solicitudes recibidas"
        case sent = "Solicitudes enviadas"
        case blocked = "Bloqueados"
    }
    @State private var management: Management?
    @State private var query = ""
    @State private var lastSearch = ""
    @State private var results: [Player] = []
    @State private var searching = false
    @State private var failure: String?

    private var searchingByName: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let management {
                HStack {
                    Button { self.management = nil } label: {
                        Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(purple).frame(width: 44, height: 44)
                            .background(.white.opacity(0.85), in: Circle())
                    }.buttonStyle(.plain).accessibilityLabel("Volver a Amigos")
                    Text(management.rawValue).font(nunito(21, "Black")).accessibilityAddTraits(.isHeader)
                }
                managementList(management)
            } else {
                HStack {
                    Text("Amigos").font(nunito(26, "Black")).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Menu {
                        ForEach(Management.allCases, id: \.self) { item in
                            Button(item.rawValue) { management = item }
                        }
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(purple).frame(width: 44, height: 44)
                            .background(.white.opacity(0.86), in: Circle())
                            .overlay(alignment: .topTrailing) {
                                if let pending = session.friends?.summary.pendingReceived, pending > 0 {
                                    Text(String(pending)).font(nunito(10, "Black")).foregroundStyle(.white)
                                        .padding(5).background(rose, in: Circle()).offset(x: 3, y: -3)
                                }
                            }
                    }.accessibilityLabel("Solicitudes de amistad y bloqueados")
                }
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(slate)
                    TextField("Busca por nombre o código", text: $query)
                        .font(nunito(15)).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(slate)
                                .frame(minWidth: 34, minHeight: 36)
                        }.buttonStyle(.plain).accessibilityLabel("Limpiar búsqueda")
                    }
                }.padding(.horizontal, 14).frame(minHeight: 52)
                    .background(.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 16))
                    .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(purple.opacity(0.09), lineWidth: 1) }

                if searchingByName {
                    if searching { ProgressView().tint(purple).frame(maxWidth: .infinity) }
                    if let failure { Text(failure).font(nunito(13)).foregroundStyle(rose) }
                    if !searching && results.isEmpty && failure == nil {
                        empty("No encontramos jugadores.")
                    }
                    playerGrid(results)
                } else if let data = session.friends {
                    if data.friends.isEmpty {
                        empty("Todavía no tienes amigos.")
                    } else {
                        HStack {
                            Text("Mis amigos").font(nunito(17, "Black"))
                            Spacer()
                            Text(String(data.summary.friendsCount)).font(nunito(13, "Black")).foregroundStyle(slate)
                        }
                        playerGrid(data.friends.map(\.player))
                    }
                } else if session.friendsError == nil {
                    ProgressView().tint(purple).frame(maxWidth: .infinity)
                }
            }
            if let failure = session.friendsError ?? session.error {
                Text(failure).font(nunito(13)).foregroundStyle(rose)
                Button("Reintentar") { Task { await session.refresh() } }.foregroundStyle(purple)
            }
        }
        .task(id: "\(management?.rawValue ?? "")|\(query)|\(session.communityRevision)") {
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard management == nil, !text.isEmpty else { results = []; lastSearch = ""; searching = false; failure = nil; return }
            if lastSearch != text { results = []; lastSearch = text }
            searching = results.isEmpty
            failure = nil
            do {
                try await Task.sleep(nanoseconds: 350_000_000)
                let found = try await session.findPlayers(text)
                if !Task.isCancelled { results = found; searching = false }
            } catch {
                if !Task.isCancelled { failure = (error as? APIError)?.detail ?? "No se pudo buscar jugadores."; results = []; searching = false }
            }
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(nunito(14)).foregroundStyle(slate)
    }

    private func playerGrid(_ players: [Player]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 99), spacing: 10, alignment: .top)], spacing: 10) {
            ForEach(players) { player in
                Button { open(player) } label: {
                    Card(radius: 18) {
                        VStack(spacing: 7) {
                            Art(player.figure).frame(height: 100).frame(maxWidth: .infinity)
                                .padding(.top, 5)
                                .background(heroGradient, in: RoundedRectangle(cornerRadius: 12))
                            Text(player.fullName).font(nunito(12, "Black")).foregroundStyle(ink)
                                .lineLimit(2).multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity, minHeight: 33, alignment: .top)
                        }.padding(8).frame(maxWidth: .infinity)
                    }
                }.buttonStyle(.plain).accessibilityLabel("Ver perfil de \(player.fullName)")
            }
        }
    }

    @ViewBuilder private func managementList(_ selected: Management) -> some View {
        if let data = session.friends {
            switch selected {
            case .received:
                if data.received.isEmpty { empty("No tienes solicitudes recibidas.") }
                ForEach(data.received) { friendRow($0.player, status: Friendship(status: "request_received", friendshipId: $0.id)) }
            case .sent:
                if data.sent.isEmpty { empty("No tienes solicitudes enviadas.") }
                ForEach(data.sent) { friendRow($0.player, status: Friendship(status: "request_sent", friendshipId: $0.id)) }
            case .blocked:
                if data.blocks.isEmpty { empty("No tienes jugadores bloqueados.") }
                ForEach(data.blocks, id: \.player.id) { friendRow($0.player, status: Friendship(status: "blocked", friendshipId: nil)) }
            }
        } else if session.friendsError == nil { ProgressView().tint(purple).frame(maxWidth: .infinity) }
    }

    private func friendRow(_ player: Player, status: Friendship?) -> some View {
        Card(radius: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Button { open(player) } label: {
                    HStack {
                        Avatar(name: player.avatar, size: 44)
                        Text(player.fullName).font(nunito(15, "Black")).foregroundStyle(ink)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(purple)
                    }
                }.buttonStyle(.plain)
                FriendshipControls(session: session, player: player, friendship: status)
            }.padding(13)
        }
    }
}

@MainActor
private struct FriendshipControls: View {
    @ObservedObject var session: SessionModel
    let player: Player
    let friendship: Friendship?
    @State private var confirmation: FriendshipAction?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let state = friendship {
                if state.status == "request_sent" { Text("Solicitud enviada").font(nunito(12, "Black")).foregroundStyle(slate) }
                HStack(spacing: 9) {
                    switch state.status {
                    case "none": action("Agregar amigo", .add)
                    case "request_sent": action("Cancelar solicitud", .cancel)
                    case "request_received": action("Aceptar", .accept); action("Rechazar", .reject)
                    case "friends": action("Amigos · Eliminar", .remove)
                    case "blocked": action("Desbloquear", .unblock)
                    case "unavailable": Text("No disponible").font(nunito(13)).foregroundStyle(slate)
                    default: EmptyView()
                    }
                    if ["none", "request_sent", "request_received", "friends"].contains(state.status) {
                        Button { confirmation = .block } label: {
                            Image(systemName: "ellipsis.circle").font(.system(size: 22)).foregroundStyle(purple)
                                .frame(minWidth: 44, minHeight: 44)
                        }.accessibilityLabel("Bloquear jugador").disabled(session.busy || player.userId == nil)
                    }
                }
            }
        }
        .confirmationDialog(confirmation == .block ? "¿Bloquear a \(player.name)?" : "¿Eliminar a \(player.name) de tus amigos?",
                            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), titleVisibility: .visible) {
            Button(confirmation == .block ? "Bloquear" : "Eliminar", role: .destructive) {
                if let selected = confirmation { perform(selected) }
                confirmation = nil
            }
            Button("Volver", role: .cancel) { confirmation = nil }
        }
    }
    private func action(_ title: String, _ item: FriendshipAction) -> some View {
        Button {
            if item == .remove { confirmation = item } else { perform(item) }
        } label: {
            Text(title).font(nunito(12, "Black")).foregroundStyle(purple)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(purple.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain).disabled(session.busy || (["request_sent", "request_received"].contains(friendship?.status ?? "") ? friendship?.friendshipId == nil : player.userId == nil))
    }
    private func perform(_ action: FriendshipAction) {
        Task { _ = await session.changeFriendship(action, player: player, id: friendship?.friendshipId) }
    }
}

@MainActor
private struct ProfileFriendshipButton: View {
    @ObservedObject var session: SessionModel
    let player: Player
    let state: Friendship
    @State private var confirmation: FriendshipAction?

    private var symbol: String {
        switch state.status {
        case "friends": return "checkmark"
        case "request_sent": return "clock"
        case "request_received": return "person.badge.plus"
        case "blocked", "unavailable": return "lock"
        default: return "plus"
        }
    }

    private var title: String {
        switch state.status {
        case "friends": return "Amigos"
        case "request_sent": return "Solicitud enviada"
        case "request_received": return "Solicitud recibida"
        case "blocked": return "Desbloquear"
        case "unavailable": return "No disponible"
        default: return "Agregar amigo"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            if state.status == "none" {
                Button { perform(.add) } label: { circle(symbol, filled: true) }
                    .buttonStyle(.plain).disabled(session.busy || player.userId == nil)
                    .accessibilityLabel(title)
                Menu {
                    Button("Bloquear", role: .destructive) { confirmation = .block }
                } label: { circle("ellipsis", filled: false) }
                    .disabled(session.busy || player.userId == nil).accessibilityLabel("Más opciones")
            } else if state.status == "unavailable" {
                circle(symbol, filled: false).accessibilityLabel(title)
            } else if state.status != "self" {
                Menu {
                    switch state.status {
                    case "friends":
                        Button("Eliminar amigo", role: .destructive) { confirmation = .remove }
                            .disabled(player.userId == nil)
                    case "request_sent":
                        Button("Cancelar solicitud") { perform(.cancel) }.disabled(state.friendshipId == nil)
                    case "request_received":
                        Button("Aceptar solicitud") { perform(.accept) }.disabled(state.friendshipId == nil)
                        Button("Rechazar solicitud", role: .destructive) { perform(.reject) }.disabled(state.friendshipId == nil)
                    case "blocked":
                        Button("Desbloquear") { perform(.unblock) }.disabled(player.userId == nil)
                    default: EmptyView()
                    }
                    if ["friends", "request_sent", "request_received"].contains(state.status) {
                        Button("Bloquear", role: .destructive) { confirmation = .block }.disabled(player.userId == nil)
                    }
                } label: { circle(symbol, filled: state.status == "friends" || state.status == "request_received") }
                    .disabled(session.busy).accessibilityLabel(title)
            }
        }
        .confirmationDialog(confirmation == .block ? "¿Bloquear a \(player.name)?" : "¿Eliminar a \(player.name) de tus amigos?",
                            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), titleVisibility: .visible) {
            Button(confirmation == .block ? "Bloquear" : "Eliminar", role: .destructive) {
                if let selected = confirmation { perform(selected) }
                confirmation = nil
            }
            Button("Volver", role: .cancel) { confirmation = nil }
        }
    }

    private func circle(_ icon: String, filled: Bool) -> some View {
        Image(systemName: icon).font(.system(size: 18, weight: .semibold))
            .foregroundStyle(filled ? .white : purple)
            .frame(width: 44, height: 44)
            .background(filled ? purple : .white.opacity(0.9), in: Circle())
    }

    private func perform(_ action: FriendshipAction) {
        Task { _ = await session.changeFriendship(action, player: player, id: state.friendshipId) }
    }
}

@MainActor
private struct RivalSocialPanel<Content: View>: View {
    @ObservedObject var session: SessionModel
    let selected: Player
    let backTitle: String
    let back: () -> Void
    let challenge: () -> Void
    @ViewBuilder var content: Content
    @State private var loaded: Player?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                backLink(backTitle, action: back)
                Spacer(minLength: 4)
                if let player = loaded, let friendship = player.friendship {
                    ProfileFriendshipButton(session: session, player: player, state: friendship)
                } else if loaded == nil && failure == nil {
                    ProgressView().tint(purple).frame(width: 44, height: 44)
                }
            }
            if let player = loaded, player.friendsCount != nil || ["request_sent", "request_received"].contains(player.friendship?.status ?? "") {
                HStack(spacing: 6) {
                    if let count = player.friendsCount { Text("\(count) amigos").font(nunito(12)).foregroundStyle(slate) }
                    if player.friendship?.status == "request_sent" {
                        Text("Solicitud enviada").font(nunito(12, "Black")).foregroundStyle(purple)
                    } else if player.friendship?.status == "request_received" {
                        Text("Solicitud recibida").font(nunito(12, "Black")).foregroundStyle(purple)
                    }
                }.frame(maxWidth: .infinity, alignment: .trailing)
            }
            if let failure = failure ?? session.error { Text(failure).font(nunito(13)).foregroundStyle(rose) }
            content
            if let player = loaded, !["blocked", "unavailable"].contains(player.friendship?.status ?? ""), player.userId != nil {
                PrimaryButton(label: "Retar 1 vs 1", enabled: !session.busy, action: challenge)
            }
        }
        .task(id: "\(selected.uuid ?? "")|\(session.communityRevision)") {
            do {
                let result = try await session.friendProfile(selected)
                if !Task.isCancelled { loaded = result; failure = nil }
            } catch {
                if !Task.isCancelled { loaded = nil; failure = (error as? APIError)?.detail ?? "No se pudo consultar el jugador." }
            }
        }
    }
}

@MainActor
private struct NotificationInbox: View {
    let notices: [DuelNotice]
    let simulate: (String, String) -> Void
    let open: (DuelNotice) -> Void
    let readAll: () -> Void
    @State private var permission: UNAuthorizationStatus = .notDetermined
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Notificaciones").font(nunito(24, "Black")).accessibilityAddTraits(.isHeader)
            Card {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Avisos del celular").font(nunito(15, "Black"))
                    Text("Actívalos para probar los avisos de Rivalia en el sistema.")
                        .font(nunito(13)).foregroundStyle(slate)
                    if permission == .authorized || permission == .provisional {
                        Text("Avisos activados").font(nunito(13, "Black")).foregroundStyle(mint)
                    } else if permission == .denied {
                        Button("Abrir ajustes") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }.font(nunito(13, "Black")).foregroundStyle(purple).frame(minHeight: 44)
                    } else {
                        Button("Activar avisos del celular") {
                            Task {
                                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                                await refreshPermission()
                            }
                        }.font(nunito(13, "Black")).foregroundStyle(purple).frame(minHeight: 44)
                    }
                }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Text("Bandeja").font(nunito(17, "Black"))
                Spacer()
                if notices.contains(where: { !$0.read }) {
                    Button("Marcar todo como leído", action: readAll).font(nunito(12, "Black")).foregroundStyle(purple)
                }
            }
            if notices.isEmpty {
                Text("Aquí verás los avisos sobre tus retos, resultados y recompensas.")
                    .font(nunito(14)).foregroundStyle(slate)
            }
            ForEach(notices) { item in
                Button { open(item) } label: {
                    Card {
                        HStack(alignment: .top, spacing: 10) {
                            Glyph("bell", 17, item.read ? slate : purple)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).font(nunito(14, "Black")).foregroundStyle(ink)
                                Text(item.message).font(nunito(13)).foregroundStyle(slate)
                                Text(item.time, style: .relative).font(nunito(11)).foregroundStyle(slate)
                            }
                            Spacer()
                            if !item.read { Circle().fill(purple).frame(width: 8, height: 8).padding(.top, 5) }
                        }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.buttonStyle(.plain)
            }
            Text("Probar notificaciones").font(nunito(17, "Black")).accessibilityAddTraits(.isHeader)
            Text("Cada prueba aparece en la bandeja. Con permiso activo, el aviso del celular se envía en tres segundos.")
                .font(nunito(13)).foregroundStyle(slate)
            ForEach(DuelNotice.examples.indices, id: \.self) { index in
                let sample = DuelNotice.examples[index]
                Button {
                    simulate(sample.title, sample.message)
                } label: {
                    HStack {
                        Glyph("bolt", 17)
                        Text(sample.title).font(nunito(14, "Black")).foregroundStyle(ink)
                        Spacer()
                    }.padding(12).frame(minHeight: 46).background(.white, in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain)
            }
        }
        .task(id: phase) { if phase == .active { await refreshPermission() } }
    }

    private func refreshPermission() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        permission = settings.authorizationStatus
    }
}
