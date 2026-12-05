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
                .tint(Color(red: 0.43, green: 0.16, blue: 0.85))
        }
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
        let demo = duelId == nil
        let trigger = demo ? UNTimeIntervalNotificationTrigger(timeInterval: 3, repeats: false) : nil
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}
