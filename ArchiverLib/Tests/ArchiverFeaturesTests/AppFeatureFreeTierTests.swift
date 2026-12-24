import ArchiverDatabase
import ArchiverModels
import ComposableArchitecture
import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import Testing

@testable import ArchiverFeatures

/// Two Inbox documents, the newer one first like the list shows them, and one that is already filed.
private let newerScan = Document(id: -41, rootKey: "test", url: URL(filePath: "/Archive/untagged/scan1.pdf"), date: Date(timeIntervalSince1970: 200), specification: "scan1", tags: [], isTagged: false, sizeInBytes: 10, downloadStatus: 1)
private let olderScan = Document(id: -42, rootKey: "test", url: URL(filePath: "/Archive/untagged/scan2.pdf"), date: Date(timeIntervalSince1970: 100), specification: "scan2", tags: [], isTagged: false, sizeInBytes: 10, downloadStatus: 1)
private let filedDocument = Document(id: -43, rootKey: "test", url: URL(filePath: "/Archive/2024/2024-01-01--filed__tag.pdf"), date: Date(timeIntervalSince1970: 300), specification: "filed", tags: ["tag"], isTagged: true, sizeInBytes: 10, downloadStatus: 1)

/// Neither a `DocumentSafetyError` nor a `LocalizedError`, so a failed save posts no alert here.
private struct SaveFailure: Error {}

@MainActor
@Suite(.dependencies {
    try $0.bootstrapDatabase()
    try $0.defaultDatabase.write { db in
        try db.seed {
            newerScan
            olderScan
            filedDocument
        }
    }
})
struct AppFeatureFreeTierTests {
    // MARK: - Counting

    @Test(arguments: [0, FreeTier.documentLimit - 2])
    func filingAnInboxDocumentWithoutPremiumUsesAFreeDocument(filed: Int) async throws {
        let state = try await Self.stateWithOpenInboxDocument(premiumStatus: .inactive, filed: filed)
        let saved = LockIsolated<[Int]>([])
        let store = Self.savingStore(state, saved: saved)

        await store.send(Self.saveFromInbox(newerScan))
        await store.finish()

        #expect(store.state.freeDocumentsFiled == filed + 1)
        #expect(saved.value == [newerScan.id])
        // Free documents remain, so the Inbox moves on to the next document.
        #expect(store.state.untaggedDocumentList.documentDetails?.document.id == olderScan.id)
        #expect(store.state.untaggedDocumentList.selectedDocumentId == olderScan.id)
    }

    /// The index-status searches list Inbox documents too, so the archive list can file one.
    @Test
    func filingAnInboxDocumentThroughTheArchiveListUsesAFreeDocumentToo() async throws {
        var state = try await Self.stateWithOpenInboxDocument(premiumStatus: .inactive, filed: 0)
        state.selectedTab = .search
        state.archiveList.documentDetails = .init(document: olderScan)
        let saved = LockIsolated<[Int]>([])
        let store = Self.savingStore(state, saved: saved)

        await store.send(Self.saveFromArchiveList(olderScan))
        await store.finish()

        #expect(store.state.freeDocumentsFiled == 1)
        #expect(saved.value == [olderScan.id])
        // Free documents remain, so the document open in the Inbox stays as it is.
        #expect(store.state.untaggedDocumentList.documentDetails?.document.id == newerScan.id)
    }

    /// The count depends on `isTagged` of the document the form hands over, so the form itself files here.
    @Test
    func savingInTheInboxFormUsesAFreeDocument() async throws {
        var state = try await Self.stateWithOpenInboxDocument(premiumStatus: .inactive, filed: 0)
        state.untaggedDocumentList.documentDetails?.documentInformationForm.document.tags = ["tag"]
        let saved = LockIsolated<[Int]>([])
        let store = Self.savingStore(state, saved: saved)

        await store.send(.untaggedDocumentList(.documentDetails(.presented(.showDocumentInformationForm(.onSaveButtonTapped)))))
        await store.receive(\.untaggedDocumentList.documentDetails.presented.showDocumentInformationForm.delegate)
        await store.finish()

        #expect(store.state.freeDocumentsFiled == 1)
        #expect(saved.value == [newerScan.id])
    }

    @Test(arguments: [PremiumStatus.loading, .active])
    func aUserWhoseStatusIsNotInactiveIsNeitherCountedNorBlocked(premiumStatus: PremiumStatus) async throws {
        let state = try await Self.stateWithOpenInboxDocument(premiumStatus: premiumStatus, filed: FreeTier.documentLimit)
        let saved = LockIsolated<[Int]>([])
        let store = Self.savingStore(state, saved: saved)

        await store.send(Self.saveFromInbox(newerScan))
        await store.finish()

        #expect(store.state.freeDocumentsFiled == FreeTier.documentLimit)
        #expect(saved.value == [newerScan.id])
        #expect(store.state.untaggedDocumentList.documentDetails?.document.id == olderScan.id)
    }

    @Test
    func editingAnArchivedDocumentIsNeitherCountedNorBlocked() async throws {
        var state = Self.state(premiumStatus: .inactive, filed: FreeTier.documentLimit)
        state.archiveList.documentDetails = .init(document: filedDocument)
        let saved = LockIsolated<[Int]>([])
        let store = Self.savingStore(state, saved: saved)

        await store.send(Self.saveFromArchiveList(filedDocument))
        await store.finish()

        #expect(saved.value == [filedDocument.id])
        #expect(store.state.freeDocumentsFiled == FreeTier.documentLimit)
        #expect(store.state.selectedTab == .search)
    }

    // MARK: - The Limit

    @Test
    func theLastFreeDocumentClosesTheInboxDocumentInsteadOfSelectingTheNext() async throws {
        let state = try await Self.stateWithOpenInboxDocument(premiumStatus: .inactive, filed: FreeTier.documentLimit - 1)
        let saved = LockIsolated<[Int]>([])
        let store = Self.savingStore(state, saved: saved)

        await store.send(Self.saveFromInbox(newerScan))
        await store.finish()

        #expect(store.state.freeDocumentsFiled == FreeTier.documentLimit)
        #expect(saved.value == [newerScan.id])
        // The paywall takes over the Inbox, and a selected next document would cover it.
        #expect(store.state.untaggedDocumentList.isPaywallShown)
        #expect(store.state.untaggedDocumentList.documentDetails == nil)
        #expect(store.state.untaggedDocumentList.selectedDocumentId == nil)
    }

    /// The Inbox keeps its open document while another tab is in front, where it would cover the paywall.
    @Test
    func theLastFreeDocumentFiledThroughTheArchiveListClosesTheInboxDocument() async throws {
        var state = try await Self.stateWithOpenInboxDocument(premiumStatus: .inactive, filed: FreeTier.documentLimit - 1)
        state.selectedTab = .search
        state.archiveList.documentDetails = .init(document: olderScan)
        let saved = LockIsolated<[Int]>([])
        let store = Self.savingStore(state, saved: saved)

        await store.send(Self.saveFromArchiveList(olderScan))
        await store.finish()

        #expect(store.state.freeDocumentsFiled == FreeTier.documentLimit)
        #expect(saved.value == [olderScan.id])
        #expect(store.state.untaggedDocumentList.documentDetails == nil)
        #expect(store.state.selectedTab == .search)
    }

    @Test
    func aSaveWithoutAFreeDocumentLeftIsBlocked() async throws {
        var state = try await Self.stateWithOpenInboxDocument(premiumStatus: .inactive, filed: FreeTier.documentLimit)
        state.selectedTab = .search
        state.archiveList.documentDetails = .init(document: olderScan)
        let saved = LockIsolated<[Int]>([])
        let store = Self.savingStore(state, saved: saved)

        await store.send(Self.saveFromArchiveList(olderScan))
        await store.finish()

        #expect(saved.value.isEmpty)
        #expect(store.state.freeDocumentsFiled == FreeTier.documentLimit)
        // Still open with its input, so the save can be repeated with premium.
        #expect(store.state.archiveList.documentDetails?.document.id == olderScan.id)
        #expect(store.state.untaggedDocumentList.documentDetails == nil)
        #expect(store.state.untaggedDocumentList.selectedDocumentId == nil)
        // The Inbox is where the paywall shows.
        #expect(store.state.selectedTab == .inbox)
    }

    /// The selection is one value for both lists, so closing the Inbox would deselect the archive list's row.
    @Test
    func aBlockedSaveFromTheArchiveListKeepsItsSelection() async throws {
        var state = Self.state(premiumStatus: .inactive, filed: FreeTier.documentLimit)
        state.selectedTab = .search
        state.archiveList.documentDetails = .init(document: olderScan)
        state.archiveList.$selectedDocumentId.withLock { $0 = olderScan.id }
        let saved = LockIsolated<[Int]>([])
        let store = Self.savingStore(state, saved: saved)

        await store.send(Self.saveFromArchiveList(olderScan))
        await store.finish()

        #expect(saved.value.isEmpty)
        #expect(store.state.freeDocumentsFiled == FreeTier.documentLimit)
        #expect(store.state.archiveList.documentDetails?.document.id == olderScan.id)
        #expect(store.state.archiveList.selectedDocumentId == olderScan.id)
        #expect(store.state.selectedTab == .inbox)
    }

    // MARK: - Failed Saves

    @Test
    func aFailedSaveGivesTheFreeDocumentBack() async throws {
        let state = try await Self.stateWithOpenInboxDocument(premiumStatus: .inactive, filed: 1)
        // The save fails only once the test lets it, so the count can be read while it is still running.
        let (gate, release) = AsyncStream<Void>.makeStream()
        let store = TestStore(initialState: state) {
            AppFeature()
        } withDependencies: {
            $0.archiveStore.saveDocument = { _, _ in
                _ = await gate.first { _ in true }
                throw SaveFailure()
            }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(Self.saveFromInbox(newerScan))
        // Counted by the reducer, before the save has finished.
        #expect(store.state.freeDocumentsFiled == 2)

        release.yield()
        await store.receive(\.freeDocumentSaveFailed)
        #expect(store.state.freeDocumentsFiled == 1)
        await store.finish()
    }

    /// Otherwise failing edits of archived documents would hand out free documents.
    @Test
    func aFailedSaveThatUsedNoFreeDocumentGivesNothingBack() async throws {
        var state = Self.state(premiumStatus: .inactive, filed: 2)
        state.archiveList.documentDetails = .init(document: filedDocument)
        let attempts = LockIsolated<[Int]>([])
        let store = TestStore(initialState: state) {
            AppFeature()
        } withDependencies: {
            $0.archiveStore.saveDocument = { document, _ in
                attempts.withValue { $0.append(document.id) }
                throw SaveFailure()
            }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(Self.saveFromArchiveList(filedDocument))
        await store.finish()

        #expect(attempts.value == [filedDocument.id])
        #expect(store.state.freeDocumentsFiled == 2)
    }

    @Test
    func theRefundNeverGoesBelowZero() async throws {
        let state = Self.state(premiumStatus: .inactive, filed: 1)
        let store = TestStore(initialState: state) {
            AppFeature()
        }

        await store.send(.freeDocumentSaveFailed) {
            $0.$freeDocumentsFiled.withLock { $0 = 0 }
        }
        await store.send(.freeDocumentSaveFailed)
        #expect(store.state.freeDocumentsFiled == 0)
    }

    // MARK: - Paywall Request

    @Test
    func activatePremiumInTheSettingsRequestsThePaywall() async throws {
        var state = try await Self.stateWithOpenInboxDocument(premiumStatus: .inactive, filed: 0)
        state.selectedTab = .search
        let store = TestStore(initialState: state) {
            AppFeature()
        }

        await store.send(.settings(.premiumSection(.delegate(.switchToInboxTab)))) {
            $0.selectedTab = .inbox
            $0.untaggedDocumentList.isPaywallRequested = true
            // An open document would cover the paywall.
            $0.untaggedDocumentList.documentDetails = nil
            $0.untaggedDocumentList.$selectedDocumentId.withLock { $0 = nil }
        }
        #expect(store.state.untaggedDocumentList.isPaywallShown)
    }

    @Test
    func cancellingARequestedPaywallReturnsToTheInbox() async throws {
        var state = Self.state(premiumStatus: .inactive, filed: FreeTier.documentLimit - 1)
        state.selectedTab = .inbox
        state.untaggedDocumentList.isPaywallRequested = true
        let store = TestStore(initialState: state) {
            AppFeature()
        }

        await store.send(.untaggedDocumentList(.delegate(.onCancelIapButtonTapped))) {
            $0.untaggedDocumentList.isPaywallRequested = false
        }
        #expect(store.state.selectedTab == .inbox)
        #expect(!store.state.untaggedDocumentList.isPaywallShown)
    }

    @Test
    func cancellingThePaywallAtTheLimitLeavesTheInbox() async throws {
        var state = Self.state(premiumStatus: .inactive, filed: FreeTier.documentLimit)
        state.selectedTab = .inbox
        state.untaggedDocumentList.isPaywallRequested = true
        let store = TestStore(initialState: state) {
            AppFeature()
        }

        await store.send(.untaggedDocumentList(.delegate(.onCancelIapButtonTapped))) {
            $0.untaggedDocumentList.isPaywallRequested = false
            // Without a free document the Inbox has nothing but the paywall to show.
            $0.selectedTab = .search
        }
    }

    /// Otherwise the paywall is still there on return, and the Inbox looks locked with free documents left.
    @Test
    func leavingTheInboxEndsThePaywallRequest() async throws {
        var state = Self.state(premiumStatus: .inactive, filed: 0)
        state.selectedTab = .inbox
        state.untaggedDocumentList.isPaywallRequested = true
        let store = TestStore(initialState: state) {
            AppFeature()
        }

        await store.send(.binding(.set(\.selectedTab, .statistics))) {
            $0.selectedTab = .statistics
            $0.untaggedDocumentList.isPaywallRequested = false
        }
    }

    /// The Settings select the Inbox through the reducer; a tab view writing that tab back must not undo the request.
    @Test
    func selectingTheInboxKeepsThePaywallRequest() async throws {
        var state = Self.state(premiumStatus: .inactive, filed: 0)
        state.selectedTab = .inbox
        state.untaggedDocumentList.isPaywallRequested = true
        let store = TestStore(initialState: state) {
            AppFeature()
        }

        await store.send(.binding(.set(\.selectedTab, .inbox)))
        #expect(store.state.untaggedDocumentList.isPaywallShown)
    }

    @Test(arguments: [PremiumStatus.active, .loading])
    func aStatusOtherThanInactiveEndsThePaywallRequest(premiumStatus: PremiumStatus) async throws {
        var state = Self.state(premiumStatus: .inactive, filed: 0)
        state.untaggedDocumentList.isPaywallRequested = true
        let store = TestStore(initialState: state) {
            AppFeature()
        }

        await store.send(.premiumStatusChanged(premiumStatus)) {
            $0.$premiumStatus.withLock { $0 = premiumStatus }
            $0.untaggedDocumentList.isPaywallRequested = false
        }
    }

    /// Every scene activation sends the status again - also the one after the purchase sheet closes.
    @Test
    func anUnchangedInactiveStatusKeepsThePaywallRequest() async throws {
        var state = Self.state(premiumStatus: .inactive, filed: 0)
        state.untaggedDocumentList.isPaywallRequested = true
        let store = TestStore(initialState: state) {
            AppFeature()
        }

        await store.send(.premiumStatusChanged(.inactive))
        #expect(store.state.untaggedDocumentList.isPaywallShown)
    }

    // MARK: - Premium Status

    @Test
    func aStatusThatTurnsInactiveAtTheLimitClosesTheInboxDocument() async throws {
        let state = try await Self.stateWithOpenInboxDocument(premiumStatus: .loading, filed: FreeTier.documentLimit)
        let store = TestStore(initialState: state) {
            AppFeature()
        }

        await store.send(.premiumStatusChanged(.inactive)) {
            $0.$premiumStatus.withLock { $0 = .inactive }
            $0.untaggedDocumentList.documentDetails = nil
            $0.untaggedDocumentList.$selectedDocumentId.withLock { $0 = nil }
        }
        #expect(store.state.untaggedDocumentList.isPaywallShown)
    }

    @Test
    func aStatusThatTurnsInactiveBelowTheLimitKeepsTheInboxDocumentOpen() async throws {
        let state = try await Self.stateWithOpenInboxDocument(premiumStatus: .loading, filed: FreeTier.documentLimit - 1)
        let store = TestStore(initialState: state) {
            AppFeature()
        }

        await store.send(.premiumStatusChanged(.inactive)) {
            $0.$premiumStatus.withLock { $0 = .inactive }
        }
        #expect(store.state.untaggedDocumentList.documentDetails?.document.id == newerScan.id)
    }

    /// A customer who used the free documents before buying keeps a counter at the limit.
    @Test
    func aStatusThatTurnsActiveAtTheLimitKeepsTheInboxDocumentOpen() async throws {
        let state = try await Self.stateWithOpenInboxDocument(premiumStatus: .loading, filed: FreeTier.documentLimit)
        let store = TestStore(initialState: state) {
            AppFeature()
        }

        await store.send(.premiumStatusChanged(.active)) {
            $0.$premiumStatus.withLock { $0 = .active }
        }
        #expect(store.state.untaggedDocumentList.documentDetails?.document.id == newerScan.id)
    }

    /// The selection is one value for both lists, and the status arrives on every scene activation.
    @Test
    func aStatusAtTheLimitLeavesTheArchiveListsSelectionAlone() async throws {
        var state = Self.state(premiumStatus: .inactive, filed: FreeTier.documentLimit)
        state.archiveList.documentDetails = .init(document: filedDocument)
        state.archiveList.$selectedDocumentId.withLock { $0 = filedDocument.id }
        let store = TestStore(initialState: state) {
            AppFeature()
        }

        await store.send(.premiumStatusChanged(.inactive))
        #expect(store.state.archiveList.selectedDocumentId == filedDocument.id)
    }

    // MARK: - Screenshots

    #if DEBUG
    @Test
    func theTrialScreenshotShowsThePaywall() {
        let state = ScreenshotCase.trial.initialState

        #expect(state.selectedTab == .inbox)
        #expect(state.untaggedDocumentList.isPaywallShown)
    }
    #endif

    // MARK: - Helpers

    /// A user of the given status who has filed `filed` Inbox documents on this device.
    private static func state(premiumStatus: PremiumStatus, filed: Int) -> AppFeature.State {
        let state = AppFeature.State()
        state.$premiumStatus.withLock { $0 = premiumStatus }
        state.$freeDocumentsFiled.withLock { $0 = filed }
        return state
    }

    /// The same user in the Inbox, with the newer scan open.
    private static func stateWithOpenInboxDocument(premiumStatus: PremiumStatus, filed: Int) async throws -> AppFeature.State {
        var state = Self.state(premiumStatus: premiumStatus, filed: filed)
        state.selectedTab = .inbox
        try await state.untaggedDocumentList.$documents.load()
        state.untaggedDocumentList.documentDetails = .init(document: newerScan)
        state.untaggedDocumentList.$selectedDocumentId.withLock { $0 = newerScan.id }
        return state
    }

    /// A non-exhaustive store whose archive records the ids it is asked to save.
    private static func savingStore(_ state: AppFeature.State, saved: LockIsolated<[Int]>) -> TestStoreOf<AppFeature> {
        let store = TestStore(initialState: state) {
            AppFeature()
        } withDependencies: {
            $0.archiveStore.saveDocument = { document, _ in saved.withValue { $0.append(document.id) } }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)
        return store
    }

    private static func saveFromInbox(_ document: Document) -> AppFeature.Action {
        .untaggedDocumentList(.documentDetails(.presented(.showDocumentInformationForm(.delegate(.saveDocument(document, shouldUpdatePdfMetadata: false))))))
    }

    private static func saveFromArchiveList(_ document: Document) -> AppFeature.Action {
        .archiveList(.documentDetails(.presented(.showDocumentInformationForm(.delegate(.saveDocument(document, shouldUpdatePdfMetadata: false))))))
    }
}
