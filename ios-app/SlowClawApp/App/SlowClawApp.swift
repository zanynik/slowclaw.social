import SwiftUI
import NaturalLanguage
import BackgroundTasks

@main
struct SlowClawApp: App {
    @StateObject private var store = Store.shared
    @StateObject private var processor = Processor.shared
    @StateObject private var cloud = CloudSync.shared
    @StateObject private var recorder = AudioRecorder()
    @StateObject private var atlas = AtlasStore.shared
    @StateObject private var works = WorksStore.shared
    @StateObject private var discover = DiscoverStore.shared
    @StateObject private var local = LocalServer.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Before any store reads its file.
        Backup.finishRestore()
        DailyNote.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(processor)
                .environmentObject(cloud)
                .environmentObject(recorder)
                .environmentObject(atlas)
                .environmentObject(works)
                .environmentObject(discover)
                .environmentObject(local)
                .task {
                    LegacyImport.runIfNeeded(store: store)
                    Store.removeOldBook()
                    store.removeLeftoverAudio()
                    atlas.onLocalChange = { CloudSync.shared.schedulePush() }
                    works.onLocalChange = { CloudSync.shared.schedulePush() }
                    discover.onLocalChange = { CloudSync.shared.schedulePush() }
                    AudioImport.importShared()
                    processor.start()
                    if local.enabled { local.start() }
                    PublishQueue.shared.resume()
                    await cloud.sync()
                    OpenWriter.shared.kick()
                }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            AppLock.shared.phaseChanged(phase, recorder: recorder)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                DailyNote.shared.opened()
                AudioImport.importShared()
                processor.kick()
                if local.enabled { local.start() }
                PublishQueue.shared.resume()
                Task { await cloud.sync(); OpenWriter.shared.kick() }
            case .background:
                store.saveNow()
                atlas.saveNow()
                works.saveNow()
                discover.saveNow()
                DailyNote.shared.left()
                // iOS suspends the app in the background; the browser reconnects on return.
                local.stop()
                BackgroundLook.plan()
            default:
                break
            }
        }
        .backgroundTask(.appRefresh(BackgroundLook.id)) { await BackgroundLook.run() }
    }
}

/// Lets the Feed go on while the app is closed. iOS decides if and when, mostly for people who open the app often, and gives about half a minute.
/// The next opening does whatever did not happen.
@MainActor
enum BackgroundLook {
    /// Also in Info.plist.
    nonisolated static let id = "com.slowclaw.app.look"

    static func plan() {
        guard OpenWriter.shared.mapsIdeas else { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id); return }
        let request = BGAppRefreshTaskRequest(identifier: id)
        request.earliestBeginDate = Date().addingTimeInterval(OpenQuiet.every)
        // Refused in the simulator, and when the person turned background refresh off.
        try? BGTaskScheduler.shared.submit(request)
    }

    static func run() async {
        plan()
        // A tap on Publish that is still waiting goes first.
        await PublishQueue.shared.workInBackground()
        await OpenWriter.shared.workInBackground()
        Store.shared.saveNow()
        AtlasStore.shared.saveNow()
        WorksStore.shared.saveNow()
        DailyNote.shared.plan()
    }
}

enum AppTab: Hashable { case journal, feed, projects, discover }

struct RootView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var discover: DiscoverStore
    @EnvironmentObject private var recorder: AudioRecorder
    @EnvironmentObject private var works: WorksStore
    @State private var tab: AppTab = .journal
    @State private var showRecorder = false
    @State private var didAutoOpen = false
    @State private var showWelcome = false
    @State private var askMakers = false
    @State private var recordAfterWelcome = false
    @ObservedObject private var recordRequest = RecordRequest.shared
    @ObservedObject private var note = DailyNote.shared
    @ObservedObject private var lock = AppLock.shared

    var body: some View {
        TabView(selection: $tab) {
            JournalListView(showRecorder: $showRecorder)
                .tabItem { Label("Journal", systemImage: "book.closed") }
                .tag(AppTab.journal)
            FeedView()
                .tabItem { Label("Feed", systemImage: "sparkles.rectangle.stack") }
                .badge(tab == .feed ? 0 : works.newSinceLastLook)
                .tag(AppTab.feed)
            ProjectsView()
                .tabItem { Label("Projects", systemImage: "square.grid.2x2") }
                .tag(AppTab.projects)
            DiscoverView()
                .tabItem { Label("Discover", systemImage: "sparkle.magnifyingglass") }
                .badge(tab == .discover ? 0 : discover.newCount)
                .tag(AppTab.discover)
        }
        // Until the lock's own window is there.
        .overlay { if lock.locked { Color(.systemBackground).ignoresSafeArea() } }
        .fullScreenCover(isPresented: $showRecorder, onDismiss: { recordRequest.question = nil }) {
            RecordView(question: recordRequest.question)
        }
        .background {
            // A cover of its own: a view can only hold one at a time.
            Color.clear.fullScreenCover(isPresented: $showWelcome, onDismiss: {
                if recordAfterWelcome { recordAfterWelcome = false; tab = .journal; showRecorder = true }
            }) { WelcomeView(record: $recordAfterWelcome) }
        }
        .background { Color.clear.sheet(isPresented: $askMakers) { MakersSheet() } }
        .onAppear {
            #if DEBUG
            SampleData.loadIfAsked()
            if let sample = SampleData.tab { tab = sample; return }
            #endif
            if note.openFeed { note.openFeed = false; tab = .feed }
            if recordRequest.pending && !didAutoOpen && !lock.locked {
                didAutoOpen = true
                recordRequest.pending = false
                showRecorder = true
            } else if WelcomeView.isNeeded {
                showWelcome = true
            } else if MakersSheet.isNeeded {
                askMakers = true
            }
        }
        .onChange(of: tab) { _, tab in
            // When something else was open at the start, or the Feed went to the ordinary way since.
            if tab == .feed, !showRecorder, !showWelcome, MakersSheet.isNeeded { askMakers = true }
        }
        .onChange(of: recordRequest.pending) { _, pending in
            // Siri / Action Button / Shortcuts asked to record.
            // While locked, the lock screen takes it.
            guard pending, !lock.locked else { return }
            recordRequest.pending = false
            // The question comes back with the Feed.
            askMakers = false
            tab = .journal
            showRecorder = true
        }
        .onChange(of: note.openFeed) { _, open in
            // A tap on the daily notification.
            guard open else { return }
            note.openFeed = false
            tab = .feed
        }
        .modifier(PublishAlert(busy: showRecorder || showWelcome || askMakers))
        .alert("Storage problem", isPresented: Binding(
            get: { store.loadError != nil },
            set: { if !$0 { store.loadError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.loadError ?? "")
        }
    }
}
