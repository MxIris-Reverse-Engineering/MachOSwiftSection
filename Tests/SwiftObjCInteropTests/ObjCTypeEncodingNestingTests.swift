import Foundation
import Testing
@_spi(Internals) @testable import SwiftObjCInterop

/// A type encoding nesting deeper than any declaration spells — a malformed
/// binary's method or property type. The reader recursed once per level, and
/// ten thousand `^`s ran the thread out of stack, taking the host with it
/// (2026-11-29 codebase audit, finding 13).
@Suite
struct ObjCTypeEncodingNestingTests {
    @Test func aPointerChainNestingPastTheLimitReadsAsNoType() async {
        await #expect(processExitsWith: .success) {
            let encoding = String(repeating: "^", count: 200_000) + "i"
            exit(ObjCTypeEncodingParser.type(from: encoding) == nil ? EXIT_SUCCESS : 2)
        }
    }

    @Test func nestedArraysAndBlocksPastTheLimitReadAsNoType() async {
        await #expect(processExitsWith: .success) {
            let arrays = String(repeating: "[1", count: 200_000) + "i" + String(repeating: "]", count: 200_000)
            let blocks = String(repeating: "@?<", count: 200_000) + "v" + String(repeating: "@?>", count: 200_000)
            let isRejected = ObjCTypeEncodingParser.type(from: arrays) == nil
                && ObjCTypeEncodingParser.methodType(from: "v16@0:8" + blocks) == nil
            exit(isRejected ? EXIT_SUCCESS : 2)
        }
    }

    @Test func nestingWithinTheLimitStillReads() {
        let depth = ObjCTypeEncodingParser.maximumNestingDepth
        var expected = ObjCEncodedType.int
        for _ in 0 ..< depth {
            expected = .pointer(expected, isConst: false)
        }
        #expect(ObjCTypeEncodingParser.type(from: String(repeating: "^", count: depth) + "i") == expected)
        #expect(ObjCTypeEncodingParser.type(from: String(repeating: "^", count: depth + 1) + "i") == nil)
    }
}
