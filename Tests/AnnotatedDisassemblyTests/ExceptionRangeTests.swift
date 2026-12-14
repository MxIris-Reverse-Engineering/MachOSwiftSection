import Foundation
import Testing
import MachOKit
import MachOKitExtensions
import SwiftSectionFixtureSupport
@_spi(Internals) import MachOCodeReferences
@_spi(Internals) import MachOUnwindTables
@testable import CrossReferenceAnalysis
@testable import AnnotatedDisassembly

/// The exception ranges of a disassembly: the call-site records of the
/// function's language-specific data area that name a landing pad, each
/// with what the landing pad does (evolution proposal
/// `annotated-disassembly-exceptions-and-branch-sources`, step 4).
@Suite
struct ExceptionRangeTests {
    /// Objective-C `@catch` clauses of a class and of `id`, and C++ code
    /// that catches a type or runs a destructor while unwinding.
    private static let objectiveCSource = """
    #import <Foundation/Foundation.h>
    __attribute__((noinline)) void exceptionRangeThrower(id object) { [object removeAllObjects]; }
    int catchesAnException(id object) {
        @try {
            exceptionRangeThrower(object);
        } @catch (NSException *exception) {
            return 1;
        }
        return 0;
    }
    int catchesAnyObject(id object) {
        @try {
            exceptionRangeThrower(object);
        } @catch (id thrown) {
            return 2;
        }
        return 0;
    }
    int plainExceptionRangeFunction(int value) { return value + 1; }
    @interface ExceptionRangeError : NSException
    @end
    @implementation ExceptionRangeError
    @end
    int catchesAnErrorOfThisImage(id object) {
        @try {
            exceptionRangeThrower(object);
        } @catch (ExceptionRangeError *error) {
            return 3;
        }
        return 0;
    }
    """

    private static let cPlusPlusSource = """
    #include <stdexcept>
    struct ExceptionRangeGuard {
        int *counter;
        ~ExceptionRangeGuard() { ++*counter; }
    };
    extern "C" __attribute__((noinline)) void exceptionRangeCPlusPlusThrower(int value) {
        if (value > 0) throw std::runtime_error("thrown");
    }
    extern "C" void cleansUpWithAGuard(int value, int *counter) {
        ExceptionRangeGuard guard{counter};
        exceptionRangeCPlusPlusThrower(value);
    }
    extern "C" int catchesARuntimeError(int value) {
        try {
            exceptionRangeCPlusPlusThrower(value);
        } catch (const std::runtime_error &) {
            return 3;
        }
        return 0;
    }
    """

    /// `_landsInAColdPart`'s one call lands in another function,
    /// `_landsInAColdPartCold`, four bytes in: the landing pad offset runs
    /// past the end of the function, as code split into a `.cold` part does.
    /// `_landsAtAColdPartStart` lands at the first instruction of the function
    /// right after it — the address its own end is.
    /// Without `.subsections_via_symbols` and with no alignment between the
    /// two functions, so that the offset across them is a constant the
    /// assembler can write as ULEB128.
    private static let coldPartAssembly = """
        .section __TEXT,__text,regular,pure_instructions

        .globl _landsInAColdPart
        .p2align 2
    _landsInAColdPart:
    Lcold_function_begin:
        .cfi_startproc
        .cfi_personality 155, ___gxx_personality_v0
        .cfi_lsda 16, Lcold_exception
        stp x29, x30, [sp, #-16]!
        mov x29, sp
        .cfi_def_cfa w29, 16
        .cfi_offset w30, -8
        .cfi_offset w29, -16
    Lcold_call_begin:
        bl _exceptionRangeCPlusPlusThrower
    Lcold_call_end:
        mov w0, #0
        ldp x29, x30, [sp], #16
        ret
        .cfi_endproc

        .globl _landsInAColdPartCold
    _landsInAColdPartCold:
        nop
    Lcold_landing_pad:
        bl ___cxa_begin_catch
        bl ___cxa_end_catch
        mov w0, #9
        ldp x29, x30, [sp], #16
        ret

        .globl _landsAtAColdPartStart
        .p2align 2
    _landsAtAColdPartStart:
    Ledge_function_begin:
        .cfi_startproc
        .cfi_personality 155, ___gxx_personality_v0
        .cfi_lsda 16, Ledge_exception
        stp x29, x30, [sp, #-16]!
        mov x29, sp
        .cfi_def_cfa w29, 16
        .cfi_offset w30, -8
        .cfi_offset w29, -16
    Ledge_call_begin:
        bl _exceptionRangeCPlusPlusThrower
    Ledge_call_end:
        mov w0, #0
        ldp x29, x30, [sp], #16
        ret
        .cfi_endproc

        .globl _landsAtAColdPartStartCold
    _landsAtAColdPartStartCold:
    Ledge_landing_pad:
        bl ___cxa_begin_catch
        bl ___cxa_end_catch
        mov w0, #10
        ldp x29, x30, [sp], #16
        ret

        .section __TEXT,__gcc_except_tab
        .p2align 2
    Ledge_exception:
        .byte 255
        .byte 155
        .uleb128 Ledge_type_table_end-Ledge_type_table_reference
    Ledge_type_table_reference:
        .byte 1
        .uleb128 Ledge_call_sites_end-Ledge_call_sites_begin
    Ledge_call_sites_begin:
        .uleb128 Ledge_call_begin-Ledge_function_begin
        .uleb128 Ledge_call_end-Ledge_call_begin
        .uleb128 Ledge_landing_pad-Ledge_function_begin
        .byte 1
    Ledge_call_sites_end:
        .byte 1
        .byte 0
        .p2align 2
        .long 0
    Ledge_type_table_end:

        .p2align 2
    Lcold_exception:
        .byte 255
        .byte 155
        .uleb128 Lcold_type_table_end-Lcold_type_table_reference
    Lcold_type_table_reference:
        .byte 1
        .uleb128 Lcold_call_sites_end-Lcold_call_sites_begin
    Lcold_call_sites_begin:
        .uleb128 Lcold_call_begin-Lcold_function_begin
        .uleb128 Lcold_call_end-Lcold_call_begin
        .uleb128 Lcold_landing_pad-Lcold_function_begin
        .byte 1
    Lcold_call_sites_end:
        .byte 1
        .byte 0
        .p2align 2
        .long 0
    Lcold_type_table_end:

    """

    private static func libraryURL() throws -> URL {
        try FixtureCompiler.shared.dynamicLibrary(
            named: "ExceptionRanges",
            language: .c,
            sourceFiles: [
                FixtureSourceFile(name: "ExceptionRanges.m", contents: objectiveCSource),
                FixtureSourceFile(name: "ExceptionRanges.cpp", contents: cPlusPlusSource),
                FixtureSourceFile(name: "ColdPart.s", contents: coldPartAssembly),
            ],
            arguments: ["-arch", "arm64", "-O1", "-framework", "Foundation", "-lc++"]
        )
    }

    private static func analyzer(ofLibraryAt url: URL) throws -> CrossReferenceAnalyzer {
        try CrossReferenceAnalyzer(machOFiles: [MachOFile(url: url)])
    }

    private static func function(named name: String, in analyzer: CrossReferenceAnalyzer) throws -> CodeFunction {
        try #require(analyzer.functions(inImageAt: 0).first { $0.name == .symbol(name) }, "no function \(name)")
    }

    private static func exceptionRanges(ofFunctionNamed name: String) throws -> [ExceptionRange] {
        let analyzer = try analyzer(ofLibraryAt: libraryURL())
        return try analyzer.disassembly(of: function(named: name, in: analyzer)).exceptionRanges
    }

    /// The name a type handler's symbolication gives, wherever it sits: the
    /// symbol bound to a slot, or the symbol at the address.
    static func symbolName(of type: ExceptionType) -> String? {
        switch type.symbolication.meaning {
        case .pointerSlot(_, .importedSymbol(let name)): name
        case .symbol(let name, 0): name
        default: nil
        }
    }

    // MARK: - Handlers

    /// `@catch (NSException *)` catches the type named by the class's
    /// exception type record.
    @Test func aCatchTypeIsSymbolicated() throws {
        let ranges = try Self.exceptionRanges(ofFunctionNamed: "_catchesAnException")
        let names = ranges.flatMap(\.handlers).compactMap { handler -> String? in
            if case .catching(let type) = handler { Self.symbolName(of: type) } else { nil }
        }
        #expect(names.contains("_OBJC_EHTYPE_$_NSException"), "ranges: \(ranges)")
    }

    /// `@catch (id)` is a catch of a type too: the runtime's `id` record,
    /// not a null entry.
    @Test func anObjectiveCCatchOfIdNamesItsType() throws {
        let ranges = try Self.exceptionRanges(ofFunctionNamed: "_catchesAnyObject")
        let names = ranges.flatMap(\.handlers).compactMap { handler -> String? in
            if case .catching(let type) = handler { Self.symbolName(of: type) } else { nil }
        }
        #expect(names.contains("_OBJC_EHTYPE_id"), "ranges: \(ranges)")
    }

    /// A catch of a class this image defines names the class's exception
    /// record too: the compiler emits it weak, so its slot is bound by name
    /// like any other.
    @Test func aCatchOfAClassOfThisImageNamesItsRecord() throws {
        let ranges = try Self.exceptionRanges(ofFunctionNamed: "_catchesAnErrorOfThisImage")
        let names = ranges.flatMap(\.handlers).compactMap { handler -> String? in
            if case .catching(let type) = handler { Self.symbolName(of: type) } else { nil }
        }
        #expect(names.contains("_OBJC_EHTYPE_$_ExceptionRangeError"), "ranges: \(ranges)")
    }

    /// A C++ `catch` names the type's `std::type_info`.
    @Test func aCPlusPlusCatchNamesItsTypeInformation() throws {
        let ranges = try Self.exceptionRanges(ofFunctionNamed: "_catchesARuntimeError")
        let names = ranges.flatMap(\.handlers).compactMap { handler -> String? in
            if case .catching(let type) = handler { Self.symbolName(of: type) } else { nil }
        }
        #expect(names.contains("__ZTISt13runtime_error"), "ranges: \(ranges)")
    }

    /// A record with no action — a destructor run while unwinding — is a
    /// cleanup.
    @Test func aRecordWithoutAnActionIsACleanup() throws {
        let ranges = try Self.exceptionRanges(ofFunctionNamed: "_cleansUpWithAGuard")
        #expect(ranges.contains { $0.handlers == [.cleanup] }, "ranges: \(ranges)")
    }

    // MARK: - Records left out, functions without

    /// Only the records naming a landing pad become ranges, in table order.
    @Test func aCallSiteWithoutALandingPadIsLeftOut() throws {
        let analyzer = try Self.analyzer(ofLibraryAt: Self.libraryURL())
        let function = try Self.function(named: "_catchesARuntimeError", in: analyzer)
        let ranges = try analyzer.disassembly(of: function).exceptionRanges
        let dataArea = try #require(try UnwindTableReader(images: analyzer.imageSet).languageSpecificDataArea(ofFunctionAt: function.location.address, inImageAt: 0))
        let withLandingPads = dataArea.callSites.filter { $0.landingPad != nil }
        try #require(withLandingPads.count < dataArea.callSites.count, "every record names a landing pad: \(dataArea.callSites)")

        #expect(ranges.map(\.addresses) == withLandingPads.map(\.addresses))
        #expect(ranges.map(\.landingPad) == withLandingPads.compactMap(\.landingPad))
    }

    /// A landing pad in another function is named by that function, with
    /// the offset into it: the facade names it as it names a call's target.
    @Test func aLandingPadInAnotherFunctionIsNamedByIt() throws {
        let analyzer = try Self.analyzer(ofLibraryAt: Self.libraryURL())
        let function = try Self.function(named: "_landsInAColdPart", in: analyzer)
        let cold = try Self.function(named: "_landsInAColdPartCold", in: analyzer)
        let disassembly = try analyzer.disassembly(of: function)
        let range = try #require(disassembly.exceptionRanges.first)

        #expect(range.landingPad == cold.location.address + 4)
        #expect(disassembly.annotatedText().contains("-> landing pad 0x\(String(cold.location.address + 4, radix: 16)) (_landsInAColdPartCold+0x4)"))
    }

    /// A landing pad at the very address the function ends at is the next
    /// function's first instruction, named by it in both styles — not an
    /// offset of this function, where no line has it.
    @Test func aLandingPadAtTheFunctionsEndIsNamedByTheNextFunction() throws {
        let analyzer = try Self.analyzer(ofLibraryAt: Self.libraryURL())
        let function = try Self.function(named: "_landsAtAColdPartStart", in: analyzer)
        let cold = try Self.function(named: "_landsAtAColdPartStartCold", in: analyzer)
        try #require(cold.location.address == function.location.address + UInt64(function.size))
        let disassembly = try analyzer.disassembly(of: function)
        let note = "-> landing pad 0x\(String(cold.location.address, radix: 16)) (_landsAtAColdPartStartCold)"

        #expect(disassembly.exceptionRanges.first?.landingPad == cold.location.address)
        #expect(disassembly.annotatedText().contains(note))
        #expect(disassembly.annotatedText(style: .compact).contains(note))
    }

    /// A function with no language-specific data area has no ranges.
    @Test func aFunctionWithoutADataAreaHasNoExceptionRanges() throws {
        #expect(try Self.exceptionRanges(ofFunctionNamed: "_plainExceptionRangeFunction").isEmpty)
    }

    /// An `__unwind_info` that cannot be read leaves every function without
    /// ranges; the disassembly is still made.
    @Test func anUnreadableDataAreaLeavesNoRangesAndStillDisassembles() throws {
        let patched = try CompiledFixtureCopies.patchedCopy(of: Self.libraryURL()) { bytes, file in
            guard let unwindInfo = file.sections64.first(where: { $0.segmentName == "__TEXT" && $0.sectionName == "__unwind_info" }) else {
                throw CompiledFixtureCopies.Failure(description: "the library has no __unwind_info")
            }
            // Version 2: no version this reader knows.
            CompiledFixtureCopies.write(UInt32(2), at: unwindInfo.offset, in: &bytes)
        }
        let analyzer = try Self.analyzer(ofLibraryAt: patched)
        let disassembly = try analyzer.disassembly(of: Self.function(named: "_catchesAnException", in: analyzer))

        #expect(disassembly.exceptionRanges.isEmpty)
        #expect(!disassembly.instructions.isEmpty)
    }
}

/// `+[NSColor disabledControlTextColor]` in the archived macOS 27.2 cache,
/// the function the proposal compared with IDA and Hopper.
@Suite(.enabled(if: ArchivedAppKitCache.exists, "this Mac has no archived macOS 27.2 cache"))
struct ArchivedAppKitExceptionRangeTests {
    /// Four of its seven records name a landing pad: a catch of everything,
    /// two cleanups, a catch of everything — Hopper's four try blocks.
    @Test func theLockedGetterHasItsFourExceptionRanges() throws {
        let analyzer = try CrossReferenceAnalyzer(dyldCache: FullDyldCache(url: ArchivedAppKitCache.url))
        let imageIndex = try #require(analyzer.imageIndex(forPath: ArchivedAppKitCache.appKitPath))
        let function = try #require(analyzer.function(containing: CodeLocation(imageIndex: imageIndex, address: 0x18A4_81178)))
        try #require(function.location.address == 0x18A4_81178)

        #expect(try analyzer.disassembly(of: function).exceptionRanges == [
            ExceptionRange(addresses: 0x18A4_811D8 ..< 0x18A4_811E0, landingPad: 0x18A4_81220, handlers: [.catchAll]),
            ExceptionRange(addresses: 0x18A4_811F0 ..< 0x18A4_81200, landingPad: 0x18A4_81234, handlers: [.cleanup]),
            ExceptionRange(addresses: 0x18A4_81218 ..< 0x18A4_8121C, landingPad: 0x18A4_8122C, handlers: [.cleanup]),
            ExceptionRange(addresses: 0x18A4_8123C ..< 0x18A4_81240, landingPad: 0x18A4_81248, handlers: [.catchAll]),
        ])
    }
}

extension ArchivedAppKitExceptionRangeTests {
    /// A catch of a named type in a cache image: the type-table entry is a
    /// slot of the GOT the cache keeps outside every image, which a lookup
    /// in the function's own image alone reads as unmapped — the class's
    /// exception record, printed as the class.
    @Test func aCatchOfANamedTypeIsNamedThroughItsSlot() throws {
        let analyzer = try CrossReferenceAnalyzer(dyldCache: FullDyldCache(url: ArchivedAppKitCache.url))
        let imageIndex = try #require(analyzer.imageIndex(forPath: ArchivedAppKitCache.appKitPath))
        let reader = UnwindTableReader(images: analyzer.imageSet)
        let function = try #require(analyzer.functions(inImageAt: imageIndex).first { function in
            guard let dataArea = try? reader.languageSpecificDataArea(ofFunctionAt: function.location.address, inImageAt: imageIndex) else { return false }
            return dataArea.callSites.contains { callSite in
                callSite.actions.contains { action in
                    if case .catchType(.indirect?) = action { true } else { false }
                }
            }
        }, "AppKit catches no named type")
        let disassembly = try analyzer.disassembly(of: function)
        let types = disassembly.exceptionRanges.flatMap(\.handlers).compactMap { handler -> ExceptionType? in
            if case .catching(let type) = handler { type } else { nil }
        }
        let type = try #require(types.first, "\(disassembly.exceptionRanges)")
        guard let name = ExceptionRangeTests.symbolName(of: type) else {
            Issue.record("the type of 0x\(String(function.location.address, radix: 16)) is \(type.symbolication.meaning)")
            return
        }
        let classRecordPrefix = "_OBJC_EHTYPE_$_"
        #expect(name.hasPrefix(classRecordPrefix), "\(name)")
        #expect(disassembly.annotatedText().contains(": catch " + name.dropFirst(classRecordPrefix.count)))
    }
}

enum ArchivedAppKitCache {
    static let url = URL(fileURLWithPath: "/Volumes/DyldSharedCaches/macOS/27.2/dyld_shared_cache_arm64e")
    static let appKitPath = "/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit"

    static var exists: Bool {
        FileManager.default.fileExists(atPath: url.path)
    }
}
