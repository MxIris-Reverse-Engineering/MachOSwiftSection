import Foundation
import Testing
import MachOKit
import SwiftSectionFixtureSupport
@testable import CrossReferenceAnalysis
@testable import AnnotatedDisassembly
import CrossReferenceTestingSupport

/// The mixed text of a disassembled function: branch and call targets
/// replaced by names or by offsets into the function, every other address
/// explained in a comment at the end of its line (evolution proposal
/// `function-catalog-and-annotated-disassembly`, step 5).
///
/// The disassemblies are built by hand: the text is a function of the
/// model alone, and each test names the one rule it pins.
@Suite
struct AnnotatedDisassemblyTextTests {
    private static let imagePath = "/System/Library/Frameworks/Foundation.framework/Versions/C/Foundation"

    private static func location(_ address: UInt64, imageIndex: Int = 0) -> CodeLocation {
        CodeLocation(imageIndex: imageIndex, address: address)
    }

    private static func function(at address: UInt64, size: Int, name: CodeFunction.Name?, imageIndex: Int = 0) -> CodeFunction {
        CodeFunction(location: location(address, imageIndex: imageIndex), size: size, name: name, foldedSymbolNames: [], isRuntimeHelper: false)
    }

    private static func instruction(
        _ address: UInt64,
        _ mnemonic: String,
        _ operandText: String = "",
        operandAddress: OperandAddress? = nil,
        references: [CodeReference] = []
    ) -> DisassembledInstruction {
        DisassembledInstruction(address: address, word: 0, mnemonic: mnemonic, operandText: operandText, operandAddress: operandAddress, references: references)
    }

    private static func operandAddress(
        _ address: UInt64,
        _ role: OperandAddress.Role,
        _ meaning: AddressSymbolication.Meaning,
        function: CodeFunction? = nil,
        segmentName: String = "__TEXT",
        sectionName: String? = nil
    ) -> OperandAddress {
        OperandAddress(
            address: address,
            role: role,
            symbolication: AddressSymbolication(address: address, imagePath: imagePath, segmentName: segmentName, sectionName: sectionName, meaning: meaning),
            function: function
        )
    }

    private static func reference(
        at instructionAddress: UInt64,
        in function: CodeFunction,
        _ kind: CodeReferenceKind,
        _ target: CodeReferenceTarget,
        route: CodeReferenceRoute = .direct
    ) -> CodeReference {
        CodeReference(function: function.location, instructionAddress: instructionAddress, kind: kind, target: target, route: route, isRuntimeHelperCall: false)
    }

    private static func functionMeaning(_ function: CodeFunction, at address: UInt64) -> AddressSymbolication.Meaning {
        .function(start: function.location, name: function.name?.spelling, offset: address - function.location.address)
    }

    private static let callee = function(at: 0x2000, size: 0x40, name: .symbol("_callee"))

    /// A call or a branch to another function keeps its address and names
    /// the function in the comment, with the offset into it when the target
    /// is not its first instruction — whichever source named it.
    @Test func callTargetsAreNamedInTheComment() {
        let caller = Self.function(at: 0x1000, size: 16, name: .symbol("_caller"))
        let method = Self.function(at: 0x3000, size: 8, name: .objectiveCMethod(className: "NSCache", selector: "init", isClassMethod: false))
        let disassembly = FunctionDisassembly(function: caller, imagePath: Self.imagePath, instructions: [
            Self.instruction(0x1000, "bl", "#0x2000", operandAddress: Self.operandAddress(0x2000, .callTarget, Self.functionMeaning(Self.callee, at: 0x2000), function: Self.callee)),
            Self.instruction(0x1004, "bl", "#0x2010", operandAddress: Self.operandAddress(0x2010, .callTarget, Self.functionMeaning(Self.callee, at: 0x2010), function: Self.callee)),
            Self.instruction(0x1008, "b", "#0x3000", operandAddress: Self.operandAddress(0x3000, .branchTarget, Self.functionMeaning(method, at: 0x3000), function: method)),
            Self.instruction(0x100C, "ret"),
        ])
        #expect(disassembly.annotatedText() == """
        _caller  Foundation  0x1000  16 bytes  (symbol)
        0x1000  bl    #0x2000                   ; _callee
        0x1004  bl    #0x2010                   ; _callee+0x10
        0x1008  b     #0x3000                   ; -[NSCache init]
        0x100c  ret

        """)
    }

    /// A branch that stays in the function keeps its address and adds
    /// nothing to its own line: the line it lands on starts with that
    /// address, and names the branch among those reaching it.
    @Test func branchesInsideTheFunctionKeepTheirAddress() {
        let loop = Self.function(at: 0x1000, size: 16, name: .symbol("_loop"))
        let disassembly = FunctionDisassembly(function: loop, imagePath: Self.imagePath, instructions: [
            Self.instruction(0x1000, "cbz", "x0, #0x100c", operandAddress: Self.operandAddress(0x100C, .branchTarget, Self.functionMeaning(loop, at: 0x100C), function: loop)),
            Self.instruction(0x1004, "tbnz", "w1, #3, #0x1000", operandAddress: Self.operandAddress(0x1000, .branchTarget, Self.functionMeaning(loop, at: 0x1000), function: loop)),
            Self.instruction(0x1008, "b.ne", "#0x1004", operandAddress: Self.operandAddress(0x1004, .branchTarget, Self.functionMeaning(loop, at: 0x1004), function: loop)),
            Self.instruction(0x100C, "ret"),
        ])
        #expect(disassembly.annotatedText() == """
        _loop  Foundation  0x1000  16 bytes  (symbol)
        0x1000  cbz   x0, #0x100c               ; from 0x1004
        0x1004  tbnz  w1, #3, #0x1000           ; from 0x1008
        0x1008  b.ne  #0x1004
        0x100c  ret                             ; from 0x1000

        """)
    }

    /// A target in a function nothing names has nothing to add to its
    /// address — one `functions` and `refs --function` take — and an unnamed
    /// function's header leads with its address.
    @Test func unnamedTargetsKeepTheirAddress() {
        let unnamedCaller = Self.function(at: 0x1000, size: 8, name: nil)
        let unnamedCallee = Self.function(at: 0x5000, size: 0x20, name: nil)
        let disassembly = FunctionDisassembly(function: unnamedCaller, imagePath: Self.imagePath, instructions: [
            Self.instruction(0x1000, "bl", "#0x5000", operandAddress: Self.operandAddress(0x5000, .callTarget, Self.functionMeaning(unnamedCallee, at: 0x5000), function: unnamedCallee)),
            Self.instruction(0x1004, "b", "#0x5008", operandAddress: Self.operandAddress(0x5008, .branchTarget, Self.functionMeaning(unnamedCallee, at: 0x5008), function: unnamedCallee)),
        ])
        #expect(disassembly.annotatedText() == """
        0x1000  Foundation  8 bytes  (no name)
        0x1000  bl    #0x5000
        0x1004  b     #0x5008

        """)
    }

    /// A model a host builds by hand may say a target lands in a function
    /// that starts after it, or name a stub's target by a function starting
    /// after the target: such a target is in no function — the call's is
    /// explained as its symbolication has it, the stub's named by its bare
    /// address — rather than as an offset into one.
    @Test func aTargetBeforeItsFunctionsStartPrintsAsItsAddress() {
        let caller = Self.function(at: 0x1000, size: 8, name: .symbol("_caller"))
        let disassembly = FunctionDisassembly(
            function: caller,
            imagePath: Self.imagePath,
            instructions: [
                Self.instruction(0x1000, "bl", "#0x1ff0", operandAddress: Self.operandAddress(0x1FF0, .callTarget, .unmapped, function: Self.callee)),
                Self.instruction(0x1004, "bl", "#0x6000", operandAddress: Self.operandAddress(0x6000, .callTarget, .stub(hops: [0x6000], target: .function(Self.location(0x1FF0))))),
            ],
            referencedFunctions: [Self.location(0x1FF0): Self.callee]
        )
        #expect(disassembly.annotatedText() == """
        _caller  Foundation  0x1000  8 bytes  (symbol)
        0x1000  bl    #0x1ff0                   ; unmapped
        0x1004  bl    #0x6000                   ; 0x1ff0

        """)
    }

    /// Given its context, an unnamed function's header says who calls it;
    /// a named function's header ignores a context.
    @Test func anUnnamedFunctionsHeaderCarriesItsContext() {
        let unnamed = Self.function(at: 0x1000, size: 4, name: nil)
        let caller = Self.function(at: 0x3000, size: 8, name: .objectiveCMethod(className: "NSCache", selector: "initWithName:", isClassMethod: false))
        let context = UnnamedFunctionContext(callers: [caller], addressTakers: [])
        let instructions = [Self.instruction(0x1000, "ret")]
        #expect(FunctionDisassembly(function: unnamed, imagePath: Self.imagePath, instructions: instructions).annotatedText(context: context) == """
        0x1000  Foundation  4 bytes  (no name; only called from -[NSCache initWithName:])
        0x1000  ret

        """)
        #expect(FunctionDisassembly(function: unnamed, imagePath: Self.imagePath, instructions: instructions).annotatedText(context: UnnamedFunctionContext(callers: [], addressTakers: [])) == """
        0x1000  Foundation  4 bytes  (no name; no caller found)
        0x1000  ret

        """)
        #expect(FunctionDisassembly(function: Self.callee, imagePath: Self.imagePath, instructions: [Self.instruction(0x2000, "ret")]).annotatedText(context: context) == """
        _callee  Foundation  0x2000  64 bytes  (symbol)
        0x2000  ret

        """)
    }

    /// A call through a stub, a stub island or a cache's shared stub keeps
    /// the stub's address and names where the chain ends: the function, the
    /// imported name as imported, a selector stub as the `objc_msgSend$` stub
    /// the linker names it. A target no image maps says so.
    @Test func stubsPrintTheirFinalTarget() {
        let caller = Self.function(at: 0x1000, size: 20, name: .symbol("_caller"))
        let release = Self.function(at: 0x9000, size: 0x10, name: .symbol("_CFRelease"), imageIndex: 1)
        let disassembly = FunctionDisassembly(
            function: caller,
            imagePath: Self.imagePath,
            instructions: [
                Self.instruction(0x1000, "bl", "#0x6000", operandAddress: Self.operandAddress(0x6000, .callTarget, .stub(hops: [0x6000], target: .function(Self.callee.location)))),
                Self.instruction(0x1004, "bl", "#0x6010", operandAddress: Self.operandAddress(0x6010, .callTarget, .stub(hops: [0x6010], target: .importedSymbol(name: "_puts")))),
                Self.instruction(0x1008, "b", "#0x6020", operandAddress: Self.operandAddress(0x6020, .branchTarget, .stub(hops: [0x6020, 0x6030], target: .function(release.location)))),
                Self.instruction(0x100C, "bl", "#0x6040", operandAddress: Self.operandAddress(0x6040, .callTarget, .stub(hops: [0x6040], target: .messageSend(selector: "count", receiver: .unknown)))),
                Self.instruction(0x1010, "bl", "#0x7ff00000", operandAddress: Self.operandAddress(0x7FF0_0000, .callTarget, .unmapped)),
            ],
            referencedFunctions: [Self.callee.location: Self.callee, release.location: release]
        )
        #expect(disassembly.annotatedText() == """
        _caller  Foundation  0x1000  20 bytes  (symbol)
        0x1000  bl    #0x6000                   ; _callee
        0x1004  bl    #0x6010                   ; _puts
        0x1008  b     #0x6020                   ; _CFRelease
        0x100c  bl    #0x6040                   ; _objc_msgSend$count
        0x1010  bl    #0x7ff00000               ; unmapped

        """)
    }

    /// A send names the method it reaches as far as the receiver is known:
    /// a class literal's class method, the sending method's own class for
    /// its receiver, `?` otherwise; a send to `super` names the class the
    /// lookup starts above.
    @Test func messageSendsAreCommentedWithTheMethod() {
        let method = Self.function(at: 0x1000, size: 16, name: .objectiveCMethod(className: "NSCache", selector: "initWithName:", isClassMethod: false))
        let messageSend = Self.operandAddress(0x6000, .callTarget, .stub(hops: [0x6000], target: .importedSymbol(name: "_objc_msgSend")))
        let allocInit = Self.operandAddress(0x6010, .callTarget, .stub(hops: [0x6010], target: .importedSymbol(name: "_objc_alloc_init")))
        let superSend = Self.operandAddress(0x6020, .callTarget, .stub(hops: [0x6020], target: .importedSymbol(name: "_objc_msgSendSuper2")))
        let disassembly = FunctionDisassembly(function: method, imagePath: Self.imagePath, instructions: [
            Self.instruction(0x1000, "bl", "#0x6000", operandAddress: messageSend, references: [
                Self.reference(at: 0x1000, in: method, .call, .messageSend(selector: "initWithName:", receiver: .unknown), route: .imageStub),
            ]),
            Self.instruction(0x1004, "bl", "#0x6010", operandAddress: allocInit, references: [
                Self.reference(at: 0x1004, in: method, .call, .messageSend(selector: "alloc", receiver: .classLiteral("NSCache")), route: .imageStub),
                Self.reference(at: 0x1004, in: method, .call, .messageSend(selector: "init", receiver: .unknown), route: .imageStub),
            ]),
            Self.instruction(0x1008, "bl", "#0x6000", operandAddress: messageSend, references: [
                Self.reference(at: 0x1008, in: method, .call, .messageSend(selector: "description", receiver: .methodReceiver), route: .imageStub),
            ]),
            Self.instruction(0x100C, "bl", "#0x6020", operandAddress: superSend, references: [
                Self.reference(at: 0x100C, in: method, .call, .superMessageSend(selector: "init", className: "NSObject"), route: .imageStub),
            ]),
        ])
        #expect(disassembly.annotatedText() == """
        -[NSCache initWithName:]  Foundation  0x1000  16 bytes  (ObjC method table)
        0x1000  bl    #0x6000                   ; _objc_msgSend; -[? initWithName:]
        0x1004  bl    #0x6010                   ; _objc_alloc_init; +[NSCache alloc]; -[? init]
        0x1008  bl    #0x6000                   ; _objc_msgSend; -[NSCache description]
        0x100c  bl    #0x6020                   ; _objc_msgSendSuper2; -[super init] above NSObject

        """)
    }

    /// A string prints quoted, its control characters and quotes escaped,
    /// a longer one than 120 characters cut to its first 80 and last 40; a
    /// constant string with `@`, a selector's characters as a selector.
    @Test func stringsAreQuotedAndTruncated() {
        let function = Self.function(at: 0x1000, size: 16, name: .symbol("_strings"))
        let characters = "line one\n\"quoted\"\ttab"
        let longCharacters = String(repeating: "a", count: 150)
        let disassembly = FunctionDisassembly(function: function, imagePath: Self.imagePath, instructions: [
            Self.instruction(0x1000, "add", "x0, x0, #0x1a0", operandAddress: Self.operandAddress(0x41A0, .materialized, .cString(characters), sectionName: "__cstring"), references: [
                Self.reference(at: 0x1000, in: function, .reference, .cString(characters), route: .addressMaterialization),
            ]),
            Self.instruction(0x1004, "add", "x2, x2, #0x1c0", operandAddress: Self.operandAddress(0x51C0, .materialized, .constantString(longCharacters), sectionName: "__cfstring")),
            Self.instruction(0x1008, "add", "x1, x1, #0x10", operandAddress: Self.operandAddress(0x6010, .materialized, .cString("initWithName:"), sectionName: "__objc_methname")),
            Self.instruction(0x100C, "add", "x1, x1, #0x20", operandAddress: Self.operandAddress(0x6020, .materialized, .cString("count"), sectionName: "__objc_methname"), references: [
                Self.reference(at: 0x100C, in: function, .reference, .selector("count"), route: .addressMaterialization),
            ]),
        ])
        let truncated = String(repeating: "a", count: 80) + "…" + String(repeating: "a", count: 40)
        #expect(disassembly.annotatedText() == """
        _strings  Foundation  0x1000  16 bytes  (symbol)
        0x1000  add   x0, x0, #0x1a0            ; "line one\\n\\"quoted\\"\\ttab"
        0x1004  add   x2, x2, #0x1c0            ; @"\(truncated)"
        0x1008  add   x1, x1, #0x10             ; selector "initWithName:"
        0x100c  add   x1, x1, #0x20             ; selector "count"

        """)
    }

    /// Swift names — a symbol, a name rebuilt from metadata, a type a
    /// reference names — print demangled, simplified but with their module,
    /// which tells two frameworks' types of one name apart; the standard
    /// library's go without `Swift.`. Asked for, mangled, as the binary
    /// spells them. A C name prints as it is either way, and so does a
    /// Swift-looking name that does not demangle.
    @Test func swiftNamesAreDemangledUnlessMangledIsAsked() {
        let method = Self.function(at: 0x1000, size: 20, name: .symbol("_$s4Main6EngineC5resetyyF"))
        let accessor = Self.function(at: 0x2000, size: 0x20, name: .swiftMetadata(mangledName: "$s4Main6EngineCMa"))
        let typeTarget = CodeReferenceTarget.swiftType(descriptor: Self.location(0x8000))
        let disassembly = FunctionDisassembly(
            function: method,
            imagePath: Self.imagePath,
            instructions: [
                Self.instruction(0x1000, "bl", "#0x2000", operandAddress: Self.operandAddress(0x2000, .callTarget, Self.functionMeaning(accessor, at: 0x2000), function: accessor), references: [
                    Self.reference(at: 0x1000, in: method, .reference, typeTarget),
                ]),
                Self.instruction(0x1004, "ldr", "x0, [x8, #0x8]", operandAddress: Self.operandAddress(0x9008, .load, .symbol(name: "_kCFAllocatorDefault", offset: 8))),
                Self.instruction(0x1008, "ldr", "x1, [x8, #0x10]", operandAddress: Self.operandAddress(0x9010, .load, .symbol(name: "_$sGarbage", offset: 0))),
                Self.instruction(0x100C, "bl", "#0x3000", operandAddress: Self.operandAddress(0x3000, .callTarget, .symbol(name: "_$sSa6appendyyxnF", offset: 0))),
                Self.instruction(0x1010, "ret"),
            ],
            referencedSwiftTypeKeys: [typeTarget: ["4Main6EngineC", "Si"]]
        )
        #expect(disassembly.annotatedText() == """
        Main.Engine.reset()  Foundation  0x1000  20 bytes  (symbol)
        0x1000  bl    #0x2000                   ; type metadata accessor for Main.Engine; type Main.Engine, Int
        0x1004  ldr   x0, [x8, #0x8]            ; _kCFAllocatorDefault+0x8
        0x1008  ldr   x1, [x8, #0x10]           ; _$sGarbage
        0x100c  bl    #0x3000                   ; Array.append(_:)
        0x1010  ret

        """)
        #expect(disassembly.annotatedText(swiftSymbols: .mangled) == """
        _$s4Main6EngineC5resetyyF  Foundation  0x1000  20 bytes  (symbol)
        0x1000  bl    #0x2000                   ; $s4Main6EngineCMa; type 4Main6EngineC, Si
        0x1004  ldr   x0, [x8, #0x8]            ; _kCFAllocatorDefault+0x8
        0x1008  ldr   x1, [x8, #0x10]           ; _$sGarbage
        0x100c  bl    #0x3000                   ; _$sSa6appendyyxnF
        0x1010  ret

        """)
    }

    /// Every mangling prefix the demangler reads is a Swift name: Swift
    /// 4.0's `_T0`, Swift 4.2's `$S`, embedded Swift's `$e`, each with or
    /// without the leading underscore — not only today's `$s`.
    @Test(arguments: [
        ("_T08mangling14varargsVsArrayySi3arrd_SS1ntF", "mangling.varargsVsArray(arr:n:)"),
        ("$S8mangling14varargsVsArray3arr1nySid_SStF", "mangling.varargsVsArray(arr:n:)"),
        ("_$S8mangling14varargsVsArray3arr1nySid_SStF", "mangling.varargsVsArray(arr:n:)"),
        ("$e4main8MyStructV3fooyyF", "main.MyStruct.foo()"),
        ("_$e4main8MyStructV3fooyyF", "main.MyStruct.foo()"),
    ])
    func olderAndEmbeddedManglingsAreDemangled(symbol: String, displayName: String) {
        #expect(CodeFunction.Name.symbol(symbol).displayName() == displayName)
        #expect(CodeFunction.Name.symbol(symbol).displayName(swiftSymbols: .mangled) == symbol)
    }

    /// A Swift name another image exports reads as any other Swift name:
    /// demangled where a stub's chain ends, after a call through a
    /// register, behind `slot ->`, `stub ->` and `&` — mangled only when
    /// asked for. A C import prints as it is either way.
    @Test func importedSwiftNamesAreDemangledToo() {
        let caller = Self.function(at: 0x1000, size: 24, name: .symbol("_caller"))
        let printName = "_$ss5print_9separator10terminatoryypd_S2StF"
        let printStub = Self.operandAddress(0x6000, .callTarget, .stub(hops: [0x6000], target: .importedSymbol(name: printName)))
        let disassembly = FunctionDisassembly(function: caller, imagePath: Self.imagePath, instructions: [
            Self.instruction(0x1000, "bl", "#0x6000", operandAddress: printStub),
            Self.instruction(0x1004, "ldr", "x8, [x8, #0x10]", operandAddress: Self.operandAddress(0x7010, .load, .pointerSlot(.globalOffsetTable, target: .importedSymbol(name: printName))), references: [
                Self.reference(at: 0x1004, in: caller, .reference, .importedSymbol(name: printName), route: .pointerSlot),
            ]),
            Self.instruction(0x1008, "blr", "x8", references: [
                Self.reference(at: 0x1008, in: caller, .call, .importedSymbol(name: printName), route: .pointerSlot),
            ]),
            Self.instruction(0x100C, "add", "x0, x0, #0x10", operandAddress: Self.operandAddress(0x7810, .materialized, .symbol(name: "_puts", offset: 0)), references: [
                Self.reference(at: 0x100C, in: caller, .reference, .importedSymbol(name: printName), route: .addressMaterialization),
            ]),
            Self.instruction(0x1010, "add", "x1, x1, #0x0", operandAddress: Self.operandAddress(0x6000, .materialized, .stub(hops: [0x6000], target: .importedSymbol(name: printName)))),
            Self.instruction(0x1014, "bl", "#0x6010", operandAddress: Self.operandAddress(0x6010, .callTarget, .stub(hops: [0x6010], target: .importedSymbol(name: "_puts")))),
        ])
        #expect(disassembly.annotatedText() == """
        _caller  Foundation  0x1000  24 bytes  (symbol)
        0x1000  bl    #0x6000                   ; print(_:separator:terminator:)
        0x1004  ldr   x8, [x8, #0x10]           ; slot -> print(_:separator:terminator:)
        0x1008  blr   x8                        ; print(_:separator:terminator:)
        0x100c  add   x0, x0, #0x10             ; &print(_:separator:terminator:)
        0x1010  add   x1, x1, #0x0              ; stub -> print(_:separator:terminator:)
        0x1014  bl    #0x6010                   ; _puts

        """)
        #expect(disassembly.annotatedText(swiftSymbols: .mangled) == """
        _caller  Foundation  0x1000  24 bytes  (symbol)
        0x1000  bl    #0x6000                   ; \(printName)
        0x1004  ldr   x8, [x8, #0x10]           ; slot -> \(printName)
        0x1008  blr   x8                        ; \(printName)
        0x100c  add   x0, x0, #0x10             ; &\(printName)
        0x1010  add   x1, x1, #0x0              ; stub -> \(printName)
        0x1014  bl    #0x6010                   ; _puts

        """)
    }

    /// Capstone's operand text is never rewritten: the comment names the
    /// target whatever the text says.
    @Test func operandTextIsPrintedAsCapstoneWroteIt() {
        let function = Self.function(at: 0x1000, size: 8, name: .symbol("_function"))
        let disassembly = FunctionDisassembly(function: function, imagePath: Self.imagePath, instructions: [
            Self.instruction(0x1000, "bl", "#0x9999", operandAddress: Self.operandAddress(0x2000, .callTarget, Self.functionMeaning(Self.callee, at: 0x2000), function: Self.callee)),
            Self.instruction(0x1004, "bl", "#0x12000", operandAddress: Self.operandAddress(0x2000, .callTarget, Self.functionMeaning(Self.callee, at: 0x2000), function: Self.callee)),
        ])
        #expect(disassembly.annotatedText() == """
        _function  Foundation  0x1000  8 bytes  (symbol)
        0x1000  bl    #0x9999                   ; _callee
        0x1004  bl    #0x12000                  ; _callee

        """)
    }

    /// A call to a Swift type's metadata accessor is named as one — `type
    /// metadata accessor for Main.Engine` — so the type the scan recorded
    /// there goes unsaid, wherever the accessor is reached from. A call to
    /// the runtime that instantiates a type says nothing of the type, which
    /// the comment still names.
    @Test func aCallToATypesMetadataAccessorNamesTheTypeOnce() {
        let method = Self.function(at: 0x1000, size: 16, name: .symbol("_$s4Main6EngineC5resetyyF"))
        let accessor = Self.function(at: 0x2000, size: 0x20, name: .symbol("_$s4Main6EngineCMa"))
        let engineType = CodeReferenceTarget.swiftType(descriptor: Self.location(0x8000))
        let dataType = CodeReferenceTarget.swiftType(descriptor: Self.location(0x8100, imageIndex: 1))
        let instantiatedEngineType = CodeReferenceTarget.swiftType(descriptor: Self.location(0x8200))
        let dataAccessorStub = Self.operandAddress(0x6000, .callTarget, .stub(hops: [0x6000], target: .importedSymbol(name: "_$s10Foundation4DataVMa")))
        let instantiationStub = Self.operandAddress(0x6010, .callTarget, .stub(hops: [0x6010], target: .importedSymbol(name: "___swift_instantiateConcreteTypeFromMangledNameV2")))
        let disassembly = FunctionDisassembly(
            function: method,
            imagePath: Self.imagePath,
            instructions: [
                Self.instruction(0x1000, "bl", "#0x2000", operandAddress: Self.operandAddress(0x2000, .callTarget, Self.functionMeaning(accessor, at: 0x2000), function: accessor), references: [
                    Self.reference(at: 0x1000, in: method, .call, .function(accessor.location)),
                    Self.reference(at: 0x1000, in: method, .reference, engineType),
                ]),
                Self.instruction(0x1004, "bl", "#0x6000", operandAddress: dataAccessorStub, references: [
                    Self.reference(at: 0x1004, in: method, .reference, dataType, route: .imageStub),
                ]),
                Self.instruction(0x1008, "bl", "#0x6010", operandAddress: instantiationStub, references: [
                    Self.reference(at: 0x1008, in: method, .reference, instantiatedEngineType, route: .imageStub),
                ]),
                Self.instruction(0x100C, "ret"),
            ],
            referencedFunctions: [accessor.location: accessor],
            referencedSwiftTypeKeys: [engineType: ["4Main6EngineC"], dataType: ["10Foundation4DataV"], instantiatedEngineType: ["4Main6EngineC"]]
        )
        #expect(disassembly.annotatedText() == """
        Main.Engine.reset()  Foundation  0x1000  16 bytes  (symbol)
        0x1000  bl    #0x2000                   ; type metadata accessor for Main.Engine
        0x1004  bl    #0x6000                   ; type metadata accessor for Foundation.Data
        0x1008  bl    #0x6010                   ; ___swift_instantiateConcreteTypeFromMangledNameV2; type Main.Engine
        0x100c  ret

        """)
    }

    /// An async function's partial functions — where it resumes after each
    /// suspension point — say which they are; simplified, every part of the
    /// function would read as the function itself.
    @Test func asyncPartialFunctionsSayWhichTheyAre() {
        let function = "_$sSo12NSURLSessionC10FoundationE4data4from8delegateAC4DataV_So13NSURLResponseCtAC3URLV_So0A12TaskDelegate_pSgtYaKF"
        let functionName = "__C.NSURLSession.data(from:delegate:)"
        #expect(CodeFunction.Name.symbol(function).displayName() == functionName)
        #expect(CodeFunction.Name.symbol(function + "TY0_").displayName() == "(1) suspend resume partial function for " + functionName)
        #expect(CodeFunction.Name.symbol(function + "TQ1_").displayName() == "(2) await resume partial function for " + functionName)
    }

    /// The other rows of the comment table: a class read through a GOT
    /// slot, a selector reference, an instance variable, a function's
    /// address, a slot and what it holds, the nearest symbol, a store, an
    /// indirect call — and nothing for data no symbol names.
    @Test func otherAddressesAreCommented() {
        let function = Self.function(at: 0x1000, size: 48, name: .symbol("_function"))
        let release = Self.function(at: 0x9000, size: 0x10, name: .symbol("_CFRelease"), imageIndex: 1)
        let classLocation = Self.location(0xA000, imageIndex: 1)
        let disassembly = FunctionDisassembly(
            function: function,
            imagePath: Self.imagePath,
            instructions: [
                Self.instruction(0x1000, "ldr", "x0, [x8, #0x868]", operandAddress: Self.operandAddress(0x7868, .load, .pointerSlot(.globalOffsetTable, target: .objectiveCClass(name: "NSCache", location: classLocation))), references: [
                    Self.reference(at: 0x1000, in: function, .reference, .objectiveCClass(name: "NSCache", location: classLocation), route: .pointerSlot),
                ]),
                Self.instruction(0x1004, "ldr", "x1, [x1, #0x2f0]", operandAddress: Self.operandAddress(0x82F0, .load, .pointerSlot(.selectorReference, target: .selector("initWithName:")))),
                Self.instruction(0x1008, "ldr", "w8, [x8, #0x10]", operandAddress: Self.operandAddress(0x8410, .load, .pointerSlot(.instanceVariableOffset, target: .objectiveCInstanceVariable(className: "NSCache", name: "_name"))), references: [
                    Self.reference(at: 0x1008, in: function, .reference, .objectiveCInstanceVariable(className: "NSCache", name: "_name"), route: .pointerSlot),
                ]),
                Self.instruction(0x100C, "adr", "x0, #0x2000", operandAddress: Self.operandAddress(0x2000, .materialized, Self.functionMeaning(Self.callee, at: 0x2000), function: Self.callee), references: [
                    Self.reference(at: 0x100C, in: function, .reference, .function(Self.callee.location), route: .addressMaterialization),
                ]),
                Self.instruction(0x1010, "ldr", "x16, [x16, #0x8]", operandAddress: Self.operandAddress(0x7008, .load, .pointerSlot(.globalOffsetTable, target: .function(release.location)))),
                Self.instruction(0x1014, "ldr", "x16, [x16, #0x10]", operandAddress: Self.operandAddress(0x7010, .load, .pointerSlot(.globalOffsetTable, target: .importedSymbol(name: "_free")))),
                Self.instruction(0x1018, "str", "w9, [x8, #0x18]", operandAddress: Self.operandAddress(0x9018, .store, .symbol(name: "_gCounter", offset: 8))),
                Self.instruction(0x101C, "str", "x9, [x8]", operandAddress: Self.operandAddress(0x9100, .store, .data)),
                Self.instruction(0x1020, "blr", "x8", references: [
                    Self.reference(at: 0x1020, in: function, .call, .indirect(IndirectCallEvidence(tableOffset: 0x18, pointerAuthenticationConstant: 0x1234, isAddressBlended: true)), route: .indirect),
                ]),
                Self.instruction(0x1024, "blr", "x9", references: [
                    Self.reference(at: 0x1024, in: function, .call, .indirect(IndirectCallEvidence(tableOffset: nil, pointerAuthenticationConstant: nil, isAddressBlended: false)), route: .indirect),
                ]),
                Self.instruction(0x1028, "ldr", "q0, #0x3000", operandAddress: Self.operandAddress(0x3000, .literalLoad, .data)),
                Self.instruction(0x102C, ".long", "0x00201220"),
            ],
            referencedFunctions: [Self.callee.location: Self.callee, release.location: release]
        )
        #expect(disassembly.annotatedText() == """
        _function  Foundation  0x1000  48 bytes  (symbol)
        0x1000  ldr   x0, [x8, #0x868]          ; class NSCache (GOT slot)
        0x1004  ldr   x1, [x1, #0x2f0]          ; selector "initWithName:"
        0x1008  ldr   w8, [x8, #0x10]           ; ivar NSCache._name
        0x100c  adr   x0, #0x2000               ; &_callee
        0x1010  ldr   x16, [x16, #0x8]          ; slot -> _CFRelease
        0x1014  ldr   x16, [x16, #0x10]         ; slot -> _free
        0x1018  str   w9, [x8, #0x18]           ; store _gCounter+0x8
        0x101c  str   x9, [x8]                  ; store 0x9100
        0x1020  blr   x8                        ; indirect: offset 0x18, discriminator 0x1234, address-blended
        0x1024  blr   x9                        ; indirect
        0x1028  ldr   q0, #0x3000
        0x102c  .long 0x00201220

        """)
    }

    /// A C and Objective-C function compiled into a library: a call to a
    /// function of the library, a call through a stub to `puts` with the
    /// string it prints, a message sent through a selector stub, and
    /// branches inside the function.
    private static let fixtureSource = """
    #import <Foundation/Foundation.h>
    #include <stdio.h>
    __attribute__((noinline)) int annotatedCallee(int value) { return value * 3; }
    int annotatedCaller(id object, int value) {
        puts("annotated characters");
        if (value > 2) [object removeAllObjects];
        return annotatedCallee(value) + 1;
    }
    """

    /// The whole text of a compiled function, character for character —
    /// the addresses taken from the library's symbol table and its
    /// `__cstring` section, not from the analysis.
    @Test func aCompiledFunctionPrintsAsExpected() throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "AnnotatedDisassembly",
            language: .c,
            sourceFiles: [FixtureSourceFile(name: "AnnotatedDisassembly.m", contents: Self.fixtureSource)],
            arguments: ["-arch", "arm64", "-O1", "-fobjc-arc", "-framework", "Foundation"]
        )
        let machO = try MachOFile(url: library)
        let analyzer = try CrossReferenceAnalyzer(machOFiles: [machO], recordingStringReferences: true)
        let caller = try #require(analyzer.functions(inImageAt: 0).first { $0.name == .symbol("_annotatedCaller") })
        let text = try analyzer.disassembly(of: caller).annotatedText()

        func symbolAddress(_ name: String) throws -> UInt64 {
            try #require(machO.symbols.first { $0.name == name }.map { UInt64($0.offset) }, "no symbol \(name)")
        }
        let callerStart = try symbolAddress("_annotatedCaller")
        let cStrings = try #require(machO.sections64.first { $0.sectionName == "__cstring" })
        let fileBytes = try Data(contentsOf: library)
        let sectionBytes = fileBytes[cStrings.offset..<(cStrings.offset + cStrings.size)]
        let stringRange = try #require(sectionBytes.range(of: Data("annotated characters\0".utf8)))
        let stringAddress = UInt64(cStrings.address + (stringRange.lowerBound - cStrings.offset))

        func address(_ offset: UInt64) -> String { "0x" + String(callerStart + offset, radix: 16) }
        // Capstone prints the page `adrp` builds as an address, zero as `0`,
        // and an immediate up to 9 in decimal.
        let page = stringAddress & ~0xFFF
        let pageText = page == 0 ? "0" : "0x" + String(page, radix: 16)
        let pageOffset = stringAddress & 0xFFF
        let pageOffsetText = pageOffset <= 9 ? "#\(pageOffset)" : "#0x" + String(pageOffset, radix: 16)
        let stringLine = "add   x0, x0, \(pageOffsetText)".padding(toLength: 32, withPad: " ", startingAt: 0) + "; \"annotated characters\""
        // A call's target as Capstone prints it — a bare address, no `#` —
        // read from the `bl` word itself, and the comment naming it.
        let textSection = try #require(machO.sections64.first { $0.sectionName == "__text" })
        func callLine(_ offset: UInt64, _ comment: String) -> String {
            let fileOffset = textSection.offset + Int(callerStart + offset - UInt64(textSection.address))
            let word = fileBytes[fileOffset ..< fileOffset + 4].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            let displacement = Int64(Int32(bitPattern: (word & 0x03FF_FFFF) << 6) >> 6) * 4
            let target = UInt64(Int64(callerStart + offset) + displacement)
            return "bl    0x\(String(target, radix: 16))".padding(toLength: 32, withPad: " ", startingAt: 0) + "; " + comment
        }
        #expect(text == """
        _annotatedCaller  libAnnotatedDisassembly.dylib  \(address(0))  88 bytes  (symbol)
        \(address(0x00))  stp   x20, x19, [sp, #-0x20]!
        \(address(0x04))  stp   x29, x30, [sp, #0x10]
        \(address(0x08))  add   x29, sp, #0x10
        \(address(0x0C))  mov   x19, x1
        \(address(0x10))  \(callLine(0x10, "_objc_retain"))
        \(address(0x14))  mov   x20, x0
        \(address(0x18))  adrp  x0, \(pageText)
        \(address(0x1C))  \(stringLine)
        \(address(0x20))  \(callLine(0x20, "_puts"))
        \(address(0x24))  cmp   w19, #3
        \(address(0x28))  b.lt  \(address(0x34))
        \(address(0x2C))  mov   x0, x20
        \(address(0x30))  \(callLine(0x30, "_objc_msgSend$removeAllObjects; -[? removeAllObjects]"))
        \(address(0x34))  \("mov   x0, x19".padding(toLength: 32, withPad: " ", startingAt: 0)); from \(address(0x28))
        \(address(0x38))  \(callLine(0x38, "_annotatedCallee"))
        \(address(0x3C))  mov   x19, x0
        \(address(0x40))  mov   x0, x20
        \(address(0x44))  \(callLine(0x44, "_objc_release"))
        \(address(0x48))  add   w0, w19, #1
        \(address(0x4C))  ldp   x29, x30, [sp, #0x10]
        \(address(0x50))  ldp   x20, x19, [sp], #0x20
        \(address(0x54))  ret

        """)
    }

    /// What a shared cache rewrote or resolved: the string an `add` builds in
    /// libobjc's `__OBJC_RO`, where the cache keeps every selector, is the
    /// selector the rewritten load read; a C string elsewhere stays a
    /// string; a GOT slot holding a data symbol's address names the symbol
    /// (step 6A).
    @Test func whatACacheRewroteOrResolvedIsCommentedByName() {
        let function = Self.function(at: 0x1000, size: 12, name: .symbol("_function"))
        let disassembly = FunctionDisassembly(function: function, imagePath: Self.imagePath, instructions: [
            Self.instruction(0x1000, "add", "x1, x8, #0x7d0", operandAddress: Self.operandAddress(0x1F4D_8E7D0, .materialized, .cString("start"), segmentName: "__OBJC_RO")),
            Self.instruction(0x1004, "add", "x0, x0, #0x10", operandAddress: Self.operandAddress(0x5010, .materialized, .cString("start"), sectionName: "__cstring")),
            Self.instruction(0x1008, "ldr", "x8, [x8, #0x7f0]", operandAddress: Self.operandAddress(0x1E01_CC7F0, .load, .pointerSlot(.globalOffsetTable, target: .importedSymbol(name: "___stack_chk_guard")))),
        ])
        #expect(disassembly.annotatedText() == """
        _function  Foundation  0x1000  12 bytes  (symbol)
        0x1000  add   x1, x8, #0x7d0            ; selector "start"
        0x1004  add   x0, x0, #0x10             ; "start"
        0x1008  ldr   x8, [x8, #0x7f0]          ; slot -> ___stack_chk_guard

        """)
    }

    /// The same, read from this Mac's shared cache: Foundation's
    /// `-[NSOperation start]` hands its `_cmd` to `_NSMethodExceptionProem`
    /// and checks its stack guard, in the process and from the cache file.
    @Test(.enabled(if: SharedAnalyzer.analyzer != nil, "needs an arm64 process with a dyld shared cache"))
    func aCacheMethodNamesItsSelectorAndItsStackGuard() throws {
        for analyzer in [SharedAnalyzer.analyzer, RunningCacheFileAnalyzer.analyzer].compactMap({ $0 }) {
            let disassembly = try DisassemblySymbolicationTests.operationStart(in: analyzer)
            let selectorAddress = try DisassemblySymbolicationTests.selectorArgumentAddress(in: disassembly)
            let lines = disassembly.annotatedText().split(separator: "\n").map(String.init)
            let selectorInstruction = try #require(disassembly.instructions.first { $0.operandAddress?.address == selectorAddress })
            let selectorLine = try #require(lines.first { $0.hasPrefix("0x" + String(selectorInstruction.address, radix: 16) + " ") })
            #expect(selectorLine.hasSuffix("; selector \"start\""), "\(selectorLine)")
            #expect(lines.contains { $0.hasPrefix("0x") && $0.contains(" ldr ") && $0.hasSuffix("; slot -> ___stack_chk_guard") }, "\(lines.prefix(16).joined(separator: "\n"))")
            #expect(!lines.contains { $0.contains("protoPrototype") })
        }
    }

    // MARK: - Compact style

    /// The compiled function in the compact style: Capstone's own branch
    /// text rewritten to the offset it lands on, the selector stub's name
    /// left out of the send's comment, a call out of the function keeping
    /// its address.
    @Test func aCompiledFunctionPrintsCompactly() throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "AnnotatedDisassembly",
            language: .c,
            sourceFiles: [FixtureSourceFile(name: "AnnotatedDisassembly.m", contents: Self.fixtureSource)],
            arguments: ["-arch", "arm64", "-O1", "-fobjc-arc", "-framework", "Foundation"]
        )
        let machO = try MachOFile(url: library)
        let analyzer = try CrossReferenceAnalyzer(machOFiles: [machO], recordingStringReferences: true)
        let caller = try #require(analyzer.functions(inImageAt: 0).first { $0.name == .symbol("_annotatedCaller") })
        let disassembly = try analyzer.disassembly(of: caller)
        let lines = disassembly.annotatedText(style: .compact).split(separator: "\n").map(String.init)
        #expect(lines.first == disassembly.annotatedText().split(separator: "\n").first.map(String.init))
        #expect(lines.count == 1 + 22)
        #expect(lines[1] == "+0x0 stp x20, x19, [sp, #-0x20]!")
        #expect(lines[11] == "+0x28 b.lt +0x34")
        #expect(lines[13].hasPrefix("+0x30 bl 0x"))
        #expect(lines[13].hasSuffix(" ; -[? removeAllObjects]"))
        #expect(lines[15].hasPrefix("+0x38 bl 0x"))
        #expect(lines[15].hasSuffix(" ; _annotatedCallee"))
        #expect(lines[22] == "+0x54 ret")
    }


    /// The compact style starts each line with its instruction's offset
    /// into the function, `+0x` and lowercase hexadecimal, and puts one
    /// space between the fields: no column is padded, ` ; ` opens the
    /// comment.
    @Test func compactLinesStartWithTheirOffset() {
        let function = Self.function(at: 0x1000, size: 20, name: .symbol("_function"))
        let disassembly = FunctionDisassembly(function: function, imagePath: Self.imagePath, instructions: [
            Self.instruction(0x1000, "pacibsp"),
            Self.instruction(0x1004, "sub", "sp, sp, #0x90"),
            Self.instruction(0x1008, "ldr", "x16, [x16, #0x10]", operandAddress: Self.operandAddress(0x7010, .load, .pointerSlot(.globalOffsetTable, target: .importedSymbol(name: "_free")))),
            Self.instruction(0x100C, "stp", "x29, x30, [sp, #0x80]"),
            Self.instruction(0x1010, "retab"),
        ])
        #expect(disassembly.annotatedText(style: .compact) == """
        _function  Foundation  0x1000  20 bytes  (symbol)
        +0x0 pacibsp
        +0x4 sub sp, sp, #0x90
        +0x8 ldr x16, [x16, #0x10] ; slot -> _free
        +0xc stp x29, x30, [sp, #0x80]
        +0x10 retab

        """)
    }

    /// A branch to an instruction of this function goes to that offset,
    /// spelled as the line it lands on starts — whichever instruction
    /// branches — and the rest of the operand text is left alone. A text
    /// in which no `0x…` token spells the target keeps Capstone's words.
    @Test func compactBranchesInsideTheFunctionGoToTheirOffset() {
        let loop = Self.function(at: 0x1000, size: 0x20, name: .symbol("_loop"))
        func branch(_ address: UInt64, _ mnemonic: String, _ operandText: String, to target: UInt64) -> DisassembledInstruction {
            Self.instruction(address, mnemonic, operandText, operandAddress: Self.operandAddress(target, .branchTarget, Self.functionMeaning(loop, at: target), function: loop))
        }
        let disassembly = FunctionDisassembly(function: loop, imagePath: Self.imagePath, instructions: [
            branch(0x1000, "cbz", "x0, 0x101c", to: 0x101C),
            branch(0x1004, "tbz", "w1, #0x10, 0x1000", to: 0x1000),
            branch(0x1008, "b.eq", "0x1004", to: 0x1004),
            branch(0x100C, "cbnz", "x0, 0x1010", to: 0x1010),
            branch(0x1010, "tbnz", "w2, #3, 0x1018", to: 0x1018),
            branch(0x1014, "b", "0x9999", to: 0x1000),
            Self.instruction(0x1018, "bl", "0x1000", operandAddress: Self.operandAddress(0x1000, .callTarget, Self.functionMeaning(loop, at: 0x1000), function: loop)),
            Self.instruction(0x101C, "ret"),
        ])
        #expect(disassembly.annotatedText(style: .compact) == """
        _loop  Foundation  0x1000  32 bytes  (symbol)
        +0x0 cbz x0, +0x1c ; from +0x4, +0x14
        +0x4 tbz w1, #0x10, +0x0 ; from +0x8
        +0x8 b.eq +0x4
        +0xc cbnz x0, +0x10
        +0x10 tbnz w2, #3, +0x18 ; from +0xc
        +0x14 b 0x9999
        +0x18 bl +0x0 ; from +0x10
        +0x1c ret ; from +0x0

        """)
    }

    /// A branch or a call out of the function — to another function, or to
    /// the address just past this one's last byte — keeps the address
    /// Capstone printed, which `disassemble --function` takes, and the
    /// comment names the target as in the aligned style.
    @Test func compactBranchesOutsideTheFunctionKeepTheirAddress() {
        let caller = Self.function(at: 0x1000, size: 16, name: .symbol("_caller"))
        let next = Self.function(at: 0x1010, size: 8, name: .symbol("_next"))
        let unnamed = Self.function(at: 0x5000, size: 0x20, name: nil)
        let disassembly = FunctionDisassembly(function: caller, imagePath: Self.imagePath, instructions: [
            Self.instruction(0x1000, "bl", "0x2000", operandAddress: Self.operandAddress(0x2000, .callTarget, Self.functionMeaning(Self.callee, at: 0x2000), function: Self.callee)),
            Self.instruction(0x1004, "b.ne", "0x2010", operandAddress: Self.operandAddress(0x2010, .branchTarget, Self.functionMeaning(Self.callee, at: 0x2010), function: Self.callee)),
            Self.instruction(0x1008, "bl", "0x5000", operandAddress: Self.operandAddress(0x5000, .callTarget, Self.functionMeaning(unnamed, at: 0x5000), function: unnamed)),
            Self.instruction(0x100C, "b", "0x1010", operandAddress: Self.operandAddress(0x1010, .branchTarget, Self.functionMeaning(next, at: 0x1010), function: next)),
        ])
        #expect(disassembly.annotatedText(style: .compact) == """
        _caller  Foundation  0x1000  16 bytes  (symbol)
        +0x0 bl 0x2000 ; _callee
        +0x4 b.ne 0x2010 ; _callee+0x10
        +0x8 bl 0x5000
        +0xc b 0x1010 ; _next

        """)
    }

    /// A send through a selector stub names the method alone: the
    /// `_objc_msgSend$<selector>` stub before it says nothing the method
    /// does not — for an instance method of a known class, a class method
    /// and a receiver nobody knows alike. A send through `objc_msgSend`
    /// itself, or to `super`, keeps the name of what it calls.
    @Test func compactSendCommentsNameTheMethodOnce() {
        let method = Self.function(at: 0x1000, size: 20, name: .objectiveCMethod(className: "NSOperation", selector: "start", isClassMethod: false))
        func selectorStub(_ address: UInt64, _ selector: String) -> OperandAddress {
            Self.operandAddress(address, .callTarget, .stub(hops: [address], target: .messageSend(selector: selector, receiver: .unknown)))
        }
        let messageSend = Self.operandAddress(0x6100, .callTarget, .stub(hops: [0x6100], target: .importedSymbol(name: "_objc_msgSend")))
        let superSend = Self.operandAddress(0x6200, .callTarget, .stub(hops: [0x6200], target: .importedSymbol(name: "_objc_msgSendSuper2")))
        let disassembly = FunctionDisassembly(function: method, imagePath: Self.imagePath, instructions: [
            Self.instruction(0x1000, "bl", "0x6000", operandAddress: selectorStub(0x6000, "isReady"), references: [
                Self.reference(at: 0x1000, in: method, .call, .messageSend(selector: "isReady", receiver: .methodReceiver), route: .imageStub),
            ]),
            Self.instruction(0x1004, "bl", "0x6020", operandAddress: selectorStub(0x6020, "string"), references: [
                Self.reference(at: 0x1004, in: method, .call, .messageSend(selector: "string", receiver: .classLiteral("NSString")), route: .imageStub),
            ]),
            Self.instruction(0x1008, "bl", "0x6040", operandAddress: selectorStub(0x6040, "setTotalUnitCount:"), references: [
                Self.reference(at: 0x1008, in: method, .call, .messageSend(selector: "setTotalUnitCount:", receiver: .unknown), route: .imageStub),
            ]),
            Self.instruction(0x100C, "bl", "0x6100", operandAddress: messageSend, references: [
                Self.reference(at: 0x100C, in: method, .call, .messageSend(selector: "cancel", receiver: .unknown), route: .imageStub),
            ]),
            Self.instruction(0x1010, "bl", "0x6200", operandAddress: superSend, references: [
                Self.reference(at: 0x1010, in: method, .call, .superMessageSend(selector: "start", className: "NSObject"), route: .imageStub),
            ]),
        ])
        #expect(disassembly.annotatedText(style: .compact) == """
        -[NSOperation start]  Foundation  0x1000  20 bytes  (ObjC method table)
        +0x0 bl 0x6000 ; -[NSOperation isReady]
        +0x4 bl 0x6020 ; +[NSString string]
        +0x8 bl 0x6040 ; -[? setTotalUnitCount:]
        +0xc bl 0x6100 ; _objc_msgSend; -[? cancel]
        +0x10 bl 0x6200 ; _objc_msgSendSuper2; -[super start] above NSObject

        """)
        #expect(disassembly.annotatedText().contains("; _objc_msgSend$isReady; -[NSOperation isReady]"))
    }

    /// A send through a selector stub the scan did not recognize keeps the
    /// stub's name, the only name the line has for it — and so does one
    /// whose recorded method sends another selector.
    @Test func compactSendsNobodyRecognizedKeepTheStubName() {
        let caller = Self.function(at: 0x1000, size: 8, name: .symbol("_caller"))
        let disassembly = FunctionDisassembly(function: caller, imagePath: Self.imagePath, instructions: [
            Self.instruction(0x1000, "bl", "0x6040", operandAddress: Self.operandAddress(0x6040, .callTarget, .stub(hops: [0x6040], target: .messageSend(selector: "count", receiver: .unknown)))),
            Self.instruction(0x1004, "bl", "0x6060", operandAddress: Self.operandAddress(0x6060, .callTarget, .stub(hops: [0x6060], target: .messageSend(selector: "count", receiver: .unknown))), references: [
                Self.reference(at: 0x1004, in: caller, .call, .messageSend(selector: "length", receiver: .unknown), route: .imageStub),
            ]),
        ])
        #expect(disassembly.annotatedText(style: .compact) == """
        _caller  Foundation  0x1000  8 bytes  (symbol)
        +0x0 bl 0x6040 ; _objc_msgSend$count
        +0x4 bl 0x6060 ; _objc_msgSend$count; -[? length]

        """)
    }

    /// The header is the aligned style's, character for character: a named
    /// function's, a method's, an unnamed function's with its context.
    @Test func compactHeaderIsTheAlignedHeader() {
        let caller = Self.function(at: 0x3000, size: 8, name: .objectiveCMethod(className: "NSCache", selector: "initWithName:", isClassMethod: false))
        let cases: [(FunctionDisassembly, UnnamedFunctionContext?)] = [
            (FunctionDisassembly(function: Self.callee, imagePath: Self.imagePath, instructions: [Self.instruction(0x2000, "ret")]), nil),
            (FunctionDisassembly(function: caller, imagePath: Self.imagePath, instructions: [Self.instruction(0x3000, "ret")]), nil),
            (FunctionDisassembly(function: Self.function(at: 0x1000, size: 4, name: nil), imagePath: Self.imagePath, instructions: [Self.instruction(0x1000, "ret")]), nil),
            (
                FunctionDisassembly(function: Self.function(at: 0x1000, size: 4, name: nil), imagePath: Self.imagePath, instructions: [Self.instruction(0x1000, "ret")]),
                UnnamedFunctionContext(callers: [caller], addressTakers: [])
            ),
        ]
        for (disassembly, context) in cases {
            let alignedHeader = disassembly.annotatedText(context: context).split(separator: "\n").first
            let compactHeader = disassembly.annotatedText(style: .compact, context: context).split(separator: "\n").first
            #expect(compactHeader != nil)
            #expect(compactHeader == alignedHeader)
        }
        #expect(FunctionDisassembly(function: Self.function(at: 0x1000, size: 4, name: nil), imagePath: Self.imagePath, instructions: [Self.instruction(0x1000, "ret")])
            .annotatedText(style: .compact, context: UnnamedFunctionContext(callers: [caller], addressTakers: [])) == """
        0x1000  Foundation  4 bytes  (no name; only called from -[NSCache initWithName:])
        +0x0 ret

        """)
    }

    /// Every comment other than a send's reads as in the aligned style: a
    /// string quoted and cut, a constant string, a selector, a class read
    /// through a GOT slot, an instance variable, a function's address, a
    /// slot and what it holds, a stub, a store, an indirect call, a Swift
    /// name — mangled when asked for. Operand addresses other than a branch
    /// target's are Capstone's.
    @Test func compactKeepsEveryOtherComment() {
        let function = Self.function(at: 0x1000, size: 52, name: .symbol("_function"))
        let release = Self.function(at: 0x9000, size: 0x10, name: .symbol("_CFRelease"), imageIndex: 1)
        let classLocation = Self.location(0xA000, imageIndex: 1)
        let longCharacters = String(repeating: "a", count: 150)
        let printName = "_$ss5print_9separator10terminatoryypd_S2StF"
        let disassembly = FunctionDisassembly(
            function: function,
            imagePath: Self.imagePath,
            instructions: [
                Self.instruction(0x1000, "adrp", "x0, 0x4000"),
                Self.instruction(0x1004, "add", "x0, x0, #0x1a0", operandAddress: Self.operandAddress(0x41A0, .materialized, .cString("line one\n\"quoted\""), sectionName: "__cstring")),
                Self.instruction(0x1008, "add", "x2, x2, #0x1c0", operandAddress: Self.operandAddress(0x51C0, .materialized, .constantString(longCharacters), sectionName: "__cfstring")),
                Self.instruction(0x100C, "ldr", "x1, [x1, #0x2f0]", operandAddress: Self.operandAddress(0x82F0, .load, .pointerSlot(.selectorReference, target: .selector("initWithName:")))),
                Self.instruction(0x1010, "ldr", "x0, [x8, #0x868]", operandAddress: Self.operandAddress(0x7868, .load, .pointerSlot(.globalOffsetTable, target: .objectiveCClass(name: "NSCache", location: classLocation))), references: [
                    Self.reference(at: 0x1010, in: function, .reference, .objectiveCClass(name: "NSCache", location: classLocation), route: .pointerSlot),
                ]),
                Self.instruction(0x1014, "ldr", "w8, [x8, #0x10]", operandAddress: Self.operandAddress(0x8410, .load, .pointerSlot(.instanceVariableOffset, target: .objectiveCInstanceVariable(className: "NSCache", name: "_name"))), references: [
                    Self.reference(at: 0x1014, in: function, .reference, .objectiveCInstanceVariable(className: "NSCache", name: "_name"), route: .pointerSlot),
                ]),
                Self.instruction(0x1018, "adr", "x0, 0x2000", operandAddress: Self.operandAddress(0x2000, .materialized, Self.functionMeaning(Self.callee, at: 0x2000), function: Self.callee), references: [
                    Self.reference(at: 0x1018, in: function, .reference, .function(Self.callee.location), route: .addressMaterialization),
                ]),
                Self.instruction(0x101C, "ldr", "x16, [x16, #0x8]", operandAddress: Self.operandAddress(0x7008, .load, .pointerSlot(.globalOffsetTable, target: .function(release.location)))),
                Self.instruction(0x1020, "add", "x1, x1, #0x0", operandAddress: Self.operandAddress(0x6000, .materialized, .stub(hops: [0x6000], target: .importedSymbol(name: printName)))),
                Self.instruction(0x1024, "str", "w9, [x8, #0x18]", operandAddress: Self.operandAddress(0x9018, .store, .symbol(name: "_gCounter", offset: 8))),
                Self.instruction(0x1028, "blr", "x8", references: [
                    Self.reference(at: 0x1028, in: function, .call, .indirect(IndirectCallEvidence(tableOffset: 0x18, pointerAuthenticationConstant: 0x1234, isAddressBlended: true)), route: .indirect),
                ]),
                Self.instruction(0x102C, "adr", "x3, 0x1000", operandAddress: Self.operandAddress(0x1000, .materialized, Self.functionMeaning(function, at: 0x1000), function: function)),
                Self.instruction(0x1030, ".long", "0x00201220"),
            ],
            referencedFunctions: [Self.callee.location: Self.callee, release.location: release]
        )
        let truncated = String(repeating: "a", count: 80) + "…" + String(repeating: "a", count: 40)
        #expect(disassembly.annotatedText(style: .compact) == """
        _function  Foundation  0x1000  52 bytes  (symbol)
        +0x0 adrp x0, 0x4000
        +0x4 add x0, x0, #0x1a0 ; "line one\\n\\"quoted\\""
        +0x8 add x2, x2, #0x1c0 ; @"\(truncated)"
        +0xc ldr x1, [x1, #0x2f0] ; selector "initWithName:"
        +0x10 ldr x0, [x8, #0x868] ; class NSCache (GOT slot)
        +0x14 ldr w8, [x8, #0x10] ; ivar NSCache._name
        +0x18 adr x0, 0x2000 ; &_callee
        +0x1c ldr x16, [x16, #0x8] ; slot -> _CFRelease
        +0x20 add x1, x1, #0x0 ; stub -> print(_:separator:terminator:)
        +0x24 str w9, [x8, #0x18] ; store _gCounter+0x8
        +0x28 blr x8 ; indirect: offset 0x18, discriminator 0x1234, address-blended
        +0x2c adr x3, 0x1000 ; &_function
        +0x30 .long 0x00201220

        """)
        let mangledLines = disassembly.annotatedText(swiftSymbols: .mangled, style: .compact).split(separator: "\n")
        #expect(mangledLines.contains("+0x20 add x1, x1, #0x0 ; stub -> \(printName)"))
    }

    // MARK: - Exception ranges

    /// An exception type as a GOT slot bound to `symbol`, the symbol at the
    /// address, or an address nothing names.
    private static func exceptionType(_ symbol: String?, at address: UInt64, throughSlot: Bool = true) -> ExceptionType {
        let meaning: AddressSymbolication.Meaning = if let symbol {
            throughSlot ? .pointerSlot(.globalOffsetTable, target: .importedSymbol(name: symbol)) : .symbol(name: symbol, offset: 0)
        } else {
            .data
        }
        return ExceptionType(address: address, symbolication: AddressSymbolication(address: address, imagePath: imagePath, segmentName: "__DATA_CONST", sectionName: "__got", meaning: meaning))
    }

    /// A function guarding one call: `mov`, the call, `ret`, and a landing
    /// pad that calls again.
    private static func guardedCall(_ ranges: [ExceptionRange], referencedFunctions: [CodeLocation: CodeFunction] = [:]) -> FunctionDisassembly {
        let function = Self.function(at: 0x1000, size: 16, name: .symbol("_guarded"))
        return FunctionDisassembly(function: function, imagePath: Self.imagePath, instructions: [
            Self.instruction(0x1000, "mov", "x0, x19"),
            Self.instruction(0x1004, "bl", "#0x2000", operandAddress: Self.operandAddress(0x2000, .callTarget, Self.functionMeaning(Self.callee, at: 0x2000), function: Self.callee)),
            Self.instruction(0x1008, "ret"),
            Self.instruction(0x100C, "bl", "#0x2000", operandAddress: Self.operandAddress(0x2000, .callTarget, Self.functionMeaning(Self.callee, at: 0x2000), function: Self.callee)),
        ], referencedFunctions: referencedFunctions.merging([Self.callee.location: Self.callee]) { first, _ in first }, exceptionRanges: ranges)
    }

    /// A range's first instruction says where the range ends and where its
    /// exceptions land; the landing pad says which range lands there and
    /// what it does with the exception, after what the line already says.
    @Test func aRangeStartNamesItsEndAndLandingPad() {
        let disassembly = Self.guardedCall([
            ExceptionRange(addresses: 0x1000 ..< 0x1008, landingPad: 0x100C, handlers: [.catchAll]),
        ])
        #expect(disassembly.annotatedText() == """
        _guarded  Foundation  0x1000  16 bytes  (symbol)
        0x1000  mov   x0, x19                   ; try until 0x1008 -> landing pad 0x100c
        0x1004  bl    #0x2000                   ; _callee
        0x1008  ret
        0x100c  bl    #0x2000                   ; _callee; landing pad for 0x1000..<0x1008: catch all

        """)
    }

    /// The compact style spells every address in the function as the
    /// offset its line starts with.
    @Test func theCompactStyleSpellsRangeOffsets() {
        let disassembly = Self.guardedCall([
            ExceptionRange(addresses: 0x1000 ..< 0x1008, landingPad: 0x100C, handlers: [.catchAll]),
        ])
        #expect(disassembly.annotatedText(style: .compact) == """
        _guarded  Foundation  0x1000  16 bytes  (symbol)
        +0x0 mov x0, x19 ; try until +0x8 -> landing pad +0xc
        +0x4 bl #0x2000 ; _callee
        +0x8 ret
        +0xc bl #0x2000 ; _callee; landing pad for +0x0..<+0x8: catch all

        """)
    }

    /// A landing pad several ranges share lists every one of them, in table
    /// order, in one note while they land alike.
    @Test func aLandingPadListsEveryRangeLandingThere() {
        let function = Self.function(at: 0x1000, size: 24, name: .symbol("_shared"))
        let disassembly = FunctionDisassembly(function: function, imagePath: Self.imagePath, instructions: [
            Self.instruction(0x1000, "nop"),
            Self.instruction(0x1004, "nop"),
            Self.instruction(0x1008, "nop"),
            Self.instruction(0x100C, "ret"),
            Self.instruction(0x1010, "nop"),
            Self.instruction(0x1014, "nop"),
        ], exceptionRanges: [
            ExceptionRange(addresses: 0x1000 ..< 0x1004, landingPad: 0x1010, handlers: [.catchAll]),
            ExceptionRange(addresses: 0x1004 ..< 0x1008, landingPad: 0x1014, handlers: [.cleanup]),
            ExceptionRange(addresses: 0x1008 ..< 0x100C, landingPad: 0x1010, handlers: [.catchAll]),
        ])
        #expect(disassembly.annotatedText() == """
        _shared  Foundation  0x1000  24 bytes  (symbol)
        0x1000  nop                             ; try until 0x1004 -> landing pad 0x1010
        0x1004  nop                             ; try until 0x1008 -> landing pad 0x1014
        0x1008  nop                             ; try until 0x100c -> landing pad 0x1010
        0x100c  ret
        0x1010  nop                             ; landing pad for 0x1000..<0x1004, 0x1008..<0x100c: catch all
        0x1014  nop                             ; landing pad for 0x1004..<0x1008: cleanup

        """)
    }

    /// Ranges a pad handles differently get a note each.
    @Test func rangesLandingDifferentlyGetANoteEach() {
        let disassembly = Self.guardedCall([
            ExceptionRange(addresses: 0x1000 ..< 0x1004, landingPad: 0x100C, handlers: [.catchAll]),
            ExceptionRange(addresses: 0x1004 ..< 0x1008, landingPad: 0x100C, handlers: [.cleanup]),
        ])
        let lines = disassembly.annotatedText().split(separator: "\n").map(String.init)
        #expect(lines.last == "0x100c  bl    #0x2000                   ; _callee; landing pad for 0x1000..<0x1004: catch all; landing pad for 0x1004..<0x1008: cleanup")
    }

    /// Each handler spells its kind, a caught type by its name: an
    /// Objective-C class by the class its exception record names, `id`'s
    /// record as `id`, C++ type information by its symbol, as every C++ name
    /// of this text — in the order the personality routine tries them.
    @Test func handlersSpellTheirKinds() {
        let disassembly = Self.guardedCall([
            ExceptionRange(addresses: 0x1000 ..< 0x1008, landingPad: 0x100C, handlers: [
                .catching(Self.exceptionType("_OBJC_EHTYPE_$_NSException", at: 0x7000)),
                .catching(Self.exceptionType("_OBJC_EHTYPE_id", at: 0x7008)),
                .catching(Self.exceptionType("__ZTISt13runtime_error", at: 0x7010, throughSlot: false)),
                .exceptionSpecification,
                .cleanup,
            ]),
        ])
        let lines = disassembly.annotatedText().split(separator: "\n").map(String.init)
        #expect(lines.last == "0x100c  bl    #0x2000                   ; _callee; landing pad for 0x1000..<0x1008: catch NSException, catch id, catch __ZTISt13runtime_error, exception specification, cleanup")
    }

    /// A caught type nothing names is spelled by its address.
    @Test func anUnnamedCatchTypeIsSpelledByAddress() {
        let disassembly = Self.guardedCall([
            ExceptionRange(addresses: 0x1000 ..< 0x1008, landingPad: 0x100C, handlers: [.catching(Self.exceptionType(nil, at: 0x7020))]),
        ])
        let lines = disassembly.annotatedText().split(separator: "\n").map(String.init)
        #expect(lines.last == "0x100c  bl    #0x2000                   ; _callee; landing pad for 0x1000..<0x1008: catch 0x7020")
    }

    /// A landing pad outside the function is spelled by its address and the
    /// function holding it, and no line of this function names the range.
    @Test func aLandingPadOutsideTheFunctionIsNamed() {
        let cold = Self.function(at: 0x3000, size: 0x20, name: .symbol("_guarded.cold.1"))
        let disassembly = Self.guardedCall([
            ExceptionRange(addresses: 0x1000 ..< 0x1008, landingPad: 0x3010, handlers: [.catchAll]),
        ], referencedFunctions: [Self.location(0x3010): cold])
        let lines = disassembly.annotatedText().split(separator: "\n").map(String.init)
        #expect(lines[1] == "0x1000  mov   x0, x19                   ; try until 0x1008 -> landing pad 0x3010 (_guarded.cold.1+0x10)")
        #expect(!lines.contains { $0.contains("landing pad for") })
    }

    /// A line's own comments come first, then the ranges landing at it, the
    /// range it starts and the branches reaching it.
    @Test func theNewNotesFollowTheExistingComments() {
        let function = Self.function(at: 0x1000, size: 16, name: .symbol("_noted"))
        let disassembly = FunctionDisassembly(function: function, imagePath: Self.imagePath, instructions: [
            Self.instruction(0x1000, "cbz", "x0, #0x1008", operandAddress: Self.operandAddress(0x1008, .branchTarget, Self.functionMeaning(function, at: 0x1008), function: function)),
            Self.instruction(0x1004, "nop"),
            Self.instruction(0x1008, "bl", "#0x2000", operandAddress: Self.operandAddress(0x2000, .callTarget, Self.functionMeaning(Self.callee, at: 0x2000), function: Self.callee)),
            Self.instruction(0x100C, "ret"),
        ], referencedFunctions: [Self.callee.location: Self.callee], exceptionRanges: [
            ExceptionRange(addresses: 0x1000 ..< 0x1004, landingPad: 0x1008, handlers: [.catchAll]),
            ExceptionRange(addresses: 0x1008 ..< 0x100C, landingPad: 0x100C, handlers: [.cleanup]),
        ])
        let lines = disassembly.annotatedText().split(separator: "\n").map(String.init)
        #expect(lines[3] == "0x1008  bl    #0x2000                   ; _callee; landing pad for 0x1000..<0x1004: catch all; try until 0x100c -> landing pad 0x100c; from 0x1000")
    }

    // MARK: - Branch sources

    /// A line two branches reach names both, in address order.
    @Test func aBranchTargetListsItsSourcesInAddressOrder() {
        let loop = Self.function(at: 0x1000, size: 16, name: .symbol("_loop"))
        func branch(_ address: UInt64, _ mnemonic: String, _ operandText: String, to target: UInt64) -> DisassembledInstruction {
            Self.instruction(address, mnemonic, operandText, operandAddress: Self.operandAddress(target, .branchTarget, Self.functionMeaning(loop, at: target), function: loop))
        }
        let disassembly = FunctionDisassembly(function: loop, imagePath: Self.imagePath, instructions: [
            branch(0x1000, "b.ne", "#0x100c", to: 0x100C),
            branch(0x1004, "cbz", "x0, #0x100c", to: 0x100C),
            branch(0x1008, "b", "#0x1000", to: 0x1000),
            Self.instruction(0x100C, "ret"),
        ])
        #expect(disassembly.annotatedText() == """
        _loop  Foundation  0x1000  16 bytes  (symbol)
        0x1000  b.ne  #0x100c                   ; from 0x1008
        0x1004  cbz   x0, #0x100c
        0x1008  b     #0x1000
        0x100c  ret                             ; from 0x1000, 0x1004

        """)
    }

    /// A call into the function is no branch: the line it reaches names no
    /// source.
    @Test func aCallIsNoSource() {
        let recursive = Self.function(at: 0x1000, size: 8, name: .symbol("_recursive"))
        let disassembly = FunctionDisassembly(function: recursive, imagePath: Self.imagePath, instructions: [
            Self.instruction(0x1000, "bl", "#0x1004", operandAddress: Self.operandAddress(0x1004, .callTarget, Self.functionMeaning(recursive, at: 0x1004), function: recursive)),
            Self.instruction(0x1004, "ret"),
        ])
        #expect(!disassembly.annotatedText().contains("from"))
    }

    /// A branch out of the function reaches no line of it — not even the
    /// address just past its end.
    @Test func aBranchLeavingTheFunctionIsNoSource() {
        let caller = Self.function(at: 0x1000, size: 8, name: .symbol("_caller"))
        let next = Self.function(at: 0x1008, size: 8, name: .symbol("_next"))
        let disassembly = FunctionDisassembly(function: caller, imagePath: Self.imagePath, instructions: [
            Self.instruction(0x1000, "b", "#0x1008", operandAddress: Self.operandAddress(0x1008, .branchTarget, Self.functionMeaning(next, at: 0x1008), function: next)),
            Self.instruction(0x1004, "ret"),
        ], referencedFunctions: [next.location: next])
        #expect(!disassembly.annotatedText().contains("from"))
    }

    // MARK: - Long strings

    private static func stringLine(_ characters: String) -> String {
        let function = Self.function(at: 0x1000, size: 4, name: .symbol("_string"))
        let disassembly = FunctionDisassembly(function: function, imagePath: Self.imagePath, instructions: [
            Self.instruction(0x1000, "add", "x0, x0, #0x1a0", operandAddress: Self.operandAddress(0x41A0, .materialized, .cString(characters), sectionName: "__cstring")),
        ])
        return disassembly.annotatedText(style: .compact).split(separator: "\n").map(String.init)[1]
    }

    /// A string of up to 120 characters is quoted whole.
    @Test func aStringOfAtMostOneHundredTwentyCharactersIsWhole() {
        let characters = String(repeating: "b", count: 120)
        #expect(Self.stringLine(characters) == "+0x0 add x0, x0, #0x1a0 ; \"\(characters)\"")
    }

    /// A longer one keeps its first 80 and its last 40 characters: a path
    /// keeps its file name.
    @Test func aLongerStringKeepsItsFirstEightyAndLastFortyCharacters() {
        let characters = String(repeating: "h", count: 80) + String(repeating: "m", count: 30) + String(repeating: "t", count: 40)
        #expect(Self.stringLine(characters) == "+0x0 add x0, x0, #0x1a0 ; \"\(String(repeating: "h", count: 80))…\(String(repeating: "t", count: 40))\"")
    }

    /// The cut counts characters, not their escapes: a quote ending the head
    /// and a newline opening the tail are escaped whole.
    @Test func escapesAreAppliedAfterTheCut() {
        let characters = String(repeating: "a", count: 79) + "\"" + String(repeating: "m", count: 10) + "\n" + String(repeating: "b", count: 39)
        #expect(Self.stringLine(characters) == "+0x0 add x0, x0, #0x1a0 ; \"\(String(repeating: "a", count: 79))\\\"…\\n\(String(repeating: "b", count: 39))\"")
    }
}
