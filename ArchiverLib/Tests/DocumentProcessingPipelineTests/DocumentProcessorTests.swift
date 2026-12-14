//
//  DocumentProcessorTests.swift
//  ArchiverLib
//

import ArchiverModels
import ContentExtractorStore
import Foundation
import PDFKit
import Testing

@testable import DocumentProcessingPipeline

struct DocumentProcessorTests {

    private let stagingFolder: URL
    private let destinationFolder: URL
    private let config: ProcessingConfig

    init() throws {
        let tempFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        stagingFolder = tempFolder.appendingPathComponent("staging")
        destinationFolder = tempFolder.appendingPathComponent("untagged")
        try FileManager.default.createDirectory(at: stagingFolder, withIntermediateDirectories: true, attributes: nil)
        config = ProcessingConfig(destinationFolder: destinationFolder,
                                  pdfQuality: .lossless,
                                  processedMarker: "PDF Archiver")
    }

    private func destinationContents() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: destinationFolder, includingPropertiesForKeys: nil)
    }

    private func stagingContents() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: stagingFolder, includingPropertiesForKeys: nil)
    }

    // MARK: - Staging without a destination

    @Test
    func aPdfAndAScanAreKeptInStagingWithoutProcessing() async throws {
        let processor = DocumentProcessor(stagingFolder: stagingFolder)
        let pdfData = try Data(contentsOf: Bundle.billPDFUrl)

        await processor.stagePdf(pdfData, filename: "kept.pdf")
        let staged = try stagingContents()
        #expect(staged.count == 1)
        #expect(try Data(contentsOf: try #require(staged.first)) == pdfData)

        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let page = try #require(context.makeImage())
        await processor.stageScan([page], pdfQuality: .lossless)

        #expect(try stagingContents().count == 2)
        #expect(!FileManager.default.fileExists(atPath: destinationFolder.path))
    }

    // MARK: - PDF import

    @Test
    func importPdfMovesFileToDestinationWithPlaceholderName() async throws {
        let processor = DocumentProcessor(stagingFolder: stagingFolder)
        let pdfData = try Data(contentsOf: Bundle.billPDFUrl)
        let originalText = try #require(PDFDocument(data: pdfData)?.string)

        await processor.importPdf(pdfData, filename: "document1.pdf", config: config)
        await processor.waitForQueue()

        let created = try #require(try destinationContents().first)
        // "document1.pdf" does not follow the naming scheme, so a placeholder name is generated.
        #expect(created.lastPathComponent.contains(Document.descriptionPlaceholder.lowercased()))
        #expect(created.lastPathComponent.contains(Document.tagPlaceholder.lowercased()))

        // The file is moved as-is: content stays byte-identical.
        #expect(try Data(contentsOf: created) == pdfData)
        #expect(PDFDocument(url: created)?.string == originalText)

        // Delete-after-success: the staged copy is gone.
        #expect(try stagingContents().isEmpty)
    }

    @Test
    func importPdfKeepsParseableFilename() async throws {
        let processor = DocumentProcessor(stagingFolder: stagingFolder)
        let pdfData = try Data(contentsOf: Bundle.billPDFUrl)

        await processor.importPdf(pdfData, filename: "2019-10-01--avb-plusgarantie__zurich.pdf", config: config)
        await processor.waitForQueue()

        let created = try #require(try destinationContents().first)
        #expect(created.lastPathComponent == "2019-10-01--avb-plusgarantie__zurich.pdf")
    }

    @Test
    func importInvalidPdfKeepsStagedFile() async throws {
        let processor = DocumentProcessor(stagingFolder: stagingFolder)

        await processor.importPdf(Data("not a pdf".utf8), filename: "broken.pdf", config: config)
        await processor.waitForQueue()

        // Nothing was created, the staged file stays for the next launch.
        #expect((try? destinationContents())?.isEmpty ?? true)
        #expect(try stagingContents().count == 1)
    }

    @Test
    func importPdfLeavesNoTempFileAndKeepsBytesIdentical() async throws {
        let processor = DocumentProcessor(stagingFolder: stagingFolder)
        let pdfData = try Data(contentsOf: Bundle.billPDFUrl)

        await processor.importPdf(pdfData, filename: "document1.pdf", config: config)
        await processor.waitForQueue()

        let all = try FileManager.default.contentsOfDirectory(at: destinationFolder, includingPropertiesForKeys: nil, options: [])
        #expect(all.count == 1)
        #expect(try Data(contentsOf: #require(all.first)) == pdfData)
    }

    @Test
    func importWithKeepOriginalsRetainsTheStagedFile() async throws {
        var keepConfig = config
        keepConfig.keepOriginals = true
        keepConfig.retainedFolder = stagingFolder.deletingLastPathComponent().appendingPathComponent("retained")
        let processor = DocumentProcessor(stagingFolder: stagingFolder)
        let pdfData = try Data(contentsOf: Bundle.billPDFUrl)

        await processor.importPdf(pdfData, filename: "document1.pdf", config: keepConfig)
        await processor.waitForQueue()

        #expect(try destinationContents().count == 1)
        let retained = try FileManager.default.contentsOfDirectory(at: keepConfig.retainedFolder, includingPropertiesForKeys: nil)
        #expect(retained.count == 1)
        #expect(!FileManager.default.fileExists(atPath: stagingFolder.appendingPathComponent("Retained").path))
        #expect(Staging.batches(in: stagingFolder).isEmpty)
    }

    @Test
    func aRetainFailureMarksTheOriginalAsImportedSoItIsNotImportedAgain() async throws {
        var keepConfig = config
        keepConfig.keepOriginals = true
        // A file where the folder should be makes `retain` fail.
        let blocker = stagingFolder.deletingLastPathComponent().appendingPathComponent("blocker")
        try Data().write(to: blocker)
        keepConfig.retainedFolder = blocker
        let processor = DocumentProcessor(stagingFolder: stagingFolder)

        await processor.importPdf(try Data(contentsOf: Bundle.billPDFUrl), filename: "document1.pdf", config: keepConfig)
        await processor.waitForQueue()
        await processor.processStagedFiles(config: keepConfig)
        await processor.waitForQueue()

        #expect(try destinationContents().count == 1)
        #expect(Staging.batches(in: stagingFolder).isEmpty)
        #expect(try stagingContents().map(\.lastPathComponent) == ["document1.pdf.imported"])
    }

    @Test
    func copyVerifiedUsesATempNameThatICloudDoesNotSync() throws {
        let source = stagingFolder.appendingPathComponent("a.pdf")
        try FileManager.default.copyItem(at: Bundle.billPDFUrl, to: source)
        try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
        let destination = destinationFolder.appendingPathComponent("b.pdf")

        #expect(DocumentProcessor.tempURL(beside: destination).lastPathComponent.hasSuffix(".nosync"))
        try DocumentProcessor.copyVerified(from: source, to: destination, pageCount: try #require(PDFDocument(url: source)).pageCount)
        #expect(try destinationContents().map(\.lastPathComponent) == ["b.pdf"])
    }

    @Test
    func copyVerifiedRefusesAPageCountMismatchAndCleansUp() throws {
        let source = stagingFolder.appendingPathComponent("a.pdf")
        try FileManager.default.copyItem(at: Bundle.billPDFUrl, to: source)
        try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
        let destination = destinationFolder.appendingPathComponent("b.pdf")

        #expect(throws: (any Error).self) {
            try DocumentProcessor.copyVerified(from: source, to: destination, pageCount: 99)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(try destinationContents().isEmpty)
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test
    func importPdfNeverOverwritesAnExistingDestination() async throws {
        let processor = DocumentProcessor(stagingFolder: stagingFolder)
        let pdfData = try Data(contentsOf: Bundle.billPDFUrl)

        await processor.importPdf(pdfData, filename: "2019-10-01--same__tag.pdf", config: config)
        await processor.importPdf(pdfData, filename: "2019-10-01--same__tag.pdf", config: config)
        await processor.waitForQueue()

        #expect(try destinationContents().count == 2)
    }

    // MARK: - Staged files

    @Test
    func processStagedFilesPicksUpPdf() async throws {
        let pdfData = try Data(contentsOf: Bundle.billPDFUrl)
        try pdfData.write(to: stagingFolder.appendingPathComponent("external.pdf"))
        let processor = DocumentProcessor(stagingFolder: stagingFolder)

        await processor.processStagedFiles(config: config)
        await processor.waitForQueue()

        #expect(try destinationContents().count == 1)
        #expect(try stagingContents().isEmpty)
    }

    @Test
    func processStagedFilesDoesNotDoubleProcessInFlightFiles() async throws {
        let pdfData = try Data(contentsOf: Bundle.billPDFUrl)
        try pdfData.write(to: stagingFolder.appendingPathComponent("external.pdf"))
        let processor = DocumentProcessor(stagingFolder: stagingFolder)

        // Two triggers in a row - the second must not enqueue the same file again.
        await processor.processStagedFiles(config: config)
        await processor.processStagedFiles(config: config)
        await processor.waitForQueue()

        #expect(try destinationContents().count == 1)
    }

    // MARK: - Progress events

    @Test
    func eventsReportQueueProgress() async throws {
        let processor = DocumentProcessor(stagingFolder: stagingFolder)
        let stream = await processor.events()
        let pdfData = try Data(contentsOf: Bundle.billPDFUrl)

        await processor.importPdf(pdfData, filename: "document1.pdf", config: config)

        var events = [ProcessingEvent]()
        for await event in stream {
            events.append(event)
            if case .finished = event { break }
            if case .failed = event { break }
        }

        guard case .queued(let queuedSource) = events.first else {
            Issue.record("First event should be .queued, got \(events)")
            return
        }
        guard case .finished(let source, let document) = events.last else {
            Issue.record("Last event should be .finished, got \(events)")
            return
        }
        #expect(queuedSource == source)
        #expect(events.contains(.processing(source: source)))
        #expect(document.deletingLastPathComponent().path == destinationFolder.path)
    }

    // MARK: - Staging batches

    @Test
    func stagedScanPagesAreGroupedIntoOneBatch() throws {
        let pageData = Data("fake jpeg".utf8)
        let urls = try Staging.persist(imageJpegs: [pageData, pageData, pageData], in: stagingFolder)
        #expect(urls.count == 3)

        let batches = Staging.batches(in: stagingFolder)
        #expect(batches.count == 1)
        guard case .images(let imageUrls) = try #require(batches.first) else {
            Issue.record("Expected an images batch")
            return
        }
        // Compare filenames: enumeration may resolve the /var -> /private/var symlink.
        #expect(imageUrls.map(\.lastPathComponent) == urls.map(\.lastPathComponent))
    }

    @Test
    func foreignImagesBecomeSinglePageBatches() throws {
        try Data("fake jpeg".utf8).write(to: stagingFolder.appendingPathComponent("photo.jpg"))
        try Data("fake jpeg".utf8).write(to: stagingFolder.appendingPathComponent("scan.jpeg"))

        let batches = Staging.batches(in: stagingFolder)
        #expect(batches.count == 2)
        #expect(batches.allSatisfy { batch in
            if case .images(let urls) = batch { return urls.count == 1 }
            return false
        })
    }

    @Test
    func batchesOfMissingFolderAreEmpty() {
        let missing = stagingFolder.appendingPathComponent("does-not-exist")
        #expect(Staging.batches(in: missing).isEmpty)
    }

    // MARK: - Unique file names

    /// Shared by the staging folder and the destination folder: a free name is
    /// kept, a taken one gets a suffix in front of the extension.
    @Test
    func uniqueFileURLKeepsAFreeNameAndSuffixesATakenOne() throws {
        let free = FileManager.default.uniqueFileURL(for: "scan.pdf", in: stagingFolder)
        #expect(free.lastPathComponent == "scan.pdf")

        try Data("pdf".utf8).write(to: free)
        let taken = FileManager.default.uniqueFileURL(for: "scan.pdf", in: stagingFolder)
        #expect(taken.lastPathComponent.hasPrefix("scan-"))
        #expect(taken.pathExtension == "pdf")
        #expect(!FileManager.default.fileExists(atPath: taken.path))
    }

    // MARK: - Filename generation

    @Test
    func filenameGeneratorReusesParseableName() async {
        let filename = await FilenameGenerator.filename(reusing: "2024-05-12--rechnung__auto_werkstatt.pdf")
        #expect(filename == "2024-05-12--rechnung__auto_werkstatt.pdf")
    }

    @Test
    func filenameGeneratorCreatesPlaceholderNameOtherwise() async {
        let filename = await FilenameGenerator.filename(reusing: "Scan 2024-05-12.pdf")
        #expect(filename.contains(Document.descriptionPlaceholder.lowercased()))
        #expect(filename.contains(Document.tagPlaceholder.lowercased()))
        #expect(filename.hasSuffix(".pdf"))
    }

    // MARK: - Feature print caching (stage 3)

    @Test
    func untaggedProcessingCachesAFeaturePrintAlongsideTheAiPass() async throws {
        // Feature-print caching only runs alongside the AI pass, which is gated to the OS this
        // package's `ContentExtractorStore` requires.
        guard #available(iOS 26.0, macOS 26.0, *) else { return }
        let cache = FeaturePrintCache.inMemory()
        let processor = DocumentProcessor(stagingFolder: stagingFolder, featurePrintCache: cache)
        let document = Document.mock(url: Bundle.billPDFUrl, isTagged: false, downloadStatus: 1)

        _ = await processor.processUntaggedDocuments(in: [document], config: config, ocr: false, aiContext: AIContext())

        let entry = await cache.load(document.id)
        #expect(entry != nil)
        #expect(entry?.revision == FeaturePrintCache.currentRevision)
    }

    @Test
    func untaggedProcessingSkipsAnAlreadyCachedFeaturePrint() async throws {
        guard #available(iOS 26.0, macOS 26.0, *) else { return }
        let cache = FeaturePrintCache.inMemory()
        let document = Document.mock(url: Bundle.billPDFUrl, isTagged: false, downloadStatus: 1)
        let sentinel = FeaturePrintCache.Entry(documentID: document.id, encodedObservation: Data([9, 9, 9]), revision: FeaturePrintCache.currentRevision)
        await cache.save(sentinel)
        let processor = DocumentProcessor(stagingFolder: stagingFolder, featurePrintCache: cache)

        _ = await processor.processUntaggedDocuments(in: [document], config: config, ocr: false, aiContext: AIContext())

        // Untouched, not recomputed: the sentinel bytes prove the cached entry was never replaced.
        #expect(await cache.load(document.id)?.encodedObservation == Data([9, 9, 9]))
    }

    @Test
    func untaggedProcessingRecomputesAStaleRevisionPrint() async throws {
        // The bug this guards: `== nil` skipped on presence alone, so a print stamped with a
        // revision older than `FeaturePrintCache.currentRevision` (e.g. after a Vision revision
        // bump) would never be recomputed, and `VisualNeighbourFinder` would reject it forever.
        guard #available(iOS 26.0, macOS 26.0, *) else { return }
        let cache = FeaturePrintCache.inMemory()
        let document = Document.mock(url: Bundle.billPDFUrl, isTagged: false, downloadStatus: 1)
        let stale = FeaturePrintCache.Entry(documentID: document.id, encodedObservation: Data([9, 9, 9]), revision: FeaturePrintCache.currentRevision - 1)
        await cache.save(stale)
        let processor = DocumentProcessor(stagingFolder: stagingFolder, featurePrintCache: cache)

        _ = await processor.processUntaggedDocuments(in: [document], config: config, ocr: false, aiContext: AIContext())

        let entry = await cache.load(document.id)
        #expect(entry?.revision == FeaturePrintCache.currentRevision)
        #expect(entry?.encodedObservation != Data([9, 9, 9]))
    }

    @Test
    func untaggedProcessingBackfillsFeaturePrintsForTaggedDocuments() async throws {
        // The bug this guards: only `untaggedDocuments` were ever passed here, but
        // `VisualNeighbourFinder` reads only tagged rows - so a document tagged before this
        // shipped would never get a print, and the visual channel stayed inert for it forever.
        guard #available(iOS 26.0, macOS 26.0, *) else { return }
        let cache = FeaturePrintCache.inMemory()
        let processor = DocumentProcessor(stagingFolder: stagingFolder, featurePrintCache: cache)
        let tagged = Document.mock(url: Bundle.billPDFUrl, isTagged: true, downloadStatus: 1)

        _ = await processor.processUntaggedDocuments(in: [tagged], config: config, ocr: false, aiContext: AIContext())

        let entry = await cache.load(tagged.id)
        #expect(entry != nil)
        #expect(entry?.revision == FeaturePrintCache.currentRevision)
    }

    @Test
    func untaggedProcessingBoundsTheTaggedBackfillPerPass() async throws {
        guard #available(iOS 26.0, macOS 26.0, *) else { return }
        let cache = FeaturePrintCache.inMemory()
        let processor = DocumentProcessor(stagingFolder: stagingFolder, featurePrintCache: cache)
        // Distinct ids, same underlying file - only the count of backfilled entries matters here.
        let taggedDocuments = (0..<(DocumentProcessor.taggedFeaturePrintBackfillBudget + 1)).map { index in
            Document(id: index, rootKey: "test", url: Bundle.billPDFUrl, date: Date(), specification: "doc\(index)", tags: [], isTagged: true, sizeInBytes: 10, downloadStatus: 1)
        }

        _ = await processor.processUntaggedDocuments(in: taggedDocuments, config: config, ocr: false, aiContext: AIContext())

        var cachedCount = 0
        for document in taggedDocuments where await cache.load(document.id) != nil {
            cachedCount += 1
        }
        #expect(cachedCount == DocumentProcessor.taggedFeaturePrintBackfillBudget)
    }

    /// The in-app loop, the inbox pass and a background task share one processor. Overlapping, their
    /// passes parsed PDFs side by side, and the doubled memory ended the app in the background.
    @Test
    func overlappingUntaggedPassesNeverRunSideBySide() async throws {
        guard #available(iOS 26.0, macOS 26.0, *) else { return }
        let tracker = ConcurrencyTracker()
        // Hands out an entry, so the pass only ever reaches this load and never the model.
        let cache = SuggestionCache(
            load: { id in
                await tracker.enter()
                try? await Task.sleep(for: .milliseconds(100))
                await tracker.leave()
                return SuggestionCache.Entry(documentID: id, specification: "cached", tags: [])
            },
            save: { _ in },
            clear: { },
            count: { 0 }
        )
        let processor = DocumentProcessor(stagingFolder: stagingFolder, suggestionCache: cache)
        let documents = (1...2).map { index in
            Document(id: index, rootKey: "test", url: Bundle.billPDFUrl, date: Date(), specification: "doc\(index)", tags: [], isTagged: false, sizeInBytes: 10, downloadStatus: 1)
        }

        async let first = processor.processUntaggedDocuments(in: documents, config: config, ocr: false, aiContext: AIContext())
        async let second = processor.processUntaggedDocuments(in: documents, config: config, ocr: false, aiContext: AIContext())
        _ = await (first, second)

        #expect(await tracker.maximum == 1)
    }

    /// A fresh scan's inbox pass must not be lost behind a long pass, and requests arriving meanwhile
    /// share one follow-up pass instead of queueing one each.
    @Test(.timeLimit(.minutes(1)))
    func passesRequestedDuringARunningPassShareOneFollowUpPass() async throws {
        guard #available(iOS 26.0, macOS 26.0, *) else { return }
        let gate = LoadGate()
        let processor = DocumentProcessor(stagingFolder: stagingFolder, suggestionCache: gate.cache)
        let running = Task { await processor.processUntaggedDocuments(in: [Self.untagged(1)], config: config, ocr: false, aiContext: AIContext()) }
        await gate.waitUntilLoading()

        async let second = processor.processUntaggedDocuments(in: [Self.untagged(2)], config: config, ocr: false, aiContext: AIContext())
        async let third = processor.processUntaggedDocuments(in: [Self.untagged(2)], config: config, ocr: false, aiContext: AIContext())
        // Both requests have to be queued before the running pass may end.
        try await Task.sleep(for: .milliseconds(100))
        await gate.open()
        _ = await (running.value, second, third)

        #expect(await gate.loadedIDs == [1, 2])
    }

    @Test(.timeLimit(.minutes(1)))
    func aCancelledWaiterReturnsWithoutWaitingForTheRunningPass() async throws {
        guard #available(iOS 26.0, macOS 26.0, *) else { return }
        let gate = LoadGate()
        let processor = DocumentProcessor(stagingFolder: stagingFolder, suggestionCache: gate.cache)
        let running = Task { await processor.processUntaggedDocuments(in: [Self.untagged(1)], config: config, ocr: false, aiContext: AIContext()) }
        await gate.waitUntilLoading()

        let waiter = Task { await processor.processUntaggedDocuments(in: [Self.untagged(2)], config: config, ocr: false, aiContext: AIContext()) }
        try await Task.sleep(for: .milliseconds(100))
        waiter.cancel()

        // Returns while the running pass is still held at the gate.
        #expect(await waiter.value == UntaggedProcessingResult(ocrCount: 0, aiCacheCount: 0))
        await gate.open()
        _ = await running.value
        #expect(await gate.loadedIDs == [1])
    }

    private static func untagged(_ id: Document.ID) -> Document {
        Document(id: id, rootKey: "test", url: Bundle.billPDFUrl, date: Date(), specification: "doc\(id)", tags: [], isTagged: false, sizeInBytes: 10, downloadStatus: 1)
    }

    @Test
    func noFeaturePrintIsCachedWithoutAiContext() async throws {
        let cache = FeaturePrintCache.inMemory()
        let processor = DocumentProcessor(stagingFolder: stagingFolder, featurePrintCache: cache)
        let document = Document.mock(url: Bundle.billPDFUrl, isTagged: false, downloadStatus: 1)

        _ = await processor.processUntaggedDocuments(in: [document], config: config, ocr: false, aiContext: nil)

        #expect(await cache.load(document.id) == nil)
    }

    // MARK: - Retrieval wiring (the background AI pass must use the same finders as init got)

    @Test
    func theBackgroundAiPassQueriesTheInjectedNeighbourFinder() async throws {
        // The bug this guards: the background pass built its own `ContentExtractorStore` with
        // `.unavailable` finders, ignoring whatever `DocumentProcessor.init` was given - the cache
        // entries it wrote then carried the pre-retrieval prompt forever.
        //
        // `retrieveNeighbours` sits behind `extract()`'s Apple Intelligence availability gate, not
        // just an OS-version check, so this only asserts when the model is genuinely usable here -
        // otherwise it would fail on "AI is off" and prove nothing about the wiring.
        guard #available(iOS 26.0, macOS 26.0, *), ContentExtractorStore.getAvailability().isUsable else { return }
        let calls = CallRecorder()
        let finder = NeighbourFinder { _, _, _ in
            await calls.record()
            return []
        }
        let processor = DocumentProcessor(stagingFolder: stagingFolder,
                                          suggestionCache: .unavailable,
                                          neighbourFinder: finder)
        let document = Document.mock(url: Bundle.billPDFUrl, isTagged: false, downloadStatus: 1)

        _ = await processor.processUntaggedDocuments(in: [document], config: config, ocr: false, aiContext: AIContext())

        #expect(await calls.wasCalled, "The background pass never reached the injected neighbourFinder")
    }
}

/// Records whether a `@Sendable` closure was ever invoked - a plain `var` capture would be a data
/// race under strict concurrency.
private actor CallRecorder {
    private(set) var wasCalled = false
    func record() { wasCalled = true }
}

/// The most callers that were ever inside a closure at the same time.
private actor ConcurrencyTracker {
    private var current = 0
    private(set) var maximum = 0

    func enter() {
        current += 1
        maximum = max(maximum, current)
    }

    func leave() { current -= 1 }
}

/// A suggestion cache whose loads wait until the test opens it, recording each document id loaded.
/// It always hands out an entry, so a pass never reaches the model.
private actor LoadGate {
    private(set) var loadedIDs: [Document.ID] = []
    private var isOpen = false
    private var waitingLoads: [CheckedContinuation<Void, Never>] = []
    private var loadingObservers: [CheckedContinuation<Void, Never>] = []

    nonisolated var cache: SuggestionCache {
        SuggestionCache(
            load: { id in
                await self.load(id)
                return SuggestionCache.Entry(documentID: id, specification: "cached", tags: [])
            },
            save: { _ in },
            clear: { },
            count: { 0 }
        )
    }

    func waitUntilLoading() async {
        guard loadedIDs.isEmpty else { return }
        await withCheckedContinuation { loadingObservers.append($0) }
    }

    func open() {
        isOpen = true
        waitingLoads.forEach { $0.resume() }
        waitingLoads = []
    }

    private func load(_ id: Document.ID) async {
        loadedIDs.append(id)
        loadingObservers.forEach { $0.resume() }
        loadingObservers = []
        guard !isOpen else { return }
        await withCheckedContinuation { waitingLoads.append($0) }
    }
}
