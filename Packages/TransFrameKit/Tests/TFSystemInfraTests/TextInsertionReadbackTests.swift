import Foundation
import Testing
@testable import TFSystemInfra

@Suite("Text insertion read-back")
@MainActor
struct TextInsertionReadbackTests {
    @Test func replacesTheSelectedUTF16Range() {
        #expect(AccessibilityTextService.replacing(2..<4, in: "你好世界", with: "world") == "你好world")
        // AX ranges count UTF-16 units: the emoji is two of them.
        #expect(AccessibilityTextService.replacing(0..<2, in: "😀 hi", with: "x") == "x hi")
        #expect(AccessibilityTextService.replacing(5..<5, in: "hello", with: "!") == "hello!")
    }

    @Test func rejectsARangeOutsideTheField() {
        #expect(AccessibilityTextService.replacing(3..<9, in: "hello", with: "x") == nil)
    }

    @Test func toleratesLineEndingNormalization() {
        #expect(AccessibilityTextService.sameText("a\r\nb\rc", "a\nb\nc"))
        #expect(!AccessibilityTextService.sameText("a b", "a\nb"))
    }

    @Test func evaluatesReadbackAcrossExpectedUnchangedAndPartialResults() {
        #expect(AccessibilityTextService.evaluateReadback(before: "你好", expected: "hello", after: "hello") == .matched)
        #expect(AccessibilityTextService.evaluateReadback(before: "a\nb", expected: "a\nc", after: "a\r\nc") == .matched)
        #expect(AccessibilityTextService.evaluateReadback(before: "你好", expected: "hello", after: "你好") == .unchanged)
        #expect(AccessibilityTextService.evaluateReadback(before: "你好", expected: "hello", after: nil) == .unchanged)
        #expect(AccessibilityTextService.evaluateReadback(before: "你好", expected: "hello", after: "partial") == .changedUnexpectedly)
    }
}
