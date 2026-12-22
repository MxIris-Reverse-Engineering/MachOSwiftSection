import Testing
import Demangling
@testable import SwiftDeclarationRendering

/// Which `wrappedValue` accessors say that a type is a property wrapper.
///
/// `@propertyWrapper` is written on a type's declaration and needs a
/// `wrappedValue` the declaring module gives the type. One another module adds
/// in an extension makes no wrapper: SwiftUICore extends `Swift.Optional` with
/// a `wrappedValue`, and every stored `_x: T?` in the image used to print as
/// `@T? var x: Any?` (issue #139).
@Suite
struct WrappedValueAccessorSymbolTests {
    /// `(extension in SwiftUI):Swift.Optional.wrappedValue.getter : Any?`, as
    /// SwiftUICore exports it on macOS 27.2.
    private static let foreignExtensionGetter = "$sSq7SwiftUIE12wrappedValueypSgvg"

    @Test func wrappedValueInAnExtensionOfAnotherModulesTypeIsNoEvidence() throws {
        #expect(WrappedValueAccessorSymbol.shape(of: try demangleAsNode(Self.foreignExtensionGetter)) == nil)
        #expect(PropertyWrapperTypeCatalog.evidence(fromExportedSymbolNames: ["_" + Self.foreignExtensionGetter]) == nil)
    }

    @Test(arguments: [
        // Kit.Boxed.wrappedValue.getter : A
        "$s3Kit5BoxedV12wrappedValuexvg",
        // (extension in Kit):Kit.Boxed<A where A: Swift.Equatable>.wrappedValue.getter : A
        "$s3Kit5BoxedVAASQRzlE12wrappedValuexvg",
        // (extension in AppKit):__C.NSView.Invalidating.wrappedValue.getter : A —
        // the wrapper itself is declared in the extension.
        "$sSo6NSViewC6AppKitE12InvalidatingV12wrappedValuexvg",
    ])
    func wrappedValueOfTheDeclaringModuleIsEvidence(_ symbolName: String) throws {
        let shape = try #require(WrappedValueAccessorSymbol.shape(of: try demangleAsNode(symbolName)))
        #expect(shape.isSetter == false)
        #expect(shape.typeNode != nil)
    }
}
