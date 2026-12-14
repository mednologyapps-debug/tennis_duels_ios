import SwiftUI
import UIKit
import UserNotifications

extension Notification.Name {
    static let tennisDuelsNoticeOpened = Notification.Name("tennisDuelsNoticeOpened")
}

@main
struct TennisDuelsApp: App {
    @UIApplicationDelegateAdaptor(TennisDuelsAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            AccessView()
                .background(KeyboardDismissalHost().allowsHitTesting(false))
                .tint(Color(red: 0.43, green: 0.16, blue: 0.85))
        }
    }
}

// The passive window gesture observes taps without taking them away from SwiftUI controls.
private struct KeyboardDismissalHost: UIViewRepresentable {
    func makeUIView(context: Context) -> KeyboardDismissalView { KeyboardDismissalView() }
    func updateUIView(_ uiView: KeyboardDismissalView, context: Context) {}
    static func dismantleUIView(_ uiView: KeyboardDismissalView, coordinator: ()) {
        uiView.detach()
    }
}

private final class KeyboardDismissalView: UIView, UIGestureRecognizerDelegate {
    private weak var attachedWindow: UIWindow?
    private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard attachedWindow !== window else { return }
        detach()
        guard let window else { return }
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = self
        window.addGestureRecognizer(tap)
        attachedWindow = window
    }

    func detach() {
        attachedWindow?.removeGestureRecognizer(tap)
        attachedWindow = nil
    }

    @objc private func dismissKeyboard() {
        attachedWindow?.endEditing(true)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let window = attachedWindow else { return false }
        // Keep focus while selecting, editing or moving between text inputs.
        var view = touch.view
        while let current = view {
            if current is UITextInput { return false }
            view = current.superview
        }
        return !containsTextInput(at: touch.location(in: window), in: window, window: window)
    }

    private func containsTextInput(at point: CGPoint, in view: UIView, window: UIWindow) -> Bool {
        guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return false }
        let inside = view.bounds.contains(view.convert(point, from: window))
        if inside, view is UITextInput { return true }
        if !inside && view.clipsToBounds { return false }
        return view.subviews.contains { containsTextInput(at: point, in: $0, window: window) }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

final class TennisDuelsAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let notice = response.notification.request.identifier
        await MainActor.run {
            NotificationCenter.default.post(name: .tennisDuelsNoticeOpened, object: notice)
        }
    }
}

struct DuelNotice: Identifiable {
    let id: String
    let title: String
    let message: String
    let duelId: Int?
    let time = Date()
    var read = false
    var isMissionReward: Bool { id.hasPrefix("mission-reward-") }

    static func missionReward(_ mission: MissionData) -> DuelNotice? {
        guard mission.status == "claimed" else { return nil }
        var rewards: [String] = []
        if mission.rewardEnergy > 0 { rewards.append("\(mission.rewardEnergy) de energía") }
        if mission.rewardPoints > 0 { rewards.append("\(mission.rewardPoints) puntos de ranking") }
        guard !rewards.isEmpty else { return nil }
        return DuelNotice(id: "mission-reward-\(mission.id)", title: "¡Misión completada!",
                          message: "Completaste «\(mission.title)». Sumaste \(rewards.joined(separator: " y ")).", duelId: nil)
    }

    static let examples: [(title: String, message: String)] = [
        ("Nuevo reto", "Lucía te invitó a un duelo rankeado."),
        ("Resultado por confirmar", "Diego registró el marcador. Revísalo y confirma el resultado."),
        ("Reto aceptado", "Valeria aceptó tu reto."),
        ("Marcador en disputa", "Tu rival propuso otro marcador. Revisa los sets."),
        ("Duelo finalizado", "El resultado quedó confirmado y ya está en el historial.")
    ]

    static func fingerprint(_ duel: Duel) -> String {
        "\(duel.statusLabel)|\(duel.updatedAt ?? "")|\(duel.actions?.confirm == true)"
    }

    static func incoming(_ duel: Duel, previous: String?) -> DuelNotice? {
        let name = duel.opponent?.name ?? "Tu rival"
        let title: String
        let message: String
        switch duel.statusLabel {
        case "pending" where previous == nil && duel.received && duel.actions?.accept == true:
            title = "Nuevo reto"
            message = "\(name) te invitó a un duelo."
        case "accepted" where previous?.hasPrefix("pending|") == true && !duel.received:
            title = "Reto aceptado"
            message = "\(name) aceptó tu reto."
        case "reported", "disputed":
            guard duel.actions?.confirm == true else { return nil }
            title = duel.statusLabel == "disputed" ? "Marcador en disputa" : "Resultado por confirmar"
            message = "\(name) envió un marcador. Revísalo en Mis retos."
        case "completed" where previous != nil && previous?.hasPrefix("completed|") == false:
            title = "Duelo finalizado"
            message = "El resultado con \(name) quedó confirmado."
        case "rejected" where previous != nil && !duel.received:
            title = "Reto rechazado"
            message = "\(name) rechazó el reto."
        case "cancelled" where previous != nil && duel.received:
            title = "Reto cancelado"
            message = "\(name) canceló el reto."
        default: return nil
        }
        return DuelNotice(id: "duel-\(duel.id)-\(fingerprint(duel))", title: title, message: message, duelId: duel.id)
    }

    func deliverLocal() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = message
        content.sound = .default
        let demo = duelId == nil && !isMissionReward
        let trigger = demo ? UNTimeIntervalNotificationTrigger(timeInterval: 3, repeats: false) : nil
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}
