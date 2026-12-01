import ArchiverModels
import Foundation
import Testing

@testable import ArchiverFeatures

struct SpotlightIndexPlanTests {
    private func document(_ id: Int, _ specification: String) -> Document {
        let name = "2024-01-01--\(specification)__tag.pdf"
        return Document(
            id: id,
            rootKey: "test",
            url: URL(filePath: "/Archive/2024/\(name)"),
            date: Date(timeIntervalSince1970: 0),
            specification: specification,
            tags: ["tag"],
            isTagged: true,
            sizeInBytes: 1,
            downloadStatus: 1
        )
    }

    @Test
    func theFirstSyncStartsFromAnEmptyIndex() {
        let plan = SpotlightIndexPlan.make(previous: nil, documents: [document(1, "a"), document(2, "b")])
        #expect(plan.deletesAll)
        #expect(plan.changedDocuments.count == 2)
    }

    @Test
    func laterSyncsOnlyTouchChangesAndRemovals() {
        let first = SpotlightIndexPlan.make(previous: nil, documents: [document(1, "a"), document(2, "b"), document(3, "c")])
        let plan = SpotlightIndexPlan.make(previous: first.fingerprints, documents: [document(1, "a"), document(2, "renamed")])
        #expect(!plan.deletesAll)
        #expect(plan.removedIDs == ["3"])
        #expect(plan.changedDocuments.map(\.id) == [2])
    }
}
