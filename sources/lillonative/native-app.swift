import SwiftUI
import AppKit
import UniformTypeIdentifiers
import LilloCore

@main
struct LilloNativeApp: App {
    @AppStorage("nativeShowMenuBarIcon") private var showMenuBarIcon = NativeStartupSettings.shared.showMenuBarIcon
    private let instance: NativeInstanceLease
    @NSApplicationDelegateAdaptor(NativeAppDelegate.self) private var delegate
    init() {
        do { instance = try NativeInstanceLease(directory: LibraryStore.productionDirectory) }
        catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(EXIT_FAILURE)
        }
    }
    var body: some Scene {
        Window("Lillo", id: "main") {
            NativeRootView()
                .ignoresSafeArea(.container, edges: .top)
                .frame(minWidth: 680, minHeight: 570)
        }
        .defaultSize(width: 680, height: 570)
        .defaultLaunchBehavior(NativeStartupSettings.shared.suppressWindow(arguments: CommandLine.arguments) ? .suppressed : .automatic)
        .windowStyle(.hiddenTitleBar)
        MenuBarExtra(isInserted: $showMenuBarIcon) { NativeMenu() } label: {
            Image(nsImage: NativeVisualAssets.menuBarBrandmark).accessibilityLabel("Lillo")
        }
        Settings { NativeSettingsView().frame(width: 560, height: 650) }
    }
}

/// The SwiftUI main scene may not exist after suppressed startup. Dock and
/// menu requests share this presenter, which retains one fallback window.
@MainActor
final class NativeMainWindowPresenter {
    static let shared = NativeMainWindowPresenter()
    private var retained: NSWindow?
    private let windows: @MainActor () -> [NSWindow]
    private let create: @MainActor () -> NSWindow
    init(windows: @escaping @MainActor () -> [NSWindow] = { NSApp.windows },
         create: @escaping @MainActor () -> NSWindow = NativeMainWindowPresenter.makeWindow) {
        self.windows = windows; self.create = create
    }
    func window() -> NSWindow {
        if let existing = windows().first(where: { $0.identifier?.rawValue == "main" }) { return existing }
        if let retained { return retained }
        let window = create()
        retained = window
        return window
    }
    func show() {
        let window = window()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    static func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 570),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: true)
        window.identifier = NSUserInterfaceItemIdentifier("main")
        window.title = "Lillo"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 680, height: 570)
        window.contentView = NSHostingView(rootView: NativeRootView()
            .ignoresSafeArea(.container, edges: .top).frame(minWidth: 680, minHeight: 570))
        window.center()
        return window
    }
}

struct NativeRootView: View {
    @ObservedObject private var setup = NativeSetupModel.shared
    var body: some View {
        if setup.step == .complete { NativeWorkspaceView() }
        else { NativeOnboardingView(model: setup) }
    }
}

enum LibrarySection: String, CaseIterable, Identifiable, Hashable {
    case meetings = "Meetings"
    case dictations = "Dictations"
    var id: Self { self }
    var symbol: String { self == .meetings ? "person.2.wave.2" : "waveform" }
}

enum NativeLibraryCopy {
    static let historyTitle = "History"
    static let historyHelp = "Missed a paste? Copy it here or use Copy Last Dictation."
}

@MainActor
final class LibraryModel: ObservableObject {
    let directory: URL
    @Published var meetings: [MeetingRecord] = []
    @Published var dictations: [DictationRecord] = []
    @Published var nativeDictations: [NativeHistoryRecord] = []
    @Published var transcript = ""
    @Published var loadingTranscript = false
    @Published var error: String?
    @Published var edits: [String: LibraryMeetingEdit] = [:]
    @Published var originalNotes = ""
    @Published var loadedMeetingID: String?
    @Published var generatingNotesID: String?
    private var notesTask: Task<Void, Never>?
    private let store: LibraryStore
    private let editStore: LibraryEdits
    private let nativeHistory: NativeHistory
    private var refreshGeneration = 0
    private var selectionGeneration = 0
    @Published private(set) var hasMoreMeetings = false
    @Published private(set) var hasMoreDictations = false
    @Published private(set) var refreshing = false
    private var meetingPages = 1
    private var dictationPages = 1
    private var lastQuery = ""
    private var lastStartedRefresh = 0

    init(directory: URL = LibraryStore.productionDirectory) {
        self.directory = directory
        store = LibraryStore(directory: directory)
        editStore = LibraryEdits(root: directory.appendingPathComponent("native-library-edits"))
        nativeHistory = NativeHistory(root: directory.appendingPathComponent("native-recordings"))
    }

    func refresh(query: String, nativeMeetings: NativeMeetingModel? = nil) async {
        if query != lastQuery { meetingPages = 1; dictationPages = 1; lastQuery = query }
        refreshGeneration += 1
        let generation = refreshGeneration
        lastStartedRefresh = generation
        refreshing = true
        defer { if generation == lastStartedRefresh { refreshing = false } }
        // Refresh both libraries even if the legacy database cannot be read.
        // Toolbar, foreground return and periodic reconciliation share this path.
        await nativeMeetings?.refresh()
        guard generation == refreshGeneration, !Task.isCancelled else { return }
        do {
            let nativeDictations = try await nativeHistory.records()
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            self.nativeDictations = nativeDictations
            let titles = (try? await editStore.titleSnapshot()) ?? (titles: [:], unreadable: 1)
            let meetingLimit = meetingPages * 100
            var allMeetings: [MeetingRecord] = []
            while allMeetings.count <= meetingLimit {
                let batch = try await store.meetings(query: query, limit: min(500, meetingLimit + 1 - allMeetings.count), offset: allMeetings.count, titles: titles.titles)
                guard generation == refreshGeneration, !Task.isCancelled else { return }
                if batch.isEmpty { break }
                allMeetings.append(contentsOf: batch)
            }
            let moreMeetings = allMeetings.count > meetingLimit
            allMeetings = Array(allMeetings.prefix(meetingLimit))
            var edits: [String: LibraryMeetingEdit] = [:]
            var unreadableEdits = titles.unreadable
            for meeting in allMeetings {
                do { edits[meeting.id] = try await editStore.read(meetingID: meeting.id) }
                catch { unreadableEdits += 1 }
            }
            allMeetings.removeAll { edits[$0.id]?.removed == true }
            let dictationLimit = dictationPages * 100
            var dictations: [DictationRecord] = []
            while dictations.count <= dictationLimit {
                let batch = try await store.dictations(limit: min(500, dictationLimit + 1 - dictations.count), offset: dictations.count)
                guard generation == refreshGeneration, !Task.isCancelled else { return }
                if batch.isEmpty { break }
                dictations.append(contentsOf: batch)
            }
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            self.meetings = allMeetings
            hasMoreMeetings = moreMeetings
            hasMoreDictations = dictations.count > dictationLimit
            self.edits = edits
            self.dictations = Array(dictations.prefix(dictationLimit))
            self.nativeDictations = nativeDictations
            error = unreadableEdits == 0 ? nil : "Some native edits could not be read. Original meetings are still available; damaged edit files were preserved."
        } catch {
            guard generation == refreshGeneration else { return }
            self.error = error.localizedDescription
        }
    }

    func loadOlderMeetings(query: String) async {
        guard !refreshing, hasMoreMeetings else { return }
        meetingPages += 1
        await refresh(query: query)
    }
    func loadOlderDictations() async {
        guard !refreshing, hasMoreDictations else { return }
        dictationPages += 1
        await refresh(query: lastQuery)
    }

    func select(_ meeting: MeetingRecord) async {
        selectionGeneration += 1
        let generation = selectionGeneration
        transcript = ""
        originalNotes = ""
        loadedMeetingID = nil
        loadingTranscript = true
        defer { if generation == selectionGeneration { loadingTranscript = false } }
        do {
            let value = try await store.transcript(meetingID: meeting.id)
            let notes = try await store.notes(meetingID: meeting.id)
            guard generation == selectionGeneration, !Task.isCancelled else { return }
            transcript = value
            originalNotes = notes
            loadedMeetingID = meeting.id
        } catch {
            guard generation == selectionGeneration, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    func title(_ record: MeetingRecord) -> String { edits[record.id]?.title ?? record.title }
    func generateNotes(_ record: MeetingRecord, using generator: LocalNotes = LocalNotes()) async {
        guard generatingNotesID == nil, !Task.isCancelled else { return }
        generatingNotesID = record.id
        let work = Task {
            defer { generatingNotesID = nil; notesTask = nil }
            do {
                let source = try await store.transcript(meetingID: record.id)
                let generated = try await generator.notes(from: source)
                try Task.checkCancellation()
                // Generated output is separate from the editable personal notes.
                // Reloading the edit inside the actor preserves concurrent title/notes edits.
                let saved = try await editStore.update(meetingID: record.id, generatedNotes: generated)
                refreshGeneration += 1
                edits[record.id] = saved
            } catch {
                if !Task.isCancelled { self.error = "Notes could not be generated: \(error.localizedDescription)" }
            }
        }
        notesTask = work
        await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }
    func cancelNotes() { notesTask?.cancel() }

    func edit(_ id: String, title: String? = nil, notes: String? = nil, questions: String? = nil) async {
        refreshGeneration += 1
        do { edits[id] = try await editStore.update(meetingID: id, title: title, notes: notes, questions: questions) }
        catch { self.error = "Your edit could not be saved: \(error.localizedDescription)" }
    }
    func delete(_ record: MeetingRecord) async -> Bool {
        refreshGeneration += 1
        do {
            edits[record.id] = try await editStore.update(meetingID: record.id, removed: true)
            meetings.removeAll { $0.id == record.id }
            if loadedMeetingID == record.id {
                loadedMeetingID = nil
                transcript = ""
                originalNotes = ""
            }
            error = nil
            return true
        } catch {
            self.error = "The meeting could not be removed from Lillo. \(error.localizedDescription)"
            return false
        }
    }
}

struct NativeLibraryView: View {
    @AppStorage("autoMeetingSummary") private var autoSummary = true
    @AppStorage("promptForMeetings") private var promptForMeetings = true
    var embedded = false
    @ObservedObject private var appearance: NativeAppearance
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var nativeMeetings: NativeMeetingModel
    @State private var showRecording = false
    @StateObject private var model: LibraryModel
    @State private var section: LibrarySection? = .meetings
    @State private var selectedMeetingID: String?
    @State private var selectedDictationID: String?
    @State private var query = ""
    @State private var meetingTitle = ""
    @State private var meetingOptions = false
    @State private var importingTranscript = false
    @State private var visibleHistoryCount = 30
    @StateObject private var historyActions: NativeHistoryActions
    @ObservedObject private var historyRetry = NativeHistoryRetry.shared
    @ObservedObject private var speechModels = NativeModelSettings.shared
    @Environment(\.scenePhase) private var scenePhase

    init(model: LibraryModel = LibraryModel(), nativeMeetings: NativeMeetingModel = .shared,
         appearance: NativeAppearance = .shared, section: LibrarySection = .meetings,
         selectedMeetingID: String? = nil, selectedDictationID: String? = nil, embedded: Bool = false) {
        _historyActions = StateObject(wrappedValue: NativeHistoryActions(directory: model.directory))
        self.embedded = embedded
        _model = StateObject(wrappedValue: model)
        self.nativeMeetings = nativeMeetings
        self.appearance = appearance
        _section = State(initialValue: section)
        _selectedMeetingID = State(initialValue: selectedMeetingID)
        _selectedDictationID = State(initialValue: selectedDictationID)
    }

    private var selectedMeeting: MeetingRecord? {
        model.meetings.first { $0.id == selectedMeetingID }
    }
    private var selectedNativeMeeting: NativeMeeting? {
        nativeMeetings.records.first { $0.id.uuidString == selectedMeetingID }
    }
    private var selectedDictation: DictationRecord? {
        model.dictations.first { String($0.id) == selectedDictationID }
    }
    private var selectedNativeDictation: NativeHistoryRecord? {
        model.nativeDictations.first { $0.id.uuidString == selectedDictationID }
    }

    var body: some View {
        Group {
            if embedded {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text(section == .meetings ? "Meetings" : NativeLibraryCopy.historyTitle).font(NativeTypography.section)
                        Spacer()
                        if section != .meetings && selectedDictationID != nil {
                            Button("Back", systemImage: "chevron.left") {
                                selectedMeetingID = nil; selectedDictationID = nil
                            }.buttonStyle(NativeBorderlessButtonStyle())
                        }
                    }.padding(.horizontal, 28).padding(.top, 56)
                    if section != .meetings && selectedDictationID != nil { libraryDetail }
                    else { compactRows }
                }
            } else { splitLibrary }
        }
        .font(NativeTypography.body())
        .foregroundStyle(NativePalette.text(colorScheme))
        .scrollContentBackground(.hidden)
        .preferredColorScheme(appearance.colorScheme)
        .fileImporter(isPresented: $importingTranscript, allowedContentTypes: [.plainText, UTType(filenameExtension: "md") ?? .plainText]) { result in
            switch result {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                Task {
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    if let id = await nativeMeetings.importTranscript(from: url) {
                        query = ""; selectedMeetingID = id.uuidString
                    }
                }
            case .failure(let error): nativeMeetings.error = error.localizedDescription
            }
        }
        .onChange(of: nativeMeetings.activeID) { _, id in
            if let id { selectedMeetingID = id.uuidString }
        }
        .onChange(of: historyActions.savedOnly) { _, _ in visibleHistoryCount = 30 }
        .task { await historyActions.load() }
        .task(id: speechModels.engineAvailable ? missingTranscripts.map(\.id) : []) {
            guard speechModels.engineAvailable else { return }
            await historyRetry.recover(missingTranscripts, directory: model.directory)
        }
        .onChange(of: historyRetry.revision) { _, _ in Task { await historyActions.load(); await model.refresh(query: query) } }
        .task(id: query) {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            await model.refresh(query: query, nativeMeetings: nativeMeetings)
        }
        .task(id: selectedMeeting) { if let selectedMeeting { await model.select(selectedMeeting) } }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                if scenePhase == .active { await model.refresh(query: query, nativeMeetings: nativeMeetings) }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.refresh(query: query, nativeMeetings: nativeMeetings) } }
        }
    }

    private var splitLibrary: some View {
        NavigationSplitView {
            List(LibrarySection.allCases, selection: $section) { item in
                Label(item.rawValue, systemImage: item.symbol).tag(item)
            }
            .navigationTitle("Lillo")
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
            .safeAreaInset(edge: .bottom) {
                Label("Original recordings preserved", systemImage: "lock")
                    .font(NativeTypography.caption).foregroundStyle(.lilloSecondary).padding()
            }
        } content: {
            libraryRows.modifier(NativeContentFade())
        } detail: { libraryDetail.modifier(NativeContentFade()) }
        .background(NativeWindowMaterial(opacity: colorScheme == .light ? 100 : appearance.windowOpacity, dark: colorScheme == .dark))
    }

    private var meetingComposer: some View {
        let live = nativeMeetings.activeID != nil
        let busy = nativeMeetings.starting || nativeMeetings.stopping
        return HStack(spacing: 12) {
            if live || busy {
                if busy { ProgressView().controlSize(.small) }
                else { Circle().fill(.red).frame(width: 8, height: 8) }
                Text(nativeMeetings.stopping ? "Saving…" : nativeMeetings.starting ? "Starting…" : "Recording")
                Spacer()
            } else {
                Image(systemName: "magnifyingglass").foregroundStyle(.lilloSecondary)
                TextField("Search meetings", text: $query).textFieldStyle(.plain)
            }
            Button { meetingOptions.toggle() } label: { Image(systemName: "slider.horizontal.3").frame(width: 34, height: 34).contentShape(Circle()) }
                .buttonStyle(NativePlainButtonStyle()).help("Meeting Options").accessibilityLabel("Meeting Options")
                .popover(isPresented: $meetingOptions) {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Meeting Options").font(NativeTypography.heading())
                        TextField("Meeting name (optional)", text: $meetingTitle).disabled(live || busy)
                        Toggle("Ask to record calls", isOn: $promptForMeetings)
                        Toggle("Summarize automatically", isOn: $autoSummary)
                        Button("Import transcript…", systemImage: "doc.badge.plus") {
                            meetingOptions = false
                            Task { @MainActor in
                                await Task.yield()
                                importingTranscript = true
                            }
                        }.buttonStyle(NativeControlButtonStyle()).disabled(live || busy)
                    }.toggleStyle(NativeToggleStyle()).padding(20).frame(width: 320)
                }
            Button {
                Task {
                    if live { await nativeMeetings.stop() }
                    else {
                        query = ""
                        await nativeMeetings.start(title: meetingTitle)
                        if nativeMeetings.activeID != nil { meetingTitle = "" }
                    }
                }
            } label: {
                Label(live ? "Stop" : "Record", systemImage: live ? "stop.fill" : "record.circle")
            }.buttonStyle(NativeControlButtonStyle(primary: true)).disabled(busy)
        }
    }

    private func revealOlderHistory() async {
        if historyEntries.count > visibleHistoryCount { visibleHistoryCount += 30 }
        else { await model.loadOlderDictations() }
    }

    private var historyEntries: [NativeHistoryEntry] {
        historyActions.entries(native: model.nativeDictations, legacy: model.dictations)
    }

    private var missingTranscripts: [NativeHistoryEntry] {
        guard section == .dictations else { return [] }
        return historyEntries.filter {
            $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            historyActions.edits[$0.id]?.transcript == nil
        }
    }

    private var compactRows: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if let error = model.error { Text(error).foregroundStyle(.orange) }
                if let error = nativeMeetings.error { Text(error).foregroundStyle(.orange) }
                if section == .meetings {
                    meetingComposer.padding(.bottom, 10)
                    let matches = nativeMeetings.records.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.transcript.localizedCaseInsensitiveContains(query) }
                    if matches.isEmpty && model.meetings.isEmpty && !nativeMeetings.starting {
                        Text(query.isEmpty ? "No meetings yet" : "No matching meetings")
                            .foregroundStyle(.lilloSecondary).frame(maxWidth: .infinity).padding(.vertical, 44)
                    }
                    if !matches.isEmpty || !model.meetings.isEmpty {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(matches) { meeting in
                                HStack(alignment: .center, spacing: 12) {
                                    NativeMeetingRow(record: meeting, meetings: nativeMeetings).frame(maxWidth: .infinity, alignment: .leading)
                                    HStack(spacing: 2) {
                                        NativeMeetingDeleteControl(prompt: "Move this meeting to Trash?",
                                            message: "The transcript and recording folder will move to the macOS Trash.",
                                            disabled: nativeMeetings.activeID == meeting.id || nativeMeetings.processingID == meeting.id) {
                                            let removed = await nativeMeetings.delete(meeting)
                                            if removed, selectedMeetingID == meeting.id.uuidString { selectedMeetingID = nil }
                                            return removed
                                        }
                                        NativeMeetingDisclosure(expanded: selectedMeetingID == meeting.id.uuidString) {
                                            selectedMeetingID = selectedMeetingID == meeting.id.uuidString ? nil : meeting.id.uuidString
                                        }
                                    }.padding(.top, 3)
                                }.modifier(NativeMeetingSurface())
                                if selectedMeetingID == meeting.id.uuidString {
                                    NativeMeetingDetail(record: meeting, meetings: nativeMeetings, inline: true) { selectedMeetingID = nil }.id(meeting.id)
                                        .padding(.horizontal, 22).padding(.vertical, 20)
                                    NativeDivider()
                                }
                            }
                            ForEach(model.meetings) { meeting in
                                HStack(alignment: .center, spacing: 12) {
                                    OriginalMeetingRow(record: meeting, model: model).frame(maxWidth: .infinity, alignment: .leading)
                                    HStack(spacing: 2) {
                                        NativeMeetingDeleteControl(prompt: "Remove this meeting from Lillo?",
                                            message: "The original recording files stay unchanged; this removes the meeting from Lillo.") {
                                            let removed = await model.delete(meeting)
                                            if removed, selectedMeetingID == meeting.id { selectedMeetingID = nil }
                                            return removed
                                        }
                                        NativeMeetingDisclosure(expanded: selectedMeetingID == meeting.id) {
                                            selectedMeetingID = selectedMeetingID == meeting.id ? nil : meeting.id
                                        }
                                    }.padding(.top, 3)
                                }.modifier(NativeMeetingSurface())
                                if selectedMeetingID == meeting.id {
                                    OriginalMeetingDetail(record: meeting, model: model) { selectedMeetingID = nil }.id(meeting.id)
                                        .padding(.horizontal, 22).padding(.vertical, 20)
                                    NativeDivider()
                                }
                            }
                        }.modifier(NativeTableSurface())
                    }
                } else {
                    HStack {
                        HStack(spacing: 8) {
                            Toggle("Saved only", isOn: $historyActions.savedOnly)
                                .toggleStyle(NativeToggleStyle(showsLabel: false)).fixedSize()
                            Text("Saved only").accessibilityHidden(true)
                                .onTapGesture { historyActions.savedOnly.toggle() }
                        }
                        Spacer()
                        Button("Recordings folder", systemImage: "folder") {
                            NSWorkspace.shared.open(model.directory.appendingPathComponent("native-recordings"))
                        }.buttonStyle(NativeBorderlessButtonStyle()).fixedSize()
                    }.font(NativeTypography.caption)
                    if let error = historyRetry.error { Text(error).foregroundStyle(.orange).font(NativeTypography.caption) }
                    if let error = historyActions.error { Text(error).foregroundStyle(.orange).font(NativeTypography.caption) }
                    if let id = historyActions.lastRemoved {
                        HStack {
                            Text("Removed from history. Audio is retained.").font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                            Spacer()
                            Button("Undo") { Task { await historyActions.update(id, removed: false) } }
                        }
                    }
                    LazyVStack(alignment: .leading, spacing: 0) {
                    if historyEntries.isEmpty {
                        Text(model.refreshing ? "Loading history…" : historyActions.savedOnly ? "No saved recordings yet." : "No transcriptions yet. Start recording to build your history!")
                            .font(NativeTypography.detail).foregroundStyle(.lilloSecondary)
                            .frame(maxWidth: .infinity).padding(20)
                    }
                    ForEach(Array(historyEntries.prefix(visibleHistoryCount))) { entry in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                                    .font(NativeTypography.detail)
                                Spacer()
                                NativeHistoryRowActions(entry: entry, actions: historyActions)
                            }
                            if historyRetry.activeID == entry.id {
                                Text("Transcribing…").font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                            }
                            let text = historyActions.edits[entry.id]?.transcript ?? entry.text
                            Text(text.isEmpty ? "No transcript available." : text)
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            if let audio = entry.audio { NativeHistoryAudio(id: entry.id, audio: audio) }
                            else if let id = entry.legacyID { NativeLegacyHistoryAudio(id: id, directory: model.directory) }
                        }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 20)
                        if entry.id != historyEntries.prefix(visibleHistoryCount).last?.id { NativeDivider() }
                    }
                    }.modifier(NativeTableSurface())
                    if historyEntries.count > visibleHistoryCount || model.hasMoreDictations {
                        Button(model.refreshing ? "Loading history…" : "Load older recordings") {
                            Task { await revealOlderHistory() }
                        }.buttonStyle(NativeBorderlessButtonStyle()).disabled(model.refreshing)
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                            .task(id: "\(visibleHistoryCount):\(model.dictations.count):\(historyActions.savedOnly)") {
                                guard !Task.isCancelled else { return }
                                await revealOlderHistory()
                            }
                    }
                }
                if section == .meetings { olderRecordsButton }
            }.padding(.horizontal, 28).padding(.bottom, 28).background(NativeScrollChrome())
        }.scrollIndicators(.hidden)
    }

    private var libraryRows: some View {
            Group {
                if section == .meetings {
                    List(selection: $selectedMeetingID) {
                        ForEach(nativeMeetings.records.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.transcript.localizedCaseInsensitiveContains(query) }) { meeting in
                            NativeMeetingRow(record: meeting, meetings: nativeMeetings).tag(meeting.id.uuidString)
                        }
                        ForEach(model.meetings) { meeting in
                            OriginalMeetingRow(record: meeting, model: model).tag(meeting.id)
                        }
                        olderRecordsButton
                    }
                    .navigationTitle("Meetings")
                    .searchable(text: $query, prompt: "Search saved meetings")
                    .scrollIndicators(.hidden)
                    .background(NativeScrollChrome())
                } else {
                    List(selection: $selectedDictationID) {
                        ForEach(model.nativeDictations) { dictation in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(dictation.created, style: .date)
                                Text(dictation.text).lineLimit(2).font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                            }.padding(.vertical, 5).tag(dictation.id.uuidString)
                        }
                        ForEach(model.dictations) { dictation in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(dictation.title.isEmpty ? "Dictation" : dictation.title).lineLimit(1)
                            Text(dictation.text).lineLimit(2).font(NativeTypography.caption).foregroundStyle(.lilloSecondary)
                        }
                        .padding(.vertical, 5)
                        .tag(String(dictation.id))
                        }
                        olderRecordsButton
                    }
                    .navigationTitle("Dictations")
                    .scrollIndicators(.hidden)
                    .background(NativeScrollChrome())
                }
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 290)
            .sheet(isPresented: $showRecording) { NativeRecordingView() }
            .toolbar {
                SettingsLink { Image(systemName: "gearshape") }
                if nativeMeetings.activeID != nil {
                    Button("Stop meeting", systemImage: "stop.circle") { Task { await nativeMeetings.stop() } }
                } else {
                    Button("Record meeting", systemImage: "record.circle") { Task { await nativeMeetings.start() } }
                        .disabled(nativeMeetings.starting || nativeMeetings.stopping)
                }
                Button("Native Dictation", systemImage: "mic") { showRecording = true }
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { await model.refresh(query: query, nativeMeetings: nativeMeetings) }
                }
            }
    }

    @ViewBuilder private var olderRecordsButton: some View {
        if section == .meetings, model.hasMoreMeetings {
            Button("Load older meetings") { Task { await model.loadOlderMeetings(query: query) } }
                .buttonStyle(NativeBorderlessButtonStyle()).disabled(model.refreshing).padding(.vertical, 8)
        } else if section == .dictations, model.hasMoreDictations {
            Button("Load older dictations") { Task { await model.loadOlderDictations() } }
                .buttonStyle(NativeBorderlessButtonStyle()).disabled(model.refreshing).padding(.vertical, 8)
        }
    }

    private var libraryDetail: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let error = model.error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange).textSelection(.enabled)
                    }
                    if let error = nativeMeetings.error { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
                    if section == .meetings, let meeting = selectedNativeMeeting {
                        NativeMeetingDetail(record: meeting, meetings: nativeMeetings) { selectedMeetingID = nil }.id(meeting.id)
                                .padding(.horizontal, 18).padding(.vertical, 14)
                            NativeDivider()
                    } else if section == .meetings, let meeting = selectedMeeting {
                        OriginalMeetingDetail(record: meeting, model: model) { selectedMeetingID = nil }.id(meeting.id)
                                .padding(.horizontal, 18).padding(.vertical, 14)
                            NativeDivider()
                    } else if section == .dictations, let dictation = selectedNativeDictation {
                        Text(dictation.created, style: .date).font(NativeTypography.heading(20))
                        Text(dictation.text).textSelection(.enabled).lineSpacing(6)
                        NativeHistoryAudio(id: dictation.id.uuidString, audio: dictation.audio)
                        NativeTranscriptCopyButton(text: dictation.text)
                        Button("Show recording") { NSWorkspace.shared.activateFileViewerSelecting([dictation.audio]) }
                    } else if section == .dictations, let dictation = selectedDictation {
                        Text(dictation.title.isEmpty ? "Dictation" : dictation.title).font(NativeTypography.section)
                        Text(dictation.text).textSelection(.enabled).lineSpacing(6)
                        NativeLegacyHistoryAudio(id: dictation.id, directory: model.directory)
                        NativeTranscriptCopyButton(text: dictation.text)
                    } else {
                        ContentUnavailableView("Your saved library", systemImage: "text.document",
                            description: Text("Select a saved meeting or dictation, or start a recording from the toolbar."))
                    }
                }
                .frame(maxWidth: 760, alignment: .leading)
                .padding(32)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(NativeScrollChrome())
            }
            .scrollIndicators(.hidden)
    }
}
