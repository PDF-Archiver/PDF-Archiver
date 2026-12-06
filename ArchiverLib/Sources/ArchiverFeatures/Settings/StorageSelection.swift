//
//  StorageSelection.swift
//  ArchiverLib
//
//  Created by Julian Kahnert on 30.06.25.
//

import ArchiverModels
import ArchiverStore
import ComposableArchitecture
import Logging
import Shared
import SwiftUI
import UniformTypeIdentifiers

@Reducer
struct StorageSelection {

    @ObservableState
    struct State: Equatable {
        @Shared(.archivePathType) var selectedArchiveType: StorageType?
        var showDocumentPicker = false
        var isProcessing = false
    }

    enum Action: BindableAction, Equatable {
        case binding(BindingAction<State>)
        case onStorageTypeTapped(StorageSelectionType)
        case moveToStorageTypeStart(StorageType)
        case moveToStorageTypeEndWithNew(StorageType?)
    }

    @Dependency(\.archiveStore) var archiveStore
    @Dependency(\.userDefaultsManager) var userDefaultsManager
    @Dependency(\.notificationCenter) var notificationCenter

    var body: some ReducerOf<Self> {
        BindingReducer()
        Reduce { state, action in
            switch action {
//            case .binding(\.selectedArchiveType):
//                userDefaultsManager.setArchivePathType(state.selectedArchiveType)
//                return .none

            case .binding:
                return .none

            case .onStorageTypeTapped(let type):
                // Selecting the active type again would only move the archive onto itself.
                if type != .local, type == state.selectedArchiveType.getPath().selectionType {
                    return .none
                }
                switch type {
                case .iCloudDrive:
                    return .send(.moveToStorageTypeStart(.iCloudDrive))

                #if !os(macOS)
                case .appContainer:
                    return .send(.moveToStorageTypeStart(.appContainer))
                #endif

                case .local:
                    state.showDocumentPicker = true
                }
                return .none

            case .moveToStorageTypeStart(let type):
                // A switch is already running: its end resets `isProcessing`, not this tap.
                guard !state.isProcessing else { return .none }
                state.isProcessing = true

                return .run { send in
                    do {
                        try await archiveStore.setArchiveStorageType(type)
                        await send(.moveToStorageTypeEndWithNew(type))
                    } catch {
                        await notificationCenter.postAlert(error)
                        if (error as? StorageSwitchError) == .switchInProgress { return }
                        await send(.moveToStorageTypeEndWithNew(nil))
                    }
                }

            case .moveToStorageTypeEndWithNew(let type):
                state.isProcessing = false

                if let type {
                    state.$selectedArchiveType.withLock { $0 = type }
                }
                return .none
            }
        }
    }
}

struct StorageSelectionView: View {
    @Bindable var store: StoreOf<StorageSelection>

    var body: some View {
        Form {
            let activeType = store.selectedArchiveType.getPath()
            Section(footer: activeType.selectionType.descriptionView) {
                // The binding reads the stored type, so cancelling the folder picker keeps the previous selection.
                Picker(selection: Binding(
                    get: { activeType.selectionType },
                    set: { store.send(.onStorageTypeTapped($0)) }
                )) {
                    ForEach(StorageSelectionType.allCases, id: \.rawValue) { storageType in
                        Label {
                            Text(storageType.title, bundle: #bundle)
                        } icon: {
                            Image(systemName: storageType.icon)
                        }
                        .tag(storageType)
                    }
                } label: {
                    Text("Storage", bundle: #bundle)
                }
                #if os(macOS)
                // with its label, a grouped form puts the radio buttons in one row next to it;
                // without it, each option gets a row of its own
                .pickerStyle(.radioGroup)
                .labelsHidden()
                #else
                .pickerStyle(.inline)
                // the section footer already names the active option, the title row only adds noise
                .labelsHidden()
                #endif

                if case .local(let url) = activeType {
                    LabeledContent {
                        Text(url.lastPathComponent)
                    } label: {
                        Text("Folder", bundle: #bundle)
                    }
                }
            }
            HStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(Color.tertiaryLabelAsset)

                Text("PDF Archiver is not a backup solution. Please make backups of the archived PDFs regularly.", bundle: #bundle)
                    .foregroundStyle(Color.secondaryLabelAsset)
                    .font(.footnote)
            }
            .fileImporter(isPresented: $store.showDocumentPicker, allowedContentTypes: [UTType.folder], onCompletion: { result in
                switch result {
                case .success(let url):
                    // Securely access the URL to save a bookmark
                    guard url.startAccessingSecurityScopedResource() else {
                        // Handle the failure here.
                        return
                    }
                    store.send(.moveToStorageTypeStart(.local(url)))

                case .failure(let error):
                    Logger.settings.faultAndAssert("Failed to import a local folder", metadata: ["error": "\(LogRedact.describe(error))"])
                    NotificationCenter.default.postAlert(error)
                }
                store.showDocumentPicker = false
            })
        }
        #if !os(macOS)
        .padding()
        #endif
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .disabled(store.isProcessing)
        .overlay {
            if store.isProcessing {
                Color.black.opacity(0.3)
                    .ignoresSafeArea()

                VStack(spacing: 16) {
                    ProgressView()
                        .scaleEffect(1.5)
                    Text("Migrating documents...", bundle: #bundle)
                        .font(.headline)
                        .foregroundStyle(.primary)
                }
                .padding(32)
                .background(.regularMaterial)
                .cornerRadius(16)
            }
        }
    }
}

enum StorageSelectionType: String, CaseIterable {
    case iCloudDrive
    #if !os(macOS)
    case appContainer
    #endif
    case local

    private static let appleDocumentationURL = URL(string: "https://support.apple.com/en-us/HT210598")!

    var title: LocalizedStringKey {
        switch self {
        case .iCloudDrive:
            return "iCloud Drive"

        #if !os(macOS)
        case .appContainer:
            return "Local"
        #endif

        case .local:
            return "Folder"
        }
    }

    var icon: String {
        switch self {
        case .iCloudDrive:
            return "icloud"

        #if !os(macOS)
        case .appContainer:
            return "iphone"
        #endif

        case .local:
            return "folder"
        }
    }

    @ViewBuilder
    var descriptionView: some View {
        switch self {
        case .iCloudDrive:
            Text("Synchronized - Your documents are stored in iCloud Drive. They are available to you on all devices with the same iCloud account, e.g. iPhone, iPad and Mac.", bundle: #bundle)

        #if !os(macOS)
        case .appContainer:
            VStack(alignment: .leading) {
                Text("Not synchronized - your documents are only stored locally in this app. They can be transferred via the Finder on a Mac, for example.", bundle: #bundle)
                Link("https://support.apple.com/en-us/HT210598", destination: Self.appleDocumentationURL)
            }
            // A `Link` ignores the footer's implicit text style and would render at body size.
            .font(.footnote)
        #endif

        case .local:
            Text("Your documents are stored in a folder you choose, e.g. in iCloud Drive, on an external drive or in a shared folder. Synchronization is handled by the folder's provider.", bundle: #bundle)
        }
    }
}

extension StorageType {
    /// The row of the storage selection that stands for this type, folder URL dropped.
    var selectionType: StorageSelectionType {
        switch self {
        case .iCloudDrive:
            return .iCloudDrive

        #if !os(macOS)
        case .appContainer:
            return .appContainer
        #endif

        case .local:
            return .local
        }
    }

    var title: LocalizedStringKey {
        selectionType.title
    }
}

#Preview("StorageSelection", traits: .fixedLayout(width: 800, height: 600)) {
    StorageSelectionView(
        store: Store(initialState: StorageSelection.State()) {
            StorageSelection()
                ._printChanges()
        }
    )
}
