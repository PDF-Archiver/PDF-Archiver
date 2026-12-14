//
//  DocumentProcessor.swift
//  ArchiverLib
//
//  Created by Julian Kahnert on 07.07.26.
//

import ArchiverModels
import ContentExtractorStore
import CoreGraphics
import Foundation
import Logging
import PDFKit

/// Result of one untagged-documents pass.
public struct UntaggedProcessingResult: Sendable, Equatable {
    /// Number of documents that received an OCR text layer.
    public let ocrCount: Int
    /// Number of newly created AI suggestion cache entries.
    public let aiCacheCount: Int

    public init(ocrCount: Int, aiCacheCount: Int) {
        self.ocrCount = ocrCount
        self.aiCacheCount = aiCacheCount
    }
}

/// The single entry point for document processing.
///
/// The actor accepts requests (scanned pages, imported PDF data, files found
/// in the staging folder), serializes them into a FIFO queue, tracks progress
/// via ``events()`` and forwards each request to the processing core. Finished
/// documents are written to the destination folder of the per-request
/// ``ProcessingConfig``.
///
/// # Crash safety
///
/// Every request is persisted in the staging folder before it enters the
/// queue and deleted only after the finished document was written. A crash
/// mid-processing therefore never loses a document — the staged file is
/// picked up by the next ``processStagedFiles(config:)`` run. The in-memory
/// in-flight set prevents a second trigger from double-processing files that
/// are already queued.
///
/// # Queue
///
/// Requests are chained: each queue task first awaits its predecessor, so
/// documents are processed strictly one at a time while intake stays
/// non-blocking. ``importScan(_:config:)`` awaits exactly its own task and
/// returns the created document URL (used by scan-and-share).
public actor DocumentProcessor {

    private let stagingFolder: URL
    private var queueTail: Task<URL?, Never>?
    private var inFlight = Set<URL>()
    /// Files the untagged processing is currently rewriting. Prevents overlapping
    /// passes (documentsChanged restart, background task) from opening or
    /// writing the same document concurrently.
    private var untaggedInFlight = Set<URL>()
    /// The in-app loop, the inbox pass and a background task share this processor; side by side
    /// their passes parse PDFs at once and add up their memory. So one pass runs at a time, and
    /// every request arriving meanwhile joins the single `queuedUntaggedPass` that follows it.
    private var runningUntaggedPass: UntaggedPass?
    private var queuedUntaggedPass: UntaggedPass?
    private var eventContinuations: [UUID: AsyncStream<ProcessingEvent>.Continuation] = [:]
    /// Lazily created `ContentExtractorStore`. Type-erased because Swift does
    /// not allow stored properties of an `@available(iOS 26, macOS 26)` type
    /// while the package still deploys to iOS 18 / macOS 15.
    private var contentExtractorStorage: AnyObject?
    private let suggestionCache: SuggestionCache
    private let featurePrintCache: FeaturePrintCache
    private let neighbourFinder: NeighbourFinder
    private let visualNeighbourFinder: VisualNeighbourFinder

    /// - Parameter stagingFolder: Crash-safe inbox for incoming documents.
    ///   In the app this is the shared temp folder the Share Extension also
    ///   writes to.
    /// - Parameter suggestionCache: Where the background pass remembers what the model suggested.
    ///   Defaulting to `.unavailable` would silently throw every suggestion away.
    /// - Parameter featurePrintCache: Where the background pass remembers each document's Vision
    ///   feature print (stage 3's visual retrieval fallback). Defaulting to `.unavailable` simply
    ///   skips computing them.
    /// - Parameter neighbourFinder: Text retrieval for the background AI pass's prompt - the same
    ///   finder the interactive path uses. Left at `.unavailable`, the cache entries this pass
    ///   writes would carry the pre-retrieval prompt, and the interactive path would then read
    ///   them back on a cache hit without ever retrieving anything itself.
    /// - Parameter visualNeighbourFinder: Stage 3's fallback for the same pass.
    public init(stagingFolder: URL,
                suggestionCache: SuggestionCache = .unavailable,
                featurePrintCache: FeaturePrintCache = .unavailable,
                neighbourFinder: NeighbourFinder = .unavailable,
                visualNeighbourFinder: VisualNeighbourFinder = .unavailable) {
        self.stagingFolder = stagingFolder
        self.suggestionCache = suggestionCache
        self.featurePrintCache = featurePrintCache
        self.neighbourFinder = neighbourFinder
        self.visualNeighbourFinder = visualNeighbourFinder
    }

    // MARK: - Intake

    /// Import scanned pages: persist them as JPEGs (compressed per
    /// `config.pdfQuality`), run OCR and combine them into one searchable PDF
    /// in the destination folder.
    ///
    /// - Returns: The URL of the created document, or `nil` on failure.
    @discardableResult
    public func importScan(_ pages: [CGImage], config: ProcessingConfig) async -> URL? {
        let quality = CGFloat(config.pdfQuality.rawValue)
        do {
            let imageJpegs = try await Self.encodeJpegs(pages, quality: quality)
            guard !imageJpegs.isEmpty else { throw ProcessingError.noPagesRendered }

            // Persisting and enqueueing stay on the actor with no suspension in
            // between: a `processStagedFiles` run would otherwise find the new
            // files before they are in flight and enqueue them a second time.
            let urls = try Staging.persist(imageJpegs: imageJpegs, in: stagingFolder)
            return await enqueue(.images(urls), config: config).value
        } catch {
            Logger.documentProcessor.errorAndAssert("Scan import failed", metadata: ["error": "\(LogRedact.describe(error))"])
            return nil
        }
    }

    /// Import PDF data (drag & drop, file importer): persist it in the staging
    /// folder and enqueue it. Processing continues after this method returns.
    public func importPdf(_ data: Data, filename: String?, config: ProcessingConfig) {
        do {
            let url = try Staging.persist(pdfData: data, filename: filename, in: stagingFolder)
            enqueue(.pdf(url), config: config)
        } catch {
            Logger.documentProcessor.errorAndAssert("PDF import failed", metadata: ["error": "\(LogRedact.describe(error))"])
        }
    }

    /// Keeps a PDF in the staging folder without processing it, for when the destination cannot be resolved right now.
    /// `processStagedFiles` picks it up later.
    public func stagePdf(_ data: Data, filename: String?) {
        do {
            _ = try Staging.persist(pdfData: data, filename: filename, in: stagingFolder)
        } catch {
            Logger.documentProcessor.errorAndAssert("Staging a PDF failed", metadata: ["error": "\(LogRedact.describe(error))"])
        }
    }

    /// Keeps scanned pages in the staging folder without processing them; see ``stagePdf(_:filename:)``.
    public func stageScan(_ pages: [CGImage], pdfQuality: PDFQuality) async {
        do {
            let jpegs = try await Self.encodeJpegs(pages, quality: CGFloat(pdfQuality.rawValue))
            _ = try Staging.persist(imageJpegs: jpegs, in: stagingFolder)
        } catch {
            Logger.documentProcessor.errorAndAssert("Staging a scan failed", metadata: ["error": "\(LogRedact.describe(error))"])
        }
    }

    /// Enqueue everything currently in the staging folder that is not already
    /// in flight — files from the Share Extension, recovered files from an
    /// interrupted run, or files placed there by other means.
    public func processStagedFiles(config: ProcessingConfig) {
        for batch in Staging.batches(in: stagingFolder) {
            // Compare symlink-resolved paths: directory enumeration may return
            // /private/var URLs for files that were staged under /var.
            guard !batch.sourceUrls.contains(where: { inFlight.contains($0.resolvingSymlinksInPath()) }) else { continue }
            enqueue(batch, config: config)
        }
    }

    // MARK: - Untagged processing

    /// Process untagged documents where they are: add an OCR text layer to
    /// image-only PDFs (in place, dedup via the `Creator` marker) and — when
    /// `ai` is set — pre-compute AI suggestion cache entries.
    ///
    /// One pass runs at a time. A call during a running pass waits for it and then runs, together
    /// with every other call that arrived meanwhile: their documents are merged, the newest
    /// settings win, and all of them get that pass's result. A cancelled caller returns at once
    /// with an empty result; a pass whose callers all left is cancelled, which propagates into
    /// the per-page OCR checks. It does not enter the import queue: the pass and the import queue
    /// never touch the same file.
    ///
    /// - Parameters:
    ///   - documents: ALL documents of the archive. The pass filters
    ///     untagged, locally available documents itself; the tagged rest
    ///     serves as prompt context for the AI pass, and - up to a bounded
    ///     budget per call - as a feature-print backfill for `VisualNeighbourFinder`,
    ///     which reads only tagged rows.
    ///   - ocr: Whether image-only PDFs should get a text layer.
    ///   - aiContext: Set to pre-compute AI suggestion cache entries.
    @discardableResult
    public func processUntaggedDocuments(in documents: [Document], config: ProcessingConfig, ocr: Bool, aiContext: AIContext?) async -> UntaggedProcessingResult {
        guard !Task.isCancelled else { return .empty }
        let request = UntaggedRequest(documents: documents, config: config, ocr: ocr, aiContext: aiContext)
        let pass: UntaggedPass
        if runningUntaggedPass == nil {
            pass = UntaggedPass(request: request)
            start(pass)
        } else if let queued = queuedUntaggedPass {
            queued.request.merge(request)
            pass = queued
        } else {
            Logger.documentProcessor.notice("Untagged pass queued behind the running one")
            pass = UntaggedPass(request: request)
            queuedUntaggedPass = pass
        }

        let passID = pass.id
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            // Registered unconditionally: a cancellation from here on reaches `leaveUntaggedPass`
            // only after this continuation is in place, since the actor runs it once we suspend.
            await withCheckedContinuation { continuation in
                pass.waiters[waiterID] = continuation
            }
        } onCancel: {
            Task { await self.leaveUntaggedPass(passID, waiterID: waiterID) }
        }
    }

    private func start(_ pass: UntaggedPass) {
        runningUntaggedPass = pass
        pass.task = Task {
            let result = await runUntaggedPass(pass.request)
            finish(pass, with: result)
        }
    }

    private func finish(_ pass: UntaggedPass, with result: UntaggedProcessingResult) {
        pass.waiters.values.forEach { $0.resume(returning: result) }
        pass.waiters = [:]
        runningUntaggedPass = nil
        if let next = queuedUntaggedPass {
            queuedUntaggedPass = nil
            start(next)
        }
    }

    private func leaveUntaggedPass(_ passID: UUID, waiterID: UUID) {
        let pass = [runningUntaggedPass, queuedUntaggedPass].compactMap(\.self).first { $0.id == passID }
        guard let pass, let continuation = pass.waiters.removeValue(forKey: waiterID) else { return }
        continuation.resume(returning: .empty)
        guard pass.waiters.isEmpty else { return }
        if pass === queuedUntaggedPass {
            queuedUntaggedPass = nil
        } else {
            pass.task?.cancel()
        }
    }

    private func runUntaggedPass(_ request: UntaggedRequest) async -> UntaggedProcessingResult {
        let documents = request.documents
        let config = request.config
        let ocr = request.ocr
        let aiContext = request.aiContext
        let untaggedDocuments = documents.filter { !$0.isTagged && $0.downloadStatus >= 1 }

        var ocrCount = 0
        if ocr {
            let ocrStart = ContinuousClock.now
            Logger.documentProcessor.notice("Untagged OCR started", metadata: ["documentCount": "\(untaggedDocuments.count)"])
            for document in untaggedDocuments {
                guard !Task.isCancelled else { break }

                // Skip files another (e.g. just-cancelled or background) pass
                // is still rewriting - the next documentsChanged retries them.
                let url = document.url.resolvingSymlinksInPath()
                guard !untaggedInFlight.contains(url) else { continue }
                untaggedInFlight.insert(url)
                defer { untaggedInFlight.remove(url) }

                if await Self.addOcrTextLayer(at: document.url, config: config) {
                    ocrCount += 1
                }
            }
            Logger.documentProcessor.notice("Untagged OCR finished", metadata: [
                "documentCount": "\(untaggedDocuments.count)",
                "ocrCount": "\(ocrCount)",
                "cancelled": "\(Task.isCancelled)",
                "durationMs": "\(ocrStart.duration(to: .now).inMilliseconds)"
            ])
        }

        var aiCacheCount = 0
        if let aiContext, !Task.isCancelled, #available(iOS 26.0, macOS 26.0, *) {
            let aiStart = ContinuousClock.now
            Logger.documentProcessor.notice("AI cache pass started", metadata: ["documentCount": "\(documents.count)"])
            aiCacheCount = await contentExtractor.processUntaggedDocumentsInBackground(
                documents: documents,
                textExtractor: { await Self.extractText(from: $0) },
                customPrompt: aiContext.customPrompt)
            Logger.documentProcessor.notice("AI cache pass finished", metadata: [
                "aiCacheCount": "\(aiCacheCount)",
                "cancelled": "\(Task.isCancelled)",
                "durationMs": "\(aiStart.duration(to: .now).inMilliseconds)"
            ])

            // Gated on `aiContext`, not a separate flag: `contentExtractor` above is the only
            // consumer of these prints (via its `visualNeighbourFinder`), so computing one where
            // that pass is disabled would be wasted work. Passes every locally-available document,
            // not just `untaggedDocuments`: `VisualNeighbourFinder` reads only tagged rows
            // (`DocumentFeaturePrint.taggedRows`), so a document tagged before this shipped needs
            // its print backfilled too, or the visual channel stays inert for the whole existing
            // archive forever.
            await cacheMissingFeaturePrints(for: documents.filter { $0.downloadStatus >= 1 })
        }

        return UntaggedProcessingResult(ocrCount: ocrCount, aiCacheCount: aiCacheCount)
    }

    /// How many *tagged* documents get a feature print backfilled in one pass.
    ///
    /// Untagged documents are never capped - there are few of them, and each needs its own print to
    /// retrieve suggestions for itself. Tagged ones can be the whole archive (a document tagged
    /// before this shipped has no print yet, and `VisualNeighbourFinder` reads only tagged rows), so
    /// one pass backfilling all of them at once would turn a routine background sweep into
    /// thousands of Vision calls. The rest catch up on the next pass.
    static let taggedFeaturePrintBackfillBudget = 50

    /// Computes and persists a Vision feature print for every document in `documents` that does not
    /// already have a current one cached - untagged documents in full, tagged ones up to
    /// ``taggedFeaturePrintBackfillBudget`` per call.
    ///
    /// Rasterizes page 1 on its own rather than reusing the OCR pass above: `addOcrTextLayer`
    /// skips a document that already carries a text layer, which is the common case for an
    /// untagged inbox scan, so this cannot ride along with that pass.
    ///
    /// A revision mismatch is treated exactly like a cache miss - `distance(to:)` throws across
    /// revisions, so a stale entry is worse than no entry at all.
    private func cacheMissingFeaturePrints(for documents: [Document]) async {
        let passStart = ContinuousClock.now
        Logger.documentProcessor.notice("Feature prints started", metadata: ["documentCount": "\(documents.count)"])
        var taggedBackfilled = 0
        var cachedCount = 0
        var computedCount = 0
        var failedCount = 0
        for document in documents {
            guard !Task.isCancelled else { break }
            // Counted, not logged per document: the cache hit is the common case for the whole archive.
            guard await featurePrintCache.load(document.id)?.revision != FeaturePrintCache.currentRevision else {
                cachedCount += 1
                continue
            }

            if document.isTagged {
                guard taggedBackfilled < Self.taggedFeaturePrintBackfillBudget else { continue }
                taggedBackfilled += 1
            }

            let printStart = ContinuousClock.now
            guard let encoded = await Self.encodedFeaturePrint(at: document.url) else {
                failedCount += 1
                Logger.documentProcessor.debug("Feature print failed", metadata: [
                    "documentId": "\(document.id)",
                    "document": "\(LogRedact.token(document.url))"
                ])
                continue
            }
            await featurePrintCache.save(.init(documentID: document.id,
                                               encodedObservation: encoded,
                                               revision: FeaturePrintCache.currentRevision))
            computedCount += 1
            Logger.documentProcessor.debug("Feature print computed", metadata: [
                "documentId": "\(document.id)",
                "durationMs": "\(printStart.duration(to: .now).inMilliseconds)"
            ])
        }
        Logger.documentProcessor.notice("Feature prints finished", metadata: [
            "cachedCount": "\(cachedCount)",
            "computedCount": "\(computedCount)",
            "failedCount": "\(failedCount)",
            "cancelled": "\(Task.isCancelled)",
            "durationMs": "\(passStart.duration(to: .now).inMilliseconds)"
        ])
    }

    @concurrent
    private static func encodedFeaturePrint(at url: URL) async -> Data? {
        guard let pdf = PDFDocument(url: url) else { return nil }
        do {
            guard let observation = try await PDFOCREngine.firstPageFeaturePrint(of: pdf) else { return nil }
            return try PropertyListEncoder().encode(observation)
        } catch {
            Logger.ocrProcessing.error("Failed to compute a feature print", metadata: [
                "document": "\(LogRedact.token(url))",
                "error": "\(LogRedact.describe(error))"
            ])
            return nil
        }
    }

    /// Run OCR on one document, whether or not it already has a text layer.
    ///
    /// Shares `untaggedInFlight` with the automatic pass, so a manual run and
    /// the background sweep can never rewrite the same file concurrently.
    ///
    /// - Returns: `false` when the sweep already holds the file, or when OCR
    ///   failed.
    public func runOcrTextLayer(at url: URL, config: ProcessingConfig) async -> Bool {
        let resolved = url.resolvingSymlinksInPath()
        guard !untaggedInFlight.contains(resolved) else { return false }
        untaggedInFlight.insert(resolved)
        defer { untaggedInFlight.remove(resolved) }

        return await Self.addOcrTextLayer(at: url, config: config, force: true)
    }

    // MARK: - Progress

    /// A stream of progress events for the import queue. Every call returns a
    /// fresh stream, so multiple observers can listen independently.
    public func events() -> AsyncStream<ProcessingEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<ProcessingEvent>.makeStream()
        continuation.onTermination = { _ in
            Task { [weak self = self] in
                await self?.removeEventContinuation(id)
            }
        }
        eventContinuations[id] = continuation
        return stream
    }

    private func removeEventContinuation(_ id: UUID) {
        eventContinuations[id] = nil
    }

    /// Test hook: resolves when every batch enqueued so far has been processed.
    func waitForQueue() async {
        _ = await queueTail?.value
    }

    private func emit(_ event: ProcessingEvent) {
        for continuation in eventContinuations.values {
            continuation.yield(event)
        }
    }

    // MARK: - Queue

    /// Append a batch to the FIFO queue. Reads and replaces `queueTail`
    /// without suspension, so concurrent intake calls cannot interleave.
    @discardableResult
    private func enqueue(_ batch: Staging.Batch, config: ProcessingConfig) -> Task<URL?, Never> {
        for url in batch.sourceUrls {
            inFlight.insert(url.resolvingSymlinksInPath())
        }
        if let source = batch.primarySource {
            emit(.queued(source: source))
        }

        let previous = queueTail
        let task = Task(priority: .userInitiated) {
            _ = await previous?.value
            return await self.process(batch, config: config)
        }
        queueTail = task
        return task
    }

    private func process(_ batch: Staging.Batch, config: ProcessingConfig) async -> URL? {
        guard let source = batch.primarySource else { return nil }
        emit(.processing(source: source))

        let start = Date()
        do {
            let documentUrl: URL
            switch batch {
            case .images(let urls):
                documentUrl = try await Self.processImages(at: urls, config: config)

            case .pdf(let url):
                documentUrl = try await Self.processPdf(at: url, config: config)
            }

            // Delete-after-success: only now the staged originals may go away.
            for url in batch.sourceUrls {
                if config.keepOriginals {
                    Self.retain(url, in: config.retainedFolder)
                } else {
                    try? FileManager.default.removeItem(at: url)
                }
                inFlight.remove(url.resolvingSymlinksInPath())
            }

            let timeDiff = Date().timeIntervalSinceReferenceDate - start.timeIntervalSinceReferenceDate
            Logger.documentProcessor.info("Processing completed", metadata: ["document": "\(LogRedact.token(documentUrl))", "processing_time": "\(timeDiff)"])
            emit(.finished(source: source, document: documentUrl))
            return documentUrl
        } catch {
            // Expected for invalid input (e.g. a corrupt PDF was dropped). The
            // staged files stay in the folder AND are released from the
            // in-flight set, so a transient failure (file still being written
            // by the Share Extension, destination briefly unavailable) is
            // retried on the next processStagedFiles trigger.
            Logger.documentProcessor.error("Processing failed", metadata: ["error": "\(LogRedact.describe(error))"])
            for url in batch.sourceUrls {
                inFlight.remove(url.resolvingSymlinksInPath())
            }
            emit(.failed(source: source, message: "\(error)"))
            return nil
        }
    }

    // MARK: - Processing core

    /// Encoding a multi-page scan can take seconds; off the actor it does not hold
    /// up intake, events and the untagged pass in the meantime.
    @concurrent
    private static func encodeJpegs(_ pages: [CGImage], quality: CGFloat) async throws -> [Data] {
        // One page that does not encode fails the import: a document with a
        // page silently missing would look complete.
        try pages.map { page -> Data in
            guard let jpeg = PlatformImage.from(page).jpg(quality: quality) else { throw ProcessingError.pageEncodingFailed }
            return jpeg
        }
    }

    @concurrent
    private static func processImages(at urls: [URL], config: ProcessingConfig) async throws -> URL {
        let document = try await PDFOCREngine.createSearchablePDF(fromImagesAt: urls,
                                                                       marker: config.processedMarker,
                                                                       version: config.ocrEngineVersion)
        guard document.pageCount > 0 else { throw ProcessingError.noPagesRendered }

        let filename = await FilenameGenerator.filename(reusing: nil)
        let documentUrl = try uniqueDestination(for: filename, in: config.destinationFolder)
        try document.writeAtomically(to: documentUrl)
        // The staged page images are deleted next, so the result must be readable and complete first.
        do {
            try verifyReadable(documentUrl, pageCount: document.pageCount)
        } catch {
            try? FileManager.default.removeItem(at: documentUrl)
            throw error
        }
        return documentUrl
    }

    @concurrent
    private static func processPdf(at url: URL, config: ProcessingConfig) async throws -> URL {
        // Validate only - the file is moved as-is, without re-encoding it
        // through PDFKit. Text layers for image-only PDFs are added later by
        // the untagged processing.
        guard let source = PDFDocument(url: url) else { throw ProcessingError.invalidPdf }

        let filename = await FilenameGenerator.filename(reusing: url.lastPathComponent)
        let documentUrl = try uniqueDestination(for: filename, in: config.destinationFolder)
        try copyVerified(from: url, to: documentUrl, pageCount: source.pageCount)
        return documentUrl
    }

    /// A hidden temp name next to `destination`: no `.pdf` extension, so no watcher sees it, and
    /// `.nosync`, so iCloud does not upload it.
    static func tempURL(beside destination: URL) -> URL {
        destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp.nosync")
    }

    /// Copies via a hidden temp file and renames it into place only once its bytes match the source.
    /// The caller deletes the source afterwards.
    static func copyVerified(from source: URL, to destination: URL, pageCount: Int) throws {
        let temp = tempURL(beside: destination)
        do {
            try FileManager.default.copyItem(at: source, to: temp)
            guard FileManager.default.contentsEqual(atPath: source.path, andPath: temp.path) else {
                throw ProcessingError.copyVerificationFailed
            }
            try verifyReadable(temp, pageCount: pageCount)
            try FileManager.default.moveItem(at: temp, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    static func verifyReadable(_ url: URL, pageCount: Int) throws {
        guard let reread = PDFDocument(url: url), reread.pageCount == pageCount, pageCount > 0 else {
            throw ProcessingError.copyVerificationFailed
        }
    }

    /// Moves a staged original into `folder`. If that fails, the original is renamed to `*.imported`
    /// instead: the document is already imported, and a file that stays in the staging folder under
    /// its old name would be imported again on every trigger.
    private static func retain(_ url: URL, in folder: URL) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: FileManager.default.uniqueFileURL(for: url.lastPathComponent, in: folder))
        } catch {
            Logger.documentProcessor.error("Could not retain original", metadata: ["error": "\(LogRedact.describe(error))"])
            do {
                try FileManager.default.moveItem(at: url, to: url.appendingPathExtension("imported"))
            } catch {
                Logger.documentProcessor.error("Could not mark original as imported", metadata: ["error": "\(LogRedact.describe(error))"])
            }
        }
    }

    /// Add an OCR text layer to the PDF at `url`.
    ///
    /// - Parameter force: Skips both guards and OCRs the document even if it
    ///   already carries a readable text layer (the manual action).
    /// - Returns: `true` if OCR ran successfully and the file was updated.
    ///   `false` if the file was skipped (already had text, already stamped by
    ///   this engine version, or could not be opened), if OCR was cancelled, or
    ///   if OCR failed.
    @concurrent
    static func addOcrTextLayer(at url: URL, config: ProcessingConfig, force: Bool = false) async -> Bool {
        guard let pdf = PDFDocument(url: url) else {
            Logger.ocrProcessing.debug("Could not open PDF", metadata: ["document": "\(LogRedact.token(url))"])
            return false
        }

        if !force {
            guard !PDFMetadata.hasTextLayer(pdf) else { return false }
            // A file stamped by this engine version or newer was already given
            // its chance; an older stamp (or none) earns one more attempt.
            if let version = PDFMetadata.processedEngineVersion(pdf, markerPrefix: config.processedMarker),
               version >= config.ocrEngineVersion {
                return false
            }
        }

        // The file is rewritten in place: only a current version without iCloud conflicts may be.
        // A refused file is skipped, not stamped, so a later pass retries it.
        do {
            try DocumentSafety.ensureRewritable(url)
        } catch {
            Logger.ocrProcessing.debug("Skipping OCR, document not safe to rewrite", metadata: ["document": "\(LogRedact.token(url))", "reason": "\(error)"])
            return false
        }

        Logger.ocrProcessing.info("OCR processing", metadata: ["document": "\(LogRedact.token(url))"])

        do {
            try await PDFOCREngine.addTextLayer(to: pdf, quality: config.pdfQuality, force: force)
            // A pass cancelled during OCR must not write the modified pdf -
            // a successor pass may already be reading the file.
            try Task.checkCancellation()
            // OCR takes seconds; a newer version or a conflict may have arrived meanwhile.
            try DocumentSafety.ensureRewritable(url)
            if !PDFMetadata.markAsProcessed(pdf, marker: config.processedMarker, version: config.ocrEngineVersion, writeTo: url) {
                Logger.ocrProcessing.error("Failed to write OCR result", metadata: ["document": "\(LogRedact.token(url))"])
                return false
            }
            Logger.ocrProcessing.info("OCR completed", metadata: ["document": "\(LogRedact.token(url))", "pageCount": "\(pdf.pageCount)"])
            return true
        } catch let error as DocumentSafetyError {
            // Refused right before the write: no stamp, a later pass retries.
            Logger.ocrProcessing.notice("OCR result not written, document not safe to rewrite", metadata: ["document": "\(LogRedact.token(url))", "reason": "\(error)"])
            return false
        } catch is CancellationError {
            // Partially-modified `pdf` is discarded without writing, so the
            // document is retried on the next pass.
            Logger.ocrProcessing.info("OCR cancelled", metadata: ["document": "\(LogRedact.token(url))"])
            return false
        } catch {
            // A cancelled pass can surface as an error other than
            // `CancellationError`; it must neither write the partially modified
            // pdf nor stamp a document that was merely interrupted.
            guard !Task.isCancelled else {
                Logger.ocrProcessing.info("OCR cancelled", metadata: ["document": "\(LogRedact.token(url))"])
                return false
            }
            Logger.ocrProcessing.error("OCR failed", metadata: [
                "document": "\(LogRedact.token(url))",
                "error": "\(LogRedact.describe(error))"
            ])
            // The failure stamp exists to stop the automatic sweep from looping.
            // A manual run must leave the file byte-identical instead, because
            // `pdf` may already hold partially replaced pages at this point.
            guard !force else { return false }
            guard (try? DocumentSafety.ensureRewritable(url)) != nil else { return false }
            _ = PDFMetadata.markAsProcessed(pdf, marker: config.processedMarker, version: config.ocrEngineVersion, writeTo: url)
            return false
        }
    }

    /// Extract the text of the first pages (the same subset the tagging form
    /// uses for its suggestions).
    @concurrent
    private static func extractText(from url: URL) async -> String? {
        guard let document = PDFDocument(url: url) else { return nil }
        var content = ""
        for pageIndex in 0..<min(document.pageCount, 3) {
            guard content.count < Document.analysedTextLength else { break }
            content += document.page(at: pageIndex)?.string ?? ""
        }
        return content.isEmpty ? nil : content
    }

    private static func uniqueDestination(for filename: String, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return FileManager.default.uniqueFileURL(for: filename, in: folder)
    }

    @available(iOS 26.0, macOS 26.0, *)
    private var contentExtractor: ContentExtractorStore {
        if let store = contentExtractorStorage as? ContentExtractorStore {
            return store
        }
        let store = ContentExtractorStore(cache: suggestionCache,
                                          neighbourFinder: neighbourFinder,
                                          visualNeighbourFinder: visualNeighbourFinder)
        contentExtractorStorage = store
        return store
    }

    private enum ProcessingError: Error, LogSafeError {
        case invalidPdf
        case noPagesRendered
        case pageEncodingFailed
        case copyVerificationFailed

        var logDescription: String { "\(self)" }
    }
}

// MARK: - Untagged pass queue

extension UntaggedProcessingResult {
    static let empty = UntaggedProcessingResult(ocrCount: 0, aiCacheCount: 0)
}

/// What one untagged pass works on.
private struct UntaggedRequest {
    var documents: [Document]
    var config: ProcessingConfig
    var ocr: Bool
    var aiContext: AIContext?

    /// Keeps every document either request named, in their first order, with the newer copy of
    /// each; the settings are the newer request's, since they were read last.
    mutating func merge(_ newer: Self) {
        let newerByID = Dictionary(newer.documents.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let knownIDs = Set(documents.map(\.id))
        documents = documents.map { newerByID[$0.id] ?? $0 } + newer.documents.filter { !knownIDs.contains($0.id) }
        config = newer.config
        ocr = newer.ocr
        aiContext = newer.aiContext
    }
}

/// One pass and the callers waiting for its result. Only ever touched on `DocumentProcessor`.
private final class UntaggedPass {
    let id = UUID()
    var request: UntaggedRequest
    var waiters: [UUID: CheckedContinuation<UntaggedProcessingResult, Never>] = [:]
    var task: Task<Void, Never>?

    init(request: UntaggedRequest) {
        self.request = request
    }
}
