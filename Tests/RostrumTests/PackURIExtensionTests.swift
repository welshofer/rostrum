import Foundation
import Testing
@testable import Rostrum

@Suite struct PackURIExtensionTests {
    @Test func packageRelsAndOPCExtensionsMatchECMA376() throws {
        #expect(PackURI.packageRels.ext == "rels")
        #expect(PackURI("/_rels/.RELS").ext == "rels")
        #expect(PackURI("/ppt/slides/slide1.XML").ext == "xml")
        #expect(PackURI("/ppt/slides/_rels/slide1.xml.rels").ext == "rels")
        #expect(PackURI("/ppt/slides/noext").ext == "")
        #expect(PackURI("/ppt/slides/trailing.").ext == "")
        #expect(PackURI("/").ext == "")
        #expect(try ContentTypesMap().contentType(for: PackURI.packageRels) == ContentType.opcRelationships)
    }
}
