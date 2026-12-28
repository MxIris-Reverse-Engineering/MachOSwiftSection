import Semantic
import SwiftDeclaration
import SwiftDeclarationRendering
import SwiftObjCInterop

/// Marking each member with the key the member list finds it by (evolution
/// proposal `member-addresses-and-type-interface`).
extension SwiftDeclarationPrinter {
    /// The kind of the region around the member `identifier` names; `nil`
    /// when members are not marked, and for a key with a control character,
    /// which a region cannot carry.
    private func memberRegionKind(_ identifier: () -> String) -> AnnotationRegion.Kind? {
        guard configuration.marksMembers else { return nil }
        let identifier = identifier()
        guard !identifier.unicodeScalars.contains(where: { $0.value < 0x20 }) else { return nil }
        return .member(identifier)
    }

    /// `content`, one member's comments and declaration, in a region when
    /// marking members. One element to a container, marked or not.
    func memberRegion(_ identifier: @autoclosure () -> String, content: SemanticString) -> SemanticString {
        guard !content.isEmpty, let kind = memberRegionKind(identifier) else { return content }
        return SemanticString(AnnotationRegion(kind, content: content))
    }

    func memberRegion(_ identifier: @autoclosure () -> String, @SemanticStringBuilder content: () async throws -> SemanticString) async rethrows -> SemanticString {
        try await memberRegion(identifier(), content: content())
    }

    /// `rows`, one member's comments and declaration, each a row of the list
    /// it prints in, in one region when marking members: a list lays them out
    /// row by row either way.
    func memberRegion(_ identifier: @autoclosure () -> String, rows: [any SemanticStringComponent]) -> [any SemanticStringComponent] {
        guard let kind = memberRegionKind(identifier) else { return rows }
        return [AnnotationRegion(kind, content: SemanticString(components: rows))]
    }

    /// The key of `field` as `form` prints it: a tracked property's folded
    /// declaration is the computed property the macro generated, the member
    /// whose addresses its comments give, and a tracked property the image
    /// keeps no accessor of goes by its name.
    func memberIdentifier(of field: FieldDefinition, printedAs form: ModelFieldForm, folding: ObservableMacroFolding) -> String {
        switch form {
        case .asDeclared, .observationIgnored:
            MemberIdentifier.identifier(ofFieldNamed: field.name)
        case .trackedProperty(let trackedProperty), .generatedComputedProperty(let trackedProperty):
            if let memberVariable = folding.trackedMemberVariablesByName[trackedProperty.name] {
                MemberIdentifier.identifier(of: .variable(memberVariable))
            } else {
                MemberIdentifier.identifier(ofFieldNamed: trackedProperty.name)
            }
        }
    }

    /// The key of a stored property of an `@objc @implementation` that only
    /// the Objective-C ivar list records: the name it prints under.
    func memberIdentifier(of instanceVariable: ObjCImplementationClassFacts.InstanceVariable) -> String {
        MemberIdentifier.identifier(ofFieldNamed: instanceVariable.lazyPropertyName ?? instanceVariable.swiftPropertyName ?? instanceVariable.name)
    }
}
