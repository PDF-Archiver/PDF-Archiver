import Foundation
import Shared
import Testing

struct DeepLinkTests {
    private func url(_ string: String) throws -> URL {
        try #require(URL(string: string))
    }

    @Test
    func aDocumentURLIsParsed() throws {
        #expect(try DeepLink.documentID(from: url("pdfarchiver://documents/42")) == 42)
    }

    @Test
    func aNegativeIDIsParsed() throws {
        // path-hashed IDs may be negative
        #expect(try DeepLink.documentID(from: url("pdfarchiver://documents/-42")) == -42)
        #expect(DeepLink.documentID(from: DeepLink.documentURL(for: -7)) == -7)
    }

    @Test
    func widgetURLsAreNoDocumentURLs() {
        #expect(DeepLink.documentID(from: DeepLink.tag.url) == nil)
        #expect(DeepLink.documentID(from: DeepLink.scan.url) == nil)
    }

    @Test
    func anotherHostIsNoDocumentURL() throws {
        #expect(try DeepLink.documentID(from: url("pdfarchiver://settings/42")) == nil)
    }

    @Test
    func aNonNumericIDIsRejected() throws {
        #expect(try DeepLink.documentID(from: url("pdfarchiver://documents/abc")) == nil)
    }

    @Test
    func theDocumentURLRoundTrips() {
        #expect(DeepLink.documentID(from: DeepLink.documentURL(for: 123)) == 123)
    }
}
