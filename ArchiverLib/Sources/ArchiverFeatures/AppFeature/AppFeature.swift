//
//  AppFeature.swift
//  ArchiverLib
//
//  Created by Julian Kahnert on 05.07.25.
//

import ArchiverDatabase
import ArchiverModels
import ArchiverStore
import ComposableArchitecture
import Logging
import Shared
import SQLiteData
import SwiftUI
import TipKit
#if os(iOS)
import UIKit
#endif

@Reducer
struct AppFeature {
    @ObservableState
    struct State: Equatable {
        enum Tab: Hashable {
            case search
            case inbox
            case statistics
            #if !os(macOS)
            case settings
            #endif
            case sectionTags(String)
            case sectionYears(Int)
        }
        @SharedReader(.distinctFetch(AppProjectionRequest())) var projection = AppProjection()
        @SharedReader(.distinctFetch(FetchAllRequest(Document.inbox.select { $0 }))) var inbox: [Document]
        @Shared(.tutorialShown) var tutorialShown: Bool
        @Shared(.premiumStatus) var premiumStatus: PremiumStatus = .loading
        @Shared(.freeDocumentsFiled) var freeDocumentsFiled: Int

        var scenePhase: ScenePhase?
        /// Set while the scene is in the background on iOS, where the in-app loops stop.
        var areInAppLoopsPaused = false

        /// The projection's share of the tab bar, held apart from it: a reconcile republishes the
        /// projection on every commit, and each tab bar rebuild re-selects the active search tab in UIKit.
        var tabBar = TabBarContent()

        var selectedTab = Tab.search
        var showScanButton: Bool {
            selectedTab == .search && archiveList.documentDetails == nil && !archiveList.isSearching
        }
        /// The one archive tab that renders the list. All of them share the `archiveList` store, and
        /// every rendered copy would push its own document page and form for it.
        var archiveListTab: Tab {
            switch selectedTab {
            case .sectionTags, .sectionYears:
                return selectedTab

            default:
                return .search
            }
        }

        var isShowingDocument: Bool {
            switch selectedTab {
            case .search, .sectionTags, .sectionYears:
                return archiveList.documentDetails != nil

            case .inbox:
                return untaggedDocumentList.documentDetails != nil

            default:
                return false
            }
        }

        var archiveList = ArchiveList.State()
        var untaggedDocumentList = UntaggedDocumentList.State()
        var statistics = Statistics.State()
        var settings = Settings.State()
        #if os(iOS)
        var closesSettingsDestinationOnReturn = false
        #endif

        var crashReportOffer = CrashReportOffer.State()
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case archiveList(ArchiveList.Action)
        case crashReportOffer(CrashReportOffer.Action)
        case freeDocumentSaveFailed
        case inboxChanged([Document])
        case onLongBackgroundTask
        case onScenePhaseChanged(old: ScenePhase, new: ScenePhase)
        case onWidgetTagTapped
        case premiumStatusChanged(PremiumStatus)
        case projectionChanged(AppProjection)
        case untaggedDocumentList(UntaggedDocumentList.Action)
        case statistics(Statistics.Action)
        case settings(Settings.Action)
    }

    @Dependency(\.defaultDatabase) var database
    @Dependency(\.documentProcessor) var documentProcessor
    @Dependency(\.indexScheduler) var indexScheduler
    @Dependency(\.archiveStore) var archiveStore
    @Dependency(\.widgetStore) var widgetStore
    @Dependency(\.premium) var premium

    private enum CancelID {
        case indexWhileAppIsOpen
        case untaggedProcessing
    }

    /// Restarted, not duplicated: a second start cancels the loops already running.
    private func indexWhileAppIsOpen() -> Effect<Action> {
        .run(priority: .background) { _ in
            await indexScheduler.indexWhileAppIsOpen()
        }
        .cancellable(id: CancelID.indexWhileAppIsOpen, cancelInFlight: true)
    }

    var body: some ReducerOf<Self> {
        BindingReducer()

        // frist, run the ArchiveList reducer ...
        Scope(\.archiveList, action: \.archiveList) {
            ArchiveList()
        }
        Scope(\.untaggedDocumentList, action: \.untaggedDocumentList) {
            UntaggedDocumentList()
        }
        Scope(\.statistics, action: \.statistics) {
            Statistics()
        }
        Scope(\.settings, action: \.settings) {
            Settings()
        }
        Scope(\.crashReportOffer, action: \.crashReportOffer) {
            CrashReportOffer()
        }

        // ... second, run AppFeature reducer, if we need to interact (from an AppFeature domain point of view) with it
        Reduce { state, action in
            switch action {
            // No optimistic removal: the row leaves the list when the provider event arrives.
            case .archiveList(.documentDetails(.presented(.delegate(.deleteDocument(let document))))):
                // Decided by the list, not `isTagged`: the index-status searches list inbox documents too.
                let nextDocument = Self.neighbor(of: document.id, in: state.archiveList.rows)
                    .flatMap { row in
                        withErrorReporting { try database.read { try Document.find(row.id).fetchOne($0) } }
                    }
                    .flatMap(\.self)
                state.archiveList.documentDetails = nextDocument.map { .init(document: $0) }
                state.archiveList.$selectedDocumentId.withLock { $0 = nextDocument?.id }
                return delete(document)

            case .untaggedDocumentList(.documentDetails(.presented(.delegate(.deleteDocument(let document))))):
                selectInboxDocument(after: document, &state)
                return delete(document)

            case .archiveList(.documentDetails(.presented(.showDocumentInformationForm(.delegate(let delegateAction))))),
                    .untaggedDocumentList(.documentDetails(.presented(.showDocumentInformationForm(.delegate(let delegateAction))))):
                switch delegateAction {
                case .saveDocument(let document, let shouldUpdatePdfMetadata):
                    // Only filing an Inbox document uses up a free one: an archived document stays editable.
                    let usesFreeDocument = state.premiumStatus == .inactive && !document.isTagged
                    if usesFreeDocument, FreeTier.isLimitReached(premiumStatus: state.premiumStatus, filed: state.freeDocumentsFiled) {
                        // Nothing is saved without a free document: the Inbox shows the paywall instead.
                        // The archive list keeps its document: a stack popped while its tab leaves the screen goes blank.
                        // Only with an open Inbox document: the selection is shared with the archive list.
                        if state.untaggedDocumentList.documentDetails != nil {
                            closeInboxDetails(&state)
                        }
                        state.selectedTab = .inbox
                        return .none
                    }

                    state.archiveList.documentDetails = nil
                    state.archiveList.$selectedDocumentId.withLock { $0 = nil }

                    if usesFreeDocument {
                        // Counted before the effect starts: a second save cannot use the same free document.
                        state.$freeDocumentsFiled.withLock { $0 += 1 }
                    }

                    if usesFreeDocument, FreeTier.isLimitReached(premiumStatus: state.premiumStatus, filed: state.freeDocumentsFiled) {
                        // The last free document: the paywall takes over the Inbox, a document would cover it.
                        closeInboxDetails(&state)
                    } else if case .untaggedDocumentList = action {
                        selectInboxDocument(after: document, &state)
                    }

                    return .run { send in
                        do {
                            try await archiveStore.saveDocument(document, shouldUpdatePdfMetadata)
                        } catch {
                            if usesFreeDocument {
                                await send(.freeDocumentSaveFailed)
                            }
                            await Self.report(error, for: document.url, archiveStore: archiveStore)
                            Logger.app.error("Failed to save document", metadata: [
                                "documentId": "\(document.id)",
                                "error": "\(LogRedact.describe(error))"
                            ])
                        }
                    }
                }

            case .archiveList:
                return .none

            case .binding(\.selectedTab):
                // deselect the last document because the user could not selected e.g. the inspector when switching tabs
                state.archiveList.$selectedDocumentId.withLock { $0 = nil }
                if state.selectedTab != .inbox {
                    // A requested paywall ends with the visit: on return the Inbox would look locked.
                    state.untaggedDocumentList.isPaywallRequested = false
                }

                // The list reloads its rows only through its own action; a token written into its
                // state from here would show over the previous tab's rows.
                switch state.selectedTab {
                case .search:
                    return .send(.archiveList(.searchTokensReplaced([])))

                case .sectionTags(let tag):
                    return .send(.archiveList(.searchTokensReplaced([.tag(tag)])))

                case .sectionYears(let year):
                    return .send(.archiveList(.searchTokensReplaced([.year(year)])))

                case .inbox, .statistics:
                    return .none

                #if os(iOS)
                case .settings:
                    if state.closesSettingsDestinationOnReturn {
                        state.closesSettingsDestinationOnReturn = false
                        state.settings.destination = nil
                        // A fresh stack instead of a pop, which would slide the page out in view.
                        state.settings.navigationStackID += 1
                    }
                    return .none
                #endif
                }

            case .binding:
                return .none

            case .crashReportOffer:
                return .none

            case .freeDocumentSaveFailed:
                // Counted before the save ran, so a save that threw gives the free document back.
                state.$freeDocumentsFiled.withLock { $0 = max(0, $0 - 1) }
                return .none

            case .inboxChanged(let inbox):
                let remoteDocuments = inbox.filter { $0.downloadStatus == 0 }

                return .merge(
                    .run { _ in
                        await withTaskGroup(of: Void.self) { group in
                            for document in remoteDocuments {
                                group.addTask {
                                    do {
                                        try await archiveStore.startDownloadOf(document.url)
                                    } catch {
                                        Logger.app.error("Failed to start inbox prefetch download", metadata: [
                                            "documentId": "\(document.id)",
                                            "error": "\(LogRedact.describe(error))"
                                        ])
                                    }
                                }
                            }
                        }
                    },
                    // The pass restarts whenever the inbox changes; the OCR marker and the AI
                    // cache make repeated runs cheap no-ops.
                    // Background: PDFKit's `thumbnail` waits on a background thread, so a higher QoS here is a priority inversion.
                    .run(priority: .background) { _ in
                        let passStart = ContinuousClock.now
                        Logger.app.notice("[processing] Inbox pass started", metadata: [
                            "documentCount": "\(inbox.count)",
                            "remoteCount": "\(remoteDocuments.count)"
                        ])
                        // Tagged documents are the model's tag vocabulary and description examples.
                        let context = await withErrorReporting {
                            try await database.read { db in
                                try Document.aiContext().fetchAll(db)
                            }
                        }
                        let result = await documentProcessor.processUntaggedDocuments(inbox + (context ?? []))
                        let metadata: Logger.Metadata = [
                            "ocrCount": "\(result.ocrCount)",
                            "aiCacheCount": "\(result.aiCacheCount)",
                            "durationMs": "\(passStart.duration(to: .now).inMilliseconds)"
                        ]
                        if Task.isCancelled {
                            Logger.app.notice("[processing] Inbox pass cancelled", metadata: metadata)
                        } else {
                            Logger.app.notice("[processing] Inbox pass finished", metadata: metadata)
                        }

                        // An OCR run rewrites the PDF in place. Whether `NSMetadataQuery` reports
                        // that for its own process is undocumented, so the rescan is explicit.
                        guard result.ocrCount > 0 else { return }
                        await withErrorReporting {
                            try await archiveStore.reloadDocuments()
                        }
                    }
                    .cancellable(id: CancelID.untaggedProcessing, cancelInFlight: true)
                )

            case .projectionChanged(let projection):
                let suggestedTokens = [
                    projection.topTags.prefix(3).map { ArchiveList.State.SearchToken.tag($0) },
                    projection.taggedYears.prefix(3).map { ArchiveList.State.SearchToken.year($0) }
                ].flatMap(\.self)
                // The projection republishes whenever a count moves, while the top three tags and
                // years almost never do. Assigning anyway would invalidate the suggestions list under
                // the open suggestions window, which is where AppKit loses its first responder.
                if state.archiveList.searchSuggestedTokens != suggestedTokens {
                    state.archiveList.searchSuggestedTokens = suggestedTokens
                }
                // Mid-reconcile counts are interim; the tab bar takes the settled result once.
                let tabBar = TabBarContent(projection)
                if !projection.isReconciling, state.tabBar != tabBar {
                    state.tabBar = tabBar
                }

                return .run { [yearCounts = projection.yearCounts, untaggedCount = projection.untaggedCount] _ in
                    await widgetStore.updateWidget(yearCounts, untaggedCount)
                }

            case .onLongBackgroundTask:
                return .merge(
                    .publisher { state.$projection.publisher.map(Action.projectionChanged) },
                    .publisher { state.$inbox.publisher.map(Action.inboxChanged) },
                    // Own effect: what a support report needs as its baseline must not wait behind
                    // the startup work below.
                    .run(priority: .background) { _ in
                        await AppStateLog.log()
                    },
                    .run(priority: .background) { _ in
                        // check the temp folder at startup for new documents
                        await documentProcessor.processStagedFiles()

                        // trigger task scheduling - the handler itself is registered
                        // in the app initializer, as required by BGTaskScheduler
                        await indexScheduler.schedule()
                    },
                    // A separate effect so the premium status, which gates the UI, never queues
                    // behind processStagedFiles().
                    .run(priority: .medium) { send in
                        await send(.premiumStatusChanged(premium.currentStatus()))
                        for await _ in premium.transactionUpdates() {
                            await send(.premiumStatusChanged(premium.currentStatus()))
                        }
                    },
                    // Its own effect: the scheduling above returns at once, while this one runs
                    // for as long as the app is open.
                    indexWhileAppIsOpen()
                )

            case .onScenePhaseChanged(old: let old, new: let new):
                guard old != new else { return .none }
                #if os(iOS)
                // A backgrounded app gets far less memory, and the loops' PDF parsing next to a
                // background task's own pass ended it there. macOS has no background tasks.
                if new == .background {
                    state.areInAppLoopsPaused = true
                    return .cancel(id: CancelID.indexWhileAppIsOpen)
                }
                #endif
                guard new == .active else { return .none }
                // Only after the background: a restart on every `inactive` hop would drop the batch in flight.
                let loopsEffect = state.areInAppLoopsPaused ? indexWhileAppIsOpen() : .none
                state.areInAppLoopsPaused = false

                // A subscription that expired in the background produces no transaction, so this
                // is the only place that notices it - independent of the document reload below.
                let premiumEffect = Effect<Action>.run { send in
                    await send(.premiumStatusChanged(premium.currentStatus()))
                }

                // there might be situations where a user has made some document modifications while the app is in background
                // we prevent an inconsistency by triggering a document reload when the app enters forground
                // since this will already be done initially, we don't want to do it while the app is loading
                guard !state.projection.isReconciling else { return .merge(loopsEffect, premiumEffect) }

                return .merge(
                    loopsEffect,
                    premiumEffect,
                    .run { _ in
                        await withTaskGroup(of: Void.self) { group in
                            group.addTask(priority: .background) {
                                await documentProcessor.processStagedFiles()
                            }
                            group.addTask(priority: .medium) {
                                // Reported here: nothing awaits the children, so a thrown error would vanish.
                                await withErrorReporting {
                                    try await archiveStore.reloadDocuments()
                                }
                            }
                        }
                    }
                )

            case .onWidgetTagTapped:
                state.selectedTab = .inbox
                return .none

            case .untaggedDocumentList(.delegate(let delegateAction)):
                switch delegateAction {
                case .onCancelIapButtonTapped:
                    state.untaggedDocumentList.isPaywallRequested = false
                    // Still shown means the limit is reached: the Inbox has nothing else to show.
                    if state.untaggedDocumentList.isPaywallShown {
                        state.selectedTab = .search
                    }
                    return .none

                case .onIapPurchaseCompleted:
                    // A same-device purchase completes through `Product.PurchaseResult`, not
                    // `Transaction.updates`, so this is the only trigger for it.
                    return .run { send in
                        await send(.premiumStatusChanged(premium.currentStatus()))
                    }
                }

            case .untaggedDocumentList:
                return .none

            case .premiumStatusChanged(let status):
                state.$premiumStatus.withLock { $0 = status }
                if status != .inactive {
                    state.untaggedDocumentList.isPaywallRequested = false
                }
                // Only with an open Inbox document: the selection is shared with the archive list.
                if state.untaggedDocumentList.documentDetails != nil,
                   FreeTier.isLimitReached(premiumStatus: status, filed: state.freeDocumentsFiled) {
                    closeInboxDetails(&state)
                }
                return .none

            case .settings(.premiumSection(.delegate(let delegateAction))):
                switch delegateAction {
                case .switchToInboxTab:
                    // Sent by "Activate premium" only: with free documents left the Inbox would show its list.
                    state.selectedTab = .inbox
                    state.untaggedDocumentList.isPaywallRequested = true
                    closeInboxDetails(&state)
                    return .none
                }

            case .settings(.delegate(.showDocuments(let token))):
                #if os(iOS)
                // Popped once the tab is back on screen: a stack popped in the same pass as the
                // tab switch keeps its page but loses the content, leaving a blank Settings tab.
                state.closesSettingsDestinationOnReturn = true
                #endif
                state.selectedTab = .search
                state.archiveList.$selectedDocumentId.withLock { $0 = nil }
                return .send(.archiveList(.searchTokensReplaced([token])))

            case .settings:
                return .none

            case .statistics:
                return .none
            }
        }
    }

    /// Synchronous on purpose: a database read would add an async hop to the save flow and break
    /// the immediate navigation transition.
    private func delete(_ document: Document) -> Effect<Action> {
        .run { _ in
            do {
                try await archiveStore.deleteDocumentAt(document.url)
            } catch {
                await Self.report(error, for: document.url, archiveStore: archiveStore)
                Logger.app.error("Failed to delete document", metadata: [
                    "documentId": "\(document.id)",
                    "error": "\(LogRedact.describe(error))"
                ])
            }
        }
    }

    /// Tells the user why a document was left untouched; an incomplete iCloud document is fetched meanwhile.
    private static func report(_ error: any Error, for url: URL, archiveStore: ArchiveStoreDependency) async {
        if let safetyError = error as? DocumentSafetyError {
            if safetyError == .notFullyDownloaded {
                try? await archiveStore.startDownloadOf(url)
            }
        }
        // Any refusal with a message must be visible, or a save or delete looks as if it worked.
        if error is any LocalizedError {
            NotificationCenter.default.postAlert(error)
        }
    }

    private func selectInboxDocument(after document: Document, _ state: inout State) {
        let nextDocument = Self.neighbor(of: document.id, in: state.untaggedDocumentList.documents)
        state.untaggedDocumentList.documentDetails = nextDocument.map { .init(document: $0) }
        // always show the inspector when the document is not tagged
        state.untaggedDocumentList.documentDetails?.showInspector = true
        state.untaggedDocumentList.$selectedDocumentId.withLock { $0 = nextDocument?.id }
    }

    /// The details are a destination of the Inbox view, so an open document would cover the paywall.
    private func closeInboxDetails(_ state: inout State) {
        state.untaggedDocumentList.documentDetails = nil
        state.untaggedDocumentList.$selectedDocumentId.withLock { $0 = nil }
    }

    /// The item below `id`, or the one above it when `id` was the last - `nil` once nothing is left.
    private static func neighbor<Item: Identifiable>(of id: Item.ID, in items: [Item]) -> Item? {
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            return items.first
        }
        let remaining = items.filter { $0.id != id }
        return remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)]
    }
}

struct AppView: View {
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @Environment(\.scenePhase) var scenePhase
    @Bindable var store: StoreOf<AppFeature>
    @State private var tips = TipGroup(.ordered) {
        ScanShareTip()
        AfterFirstImportTip()
    }

    init(store: StoreOf<AppFeature>) {
        self.store = store
    }

    var body: some View {
        TabView(selection: $store.selectedTab) {
            #if os(iOS)
            if UIDevice.current.userInterfaceIdiom == .phone {
                Tab(value: AppFeature.State.Tab.search, role: .search) {
                    iOSArchiveTabContent
                }
            } else {
                // The search role keeps the sidebar focused on iPadOS with a minimized keyboard, so text fields can't be tapped.
                Tab(String(localized: "Archive", bundle: #bundle), systemImage: "magnifyingglass", value: AppFeature.State.Tab.search) {
                    iOSArchiveTabContent
                }
            }
            #else
            if #available(macOS 26, *) {
                Tab(value: AppFeature.State.Tab.search, role: .search) {
                    archiveList(in: .search)
                }
            } else {
                // old fallback solution
                Tab(String(localized: "Archive", bundle: #bundle), systemImage: "magnifyingglass", value: AppFeature.State.Tab.search) {
                    archiveList(in: .search)
                }
            }
            #endif

            Tab(String(localized: "Inbox", bundle: #bundle), systemImage: "tray", value: AppFeature.State.Tab.inbox) {
                untaggedDocumentList
            }
            .badge(store.tabBar.untaggedCount)

            Tab(String(localized: "Statistics", bundle: #bundle), systemImage: "chart.bar.xaxis", value: AppFeature.State.Tab.statistics) {
                StatisticsView(store: store.scope(\.statistics, action: \.statistics))
            }

            #if !os(macOS)
            Tab(String(localized: "Settings", bundle: #bundle), systemImage: "gear", value: AppFeature.State.Tab.settings) {
                SettingsView(store: store.scope(\.settings, action: \.settings))
            }
            #endif

            TabSection(String(localized: "Tags", bundle: #bundle)) {
                ForEach(store.tabBar.topTags, id: \.self) { tag in
                    Tab(tag, systemImage: "tag", value: AppFeature.State.Tab.sectionTags(tag)) {
                        archiveList(in: .sectionTags(tag))
                    }
                }
            }
            .defaultVisibility(.hidden, for: .tabBar)
            .hidden(horizontalSizeClass == .compact)

            TabSection("\(String(localized: "Years", bundle: #bundle))") {
                ForEach(store.tabBar.taggedYears, id: \.self) { year in
                    Tab("\(year, format: .number.grouping(.never))", systemImage: "calendar", value: AppFeature.State.Tab.sectionYears(year)) {
                        archiveList(in: .sectionYears(year))
                    }
                }
            }
            .defaultVisibility(.hidden, for: .tabBar)
            .hidden(horizontalSizeClass == .compact)
        }
        .tabViewStyle(.sidebarAdaptable)
        #if os(macOS)
        // Window-wide on the Mac, so a drop lands on any tab and the import sits in the toolbar.
        .modifier(ScanButtonModifier(showButton: store.showScanButton,
                                     currentTip: store.tutorialShown ? tips.currentTip : nil,
                                     isShowingDocument: store.isShowingDocument))
        #endif
        .task {
            await store.send(.onLongBackgroundTask).finish()
        }
        .apply { content in
            #if os(iOS)
            if #available(iOS 26.0, *) {
                content.tabBarMinimizeBehavior(.onScrollDown)
            } else {
                content
            }
            #else
            content
            #endif
        }
        .modifier(AlertDataModelProvider())
        .crashReportOffer(store: store.scope(\.crashReportOffer, action: \.crashReportOffer))
        .sheet(isPresented: Binding(store.$tutorialShown).flipped) {
            OnboardingView(isPresented: Binding(store.$tutorialShown).flipped)
                #if os(macOS)
                .frame(width: 500, height: 400)
                #endif
        }
        .onChange(of: scenePhase) { old, new in
            store.send(.onScenePhaseChanged(old: old, new: new))
        }
        .onOpenURL { url in
            switch url {
            case DeepLink.tag.url:
                store.send(.onWidgetTagTapped)

            default:
                break
            }
        }
    }

    #if os(iOS)
    private var iOSArchiveTabContent: some View {
        archiveList(in: .search)
            // No tip here yet: its popover and the scan sheet are presented from the same view,
            // and whether the sheet still opens under a visible popover is unchecked on a device.
            .modifier(ScanButtonModifier(showButton: store.showScanButton, currentTip: nil))
    }
    #endif

    /// iPadOS lays out the hidden Tags and Years tabs when the keyboard first appears. A form there
    /// shares the store's focus binding and clears the focus of the tapped text field.
    @ViewBuilder
    private func archiveList(in tab: AppFeature.State.Tab) -> some View {
        if store.archiveListTab == tab {
            NavigationStack {
                ArchiveListView(store: store.scope(\.archiveList, action: \.archiveList))
                    .navigationTitle(Text("Archive", bundle: #bundle))
                    .modifier(ReconcilingIndicator(store: store))
            }
        }
    }

    private var untaggedDocumentList: some View {
        NavigationStack {
            UntaggedDocumentListView(store: store.scope(\.untaggedDocumentList, action: \.untaggedDocumentList))
                .navigationTitle(Text("Inbox", bundle: #bundle))
                .modifier(ReconcilingIndicator(store: store))
        }
    }
}

/// Its own modifier so that only this toolbar observes the projection, not the whole `TabView`.
private struct ReconcilingIndicator: ViewModifier {
    let store: StoreOf<AppFeature>

    func body(content: Content) -> some View {
        content.toolbar {
            loadingIndicator
        }
    }

    @ToolbarContentBuilder
    private var loadingIndicator: some ToolbarContent {
        if store.projection.isReconciling {
            #if os(macOS)
            ToolbarItem(placement: .status) {
                ProgressView()
                    .frame(width: 32, height: 32)
                    .controlSize(.small)
            }
            #else
            ToolbarItem(placement: .automatic) {
                ProgressView()
            }
            #endif
        }
    }
}

#Preview {
    AppView(store: Store(initialState: AppFeature.State()) {
        AppFeature()
            ._printChanges()
    })
}
