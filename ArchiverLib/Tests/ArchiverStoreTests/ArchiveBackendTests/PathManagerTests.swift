//
//  PDFProcessingTests.swift
//
//
//  Created by Julian Kahnert on 01.12.20.
//

import ArchiverModels
import Foundation
import PDFKit
import Testing

@testable import ArchiverStore

@MainActor
final class PathManagerTests {
    nonisolated static let tempFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    init() throws {
        try FileManager.default.createDirectory(at: Self.tempFolder, withIntermediateDirectories: true, attributes: nil)
    }

    deinit {
        // swiftlint:disable:next force_try
        try! FileManager.default.removeItem(at: Self.tempFolder)
    }

    #if os(macOS)
    @Test(.disabled("Currently not working"))
    func archiveChangeMacOS() async throws {
        let currentArchiveFolder = Self.tempFolder.appendingPathComponent("CurrentArchive")
        try FileManager.default.createDirectory(at: currentArchiveFolder, withIntermediateDirectories: true, attributes: nil)
//        try PathManager.shared.setArchiveUrl(with: .local(currentArchiveFolder))

        let archiveUrl = try await PathManager.shared.getArchiveUrl()

        // folders that should be copied
        try FileManager.default.createDirectory(at: archiveUrl.appendingPathComponent("untagged"), withIntermediateDirectories: true, attributes: nil)
        try FileManager.default.createDirectory(at: archiveUrl.appendingPathComponent("2020"), withIntermediateDirectories: true, attributes: nil)
        try FileManager.default.createDirectory(at: archiveUrl.appendingPathComponent("2019"), withIntermediateDirectories: true, attributes: nil)
        try FileManager.default.createDirectory(at: archiveUrl.appendingPathComponent("2018"), withIntermediateDirectories: true, attributes: nil)
        // folders that should not be copied
        try FileManager.default.createDirectory(at: archiveUrl.appendingPathComponent("inbox"), withIntermediateDirectories: true, attributes: nil)
        try FileManager.default.createDirectory(at: archiveUrl.appendingPathComponent("test"), withIntermediateDirectories: true, attributes: nil)

        let type = StorageType.local(Self.tempFolder.appendingPathComponent("NewArchive"))

        let newArchiveUrl = try type.getArchiveUrl()
        try FileManager.default.createFolderIfNotExists(newArchiveUrl)

        try await PathManager.shared.setArchiveUrl(with: type)

        let urls = try FileManager.default.contentsOfDirectory(at: newArchiveUrl, includingPropertiesForKeys: nil, options: [])
        #expect(urls.contains(where: { $0.lastPathComponent == "untagged" }))
        #expect(urls.contains(where: { $0.lastPathComponent == "2020" }))
        #expect(urls.contains(where: { $0.lastPathComponent == "2019" }))
        #expect(urls.contains(where: { $0.lastPathComponent == "2018" }))

        #expect(urls.contains(where: { $0.lastPathComponent == "inbox" }) == false)
        #expect(urls.contains(where: { $0.lastPathComponent == "test" }) == false)
    }
    #endif

    #if !os(macOS)
    @Test
    func pdfInput() async throws {
        let currentArchiveFolder = Self.tempFolder.appendingPathComponent("CurrentArchive")
        try FileManager.default.createDirectory(at: currentArchiveFolder, withIntermediateDirectories: true, attributes: nil)

        // Set initial archive path
        try await PathManager.shared.setArchiveUrl(with: .local(currentArchiveFolder))

        let archiveUrl = try await PathManager.shared.getArchiveUrl()

        // folders that should be copied
        try FileManager.default.createDirectory(at: archiveUrl.appendingPathComponent("untagged"), withIntermediateDirectories: true, attributes: nil)
        try FileManager.default.createDirectory(at: archiveUrl.appendingPathComponent("2020"), withIntermediateDirectories: true, attributes: nil)
        try FileManager.default.createDirectory(at: archiveUrl.appendingPathComponent("2019"), withIntermediateDirectories: true, attributes: nil)
        try FileManager.default.createDirectory(at: archiveUrl.appendingPathComponent("2018"), withIntermediateDirectories: true, attributes: nil)
        // empty folders hold no documents and are not moved; only folders with documents are
        for folder in ["untagged", "2020", "2019", "2018"] {
            try Data(folder.utf8).write(to: archiveUrl.appendingPathComponent(folder).appendingPathComponent("doc.pdf"))
        }
        // folders that should not be copied
        try FileManager.default.createDirectory(at: archiveUrl.appendingPathComponent("inbox"), withIntermediateDirectories: true, attributes: nil)
        try FileManager.default.createDirectory(at: archiveUrl.appendingPathComponent("test"), withIntermediateDirectories: true, attributes: nil)

        let type = StorageType.local(Self.tempFolder.appendingPathComponent("NewArchive"))

        let newArchiveUrl = try type.getArchiveUrl()

        try FileManager.default.createFolderIfNotExists(newArchiveUrl)

        try await PathManager.shared.setArchiveUrl(with: type)

        let urls = try FileManager.default.contentsOfDirectory(at: newArchiveUrl, includingPropertiesForKeys: nil, options: [])
        print(urls)
        #expect(urls.contains(where: { $0.lastPathComponent == "untagged" }))
        #expect(urls.contains(where: { $0.lastPathComponent == "2020" }))
        #expect(urls.contains(where: { $0.lastPathComponent == "2019" }))
        #expect(urls.contains(where: { $0.lastPathComponent == "2018" }))

        #expect(urls.contains(where: { $0.lastPathComponent == "inbox" }) == false)
        #expect(urls.contains(where: { $0.lastPathComponent == "test" }) == false)
    }
    #endif
}
