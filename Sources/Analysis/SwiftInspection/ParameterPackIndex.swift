import MachOKit
@_spi(Internals) import Demangling
import MachOFoundation
import MachOSwiftSection
@_spi(Internals) import MachOCaches
@_spi(Internals) import SwiftSymbols

/// Per-image index of the image's generic types that have a parameter pack in
/// scope, and of the names of those packs.
///
/// A requirement names a pack the way it names any parameter, `B: P`, and
/// source spells it `repeat each B: P`. What tells the two apart is a marker
/// in the generic signature, which the mangler writes only for the parameters
/// a signature lists. A member of a constrained extension lists its extended
/// type's parameters when there is one and it is unconstrained, and in no
/// other case (`ASTMangler::gatherGenericSignatureParts`); a member adding a
/// constraint to its own type's pack never does. The type's descriptor always
/// says which of its parameters are packs.
///
/// Keyed by the type's printed name, private discriminators included, which
/// reads the same off a descriptor and off a symbol, however either spells the
/// extensions the type is nested in.
package final class ParameterPackIndex: @unchecked Sendable {
    package static let shared = ParameterPackIndex()

    /// First asked while printing, after the indexer claimed its groups, so
    /// the group follows the symbol store's.
    private let cache = SharedCache<Storage>(evictionGroup: .parameterPacks, follows: [.swiftSymbolStore])

    private init() {}

    package final class Storage: Sendable {
        fileprivate let parameterPackNamesByTypeName: [String: Set<String>]

        /// The types' own names, without their contexts: few types have a
        /// pack in scope, and a type of another name needs no printing to be
        /// told from them.
        fileprivate let declaredNames: Set<String>

        fileprivate init(parameterPackNamesByTypeName: [String: Set<String>], declaredNames: Set<String>) {
            self.parameterPackNamesByTypeName = parameterPackNamesByTypeName
            self.declaredNames = declaredNames
        }
    }

    private static let typeNameOptions = DemangleOptions.interfaceTypeBuilderOnly.union(.showPrivateDiscriminators)

    private func storage(in machO: some MachORepresentableWithCache) -> Storage? {
        cache.storage(in: machO) { machO in
            machO.swiftSectionReader.map { Self.build(in: $0) }
        }
    }

    // MARK: - Queries

    /// The names (`A`, `B1`) of the packs among the parameters in scope in the
    /// type `typeNode` names; empty for a type this image does not declare.
    package func parameterPackNames(ofType typeNode: some DemanglingNode, in machO: some MachORepresentableWithCache) -> Set<String> {
        guard let storage = storage(in: machO), !storage.declaredNames.isEmpty,
              let declaredName = Self.declaredName(of: typeNode), storage.declaredNames.contains(declaredName)
        else { return [] }
        return storage.parameterPackNamesByTypeName[typeNode.print(using: Self.typeNameOptions)] ?? []
    }

    /// The names of the packs `requirements` constrain, which a requirement
    /// descriptor flags: for the extension of a type of another image.
    package static func parameterPackNames(constrainedBy requirements: [GenericRequirementDescriptor], in context: some ReadingContext) -> Set<String> {
        var parameterPackNames: Set<String> = []
        for requirement in requirements where requirement.flags.contains(.isPackRequirement) {
            guard let subjectNode = try? SymbolicDemangler.demangleType(for: requirement.paramMangledName(in: context), in: context),
                  let parameterName = subjectNode.first(of: .dependentGenericParamType)?.text
            else { continue }
            parameterPackNames.insert(parameterName)
        }
        return parameterPackNames
    }

    // MARK: - Build

    private static func build(in machO: some MachOSwiftSectionRepresentableWithCache) -> Storage {
        var parameterPackNamesByTypeName: [String: Set<String>] = [:]
        var declaredNames: Set<String> = []
        for descriptor in (try? machO.swift.typeContextDescriptors) ?? [] {
            let contextDescriptor = descriptor.asContextDescriptorWrapper
            guard contextDescriptor.contextDescriptor.layout.flags.isGeneric,
                  let genericContext = try? contextDescriptor.genericContext(in: machO.context),
                  genericContext.parameters.contains(where: { $0.kind == .typePack }),
                  let typeNode = try? SymbolicDemangler.demangleContext(for: contextDescriptor, in: machO.context),
                  let declaredName = declaredName(of: typeNode)
            else { continue }
            let depthLayout = GenericParameterDepthLayout.make(for: genericContext, ownedBy: contextDescriptor, in: machO.context)
            var parameterPackNames: Set<String> = []
            for (flatIndex, parameter) in genericContext.parameters.enumerated() where parameter.kind == .typePack {
                guard let position = depthLayout.position(ofParameterAt: flatIndex) else { continue }
                parameterPackNames.insert(genericParameterName(depth: UInt64(position.depth), index: UInt64(position.index)))
            }
            parameterPackNamesByTypeName[typeNode.print(using: typeNameOptions), default: []].formUnion(parameterPackNames)
            declaredNames.insert(declaredName)
        }
        return Storage(parameterPackNamesByTypeName: parameterPackNamesByTypeName, declaredNames: declaredNames)
    }

    /// The name of the nominal type `typeNode` is, without its context.
    private static func declaredName(of typeNode: some DemanglingNode) -> String? {
        var node = typeNode
        while node.kind == .type, let child = node.children.first {
            node = child
        }
        guard let nameNode = node.children.at(1) else { return nil }
        return nameNode.kind == .identifier ? nameNode.text : nameNode.children.last(where: { $0.kind == .identifier })?.text
    }
}
