import Foundation
import MachOKitExtensions
import ObjCDump
import SwiftInspection
import SwiftObjCInterop

extension ObjCClassHierarchy {
    /// Builds the hierarchy from a class's info chain: the class's own
    /// `ObjCClassInfo` first, then one per superclass up the chain (what
    /// `ObjCInterfaceIndexer.classInfoChain(forName:in:)` parses), plus the
    /// image's categories on the class.
    /// Selectors come from each info's method lists; the IMP is an address,
    /// which the member recovery resolves against the image at lookup time.
    /// The adopted protocols' selectors come from the class's and the
    /// categories' protocol lists, inherited protocols included — the
    /// indexer parses protocols fully, so the set is complete.
    ///
    /// - Parameter isAncestorChainComplete: whether the chain reached a root
    ///   class. The ObjC indexer stops silently where a superclass could not
    ///   be followed, so the caller decides from what it knows — the last
    ///   info having no superclass name is the usual test.
    public init(classInfoChain: [ObjCClassInfo], categoryInfos: [ObjCCategoryInfo] = [], isAncestorChainComplete: Bool) {
        guard let ownInfo = classInfoChain.first else {
            self.init(className: "", methods: [], ancestors: [], isAncestorChainComplete: false)
            return
        }
        var methods: [Method] = []
        var seen: Set<SelectorKey> = []
        func append(_ methodInfos: [ObjCMethodInfo], isClassMethod: Bool) {
            for methodInfo in methodInfos where seen.insert(SelectorKey(selector: methodInfo.name, isClassMethod: isClassMethod)).inserted {
                methods.append(Method(selector: methodInfo.name, isClassMethod: isClassMethod, implementation: methodInfo.imp == 0 ? nil : .address(methodInfo.imp)))
            }
        }
        append(ownInfo.methods, isClassMethod: false)
        append(ownInfo.classMethods, isClassMethod: true)
        for categoryInfo in categoryInfos {
            append(categoryInfo.methods, isClassMethod: false)
            append(categoryInfo.classMethods, isClassMethod: true)
        }
        let ancestors = classInfoChain.dropFirst().map { ancestorInfo in
            Ancestor(className: ancestorInfo.name, instanceSelectors: Set(ancestorInfo.methods.map(\.name)), classSelectors: Set(ancestorInfo.classMethods.map(\.name)), adoptedProtocolSelectors: Self.protocolSelectors(of: ancestorInfo.protocols))
        }
        let unresolvedAncestorName = isAncestorChainComplete ? nil : classInfoChain.last?.superClassName

        self.init(
            className: ownInfo.name,
            methods: methods,
            ancestors: ancestors,
            isAncestorChainComplete: isAncestorChainComplete,
            unresolvedAncestorName: unresolvedAncestorName,
            adoptedProtocolSelectors: Self.protocolSelectors(of: ownInfo.protocols + categoryInfos.flatMap(\.protocols))
        )
    }

    /// The requirements of `protocolInfos` and, recursively, of the
    /// protocols they inherit — the indexer parses protocols fully, so the
    /// set is complete.
    private static func protocolSelectors(of protocolInfos: [ObjCProtocolInfo]) -> AdoptedProtocolSelectors {
        var instanceSelectors: Set<String> = []
        var classSelectors: Set<String> = []
        var visitedProtocolNames: Set<String> = []
        func collect(_ protocolInfos: [ObjCProtocolInfo]) {
            for protocolInfo in protocolInfos where visitedProtocolNames.insert(protocolInfo.name).inserted {
                instanceSelectors.formUnion(protocolInfo.methods.map(\.name))
                instanceSelectors.formUnion(protocolInfo.optionalMethods.map(\.name))
                classSelectors.formUnion(protocolInfo.classMethods.map(\.name))
                classSelectors.formUnion(protocolInfo.optionalClassMethods.map(\.name))
                collect(protocolInfo.protocols)
            }
        }
        collect(protocolInfos)
        return AdoptedProtocolSelectors(instanceSelectors: instanceSelectors, classSelectors: classSelectors, isComplete: true)
    }

    private struct SelectorKey: Hashable {
        let selector: String
        let isClassMethod: Bool
    }
}
