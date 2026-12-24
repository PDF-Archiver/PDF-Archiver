//
//  UntaggedDocumentList.swift
//  ArchiverLib
//
//  Created by Julian Kahnert on 13.07.25.
//

import ArchiverDatabase
import ArchiverModels
import ComposableArchitecture
import Shared
import SQLiteData
import SwiftUI

@Reducer
struct UntaggedDocumentList {
    @ObservableState
    struct State: Equatable {
        @FetchAll(Document.inbox) var documents: [Document]
        @Shared(.selectedDocumentId) var selectedDocumentId: Int?
        @Shared(.premiumStatus) var premiumStatus: PremiumStatus = .loading
        @Shared(.freeDocumentsFiled) var freeDocumentsFiled: Int
        @Presents var documentDetails: DocumentDetails.State?
        /// Shows the paywall although free documents remain.
        var isPaywallRequested = false

        var isPaywallShown: Bool {
            FreeTier.isLimitReached(premiumStatus: premiumStatus, filed: freeDocumentsFiled)
                || (premiumStatus == .inactive && isPaywallRequested)
        }

        /// nil unless the user is known to have no premium.
        var freeDocumentsRemaining: Int? {
            guard premiumStatus == .inactive else { return nil }
            return FreeTier.remainingDocuments(filed: freeDocumentsFiled)
        }
    }

    enum Action {
        case selectionChanged(Int?)
        case documentDetails(PresentationAction<DocumentDetails.Action>)
        case delegate(Delegate)
        case onActivatePremiumButtonTapped

        enum Delegate {
            case onCancelIapButtonTapped
            case onIapPurchaseCompleted
        }
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .documentDetails:
                return .none

            case .selectionChanged(let documentId):
                state.$selectedDocumentId.withLock { $0 = documentId }
                guard let documentId,
                      let document = state.documents.first(where: { $0.id == documentId }) else {
                    state.documentDetails = nil
                    return .none
                }
                state.documentDetails = .init(document: document)
                return .run { send in
                    await send(.documentDetails(.presented(.updateShowInspector(true))))
                }

            case .delegate:
                return .none

            case .onActivatePremiumButtonTapped:
                state.isPaywallRequested = true
                return .none
            }
        }
        .ifLet(\.$documentDetails, action: \.documentDetails) {
            DocumentDetails()
        }
    }
}

struct UntaggedDocumentListView: View {
    @Bindable var store: StoreOf<UntaggedDocumentList>

    var body: some View {
        Group {
            #if os(macOS)
            if store.documents.isEmpty {
                ContentUnavailableView(String(localized: "No document", bundle: #bundle),
                                       systemImage: "checkmark.seal",
                                       description: Text("Congratulations! All documents are tagged. 🎉", bundle: #bundle))
            } else {
                List(store.documents, selection: Binding(get: { store.selectedDocumentId }, set: { store.send(.selectionChanged($0)) })) { document in
                    Text(document.url.lastPathComponent)
                        .tag(document.id)
                }
                .alternatingRowBackgrounds()
            }
            #else
            if store.isPaywallShown {
                IAPView(onCancel: {
                    store.send(.delegate(.onCancelIapButtonTapped))
                }, onPurchaseCompleted: {
                    store.send(.delegate(.onIapPurchaseCompleted))
                })
            } else if store.documents.isEmpty {
                ContentUnavailableView(String(localized: "No document", bundle: #bundle),
                                       systemImage: "checkmark.seal",
                                       description: Text("Congratulations! All documents are tagged. 🎉", bundle: #bundle))
            } else {
                List(store.documents, selection: Binding(get: { store.selectedDocumentId }, set: { store.send(.selectionChanged($0)) })) { document in
                    Text(document.url.lastPathComponent)
                        .tag(document.id)
                }
            }
            #endif
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // Removed, not hidden: with premium the note never comes back, so its space must not stay.
            if let remaining = store.freeDocumentsRemaining, !store.isPaywallShown {
                FreeDocumentsNote(remaining: remaining) {
                    store.send(.onActivatePremiumButtonTapped)
                }
            }
        }
        #if os(macOS)
        .sheet(isPresented: .init(get: { store.isPaywallShown }, set: { _ in }), content: {
            IAPView(onCancel: {
                store.send(.delegate(.onCancelIapButtonTapped))
            }, onPurchaseCompleted: {
                store.send(.delegate(.onIapPurchaseCompleted))
            })
            .presentationSizing(.fitted)
        })
        #endif
        .sensoryFeedback(.selection, trigger: store.selectedDocumentId)
        .documentDetailsDestination(item: $store.scope(\.$documentDetails, action: \.documentDetails))
    }
}

private struct FreeDocumentsNote: View {
    let remaining: Int
    let onActivatePremium: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                content
            }
            VStack(spacing: 2) {
                content
            }
        }
        .font(.footnote)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    @ViewBuilder
    private var content: some View {
        Text("\(remaining) of \(FreeTier.documentLimit) free documents left", bundle: #bundle)
            .foregroundStyle(.secondary)
        Button(String(localized: "Activate premium", bundle: #bundle)) {
            onActivatePremium()
        }
        #if os(macOS)
        .buttonStyle(.link)
        #endif
    }
}

#Preview {
    NavigationStack {
        UntaggedDocumentListView(
            store: Store(initialState: UntaggedDocumentList.State()) {
                UntaggedDocumentList()
                    ._printChanges()
            }
        )
    }
}

#Preview("Free documents left") {
    @Shared(.premiumStatus) var premiumStatus = PremiumStatus.loading
    NavigationStack {
        UntaggedDocumentListView(
            store: Store(initialState: UntaggedDocumentList.State()) {
                UntaggedDocumentList()
            }
        )
    }
    .onAppear { $premiumStatus.withLock { $0 = .inactive } }
}

#Preview("Free documents note") {
    VStack(spacing: 0) {
        FreeDocumentsNote(remaining: 3, onActivatePremium: {})
        FreeDocumentsNote(remaining: 2, onActivatePremium: {})
        FreeDocumentsNote(remaining: 1, onActivatePremium: {})
    }
}
