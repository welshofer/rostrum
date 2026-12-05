import Foundation
import Testing
import LecternIR

@Suite("LecternIR")
struct LecternIRTests {
    @Test("a lectern.deck/1 document decodes, and round-trips through Codable")
    func decode() throws {
        let json = #"""
        {"meta": {"title": "Q3"}, "slides": [
          {"id": "s1", "layout": "title", "title": "Q3 Review", "body": {"subtitle": "Numbers"}},
          {"id": "s2", "layout": "bullets", "title": "Wins", "body": {"bullets": [{"text": "Revenue", "subBullets": ["up 12%"]}]}}
        ]}
        """#
        let deck = try JSONDecoder().decode(DeckIR.self, from: Data(json.utf8))
        #expect(deck.irVersion == DeckIR.currentVersion)
        #expect(deck.slides.map(\.kind) == [.title, .bullets])
        #expect(deck.slides[1].body?.bullets?.first?.subBullets == ["up 12%"])
        let again = try JSONDecoder().decode(DeckIR.self, from: JSONEncoder().encode(deck))
        #expect(again == deck)
    }

    @Test("slides sent as a string holding JSON still decode")
    func doubleEncoded() throws {
        let json = #"{"meta": {"title": "x"}, "slides": "[{\"id\": \"a\", \"layout\": \"quote\"}]"}"#
        let deck = try JSONDecoder().decode(DeckIR.self, from: Data(json.utf8))
        #expect(deck.slides.first?.kind == .quote)
    }

    @Test("a real slides array with a nested schema error reports the nested error rather than String typeMismatch")
    func invalidSlideInsideRealArrayPreservesNestedDecodingError() throws {
        // 1. Missing required key `id` inside slides[0].
        let missingIdJSON = #"{"meta": {"title": "Q3"}, "slides": [{"layout": "title"}]}"#
        do {
            _ = try JSONDecoder().decode(DeckIR.self, from: Data(missingIdJSON.utf8))
            Issue.record("expected DecodingError for missing slide id")
        } catch let DecodingError.keyNotFound(key, context) {
            #expect(key.stringValue == "id")
            #expect(context.codingPath.map(\.stringValue).contains("slides"))
        } catch {
            Issue.record("expected DecodingError.keyNotFound(id), got \(error)")
        }

        // 2. Wrong nested field type (`body` as integer) inside slides[0].
        let wrongBodyJSON = #"{"meta": {"title": "Q3"}, "slides": [{"id": "s1", "layout": "title", "body": 42}]}"#
        do {
            _ = try JSONDecoder().decode(DeckIR.self, from: Data(wrongBodyJSON.utf8))
            Issue.record("expected DecodingError for wrong slide body type")
        } catch let DecodingError.typeMismatch(_, context) {
            let path = context.codingPath.map(\.stringValue)
            #expect(path.contains("slides"))
            #expect(path.contains("body"), "expected nested body path, got \(path)")
        } catch {
            Issue.record("expected nested DecodingError.typeMismatch on body, got \(error)")
        }

        // 3. Malformed double-encoded stringified slides array still emits the quoted-string diagnostic.
        let malformedStringJSON = #"{"meta": {"title": "Q3"}, "slides": "[{\"id\": bad}]"}"#
        do {
            _ = try JSONDecoder().decode(DeckIR.self, from: Data(malformedStringJSON.utf8))
            Issue.record("expected DecodingError.dataCorrupted for malformed stringified slides")
        } catch let DecodingError.dataCorrupted(context) {
            #expect(context.debugDescription.contains("real JSON array"))
        } catch {
            Issue.record("expected DecodingError.dataCorrupted, got \(error)")
        }
    }

    @Test("double-encoded sections decode and nested errors inside double-encoded slides preserve path and underlyingError")
    func doubleEncodedSectionsAndNestedSlideErrorsPreserveDetails() throws {
        // 1. Double-encoded `sections` rescues into `[IRSection]` instead of dropping to `nil`.
        let doubleSectionsJSON = #"{"meta": {"title": "Q3"}, "sections": "[{\"id\": \"sec-1\", \"title\": \"Intro\", \"slideIds\": [\"s1\"]}]", "slides": [{"id": "s1", "layout": "title"}]}"#
        let deck = try JSONDecoder().decode(DeckIR.self, from: Data(doubleSectionsJSON.utf8))
        #expect(deck.sections == [IRSection(id: "sec-1", title: "Intro", slideIds: ["s1"])])

        // Tolerant fallback: null or unrecoverable `sections` still decode as nil.
        let nullSectionsJSON = #"{"meta": {"title": "Q3"}, "sections": null, "slides": [{"id": "s1", "layout": "title"}]}"#
        #expect(try JSONDecoder().decode(DeckIR.self, from: Data(nullSectionsJSON.utf8)).sections == nil)
        let garbageSectionsJSON = #"{"meta": {"title": "Q3"}, "sections": "not json", "slides": [{"id": "s1", "layout": "title"}]}"#
        #expect(try JSONDecoder().decode(DeckIR.self, from: Data(garbageSectionsJSON.utf8)).sections == nil)

        // 2. Missing required key inside double-encoded `slides` preserves field name, path, and underlyingError.
        let missingLayoutJSON = #"{"meta": {"title": "Q3"}, "slides": "[{\"id\": \"s1\"}]"}"#
        do {
            _ = try JSONDecoder().decode(DeckIR.self, from: Data(missingLayoutJSON.utf8))
            Issue.record("expected DecodingError.dataCorrupted for missing layout in double-encoded slides")
        } catch let DecodingError.dataCorrupted(context) {
            #expect(context.debugDescription.contains("layout"))
            #expect(context.debugDescription.contains("[0]"))
            #expect(context.debugDescription.contains("real JSON array"))
            if case let DecodingError.keyNotFound(missingKey, _)? = context.underlyingError {
                #expect(missingKey.stringValue == "layout")
            } else {
                Issue.record("expected underlyingError DecodingError.keyNotFound(layout), got \(String(describing: context.underlyingError))")
            }
        } catch {
            Issue.record("expected DecodingError.dataCorrupted, got \(error)")
        }

        // 3. Wrong nested field type inside double-encoded `slides` preserves nested path and underlyingError.
        let wrongBodyJSON = #"{"meta": {"title": "Q3"}, "slides": "[{\"id\": \"s1\", \"layout\": \"title\", \"body\": 42}]"}"#
        do {
            _ = try JSONDecoder().decode(DeckIR.self, from: Data(wrongBodyJSON.utf8))
            Issue.record("expected DecodingError.dataCorrupted for wrong body type in double-encoded slides")
        } catch let DecodingError.dataCorrupted(context) {
            #expect(context.debugDescription.contains("[0].body"))
            #expect(context.debugDescription.contains("real JSON array"))
            if case DecodingError.typeMismatch? = context.underlyingError {
                // expected
            } else {
                Issue.record("expected underlyingError DecodingError.typeMismatch, got \(String(describing: context.underlyingError))")
            }
        } catch {
            Issue.record("expected DecodingError.dataCorrupted, got \(error)")
        }

        // 4. Null value for non-optional field inside double-encoded `slides` preserves nested path and valueNotFound underlyingError.
        let nullIdJSON = #"{"meta": {"title": "Q3"}, "slides": "[{\"id\": null, \"layout\": \"title\"}]"}"#
        do {
            _ = try JSONDecoder().decode(DeckIR.self, from: Data(nullIdJSON.utf8))
            Issue.record("expected DecodingError.dataCorrupted for null slide id in double-encoded slides")
        } catch let DecodingError.dataCorrupted(context) {
            #expect(context.debugDescription.contains("[0].id"))
            #expect(context.debugDescription.contains("real JSON array"))
            if case DecodingError.valueNotFound? = context.underlyingError {
                // expected
            } else {
                Issue.record("expected underlyingError DecodingError.valueNotFound, got \(String(describing: context.underlyingError))")
            }
        } catch {
            Issue.record("expected DecodingError.dataCorrupted, got \(error)")
        }

        // 5. Malformed stringified JSON still carries both 'real JSON array' hint and non-nil underlyingError.
        let malformedStringJSON = #"{"meta": {"title": "Q3"}, "slides": "[{\"id\": bad}]"}"#
        do {
            _ = try JSONDecoder().decode(DeckIR.self, from: Data(malformedStringJSON.utf8))
            Issue.record("expected DecodingError.dataCorrupted for malformed stringified slides")
        } catch let DecodingError.dataCorrupted(context) {
            #expect(context.debugDescription.contains("real JSON array"))
            #expect(context.underlyingError != nil)
        } catch {
            Issue.record("expected DecodingError.dataCorrupted, got \(error)")
        }
    }

    @Test("every known layout name round-trips")
    func vocabulary() {
        for kind in SlideLayoutKind.knownCases { #expect(SlideLayoutKind(kind.name) == kind) }
        #expect(SlideLayoutKind("novel") == .unknown("novel"))
    }
}

@Suite struct AdvancedTableIRTests {
    @Test func additiveFieldsRoundTripAndOldPayloadStaysSmall() throws {
        let old = Data(#"{"headers":["ID","Value"],"rows":[["A","1"]]}"#.utf8)
        let plain = try JSONDecoder().decode(IRTable.self, from: old)
        #expect(plain.headerRowCount == 1 && plain.grid == [["ID", "Value"], ["A", "1"]])
        let keys = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any])
        #expect(Set(keys.keys) == ["headers", "rows"])
        let table = IRTable(headers: ["Group", "Measures", ""], rows: [["A", "1", "2"]],
            additionalHeaders: [["", "Before", "After"]],
            merges: [.init(row: 0, column: 0, rowSpan: 2, columnSpan: 1), .init(row: 0, column: 1, rowSpan: 1, columnSpan: 2)],
            textDirections: [.init(row: 0, column: 0, direction: .vertical270)])
        let copy = try JSONDecoder().decode(IRTable.self, from: JSONEncoder().encode(table))
        #expect(copy == table && copy.headerRowCount == 2 && copy.grid.count == 3)
        let body = Body(panels: [.init(heading: "First", detail: "Words")])
        #expect(try JSONDecoder().decode(Body.self, from: JSONEncoder().encode(body)) == body)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(IRTableTextDirection.self, from: Data(#"{"row":0,"column":0,"direction":"arbitrary"}"#.utf8))
        }
    }
}
