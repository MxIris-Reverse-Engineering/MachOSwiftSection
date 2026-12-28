import Demangling
import MachOSwiftSection
@_spi(Internals) import SwiftInspection
@_spi(Internals) import SwiftSymbols

extension AccessLevelRecovery {
    /// The level of a stored property of an `@objc @implementation` that left
    /// no accessor, by the symbol of its field offset, if the image has that
    /// (evolution proposal `access-level-recovery`). A header may declare the
    /// property, for everyone: that the symbol is not exported says nothing.
    ///
    /// A `lazy var` is undetermined: the symbol is its storage's, which the
    /// compiler makes private whatever the property's own level is.
    package func accessLevel(
        ofPropertyStoredIn instanceVariable: ObjCImplementationClassFacts.InstanceVariable,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> Answer {
        guard instanceVariable.lazyPropertyName == nil,
              let symbolName = instanceVariable.swiftFieldOffsetSymbolName,
              let node = try? demangleAsNodeTransient(symbolName)
        else { return .undetermined }
        let nodeReference = InternedNodeReferenceCache.shared.reference(interning: node, in: machO)
        return accessLevel(ofMember: nodeReference, reachedThrough: [symbolName], isReachedThroughAnotherDeclaration: true) ?? .undetermined
    }
}
