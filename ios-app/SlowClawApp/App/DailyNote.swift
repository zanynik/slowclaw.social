import SwiftUI
import UserNotifications

/// At most one notification a day, at the time the person chose, and only when something waits: a new card in the Feed or
/// a question that is still open. Planned on this iPhone when the app is left, without a server. The words are always the
/// same ones, so nothing from a journal is on the lock screen. After one that was not opened, the same card or question
/// does not come again.
@MainActor
final class DailyNote: NSObject, ObservableObject {
    static let shared = DailyNote()

    enum Kind: String, Codable { case card, question }

    /// What was said so far, and what is planned.
    struct Record: Codable, Equatable {
        struct Planned: Codable, Equatable { var at: Date; var made: Date; var kind: Kind; var question: String? }
        var planned: Planned?
        /// Cards up to here were seen, or told about.
        var seen = Date.distantPast
        /// The question that was told about last.
        var asked: String?
        var last: Date?

        /// A planned one whose time has passed was shown.
        mutating func settle(now: Date) {
            guard let p = planned, p.at <= now else { return }
            last = p.at
            if p.kind == .card { seen = max(seen, p.made) } else { asked = p.question }
            planned = nil
        }

        /// What to say next, if anything. A new card goes before a question.
        mutating func plan(now: Date, minutes: Int, newest: Date?, question: String?, calendar: Calendar = .current) {
            settle(now: now)
            planned = nil
            let kind: Kind
            if let newest, newest > seen { kind = .card } else if let question, question != asked { kind = .question } else { return }
            guard let at = Self.time(after: now, minutes: minutes, last: last, calendar: calendar) else { return }
            planned = Planned(at: at, made: now, kind: kind, question: kind == .question ? question : nil)
        }

        /// The next time the clock shows it, and never twice on one day, also when the time was changed.
        static func time(after now: Date, minutes: Int, last: Date?, calendar: Calendar = .current) -> Date? {
            var from = now
            if let last, calendar.isDate(last, inSameDayAs: now),
               let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) { from = tomorrow.addingTimeInterval(-1) }
            return calendar.nextDate(after: from, matching: DateComponents(hour: minutes / 60, minute: minutes % 60), matchingPolicy: .nextTime)
        }
    }

    static let onKey = "slowclaw.note.on", minutesKey = "slowclaw.note.minutes"
    static let usualMinutes = 19 * 60
    private static let recordKey = "slowclaw.note.record", id = "slowclaw.daily"

    static func words(_ kind: Kind) -> String {
        switch kind {
        case .card: return "Something new is in your Feed."
        case .question: return "A question is still open. You can answer it by talking for a minute."
        }
    }

    /// Set by a tap on the notification: the Feed shows the card, or the question on top.
    @Published var openFeed = false
    /// While the app is open nothing is planned.
    var appIsOpen = false
    /// The Feed is the tab on screen.
    var feedIsOpen = false

    private var record: Record {
        get { UserDefaults.standard.data(forKey: Self.recordKey).flatMap { try? JSONDecoder().decode(Record.self, from: $0) } ?? Record() }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Self.recordKey) }
    }

    /// Before the app has finished launching, so that a tap that starts the app arrives too.
    func start() { UNUserNotificationCenter.current().delegate = self }

    func opened() {
        appIsOpen = true
        plan()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    func left() {
        appIsOpen = false
        // The Feed notes that it was looked at only when another tab is opened.
        if feedIsOpen { record.seen = Date() }
        plan()
    }

    /// Safe to call at any moment, such as after work in the background.
    func plan() {
        let center = UNUserNotificationCenter.current(), d = UserDefaults.standard
        var r = record
        defer { record = r }
        r.settle(now: Date())
        r.planned = nil
        center.removePendingNotificationRequests(withIdentifiers: [Self.id])
        guard !appIsOpen, d.bool(forKey: Self.onKey), OpenWriter.shared.mapsIdeas else { return }
        r.plan(now: Date(), minutes: d.object(forKey: Self.minutesKey) as? Int ?? Self.usualMinutes,
               newest: WorksStore.shared.newestUnseen, question: OpenWriter.shared.question)
        guard let p = r.planned else { return }
        let content = UNMutableNotificationContent()
        content.body = Self.words(p.kind)
        let when = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: p.at)
        center.add(UNNotificationRequest(identifier: Self.id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
    }

    /// Asks iOS, which shows its own question only the first time. No sound and no badge.
    func allow() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) ?? false
    }

    func isRefused() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }
}

extension DailyNote: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        Task { @MainActor in
            self.openFeed = true
            done()
        }
    }
}

/// The switch and the time, in Settings.
struct DailyNoteSection: View {
    @AppStorage(DailyNote.onKey) private var on = false
    @AppStorage(DailyNote.minutesKey) private var minutes = DailyNote.usualMinutes
    @State private var refused = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Section {
            Toggle("Daily notification", isOn: Binding(get: { on }, set: { turn($0) }))
            if on { DatePicker("Time", selection: time, displayedComponents: .hourAndMinute) }
            if refused {
                Text("Notifications are off for SlowClaw in iOS Settings.").font(.footnote).foregroundStyle(.orange)
                Link("Open iOS Settings", destination: URL(string: UIApplication.openNotificationSettingsURLString)!)
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("One a day at most, without a sound, and only when a new card or an open question is waiting. It never shows words from your journals.")
        }
        .task(id: scenePhase) { refused = await DailyNote.shared.isRefused() }
    }

    private var time: Binding<Date> {
        Binding(get: { Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date() },
                set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0) })
    }

    private func turn(_ wanted: Bool) {
        on = wanted
        // After a no from iOS the switch stays on, so it works once notifications are allowed there.
        if wanted { Task { refused = !(await DailyNote.shared.allow()) } }
    }
}
