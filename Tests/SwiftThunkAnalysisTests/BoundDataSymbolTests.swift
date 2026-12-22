import Foundation
import Testing
import MachOKit
import MachOFoundation
@_spi(Internals) import MachOAddressResolution
import Demangling
import SwiftSectionFixtureSupport
import SwiftSectionTestingSupport
@testable import SwiftThunkAnalysis

/// What a data symbol a thunk loads is, told from its name alone — the five
/// kinds the evaluator distinguishes — and how a metadata symbol is turned
/// back into the type it names.
@Suite(ExclusiveImageAccess(RuntimeBuiltProbe.moduleName))
struct BoundDataSymbolTests {
    /// Every kind, spelled as a bind spells it (leading underscore) and as a
    /// symbol table may (without).
    @Test func dataSymbolNamesAreClassifiedByWhatTheyDemangleTo() {
        let expectedKinds: [String: ThunkBoundDataSymbol.Kind] = [
            // A compiler's `…N` is an alias of the address point.
            "_$sSiN": .typeMetadata,
            "$sSiN": .typeMetadata,
            "_$s15Synchronization5MutexVN": .typeMetadata,
            "_$sSDySSypGN": .typeMetadata,
            "_$sSo8NSObjectCN": .typeMetadata,
            // The runtime's own records are full metadata.
            "_$sytN": .fullTypeMetadata,
            "_$sypN": .fullTypeMetadata,
            "_$syXlN": .fullTypeMetadata,
            "_$sBoN": .fullTypeMetadata,
            "_$sBi64_N": .fullTypeMetadata,
            "_$s7ElementSTTl": .associatedTypeDescriptor,
            "_$sSTTL": .protocolRequirementsBaseDescriptor,
            "_OBJC_CLASS_$_NSObject": .objCClass,
            "OBJC_CLASS_$_NSObject": .objCClass,
        ]
        for (name, kind) in expectedKinds {
            #expect(MachOThunkEnvironment.dataSymbol(named: name) == ThunkBoundDataSymbol(name: name, kind: kind), "\(name)")
        }
    }

    /// Anything else is no data symbol the evaluator can use: a function, a
    /// descriptor of another kind, the full metadata symbol a compiler
    /// emits (`…Mf`, whose address point is not 8 bytes in for a class), a
    /// C global, and a name that does not demangle.
    @Test func otherNamesAreNoDataSymbol() {
        for name in [
            "_$sSiMa",
            "_$sSiMn",
            "_$sSiMf",
            "_$s7SwiftUI4ViewPAAE34staticAllowsWindowActivationEventsQryFQOMQ",
            "_NSFoundationVersionNumber",
            "_swift_getWitnessTable",
            "_OBJC_METACLASS_$_NSObject",
            "_$sNotAMangling",
        ] {
            #expect(MachOThunkEnvironment.dataSymbol(named: name) == nil, "\(name)")
        }
    }

    /// The metadata symbol's node is the type it is the metadata of.
    @Test func metadataSymbolNamesTheTypeItIsTheMetadataOf() async throws {
        let printedTypes = [
            "_$sSiN": "Swift.Int",
            "_$sytN": "()",
            "_$sSDySSypGN": "Swift.Dictionary<Swift.String, Any>",
        ]
        for (symbolName, printedType) in printedTypes {
            let node = try #require(ThunkTypeNodeBuilder.typeNode(forMetadataSymbolNamed: symbolName), "\(symbolName)")
            #expect(node.kind == .type)
            #expect(await node.print(using: DemangleOptions.default) == printedType)
        }
        #expect(ThunkTypeNodeBuilder.typeNode(forMetadataSymbolNamed: "_$sSiMa") == nil)
        #expect(ThunkTypeNodeBuilder.typeNode(forMetadataSymbolNamed: "_NSFoundationVersionNumber") == nil)
    }

    /// The probe binds `()`'s metadata by name: the environment answers the
    /// slot with the symbol, as full metadata.
    @Test func probeSlotBoundToTheEmptyTupleIsFullMetadata() throws {
        let machOFile = try RuntimeBuiltProbe.machOFile(.unstripped)
        let resolver = SlotResolver(machO: machOFile)
        let environment = MachOThunkEnvironment(machO: machOFile)
        var emptyTupleSlots: [UInt64] = []
        for section in machOFile.sections64 where section.sectionName == "__got" || section.sectionName == "__auth_got" {
            for slotIndex in 0 ..< section.size / 8 {
                let slot = UInt64(section.address) &+ UInt64(slotIndex * 8)
                guard case .boundSymbol(let name)? = resolver.content(ofSlotAt: slot) else { continue }
                if name == "_$sytN" { emptyTupleSlots.append(slot) }
            }
        }
        let slot = try #require(emptyTupleSlots.first, "the probe binds no slot to _$sytN")
        #expect(environment.dataSymbol(boundInSlotAt: slot) == ThunkBoundDataSymbol(name: "_$sytN", kind: .fullTypeMetadata))
    }

    /// The probe's own class `ClosureHolder` carries its metadata symbol: at
    /// its address the environment answers it, 8 bytes on nothing.
    @Test func ownMetadataSymbolIsAnsweredAtItsAddress() throws {
        let machOFile = try RuntimeBuiltProbe.machOFile(.unstripped)
        let symbolName = "_$s17RuntimeBuiltProbe13ClosureHolderCN"
        // A debug-map entry shares the name and carries the value 0.
        var symbolValue: Int?
        for symbol in try #require(machOFile.symbols64) where symbol.name == symbolName && symbol.offset != 0 {
            symbolValue = symbol.offset
            break
        }
        let value = try #require(symbolValue, "no \(symbolName) in the probe")
        let address = try #require(ImageAddressSpace(of: machOFile).address(forSymbolValue: value))
        let environment = MachOThunkEnvironment(machO: machOFile)
        #expect(environment.dataSymbol(at: address) == ThunkBoundDataSymbol(name: symbolName, kind: .typeMetadata))
        #expect(environment.dataSymbol(at: address + 8) == nil)
    }

    /// A function type's parameter flags array is read as 32-bit words at
    /// its address in the image — here the probe's Mach-O header, whose
    /// first two words are the magic and the CPU type. An address outside
    /// the image reads nothing.
    @Test func constantWordsAreReadAtTheirAddress() throws {
        let machOFile = try RuntimeBuiltProbe.machOFile(.unstripped)
        let headerAddress = try #require(ImageAddressSpace(of: machOFile).address(forOffset: 0))
        let environment = MachOThunkEnvironment(machO: machOFile)
        #expect(environment.uint32Values(at: headerAddress, count: 2) == [0xFEED_FACF, 0x0100_000C])
        #expect(environment.uint32Values(at: headerAddress &+ 4, count: 1) == [0x0100_000C])
        #expect(environment.uint32Values(at: headerAddress &+ 0x7000_0000_0000, count: 1) == nil)
    }

    /// The name a back-deployment shim hands `dlsym` is read as a C string
    /// at its address in the image — here the first field name of the
    /// probe's `__swift5_reflstr` section (it has no `__cstring`), compared
    /// with the file's own bytes. An address outside the image reads
    /// nothing.
    @Test func cStringIsReadAtItsAddress() throws {
        let machOFile = try RuntimeBuiltProbe.machOFile(.unstripped)
        let section = try #require(machOFile.sections64.first { $0.segmentName == "__TEXT" && $0.sectionName == "__swift5_reflstr" }, "the probe has no __swift5_reflstr section")
        let fileBytes = try Data(contentsOf: try RuntimeBuiltProbe.libraryURL(.unstripped))
        let sectionStart = machOFile.headerStartOffset + Int(section.offset)
        let terminator = try #require(fileBytes[sectionStart...].firstIndex(of: 0))
        let expected = try #require(String(bytes: fileBytes[sectionStart ..< terminator], encoding: .utf8))
        let environment = MachOThunkEnvironment(machO: machOFile)
        #expect(environment.cString(at: UInt64(section.address)) == expected)
        #expect(environment.cString(at: UInt64(section.address) &+ 0x7000_0000_0000) == nil)
    }

    /// A call through one of the image's stubs reaches the function the
    /// stub's slot binds to by name: the probe calls the runtime's
    /// function type builders that way. The header is no stub.
    @Test func importedFunctionNameIsTheBindAStubReaches() throws {
        let machOFile = try RuntimeBuiltProbe.machOFile(.unstripped)
        let section = try #require(machOFile.sections64.first { $0.segmentName == "__TEXT" && $0.sectionName == "__stubs" }, "the probe has no __stubs section")
        let environment = MachOThunkEnvironment(machO: machOFile)
        var names: Set<String> = []
        for stubOffset in stride(from: 0, to: section.size, by: 4) {
            if let name = environment.importedFunctionName(calledAt: UInt64(section.address) &+ UInt64(stubOffset)) {
                names.insert(name)
            }
        }
        #expect(names.isSuperset(of: ["_swift_getFunctionTypeMetadata1", "_swift_getFunctionTypeMetadataGlobalActor"]), "\(names.sorted())")
        let headerAddress = try #require(ImageAddressSpace(of: machOFile).address(forOffset: 0))
        #expect(environment.importedFunctionName(calledAt: headerAddress) == nil)
    }

    /// A class reference that rebases onto one of the image's own classes
    /// points at the class object, which is also the class's metadata
    /// address point for a Swift class: at the probe's `ClosureHolder`
    /// the environment reads the name the Objective-C runtime knows it by,
    /// stripped or not. Anywhere else — 8 bytes in, the Mach-O header — is
    /// no class object.
    @Test(arguments: RuntimeBuiltProbe.Variant.allCases)
    func classObjectInTheImageIsNamedByItsRuntimeName(variant: RuntimeBuiltProbe.Variant) throws {
        let machOFile = try RuntimeBuiltProbe.machOFile(variant)
        let symbolName = "_$s17RuntimeBuiltProbe13ClosureHolderCN"
        var symbolValue: Int?
        for symbol in try #require(machOFile.symbols64) where symbol.name == symbolName && symbol.offset != 0 {
            symbolValue = symbol.offset
            break
        }
        let value = try #require(symbolValue, "no \(symbolName) in the probe")
        let addressSpace = ImageAddressSpace(of: machOFile)
        let address = try #require(addressSpace.address(forSymbolValue: value))
        let environment = MachOThunkEnvironment(machO: machOFile)
        #expect(environment.objCClassRuntimeName(at: address) == "_TtC17RuntimeBuiltProbe13ClosureHolder")
        #expect(environment.objCClassRuntimeName(at: address + 8) == nil)
        let headerAddress = try #require(addressSpace.address(forOffset: 0))
        #expect(environment.objCClassRuntimeName(at: headerAddress) == nil)
        #expect(environment.objCClassRuntimeName(at: headerAddress &+ 0x7000_0000_0000) == nil)
    }

    /// The probe reaches `objc_opt_self` and `swift_getObjCClassMetadata`
    /// through its stubs, which the environment knows by the names their
    /// slots bind to.
    @Test func objCClassEntryPointsAreKnownThroughTheirStubs() throws {
        let machOFile = try RuntimeBuiltProbe.machOFile(.stripped)
        let section = try #require(machOFile.sections64.first { $0.segmentName == "__TEXT" && $0.sectionName == "__stubs" }, "the probe has no __stubs section")
        let environment = MachOThunkEnvironment(machO: machOFile)
        var calleesByName: [String: ThunkCallee] = [:]
        for stubOffset in stride(from: 0, to: section.size, by: 4) {
            let stubAddress = UInt64(section.address) &+ UInt64(stubOffset)
            if let name = environment.importedFunctionName(calledAt: stubAddress), calleesByName[name] == nil {
                calleesByName[name] = environment.callee(at: stubAddress)
            }
        }
        #expect(calleesByName["_objc_opt_self"] == .objCClassObject)
        #expect(calleesByName["_swift_getObjCClassMetadata"] == .objCClassMetadata)
    }
}
