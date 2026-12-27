import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
import SwiftSectionFixtureSupport
import Demangling
@_spi(Internals) import SwiftInspection
import SwiftDeclarationRendering
import SwiftThunkAnalysis
@testable import SwiftSectionTestingSupport

/// Kind-9 *field records* resolved offline through the same reader, pinned
/// on the fixture — a standalone dylib, so no shared-cache stub and no OS
/// drift: the thunk's calls bind by name and the expected types are what
/// the fixture source declares (`NoncopyableFieldHolderTest.resource` is a
/// `NoncopyableResourceTest`, `boxedInteger` a
/// `NoncopyableGenericBoxTest<Int>`).
@Suite(.serialized)
final class FieldRecordThunkResolutionTests: MachOSwiftSectionFixtureTests, @unchecked Sendable {
    private struct ResolvedField {
        let owner: String
        let name: String
        let text: String
    }

    private func resolvedAccessorFields<MachO: MachOSwiftSectionRepresentableWithCache>(in machO: MachO) throws -> [ResolvedField] {
        let context = machO.context
        var resolved: [ResolvedField] = []
        for wrapper in try machO.swift.typeContextDescriptors {
            let descriptor = wrapper.typeContextDescriptor
            guard let fieldDescriptor = try? descriptor.fieldDescriptor(in: context) else { continue }
            let ownerLayout = AccessorThunkOwnerLayout(genericContext: try descriptor.genericContext(in: context))
            let ownerName = try SymbolicDemangler.demangleContext(for: wrapper.asContextDescriptorWrapper, in: context).print(using: .default)
            for record in try fieldDescriptor.records(in: context) {
                guard let mangledTypeName = try? record.mangledTypeName(in: context),
                      let typeNode = try? SymbolicDemangler.demangleType(for: mangledTypeName, in: context),
                      typeNode.contains(Node.Kind.accessorFunctionReference)
                else { continue }
                let resolvedNode = typeNode.resolvingAccessorFunctionReferences(in: machO, ownerLayout: ownerLayout)
                resolved.append(ResolvedField(owner: ownerName, name: try record.fieldName(in: context), text: resolvedNode.print(using: .default)))
            }
        }
        return resolved
    }

    /// The loaded image's fields, read in the file it was loaded from — a
    /// standalone one, whose addresses and file offsets drift apart after
    /// `__TEXT`. The runtime is not asked: a field of a generic type has no
    /// metadata to ask about.
    @Test func readsTheLoadedImagesFieldsAsItReadsTheFiles() throws {
        let fileFields = try resolvedAccessorFields(in: machOFile)
        let imageFields = try resolvedAccessorFields(in: machOImage)
        try #require(!fileFields.isEmpty)
        #expect(imageFields.map { "\($0.owner).\($0.name): \($0.text)" } == fileFields.map { "\($0.owner).\($0.name): \($0.text)" })
        #expect(imageFields.first { $0.name == "boxedInteger" }?.text == "SwiftFixture.AccessorFunctionReferences.NoncopyableGenericBoxTest<Swift.Int>")
    }

    @Test func resolvesTheFixturesNoncopyableFieldsToTheirDeclaredTypes() throws {
        let fields = try resolvedAccessorFields(in: machOFile)
        for field in fields { print("\(field.owner).\(field.name): \(field.text)") }
        #expect(!fields.isEmpty, "the fixture's AccessorFunctionReferences namespace is expected to carry kind-9 field records")

        func text(of name: String) -> String? { fields.first { $0.name == name }?.text }
        #expect(text(of: "resource") == "SwiftFixture.AccessorFunctionReferences.NoncopyableResourceTest")
        #expect(text(of: "boxedInteger") == "SwiftFixture.AccessorFunctionReferences.NoncopyableGenericBoxTest<Swift.Int>")
        #expect(fields.allSatisfy { !$0.text.contains("accessor function at") }, "some field is still an unread reference")
    }

    /// A thunk the reader cannot read stays in place as the honest
    /// placeholder — pinned through a resolver that answers nothing, since the
    /// disassembling one is the default for every task.
    @Test func whenTheThunkCannotBeReadTheReferencesStay() throws {
        let fields = try AccessorThunkResolution.$taskResolver.withValue(UnreadableAccessorThunkResolver()) {
            try resolvedAccessorFields(in: machOFile)
        }
        #expect(!fields.isEmpty)
        #expect(fields.allSatisfy { $0.text.contains("accessor function at") })
    }
}
