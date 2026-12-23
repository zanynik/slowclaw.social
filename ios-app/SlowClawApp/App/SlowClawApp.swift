import SwiftUI
import NaturalLanguage

@main
struct SlowClawApp: App {
    @StateObject private var store = Store.shared
    @StateObject private var processor = Processor.shared
    @StateObject private var cloud = CloudSync.shared
    @StateObject private var recorder = AudioRecorder()
    @StateObject private var book = BookStore.shared
    @StateObject private var atlas = AtlasStore.shared
    @StateObject private var works = WorksStore.shared
    @StateObject private var news = NewsStore.shared
    @StateObject private var videos = VideoStore.shared
    @StateObject private var reads = ReadsStore.shared
    @StateObject private var local = LocalServer.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(processor)
                .environmentObject(cloud)
                .environmentObject(recorder)
                .environmentObject(book)
                .environmentObject(atlas)
                .environmentObject(works)
                .environmentObject(news)
                .environmentObject(videos)
                .environmentObject(reads)
                .environmentObject(local)
                .task {
                    LegacyImport.runIfNeeded(store: store)
                    book.onLocalChange = { CloudSync.shared.schedulePush() }
                    atlas.onLocalChange = { CloudSync.shared.schedulePush() }
                    works.onLocalChange = { CloudSync.shared.schedulePush() }
                    AudioImport.importInbox()
                    processor.start()
                    if local.enabled { local.start() }
                    await cloud.sync()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                AudioImport.importInbox()
                processor.kick()
                if local.enabled { local.start() }
                Task { await cloud.sync() }
            case .background:
                store.saveNow()
                book.saveNow()
                atlas.saveNow()
                works.saveNow()
                // iOS suspends the app in the background; the browser reconnects on return.
                local.stop()
            default:
                break
            }
        }
    }
}

enum AppTab: Hashable { case journal, feed, spaces, discover }

struct RootView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var recorder: AudioRecorder
    @EnvironmentObject private var works: WorksStore
    @State private var tab: AppTab = .journal
    @State private var showRecorder = false
    @AppStorage("slowclaw.open-into-recording") private var openIntoRecording = false
    @State private var didAutoOpen = false
    @ObservedObject private var recordRequest = RecordRequest.shared

    var body: some View {
        TabView(selection: $tab) {
            JournalListView(showRecorder: $showRecorder)
                .tabItem { Label("Journal", systemImage: "book.closed") }
                .tag(AppTab.journal)
            FeedView()
                .tabItem { Label("Feed", systemImage: "sparkles.rectangle.stack") }
                .badge(tab == .feed ? 0 : works.newSinceLastLook)
                .tag(AppTab.feed)
            SpacesView()
                .tabItem { Label("Spaces", systemImage: "square.grid.2x2") }
                .tag(AppTab.spaces)
            DiscoverView()
                .tabItem { Label("Discover", systemImage: "sparkle.magnifyingglass") }
                .tag(AppTab.discover)
        }
        .fullScreenCover(isPresented: $showRecorder) {
            RecordView()
        }
        .onOpenURL { url in
            // Recordings shared from Voice Memos or Files ("Open in SlowClaw"). Several can be
            // shared at once, so take everything that is waiting, not only this file.
            guard url.isFileURL else { return }
            if AudioImport.importFiles([url]) + AudioImport.importInbox() > 0 { tab = .journal }
        }
        .onAppear {
            if (openIntoRecording || recordRequest.pending) && !didAutoOpen {
                didAutoOpen = true
                recordRequest.pending = false
                showRecorder = true
            }
        }
        .onChange(of: recordRequest.pending) { _, pending in
            // Siri / Action Button / Shortcuts asked to record.
            guard pending else { return }
            recordRequest.pending = false
            tab = .journal
            showRecorder = true
        }
        .alert("Storage problem", isPresented: Binding(
            get: { store.loadError != nil },
            set: { if !$0 { store.loadError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.loadError ?? "")
        }
    }
}
