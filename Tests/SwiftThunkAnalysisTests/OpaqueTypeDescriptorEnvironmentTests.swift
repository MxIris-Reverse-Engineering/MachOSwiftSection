import Foundation
import Testing
import MachOKit
import MachOFoundation
@_spi(Internals) import MachOAddressResolution
import SwiftSectionFixtureSupport
@testable import SwiftThunkAnalysis

/// How a real ``MachOThunkEnvironment`` reads the key-argument slots of the
/// opaque type descriptor a `swift_getOpaqueTypeMetadata2` call names: the
/// image's own by address, another image's by the name its GOT slot binds to.
///
/// The fixture is compiled on the fly and links SwiftUI alone, as a shipping
/// app does. `onChange(of:initial:_:)` is SwiftUICore's, so the probe binds to
/// its opaque type descriptor by name — the reference whose image has to be
/// located before its generic context can be read.
@Suite(.serialized)
struct OpaqueTypeDescriptorEnvironmentTests {
    private static let fixtureSource = """
    import SwiftUI

    public struct ChangeObservingView: View {
        public let value: Int
        public init(value: Int) { self.value = value }
        public var body: some View {
            Text("change").onChange(of: value) { _, _ in }
        }
    }
    """

    private static let fixtureCompilationResult: Result<URL, any Error> = {
        Result {
            try FixtureCompiler.shared.dynamicLibrary(
                named: "OpaqueDescriptorProbe",
                language: .swift,
                source: fixtureSource,
                arguments: ["-O", "-target", "arm64-apple-macosx15.0"]
            )
        }
    }()

    private func loadFixture() throws -> MachOFile {
        try HostSlice.machOFile(at: try Self.fixtureCompilationResult.get())
    }

    /// The name the probe binds `onChange`'s opaque type descriptor by: an
    /// undefined symbol, since another image defines it.
    private func boundOnChangeDescriptorName(in machOFile: MachOFile) throws -> String {
        try #require(machOFile.symbols.first { symbol in
            symbol.nlist.sectionNumber == nil && symbol.name.contains("onChange") && symbol.name.hasSuffix("QOMQ")
        }?.name, "the probe binds no onChange opaque type descriptor")
    }

    /// With nowhere to look, the descriptor's image cannot be located: the
    /// slots are unknown, and the name is reported the way an unlocated
    /// accessor bind is, so the reader names the missing image.
    @Test func unlocatedDescriptorIsReportedAsAnUnlocatedBind() throws {
        let machOFile = try loadFixture()
        let descriptorName = try boundOnChangeDescriptorName(in: machOFile)
        let environment = MachOThunkEnvironment(machO: machOFile, searchPaths: [])

        #expect(environment.argumentSlots(ofOpaqueTypeDescriptor: .boundSymbol(name: descriptorName)) == nil)
        #expect(environment.unlocatedBindNames.contains(descriptorName), "\(environment.unlocatedBindNames)")
        #expect(environment.opaqueTypeDescriptorOrigin(of: .boundSymbol(name: descriptorName)) == nil)
    }

    /// Located through the default search paths — SwiftUICore, which SwiftUI
    /// re-exports — `onChange<V: Equatable>` on `View` takes `Self` and `V`
    /// and a witness table for each; the opaque result type and its `View`
    /// conformance, which the descriptor also lists, are not passed.
    @Test(.enabled(if: FullDyldCache.cachedHost != nil, "needs the host's dyld shared cache, where SwiftUICore lives"))
    func boundDescriptorIsReadFromTheImageExportingIt() throws {
        let machOFile = try loadFixture()
        let descriptorName = try boundOnChangeDescriptorName(in: machOFile)
        let environment = MachOThunkEnvironment(machO: machOFile)

        #expect(environment.argumentSlots(ofOpaqueTypeDescriptor: .boundSymbol(name: descriptorName)) == [.type, .type, .witnessTable, .witnessTable])
        #expect(environment.unlocatedBindNames.isEmpty, "\(environment.unlocatedBindNames)")
        let origin = try #require(environment.opaqueTypeDescriptorOrigin(of: .boundSymbol(name: descriptorName)))
        #expect(DependencyLoadName.bareImageName(of: origin.machO.imagePath) == "SwiftUICore", "\(origin.machO.imagePath)")
    }

    /// The image's own descriptor is read at its address: `body` of a
    /// non-generic struct passes no arguments, although its descriptor's
    /// generic context lists the opaque result type and its `View` witness
    /// table — the caller fills the buffer from the declaration's signature,
    /// which has neither. An address that is no opaque type descriptor
    /// answers nothing.
    @Test func localDescriptorIsReadAtItsAddress() throws {
        let machOFile = try loadFixture()
        let environment = MachOThunkEnvironment(machO: machOFile, searchPaths: [])
        let descriptorSymbol = try #require(machOFile.symbols.first { symbol in
            symbol.nlist.sectionNumber != nil && symbol.name.contains("ChangeObservingView") && symbol.name.hasSuffix("4bodyQrvpQOMQ")
        }, "the probe defines no opaque type descriptor for its body")
        let descriptorAddress = try #require(environment.addressSpace.address(forSymbolValue: descriptorSymbol.offset))

        #expect(environment.argumentSlots(ofOpaqueTypeDescriptor: .address(descriptorAddress)) == [])
        let origin = try #require(environment.opaqueTypeDescriptorOrigin(of: .address(descriptorAddress)))
        #expect(origin.machO.imagePath == machOFile.imagePath)
        #expect(environment.addressSpace.address(forOffset: origin.descriptorOffset) == descriptorAddress)

        let typeDescriptorSymbol = try #require(machOFile.symbols.first { symbol in
            symbol.nlist.sectionNumber != nil && symbol.name.hasSuffix("19ChangeObservingViewVMn")
        }, "the probe defines no nominal type descriptor")
        let typeDescriptorAddress = try #require(environment.addressSpace.address(forSymbolValue: typeDescriptorSymbol.offset))
        #expect(environment.argumentSlots(ofOpaqueTypeDescriptor: .address(typeDescriptorAddress)) == nil, "a struct's descriptor is no opaque type descriptor")
    }

    /// Of the probe's GOT binds, only a slot binding to an opaque type
    /// descriptor answers with its name. Every other bind — the runtime's
    /// functions, SwiftUI's accessors and conformances — answers nothing, so
    /// the evaluator reads the slot as unknown rather than as a non-zero name.
    @Test func onlyADescriptorBindIsNamedAsAnOpaqueTypeDescriptor() throws {
        let machOFile = try loadFixture()
        let descriptorName = try boundOnChangeDescriptorName(in: machOFile)
        let environment = MachOThunkEnvironment(machO: machOFile, searchPaths: [])
        let resolver = SlotResolver(machO: machOFile)
        var namedDescriptors: [String] = []
        var otherBindNames: [String] = []
        for section in machOFile.sections64 where section.sectionName == "__got" || section.sectionName == "__auth_got" {
            for slotIndex in 0 ..< section.size / 8 {
                let slot = UInt64(section.address) &+ UInt64(slotIndex * 8)
                guard let bindName = resolver.boundSymbolName(ofSlotAt: slot) else { continue }
                if let name = environment.opaqueTypeDescriptorName(boundInSlotAt: slot) {
                    #expect(name == bindName)
                    namedDescriptors.append(name)
                } else {
                    otherBindNames.append(bindName)
                }
            }
        }
        #expect(namedDescriptors.contains(descriptorName), "\(namedDescriptors)")
        #expect(namedDescriptors.allSatisfy { $0.hasSuffix("QOMQ") }, "\(namedDescriptors)")
        #expect(!otherBindNames.isEmpty)
        #expect(!otherBindNames.contains { $0.hasSuffix("QOMQ") }, "\(otherBindNames)")
    }

    /// The predicate reads the demangling, not the spelling: a bind's name
    /// with or without its leading underscore, and nothing that merely
    /// mentions an opaque type — its descriptor's accessor (`…QOMg`) is a
    /// function.
    @Test func opaqueTypeDescriptorSymbolIsToldByItsDemangling() {
        let descriptorName = "$s7SwiftUI4ViewPAAE34staticAllowsWindowActivationEventsQryFQOMQ"
        #expect(MachOThunkEnvironment.isOpaqueTypeDescriptorSymbol(named: descriptorName))
        #expect(MachOThunkEnvironment.isOpaqueTypeDescriptorSymbol(named: "_" + descriptorName))
        for name in [
            "_$s7SwiftUI4ViewPAAE34staticAllowsWindowActivationEventsQryFQOMg",
            "_$s7SwiftUI4TextVMn",
            "_$s7SwiftUI4TextVMa",
            "_swift_getOpaqueTypeMetadata2",
            "_NSFoundationVersionNumber",
            "",
        ] {
            #expect(!MachOThunkEnvironment.isOpaqueTypeDescriptorSymbol(named: name), "\(name)")
        }
    }
}
