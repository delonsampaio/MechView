import CoreGraphics
import Foundation
import Testing
@testable import MechViewKit

@Suite("NormalizedBox and Pass2Result")
struct NormalizedBoxTests {
    private func decode(_ json: String) throws -> Pass2Result {
        try JSONDecoder().decode(Pass2Result.self, from: Data(json.utf8))
    }

    @Test func yComesBeforeX() throws {
        let box = try #require(NormalizedBox(array: [100, 200, 300, 400]))
        #expect(box.ymin == 100 && box.xmin == 200 && box.ymax == 300 && box.xmax == 400)
        let rect = box.pixelRect(in: CGSize(width: 1000, height: 2000))
        #expect(rect == CGRect(x: 200, y: 200, width: 200, height: 400))
    }

    @Test func acceptsFullFrameBounds() {
        #expect(NormalizedBox(array: [0, 0, 1000, 1000]) != nil)
    }

    @Test(arguments: [
        [Int](),
        [1, 2, 3],
        [1, 2, 3, 4, 5],
        [-1, 0, 500, 500],
        [0, -1, 500, 500],
        [0, 0, 1001, 500],
        [0, 0, 500, 1001],
        [300, 0, 300, 500],   // ymin == ymax
        [400, 0, 300, 500],   // ymin > ymax
        [0, 300, 500, 300],   // xmin == xmax
        [0, 400, 500, 300],   // xmin > xmax
    ])
    func rejectsDegenerate(array: [Int]) {
        #expect(NormalizedBox(array: array) == nil)
    }

    @Test func pass2NullBoxIsNotFound() throws {
        let result = try decode(#"{"found": false, "box_2d": null}"#)
        #expect(result.found == false)
        #expect(result.box2d == nil)
        #expect(result.validBox == nil)
    }

    @Test func pass2MissingBoxKeyDecodes() throws {
        let result = try decode(#"{"found": false}"#)
        #expect(result.box2d == nil)
        #expect(result.validBox == nil)
    }

    @Test func pass2ValidBoxAndLabel() throws {
        let result = try decode(#"{"found": true, "box_2d": [100, 200, 300, 400], "label": "left front pad"}"#)
        #expect(result.found)
        #expect(result.label == "left front pad")
        #expect(result.validBox == NormalizedBox(array: [100, 200, 300, 400]))
    }

    @Test func pass2FoundTrueButInvalidBoxHasNoValidBox() throws {
        for box in ["[300, 0, 300, 500]", "[0, 0, 1001, 500]", "[1, 2, 3]"] {
            let result = try decode(#"{"found": true, "box_2d": \#(box), "label": "x"}"#)
            #expect(result.found)
            #expect(result.validBox == nil)
        }
    }

    @Test(arguments: [#"["a", 1, 2, 3]"#, "[1.5, 2, 3, 4]", #""nope""#, "{}"])
    func pass2NonIntegerBoxDecodesToNilNotThrow(box: String) throws {
        let result = try decode(#"{"found": true, "box_2d": \#(box), "label": "x"}"#)
        #expect(result.found)
        #expect(result.box2d == nil)
        #expect(result.validBox == nil)
    }

    @Test func pass2UsesBox2dCodingKeyWhenEncoding() throws {
        let result = Pass2Result(found: true, box2d: [1, 2, 3, 4], label: "x")
        let json = try String(decoding: JSONEncoder().encode(result), as: UTF8.self)
        #expect(json.contains("\"box_2d\""))
        #expect(try decode(json) == result)
    }
}
