import LocalAuthentication
import SwiftUI
import UIKit

/// The lock: off until turned on in Settings. It covers the app at the start and after a minute away, until Face ID, Touch ID or the
/// iPhone's passcode opens it. Recording works without unlocking. It hides the app's screens; it does not encrypt its files.
@MainActor
final class AppLock: ObservableObject {
    static let shared = AppLock()

    private static let key = "slowclaw.lock"
    /// A short look at another app does not lock it.
    nonisolated static let grace: TimeInterval = 60

    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: AppLock.key)
    @Published private(set) var locked: Bool
    /// A recording made on the lock screen. Its window stays until that is saved, also when the lock opens meanwhile.
    @Published var recordingHere = false
    @Published private(set) var asking = false
    private var leftAt: Date?
    /// Ask by itself only once for each opening: after Cancel, the button asks again.
    private var asksWhenActive = true
    /// A window of its own, because sheets and full-screen covers would lie above anything in the app's window.
    private var window: UIWindow?

    private init() { locked = UserDefaults.standard.bool(forKey: Self.key) }

    nonisolated static func shouldLock(leftAt: Date?, now: Date) -> Bool {
        guard let leftAt else { return false }
        // A clock that was set back must not keep it open.
        return now < leftAt || now.timeIntervalSince(leftAt) >= grace
    }

    /// Asks before it changes, so that nobody else can lock the owner out or take the lock off.
    func set(_ on: Bool) async {
        guard on != enabled, await passes(on ? "Turn on the lock" : "Turn off the lock") else { return }
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.key)
    }

    /// Nil when the lock can be used.
    var unavailable: String? {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) ? nil : "Set a passcode in iPhone Settings first."
    }

    func unlock() async {
        guard locked else { return }
        if await passes("Open your journal") { locked = false; hide() }
    }

    private func passes(_ reason: String) async -> Bool {
        guard !asking else { return false }
        asking = true
        defer { asking = false }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // The iPhone has no passcode any more, so there is nothing to ask for, and staying shut would lock the owner out.
            return error?.code == LAError.passcodeNotSet.rawValue && locked
        }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    // MARK: - The app comes and goes

    func phaseChanged(_ phase: ScenePhase, recorder: AudioRecorder) {
        guard enabled else { return }
        switch phase {
        case .active:
            if !locked, Self.shouldLock(leftAt: leftAt, now: Date()) { locked = true }
            leftAt = nil
            guard locked else { return hide() }
            show(recorder)
            if asksWhenActive, !recordingHere, !RecordRequest.shared.pending { Task { await unlock() } }
            asksWhenActive = false
        case .inactive:
            // Also what the app switcher takes its picture of. Not under the question for Face ID itself.
            if !asking { show(recorder) }
        case .background:
            if leftAt == nil { leftAt = Date() }
            asksWhenActive = true
            show(recorder)
        @unknown default: break
        }
    }

    private func show(_ recorder: AudioRecorder) {
        guard window == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let w = UIWindow(windowScene: scene)
        w.windowLevel = .alert + 1
        w.rootViewController = UIHostingController(rootView: LockView()
            .environmentObject(recorder).environmentObject(Processor.shared).environmentObject(Store.shared))
        w.makeKeyAndVisible()
        window = w
    }

    func recorderClosed() {
        recordingHere = false
        if !locked { hide() }
    }

    private func hide() {
        guard !recordingHere else { return }
        window?.isHidden = true
        window = nil
    }
}

struct LockView: View {
    @EnvironmentObject private var recorder: AudioRecorder
    @ObservedObject private var lock = AppLock.shared
    @ObservedObject private var request = RecordRequest.shared

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text("SlowClaw").font(.title.bold())
            if lock.locked {
                Button("Unlock") { Task { await lock.unlock() } }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(lock.asking)
            }
            Spacer()
            if lock.locked {
                if recorder.isRecording, !lock.recordingHere {
                    Label(recorder.isPaused ? "Recording paused" : "Still recording", systemImage: "waveform").foregroundStyle(.red)
                } else {
                    Button { lock.recordingHere = true } label: { Label("Record without unlocking", systemImage: "mic.fill") }
                        .buttonStyle(.bordered).tint(.red).controlSize(.large)
                }
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .fullScreenCover(isPresented: $lock.recordingHere, onDismiss: lock.recorderClosed) { RecordView() }
        .onAppear(perform: recordIfAsked)
        .onChange(of: request.pending) { recordIfAsked() }
        .onChange(of: lock.locked) { recordIfAsked() }
    }

    /// Siri, the Action Button and Shortcuts record while the app stays locked.
    private func recordIfAsked() {
        guard lock.locked, request.pending else { return }
        request.pending = false
        if !recorder.isRecording { lock.recordingHere = true }
    }
}

struct AppLockSection: View {
    @ObservedObject private var lock = AppLock.shared

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { lock.enabled }, set: { on in Task { await lock.set(on) } })) {
                Label("Lock with Face ID", systemImage: "faceid")
            }
            .disabled(lock.asking || (!lock.enabled && lock.unavailable != nil))
        } footer: {
            Text((lock.enabled ? nil : lock.unavailable) ?? "Asks for Face ID, Touch ID or your passcode when you open SlowClaw. You can still record without unlocking.")
        }
    }
}
