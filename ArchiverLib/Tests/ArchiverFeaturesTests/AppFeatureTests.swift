import ArchiverDatabase
import ArchiverModels
import ComposableArchitecture
import Dependencies
import DependenciesTestSupport
import DocumentProcessingPipeline
import Foundation
import SQLiteData
import Testing

@testable import ArchiverFeatures

@MainActor
@Suite(.dependencies {
    try $0.bootstrapDatabase()
    // The launch task logs the app state, which reads this count.
    $0.archiveIndexer.pendingTextCount = { 0 }
})
struct AppFeatureTests {
    // MARK: - Tab Selection Tests

    @Test
    func tabSelectionUpdatesSearchTokens() async throws {
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            $0.continuousClock = ImmediateClock()
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        // The rows only reload through the list's own action; a token written into its state
        // from here would show the token over the previous tab's rows.
        await store.send(.binding(.set(\.selectedTab, .sectionTags("invoice"))))
        await store.receive(\.archiveList.searchTokensReplaced)
        #expect(store.state.archiveList.searchTokens == [.tag("invoice")])
        #expect(store.state.archiveList.isSearchPresented)

        await store.send(.binding(.set(\.selectedTab, .sectionYears(2024))))
        await store.receive(\.archiveList.searchTokensReplaced)
        #expect(store.state.archiveList.searchTokens == [.year(2024)])

        await store.send(.binding(.set(\.selectedTab, .search)))
        await store.receive(\.archiveList.searchTokensReplaced)
        #expect(store.state.archiveList.searchTokens.isEmpty)
        #expect(!store.state.archiveList.isSearchPresented)
    }

    @Test
    func onlyOneTabRendersTheArchiveList() {
        var state = AppFeature.State()
        #expect(state.archiveListTab == .search)

        state.selectedTab = .sectionTags("invoice")
        #expect(state.archiveListTab == .sectionTags("invoice"))
        state.selectedTab = .sectionYears(2024)
        #expect(state.archiveListTab == .sectionYears(2024))

        // The search tab keeps the list while another kind of tab is in front.
        state.selectedTab = .inbox
        #expect(state.archiveListTab == .search)
    }

    @Test
    func anOpenDocumentOnlyCountsOnTheTabThatShowsIt() {
        var state = AppFeature.State()
        #expect(!state.isShowingDocument)

        state.archiveList.documentDetails = DocumentDetails.State(document: .mock())
        #expect(state.isShowingDocument)
        state.selectedTab = .sectionTags("invoice")
        #expect(state.isShowingDocument)
        state.selectedTab = .inbox
        #expect(!state.isShowingDocument)

        state.untaggedDocumentList.documentDetails = DocumentDetails.State(document: .mock())
        #expect(state.isShowingDocument)
        state.selectedTab = .statistics
        #expect(!state.isShowingDocument)
    }

    @Test
    func showingDocumentsFromTheSearchIndexSettingsOpensTheSearchWithTheToken() async throws {
        var state = AppFeature.State(archiveList: ArchiveList.State(selectedDocumentId: Shared(value: 42)))
        state.selectedTab = .inbox
        state.archiveList.searchText = "rechnung"
        state.settings.destination = .searchIndex(SearchIndexSettings.State())
        let store = TestStore(initialState: state) {
            AppFeature()
        } withDependencies: {
            $0.continuousClock = ImmediateClock()
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.settings(.destination(.presented(.searchIndex(.delegate(.showDocuments(.withoutText)))))))
        await store.receive(\.archiveList.searchTokensReplaced)

        #expect(store.state.selectedTab == .search)
        #expect(store.state.archiveList.selectedDocumentId == nil)
        #expect(store.state.archiveList.searchText.isEmpty)
        #expect(store.state.archiveList.searchTokens == [.withoutText])
    }

    #if os(iOS)
    @Test
    func returningToSettingsAfterShowingDocumentsClosesTheSearchIndex() async throws {
        var state = AppFeature.State()
        state.selectedTab = .settings
        state.settings.destination = .searchIndex(SearchIndexSettings.State())
        let store = TestStore(initialState: state) {
            AppFeature()
        } withDependencies: {
            $0.continuousClock = ImmediateClock()
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.settings(.destination(.presented(.searchIndex(.delegate(.showDocuments(.indexFailed)))))))
        await store.receive(\.archiveList.searchTokensReplaced)
        // Still pushed while the tab leaves the screen: popping now leaves a blank page behind.
        #expect(store.state.settings.destination != nil)

        await store.send(.binding(.set(\.selectedTab, .settings)))
        #expect(store.state.settings.destination == nil)
        #expect(store.state.settings.navigationStackID == 1)

        await store.send(.settings(.onSearchIndexTapped))
        await store.send(.binding(.set(\.selectedTab, .search)))
        await store.send(.binding(.set(\.selectedTab, .settings)))
        #expect(store.state.settings.destination != nil)
    }
    #endif

    @Test
    func tabSelectionClearsSelectedDocument() async throws {
        let store = TestStore(initialState: AppFeature.State(
            archiveList: ArchiveList.State(selectedDocumentId: Shared(value: 42))
        )) {
            AppFeature()
        } withDependencies: {
            $0.continuousClock = ImmediateClock()
        }

        await store.send(.binding(.set(\.selectedTab, .inbox))) {
            $0.selectedTab = .inbox
            $0.archiveList.$selectedDocumentId.withLock { $0 = nil }
        }
    }

    // MARK: - Projection Tests

    @Test
    func theProjectionFeedsTheTabSuggestionsAndTheWidget() async throws {
        try await Self.seedArchive()
        let widgetUpdates = LockIsolated<[([Int: Int], Int)]>([])
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            $0.widgetStore.updateWidget = { yearCounts, untaggedCount in
                widgetUpdates.withValue { $0.append((yearCounts, untaggedCount)) }
            }
        }
        try await store.state.$projection.load()

        await store.send(.projectionChanged(store.state.projection)) {
            $0.archiveList.searchSuggestedTokens = [.tag("bill"), .tag("work"), .year(2024), .year(2023)]
            $0.tabBar = TabBarContent(untaggedCount: 1, topTags: ["bill", "work"], taggedYears: [2024, 2023])
        }

        #expect(widgetUpdates.value.first?.0 == [2024: 3, 2023: 1])
        #expect(widgetUpdates.value.first?.1 == 1)
    }

    /// Every tab bar rebuild re-selects the active search tab in UIKit; one per reconcile commit
    /// kept the main thread busy until the watchdog killed the app (0x8BADF00D in 4.9.0, build 650).
    @Test
    func aReconcileDoesNotRebuildTheTabBarUntilItSettles() async throws {
        let settled = TabBarContent(untaggedCount: 2, topTags: ["bill"], taggedYears: [2024])
        var state = AppFeature.State()
        state.tabBar = settled
        let store = TestStore(initialState: state) {
            AppFeature()
        } withDependencies: {
            $0.widgetStore.updateWidget = { _, _ in }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        for chunk in 1...3 {
            await store.send(.projectionChanged(AppProjection(isReconciling: true,
                                                              untaggedCount: 2 + chunk,
                                                              yearCounts: [2024: chunk],
                                                              taggedYears: Array((2024 - chunk)...2024).reversed(),
                                                              topTags: ["bill", "tag\(chunk)"])))
            #expect(store.state.tabBar == settled)
        }

        await store.send(.projectionChanged(AppProjection(isReconciling: false,
                                                          untaggedCount: 5,
                                                          yearCounts: [2024: 3],
                                                          taggedYears: [2024, 2023],
                                                          topTags: ["bill", "work"])))
        #expect(store.state.tabBar == TabBarContent(untaggedCount: 5, topTags: ["bill", "work"], taggedYears: [2024, 2023]))
    }

    /// The tab suggestions and the widget at launch depend on the bridge itself delivering, not
    /// on anyone sending `projectionChanged` by hand.
    @Test
    func theLongBackgroundTaskBridgesTheProjectionAndTheInbox() async throws {
        try await Self.seedArchive()
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            $0.documentProcessor.processStagedFiles = { }
            $0.documentProcessor.processUntaggedDocuments = { _ in UntaggedProcessingResult(ocrCount: 0, aiCacheCount: 0) }
            $0.indexScheduler.schedule = { }
            $0.indexScheduler.indexWhileAppIsOpen = { }
            $0.widgetStore.updateWidget = { _, _ in }
            $0.archiveStore.startDownloadOf = { _ in }
            $0.premium.currentStatus = { .active }
            $0.premium.transactionUpdates = { AsyncStream { $0.finish() } }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        let task = await store.send(.onLongBackgroundTask)

        await store.receive(\.projectionChanged)
        #expect(store.state.archiveList.searchSuggestedTokens.contains(.tag("bill")))

        await store.receive(\.inboxChanged)
        await task.cancel()
    }

    /// A fresh scan falls back to its creation-date year - today's - which must not reach the tab bar.
    @Test
    func anUntaggedDocumentDoesNotAppearInTheYearSuggestions() async throws {
        let currentYear = Calendar.current.component(.year, from: Date())
        @Dependency(\.defaultDatabase) var database
        try await database.write { db in
            try db.seed {
                Document(id: -10, rootKey: "test", url: URL(filePath: "/Archive/2020/2020-01-01--filed__bill.pdf"), date: appFeatureDate(2020), specification: "filed", tags: ["bill"], isTagged: true, sizeInBytes: 10, downloadStatus: 1)
                Document(id: -11, rootKey: "test", url: URL(filePath: "/Archive/untagged/scan.pdf"), date: Date(), specification: "scan", tags: [], isTagged: false, sizeInBytes: 10, downloadStatus: 1)
                DocumentTag(documentID: -10, tag: "bill")
            }
        }

        let state = AppFeature.State()
        try await state.$projection.load()

        #expect(state.projection.taggedYears == [2020])
        #expect(!state.projection.taggedYears.contains(currentYear))
        // The widget and the statistics still count it.
        #expect(state.projection.yearCounts == [2020: 1, currentYear: 1])
    }

    // MARK: - Inbox Tests

    @Test
    func theInboxDrivesThePrefetchAndTheUntaggedProcessing() async throws {
        let downloaded = LockIsolated<[URL]>([])
        let processed = LockIsolated<[Document]>([])
        let remote = Document.mock(url: URL(filePath: "/Archive/untagged/remote.pdf"), isTagged: false, downloadStatus: 0)
        let local = Document.mock(url: URL(filePath: "/Archive/untagged/local.pdf"), isTagged: false, downloadStatus: 1)

        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            $0.archiveStore.startDownloadOf = { url in downloaded.withValue { $0.append(url) } }
            $0.documentProcessor.processUntaggedDocuments = { documents in
                processed.withValue { $0 = documents }
                return UntaggedProcessingResult(ocrCount: 0, aiCacheCount: 0)
            }
        }

        await store.send(.inboxChanged([remote, local]))
        await store.finish()

        #expect(downloaded.value == [remote.url])
        #expect(processed.value.map(\.id) == [remote.id, local.id])
    }

    // MARK: - Scene Phase Tests

    @Test
    func scenePhaseActiveReloadsDocuments() async throws {
        let premium = Self.deferredPremiumStatus()
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            $0.documentProcessor.processStagedFiles = { }
            $0.archiveStore.reloadDocuments = { }
            $0.premium.currentStatus = premium.currentStatus
        }

        await store.send(.onScenePhaseChanged(old: .background, new: .active))
        premium.release.yield(.active)

        await store.receive(\.premiumStatusChanged, .active) {
            $0.$premiumStatus.withLock { $0 = .active }
        }
    }

    // Not gated on `isDocumentLoading`: a subscription can lapse in the background, and this
    // is the only place that notices it once the scene becomes active again.
    @Test
    func scenePhaseDoesNotReloadWhileReconciling() async throws {
        @Dependency(\.defaultDatabase) var database
        try await database.write { db in
            try IndexerState.find(IndexerState.singletonID).update { $0.isReconciling = true }.execute(db)
        }

        let state = AppFeature.State()
        try await state.$projection.load()
        let premium = Self.deferredPremiumStatus()
        let store = TestStore(initialState: state) {
            AppFeature()
        } withDependencies: {
            $0.premium.currentStatus = premium.currentStatus
        }

        await store.send(.onScenePhaseChanged(old: .background, new: .active))
        premium.release.yield(.inactive)

        await store.receive(\.premiumStatusChanged, .inactive) {
            $0.$premiumStatus.withLock { $0 = .inactive }
        }
    }

    /// iOS grants a backgrounded app far less memory, and the loops' PDF parsing next to a background
    /// task's own pass is what ended the app there. macOS has no background tasks; its loops keep going.
    @Test(.timeLimit(.minutes(1)))
    func theInAppLoopsStopInTheBackgroundAndRestartWhenActive() async throws {
        let (loopEvents, loopEventsContinuation) = AsyncStream<String>.makeStream()
        var events = loopEvents.makeAsyncIterator()
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            $0.documentProcessor.processStagedFiles = { }
            $0.documentProcessor.processUntaggedDocuments = { _ in UntaggedProcessingResult(ocrCount: 0, aiCacheCount: 0) }
            $0.indexScheduler.schedule = { }
            $0.indexScheduler.indexWhileAppIsOpen = {
                loopEventsContinuation.yield("started")
                try? await Task.sleep(for: .seconds(3600))
                loopEventsContinuation.yield("stopped")
            }
            $0.widgetStore.updateWidget = { _, _ in }
            $0.archiveStore.reloadDocuments = { }
            $0.premium.currentStatus = { .active }
            $0.premium.transactionUpdates = { AsyncStream { $0.finish() } }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        let task = await store.send(.onLongBackgroundTask)
        #expect(await events.next() == "started")

        await store.send(.onScenePhaseChanged(old: .active, new: .background))
        #if os(iOS)
        #expect(await events.next() == "stopped")

        await store.send(.onScenePhaseChanged(old: .background, new: .active))
        #expect(await events.next() == "started")

        await store.send(.onScenePhaseChanged(old: .active, new: .background))
        #expect(await events.next() == "stopped")
        await task.cancel()
        #else
        await store.send(.onScenePhaseChanged(old: .background, new: .active))

        // The first event after the launch: the loop outlived the background.
        await task.cancel()
        #expect(await events.next() == "stopped")
        #endif
    }

    // MARK: - Premium Status Tests

    @Test
    func theLongBackgroundTaskPublishesThePremiumStatus() async throws {
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            $0.documentProcessor.processStagedFiles = { }
            $0.documentProcessor.processUntaggedDocuments = { _ in UntaggedProcessingResult(ocrCount: 0, aiCacheCount: 0) }
            $0.indexScheduler.schedule = { }
            $0.indexScheduler.indexWhileAppIsOpen = { }
            $0.widgetStore.updateWidget = { _, _ in }
            $0.premium.currentStatus = { .active }
            $0.premium.transactionUpdates = { AsyncStream { $0.finish() } }
        }
        store.exhaustivity = .off

        let task = await store.send(.onLongBackgroundTask)

        await store.receive(\.premiumStatusChanged, .active) {
            $0.$premiumStatus.withLock { $0 = .active }
        }
        await task.cancel()
    }

    @Test
    func aTransactionUpdateReEvaluatesThePremiumStatus() async throws {
        let statuses = LockIsolated<[PremiumStatus]>([.inactive, .active])
        // The continuation is driven by the test rather than yielded up front, so the second
        // value is only produced after the assertion below has consumed the first one.
        let (updates, updatesContinuation) = AsyncStream<Void>.makeStream()
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            $0.documentProcessor.processStagedFiles = { }
            $0.documentProcessor.processUntaggedDocuments = { _ in UntaggedProcessingResult(ocrCount: 0, aiCacheCount: 0) }
            $0.indexScheduler.schedule = { }
            $0.indexScheduler.indexWhileAppIsOpen = { }
            $0.widgetStore.updateWidget = { _, _ in }
            $0.premium.currentStatus = { statuses.withValue { $0.removeFirst() } }
            $0.premium.transactionUpdates = { updates }
        }
        store.exhaustivity = .off

        let task = await store.send(.onLongBackgroundTask)

        await store.receive(\.premiumStatusChanged, .inactive) {
            $0.$premiumStatus.withLock { $0 = .inactive }
        }

        updatesContinuation.yield()
        updatesContinuation.finish()

        await store.receive(\.premiumStatusChanged, .active) {
            $0.$premiumStatus.withLock { $0 = .active }
        }
        await task.cancel()
    }

    /// A same-device purchase completes through `Product.PurchaseResult`, not `Transaction.updates`
    /// - `PaywallView`'s purchase handling is the only place that notices it.
    @Test
    func aSameDeviceIAPPurchaseReEvaluatesThePremiumStatus() async throws {
        let premium = Self.deferredPremiumStatus()
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            $0.premium.currentStatus = premium.currentStatus
        }

        await store.send(.untaggedDocumentList(.delegate(.onIapPurchaseCompleted)))
        premium.release.yield(.active)

        await store.receive(\.premiumStatusChanged, .active) {
            $0.$premiumStatus.withLock { $0 = .active }
        }
    }

    /// A premium status the test hands out once `send` has returned. A stub that answers at once
    /// lets the effect finish inside `send`, which then reports the shared status change as its own.
    private static func deferredPremiumStatus() -> (currentStatus: @Sendable () async -> PremiumStatus,
                                                    release: AsyncStream<PremiumStatus>.Continuation) {
        let (statuses, release) = AsyncStream<PremiumStatus>.makeStream()
        return ({ await statuses.first { _ in true } ?? .inactive }, release)
    }

    // MARK: - Widget Tests

    @Test
    func widgetTagTappedSwitchesToInbox() async throws {
        let store = TestStore(initialState: AppFeature.State(selectedTab: .search)) {
            AppFeature()
        }

        await store.send(.onWidgetTagTapped) {
            $0.selectedTab = .inbox
        }
    }

    // MARK: - Delete Document Tests

    @Test
    func deletingAnInboxDocumentSelectsTheNextOne() async throws {
        try await Self.seedInbox()
        var state = AppFeature.State()
        state.selectedTab = .inbox
        try await state.untaggedDocumentList.$documents.load()
        let current = try #require(state.untaggedDocumentList.documents.first { $0.id == -21 })
        let next = try #require(state.untaggedDocumentList.documents.first { $0.id == -22 })
        state.untaggedDocumentList.documentDetails = .init(document: current)
        state.untaggedDocumentList.$selectedDocumentId.withLock { $0 = current.id }

        let deleted = LockIsolated<[URL]>([])
        let store = TestStore(initialState: state) {
            AppFeature()
        } withDependencies: {
            $0.archiveStore.deleteDocumentAt = { url in deleted.withValue { $0.append(url) } }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.untaggedDocumentList(.documentDetails(.presented(.delegate(.deleteDocument(current))))))
        await store.finish()

        #expect(store.state.untaggedDocumentList.documentDetails?.document.id == next.id)
        #expect(store.state.untaggedDocumentList.selectedDocumentId == next.id)
        #expect(deleted.value == [current.url])
    }

    @Test
    func deletingTheLastInboxDocumentClosesTheDetails() async throws {
        try await Self.seedInbox()
        var state = AppFeature.State()
        try await state.untaggedDocumentList.$documents.load()
        let onlyRemaining = try #require(state.untaggedDocumentList.documents.first { $0.id == -21 })
        @Dependency(\.defaultDatabase) var database
        try await database.write { db in
            try Document.find(-22).delete().execute(db)
        }
        try await state.untaggedDocumentList.$documents.load()
        state.untaggedDocumentList.documentDetails = .init(document: onlyRemaining)

        let store = TestStore(initialState: state) {
            AppFeature()
        } withDependencies: {
            $0.archiveStore.deleteDocumentAt = { _ in }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.untaggedDocumentList(.documentDetails(.presented(.delegate(.deleteDocument(onlyRemaining))))))
        await store.finish()

        #expect(store.state.untaggedDocumentList.documentDetails == nil)
    }

    /// The "without text" search lists inbox documents too - deleting one there must move the
    /// search's details on, not the inbox's.
    @Test
    func deletingAnInboxDocumentFromTheSearchSelectsTheNextSearchResult() async throws {
        try await Self.seedInbox()
        @Dependency(\.defaultDatabase) var database
        try await database.write { db in
            try db.seed {
                DocumentIndexState(documentID: -21, sourceSize: 1, sourceModificationDate: nil, indexedAt: Date(timeIntervalSince1970: 0), outcome: .noText, characterCount: 0, extractorVersion: DocumentIndexState.currentExtractorVersion)
                DocumentIndexState(documentID: -22, sourceSize: 1, sourceModificationDate: nil, indexedAt: Date(timeIntervalSince1970: 0), outcome: .noText, characterCount: 0, extractorVersion: DocumentIndexState.currentExtractorVersion)
            }
        }
        var state = AppFeature.State()
        try await state.archiveList.$rows.load(.distinctFetch(FetchAllRequest(Document.list(tokens: [.withoutText]))))
        let rows = try await Self.documents(of: state.archiveList.rows)
        try #require(rows.count == 2)
        state.archiveList.documentDetails = .init(document: rows[0])

        let store = TestStore(initialState: state) {
            AppFeature()
        } withDependencies: {
            $0.archiveStore.deleteDocumentAt = { _ in }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.archiveList(.documentDetails(.presented(.delegate(.deleteDocument(rows[0]))))))
        await store.finish()

        #expect(store.state.archiveList.documentDetails?.document.id == rows[1].id)
        #expect(store.state.archiveList.selectedDocumentId == rows[1].id)
        #expect(store.state.untaggedDocumentList.documentDetails == nil)
    }

    @Test
    func deletingASearchResultSelectsTheOneBelowItOrAboveItWhenItWasTheLast() async throws {
        try await Self.seedArchive()
        var state = AppFeature.State()
        try await state.archiveList.$rows.load(.distinctFetch(FetchAllRequest(Document.list(tokens: []))))
        let rows = try await Self.documents(of: state.archiveList.rows)
        try #require(rows.count == 3)
        state.archiveList.documentDetails = .init(document: rows[1])

        let store = TestStore(initialState: state) {
            AppFeature()
        } withDependencies: {
            $0.archiveStore.deleteDocumentAt = { _ in }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.archiveList(.documentDetails(.presented(.delegate(.deleteDocument(rows[1]))))))
        #expect(store.state.archiveList.documentDetails?.document.id == rows[2].id)

        await store.send(.archiveList(.documentDetails(.presented(.delegate(.deleteDocument(rows[2]))))))
        #expect(store.state.archiveList.documentDetails?.document.id == rows[1].id)
        await store.finish()
    }

    // MARK: - Helpers

    private static func documents(of rows: [ArchiveSearchRow]) async throws -> [Document] {
        @Dependency(\.defaultDatabase) var database
        return try await database.read { db in
            try rows.compactMap { try Document.find($0.id).fetchOne(db) }
        }
    }

    private static func seedArchive() async throws {
        @Dependency(\.defaultDatabase) var database
        try await database.write { db in
            try db.seed {
                Document(id: -1, rootKey: "test", url: URL(filePath: "/Archive/2024/2024-01-01--a__bill_work.pdf"), date: appFeatureDate(2024), specification: "a", tags: ["bill", "work"], isTagged: true, sizeInBytes: 10, downloadStatus: 1)
                Document(id: -2, rootKey: "test", url: URL(filePath: "/Archive/2024/2024-02-01--b__bill.pdf"), date: appFeatureDate(2024), specification: "b", tags: ["bill"], isTagged: true, sizeInBytes: 10, downloadStatus: 1)
                Document(id: -3, rootKey: "test", url: URL(filePath: "/Archive/2023/2023-01-01--c__work.pdf"), date: appFeatureDate(2023), specification: "c", tags: ["work"], isTagged: true, sizeInBytes: 10, downloadStatus: 1)
                Document(id: -4, rootKey: "test", url: URL(filePath: "/Archive/untagged/scan.pdf"), date: appFeatureDate(2024), specification: "scan", tags: [], isTagged: false, sizeInBytes: 10, downloadStatus: 1)
                DocumentTag(documentID: -1, tag: "bill")
                DocumentTag(documentID: -1, tag: "work")
                DocumentTag(documentID: -2, tag: "bill")
                DocumentTag(documentID: -3, tag: "work")
            }
        }
    }

    private static func seedInbox() async throws {
        @Dependency(\.defaultDatabase) var database
        try await database.write { db in
            try db.seed {
                Document(id: -21, rootKey: "test", url: URL(filePath: "/Archive/untagged/scan1.pdf"), date: appFeatureDate(2024), specification: "scan1", tags: [], isTagged: false, sizeInBytes: 10, downloadStatus: 1)
                Document(id: -22, rootKey: "test", url: URL(filePath: "/Archive/untagged/scan2.pdf"), date: appFeatureDate(2023), specification: "scan2", tags: [], isTagged: false, sizeInBytes: 10, downloadStatus: 1)
            }
        }
    }
}

private func appFeatureDate(_ year: Int) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar.date(from: DateComponents(year: year, month: 6, day: 1)) ?? .distantPast
}
