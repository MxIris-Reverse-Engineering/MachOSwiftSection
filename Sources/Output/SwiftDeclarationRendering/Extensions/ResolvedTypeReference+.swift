import MachOKit
import MachOSwiftSection
@_spi(Internals) import Demangling
@_spi(Internals) import SwiftInspection

extension ResolvedTypeReference {
    package func node(in context: some ReadingContext) throws -> Node? {
        switch self {
        case .directTypeDescriptor(let descriptor):
            return try descriptor.map { try SymbolicDemangler.demangleContext(for: $0, in: context) }
        case .indirectTypeDescriptor(let descriptor):
            switch descriptor {
            case .symbol(let symbol):
                return try SymbolicDemangler.demangleType(for: symbol, in: context)
            case .element(let element):
                return try SymbolicDemangler.demangleContext(for: element, in: context)
            case nil:
                return nil
            }
        case .directObjCClassName(let objcClassName):
            guard let objcClassName, !objcClassName.isEmpty else { return nil }
            return Self.importedClassNode(named: objcClassName)
        case .indirectObjCClass(let objcClass):
            switch objcClass {
            case .symbol(let symbol):
                return try Self.classNode(boundTo: symbol.name) ?? SymbolicDemangler.demangleType(for: symbol, in: context)
            case .element(let element):
                guard let classDescriptor = try element.descriptor.resolve(in: context) else { return nil }
                return try SymbolicDemangler.demangleContext(for: .type(.class(classDescriptor)), in: context)
            case nil:
                return nil
            }
        }
    }

    /// The class a slot bound to an Objective-C class object leads to, in the
    /// name the runtime knows it by: that of a class written in Swift is a
    /// mangled one. `nil` for any other symbol.
    private static func classNode(boundTo symbolName: String) -> Node? {
        let classSymbolPrefix = "_OBJC_CLASS_$_"
        guard symbolName.hasPrefix(classSymbolPrefix) else { return nil }
        let runtimeName = String(symbolName.dropFirst(classSymbolPrefix.count))
        guard !runtimeName.isEmpty else { return nil }
        guard let swiftClassNode = NodeTypeNaming.swiftClassNode(fromRuntimeName: runtimeName) else {
            return importedClassNode(named: runtimeName)
        }
        return .createTransient(kind: .type, child: swiftClassNode)
    }

    private static func importedClassNode(named runtimeName: String) -> Node {
        .createTransient(kind: .type, child: .createTransient(kind: .class, children: [
            .createTransient(kind: .module, text: objcModule),
            .createTransient(kind: .identifier, text: runtimeName),
        ]))
    }
}
