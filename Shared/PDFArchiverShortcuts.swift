//
//  PDFArchiverShortcuts.swift
//  PDFArchiver
//
//  Created by Julian Kahnert on 14.03.26.
//

import AppIntents
import Shared
import SwiftUI

struct PDFArchiverShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ScanDocument(),
            phrases: [
                "Scan with \(.applicationName)",
                "Scan a document with \(.applicationName)",
                "Scanne mit \(.applicationName)",
                "Dokument scannen mit \(.applicationName)"
            ],
            shortTitle: "Scan",
            systemImageName: "doc.viewfinder"
        )
        AppShortcut(
            intent: ScanAndShareDocument(),
            phrases: [
                "Scan and share with \(.applicationName)",
                "Scanne und teile mit \(.applicationName)"
            ],
            shortTitle: "Scan & Share",
            systemImageName: "doc.viewfinder.fill"
        )
        AppShortcut(
            intent: OpenDocument(),
            phrases: [
                "Open a document in \(.applicationName)",
                "Open \(\.$document) in \(.applicationName)",
                "Show \(\.$document) in \(.applicationName)",
                "Öffne ein Dokument in \(.applicationName)",
                "Öffne \(\.$document) in \(.applicationName)",
                "Zeige \(\.$document) in \(.applicationName)"
            ],
            shortTitle: "Open Document",
            systemImageName: "doc"
        )
    }
}

extension View {
    /// Tells the system which documents the "Open <document>" phrase can name, whenever the suggested set changes.
    func refreshesShortcutParameters() -> some View {
        task {
            PDFArchiverShortcuts.updateAppShortcutParameters()
            for await _ in NotificationCenter.default.notifications(named: .suggestedDocumentsDidChange) {
                PDFArchiverShortcuts.updateAppShortcutParameters()
            }
        }
    }
}
