import CoreText
import SwiftUI
import UIKit

@MainActor
final class SessionModel: ObservableObject {
    @Published private(set) var profile: PlayerProfile?
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var styles: [Choice] = []
    @Published private(set) var ranking: Ranking?
    @Published private(set) var summary: DuelSummary?
    @Published private(set) var duels: [Duel] = []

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
                try? await api.logout(token: newToken)
                throw error
            }
        }
        await refresh()
    }

    func complete(name: String, lastname: String, gender: String, phone: String, country: String, style: Int) async {
        guard let token else { return }
        await run {
            try await api.completeProfile(token: token, name: name, lastname: lastname, gender: gender, phone: phone, country: country, style: style)
            profile = try await api.profile(token: token)
        }
        await refresh()
    }

    func refresh() async {
        guard let token, !busy else { return }
        await run {
            if profile?.player != nil {
                async let board = api.ranking(token: token)
                async let stats = api.summary(token: token)
                async let matches = api.duels(token: token)
                ranking = try await board
                summary = try await stats
                duels = try await matches
            } else {
                styles = try await api.styles(token: token)
            }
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
            if failure.status == 401, token != nil { clearSession() }
            error = failure.detail
        } catch {
            self.error = "No pudimos conectar con Tennis Duels. Inténtalo de nuevo."
        }
    }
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
        HStack(spacing: 8) {
            Glyph("paddle", 20, .white)
                .frame(width: 36, height: 36)
                .background(brandGradient, in: RoundedRectangle(cornerRadius: 12))
                .shadow(color: purple.opacity(0.36), radius: 4, x: 0, y: 4)
            HStack(spacing: 0) {
                Text("Tennis").foregroundStyle(ink)
                Text("Duels").foregroundStyle(LinearGradient(colors: [purple, rose], startPoint: .leading, endPoint: .trailing))
            }
            .font(nunito(20, "Black"))
            .tracking(-0.5)
        }
        .accessibilityElement(children: .combine)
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
    private struct RegionOption: Identifiable {
        let id: String
        let title: String
    }
    private let regions = Locale.Region.isoRegions.compactMap { region -> RegionOption? in
        guard let name = Locale(identifier: "es").localizedString(forRegionCode: region.identifier) else { return nil }
        return RegionOption(id: region.identifier, title: name)
    }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

    var body: some View {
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
                        Picker("País", selection: $country) {
                            ForEach(regions, id: \.id) { Text($0.title).tag($0.id) }
                        }
                        Picker("Estilo de juego", selection: $style) {
                            Text("Selecciona tu estilo").tag(0)
                            ForEach(session.styles) { Text($0.name).tag($0.id) }
                        }
                        if let error = session.error {
                            Text(error).foregroundStyle(rose)
                            Button("Reintentar") { Task { await session.refresh() } }.foregroundStyle(purple)
                        }
                        PrimaryButton(label: session.busy ? "Guardando…" : "Finalizar registro",
                                      enabled: !session.busy && !name.trimmingCharacters(in: .whitespaces).isEmpty &&
                                      !last.trimmingCharacters(in: .whitespaces).isEmpty && !phone.trimmingCharacters(in: .whitespaces).isEmpty && !gender.isEmpty && style > 0) {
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

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: 20) {
                    if let error = session.error {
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
                .frame(maxWidth: 620)
                .padding(16)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            }
            .refreshable { await session.refresh() }
            .id(tab)
            navigation
        }
        .sheet(item: $rival) { selected in
            ScrollView {
                VStack(spacing: 18) {
                    HStack {
                        Button("Cerrar") { rival = nil }.foregroundStyle(purple)
                        Spacer()
                        Logo()
                    }
                    hero(selected, rank: selected.ranking)
                }
                .padding(16)
            }
            .background { Backdrop() }
            .foregroundStyle(ink)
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
                    Button { tab = .duels } label: {
                        Glyph("bell", 21, ink)
                            .frame(width: 40, height: 40)
                            .background(glass, in: Circle())
                            .shadow(color: .black.opacity(0.12), radius: 3, x: 0, y: 2)
                            .overlay(alignment: .topTrailing) { countBadge.offset(x: 6, y: -5) }
                    }
                    .accessibilityLabel("Notificaciones de retos")
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 4) {
                segment("YO", icon: "user", route: .home)
                segment("RIVALES", icon: "users", route: .ranking)
            }
            .padding(4)
            .background(glass.opacity(0.46), in: RoundedRectangle(cornerRadius: 16))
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
                let active = tab == item
                let color = item == .tournaments ? slate.opacity(0.50) : active || item == .challenge ? purple : slate
                Button { tab = item } label: {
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
                        metric("RANK POINTS", String(player.score), "trophy", gold)
                        Rectangle().fill(purple.opacity(0.10)).frame(width: 1, height: 77)
                        metric("ENERGÍA", "—", "bolt", blue)
                        Rectangle().fill(purple.opacity(0.10)).frame(width: 1, height: 77)
                        metric("RETO DIARIO", "—", "calendarCheck", mint)
                    }
                    .padding(12)
                }
                .padding(.horizontal, 8)
            }
            Card {
                HStack(spacing: 4) {
                    quick("Ranking nacional", "podium", purple, .ranking)
                    quick("Buscar rival", "paddle", blue, .challenge)
                    quick("Mis retos", "swords", Color(red: 1, green: 0.40, blue: 0.16), .duels)
                }
                .padding(.horizontal, 8).padding(.vertical, 22)
            }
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
                        Text(player.flag).font(.system(size: 18))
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

    private func quick(_ label: String, _ icon: String, _ color: Color, _ route: DashboardTab) -> some View {
        Button { tab = route } label: {
            VStack(spacing: 8) {
                Glyph(icon, 25, .white).frame(width: 50, height: 50)
                    .background(color, in: Circle()).overlay { Circle().strokeBorder(.white, lineWidth: 3) }
                    .shadow(color: color.opacity(0.28), radius: 7, x: 0, y: 4)
                Text(label).font(nunito(12, "Black")).foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.68)
            }.frame(maxWidth: .infinity)
        }.buttonStyle(.plain)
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
                Text("Elige a un rival del ranking para ver su perfil.").font(nunito(14)).foregroundStyle(slate)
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
                            ForEach(Array(board.leaderboard.dropFirst(3))) { entry in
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
                    .overlay(alignment: .bottomTrailing) { Text(entry.flag).font(.system(size: 13)).padding(3).background(.white, in: Circle()) }
                Text(entry.shortName).font(nunito(12, "Black")).lineLimit(1).minimumScaleFactor(0.72)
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
                .overlay(alignment: .bottomTrailing) { Text(entry.flag).font(.system(size: 12)) }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.fullName).font(nunito(14, "Black")).lineLimit(1)
                if let style = entry.playingStyle { Text(style.name).font(nunito(12)).foregroundStyle(slate).lineLimit(1) }
            }
            Spacer(minLength: 4)
            Text(String(entry.score)).font(nunito(14, "Black")).foregroundStyle(purple)
            Text("pts").font(nunito(10)).foregroundStyle(slate)
        }
        .padding(13)
        .contentShape(Rectangle())
    }

    private var duels: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Mis retos").font(nunito(24, "Black"))
            if session.duels.isEmpty && !session.busy && session.error == nil {
                Card {
                    VStack(spacing: 9) {
                        Glyph("swords", 24)
                        Text("Aún no tienes retos").font(nunito(16, "Black"))
                    }.frame(maxWidth: .infinity).padding(26)
                }
            }
            ForEach(session.duels) { duel in
                Card {
                    HStack(spacing: 12) {
                        Avatar(name: duel.opponent?.avatar ?? "avatar_male", size: 45)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(duel.opponent?.fullName ?? "Rival").font(nunito(15, "Black"))
                            if let venue = duel.venue?.name { Text(venue).font(nunito(12)).foregroundStyle(slate) }
                        }
                        Spacer(minLength: 6)
                        Text(duel.statusLabel).font(nunito(12, "Black")).foregroundStyle(purple)
                    }.padding(16)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
