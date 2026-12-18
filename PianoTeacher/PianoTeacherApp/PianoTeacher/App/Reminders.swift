import CoreAudioKit
import PianoLessons
import SwiftUI
import UserNotifications

/// Daily practice reminders, in the buddy's voice. The next two weeks are
/// scheduled one day at a time (so each can count down to a recital), and
/// rescheduled whenever the app opens: a day already practised is skipped.
@MainActor
enum Reminders {
    static let enabledKey = "reminderEnabled"
    static let hourKey = "reminderHour"
    static let minuteKey = "reminderMinute"
    private static let prefix = "practice-reminder-"

    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    static var hour: Int { UserDefaults.standard.object(forKey: hourKey) as? Int ?? 16 }
    static var minute: Int { UserDefaults.standard.object(forKey: minuteKey) as? Int ?? 30 }

    /// Asks permission (once). Returns whether reminders can be shown.
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    /// Replaces the scheduled reminders.
    static func refresh(buddy: Buddy, name: String?, goal: NextGoal?, practisedToday: Bool) {
        let center = UNUserNotificationCenter.current()
        let ids = (0..<15).map { "\(prefix)\($0)" }
        center.removePendingNotificationRequests(withIdentifiers: ids)
        guard enabled else { return }
        let cal = Calendar.current
        let now = Date()
        for day in 0..<14 {
            if day == 0 && practisedToday { continue }
            guard let date = cal.date(byAdding: .day, value: day, to: now) else { continue }
            var parts = cal.dateComponents([.year, .month, .day], from: date)
            parts.hour = hour; parts.minute = minute
            guard let when = cal.date(from: parts), when > now else { continue }
            let text = BuddyMemory.reminder(buddy: buddy, name: name, goal: goal, daysAhead: day)
            let content = UNMutableNotificationContent()
            content.title = text.title
            content.body = text.body
            content.sound = .default
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            center.add(UNNotificationRequest(identifier: "\(prefix)\(day)", content: content, trigger: trigger))
        }
    }
}

/// Apple's own screen for pairing a Bluetooth MIDI keyboard.
struct BluetoothMIDIPicker: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UINavigationController {
        UINavigationController(rootViewController: CABTMIDICentralViewController())
    }
    func updateUIViewController(_ controller: UINavigationController, context: Context) {}
}
