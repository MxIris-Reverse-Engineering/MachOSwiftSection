import MachOSwiftSection
import OrderedCollections
@_spi(Internals) import Demangling
@_spi(Internals) import SwiftInspection
@_spi(Internals) import SwiftSymbols
import SwiftDeclaration
import SwiftDeclarationRendering
import SwiftStdlibToolbox

/// The superclass of every class one image declares, read once.
///
/// Reading a superclass materializes the class's wrapper and demangles a
/// name, so it is done in one walk over the image and shared by everything
/// that asks how its classes inherit. The table covers its own image only: a
/// reader that spans images combines the tables of
/// `SwiftDeclarationIndexer.allClassInheritanceTableSources`.
package struct ClassInheritanceTable: Sendable {
    package enum Superclass: Sendable {
        /// The class has no superclass.
        case root
        /// The class's superclass reference could not be read, which proves
        /// nothing about whether it has a superclass.
        case unreadable
        case inherits(InheritedClass)
    }

    package struct InheritedClass: Sendable {
        /// The superclass as the class spells it, generic arguments included.
        package let typeName: TypeName
        /// `typeName` mangled, in the spelling of `mangleAsString(_:)` over a
        /// type's own name. `nil` for a name the remangler does not accept.
        package let mangledName: String?
        /// The mangled name without generic arguments: the generic class
        /// itself, as its own descriptor names it. The same as `mangledName`
        /// when nothing in the superclass is bound.
        package let nominalMangledName: String?
        /// `typeName`'s printed name, which leaves generic arguments out
        /// (`TypeName.name`).
        package let qualifiedName: String
        /// The runtime name, for a superclass imported from Objective-C.
        package let objcClassName: String?
    }

    /// Every class of the image, in the order the indexer lists its types.
    package let superclassesByClassName: OrderedDictionary<TypeName, Superclass>
}

/// Holds one image's `ClassInheritanceTable` from its first use until the
/// indexer is prepared again, which starts a new storage. A storage therefore
/// stands for one state of the image's index: a reader that derived something
/// from a table compares storages by identity to learn whether it still holds,
/// and a build that outlives a preparation fills a storage nobody asks again.
package final class ClassInheritanceTableStorage: Sendable {
    @Mutex
    private var builtTable: ClassInheritanceTable? = nil

    init() {}

    /// The table, built by `build` on first use.
    ///
    /// The walk demangles, prints and mangles for every class, and a host may
    /// ask on a 512 KB cooperative thread, where each of those calls would hop
    /// to a large-stack worker on its own with the lock held. So a miss moves
    /// to a large stack first, in one hop, and takes the lock there: the walk
    /// runs inline under it and nothing hops while it is held. A hit takes the
    /// lock briefly and never hops.
    fileprivate func table(buildUsing build: @escaping @Sendable () -> ClassInheritanceTable) -> ClassInheritanceTable {
        if let builtTable { return builtTable }
        return StackSafeExecutor.withLargeStack {
            self._builtTable.withLock { builtTable in
                if let existingTable = builtTable { return existingTable }
                let newTable = build()
                builtTable = newTable
                return newTable
            }
        }
    }
}

extension SwiftDeclarationIndexer {
    /// One image's table, built when it is first asked for.
    package struct ClassInheritanceTableSource: Sendable {
        fileprivate let indexer: SwiftDeclarationIndexer<MachO>

        package let storage: ClassInheritanceTableStorage

        package var table: ClassInheritanceTable {
            storage.table { [indexer] in indexer.makeClassInheritanceTable() }
        }
    }

    /// The superclasses of the classes this indexer's own image declares;
    /// those of its sub-indexers are not in it. Built on first use after
    /// `prepare()`, and again after the image is prepared anew.
    package var classInheritanceTable: ClassInheritanceTable {
        classInheritanceTableSource.table
    }

    /// The table of this indexer's image, then those of its sub-indexers at any
    /// depth, in the order `allAllTypeDefinitions` merges them. Collecting the
    /// sources builds nothing.
    package var allClassInheritanceTableSources: [ClassInheritanceTableSource] {
        [classInheritanceTableSource] + subIndexers.flatMap(\.allClassInheritanceTableSources)
    }

    private var classInheritanceTableSource: ClassInheritanceTableSource {
        ClassInheritanceTableSource(indexer: self, storage: allStorageCache.classInheritanceTableStorage)
    }

    private func makeClassInheritanceTable() -> ClassInheritanceTable {
        var superclassesByClassName: OrderedDictionary<TypeName, ClassInheritanceTable.Superclass> = [:]
        for (className, typeDefinition) in currentStorage.allTypeDefinitions {
            guard className.kind == .class, case .class(let classDescriptor) = typeDefinition.typeContextDescriptorWrapper else { continue }
            superclassesByClassName[className] = superclass(ofClassNamed: className, describedBy: classDescriptor)
        }
        return ClassInheritanceTable(superclassesByClassName: superclassesByClassName)
    }

    private func superclass(ofClassNamed className: TypeName, describedBy classDescriptor: ClassDescriptor) -> ClassInheritanceTable.Superclass {
        // The superclass reference can live in the wrapper's trailing objects
        // (a resilient superclass), so the class wrapper is materialized here,
        // once per class (materialization discipline, evolution proposal
        // `declaration-model-descriptor-slimming`).
        //
        // Caught separately from the `superclassNode` read below: a class
        // whose wrapper cannot be read goes missing from every subclass list,
        // which must not happen without a trace.
        let classWrapper: Class
        do {
            classWrapper = try Class(descriptor: classDescriptor, in: machO.context)
        } catch {
            eventDispatcher.dispatch(
                .renderingDegraded(
                    context: .init(source: .subclassMap, subject: className.name),
                    error: error
                )
            )
            return .unreadable
        }

        // An unreadable superclass link is the ordinary "this class has no
        // usable parent" case and stays silent.
        let superclassNode: Node?
        do {
            superclassNode = try classWrapper.superclassNode(in: machO.context)
        } catch {
            return .unreadable
        }
        guard let superclassNode else { return .root }

        // The demangled tree may wrap the type or go deeper, depending on the
        // mangled shape; `first(of: .type)` is how the indexer extracts the
        // type node of an extension or a conformance as well.
        guard let superclassTypeNode = superclassNode.first(of: .type) else { return .unreadable }
        return .inherits(inheritedClass(namedBy: superclassTypeNode))
    }

    private func inheritedClass(namedBy typeNode: Node) -> ClassInheritanceTable.InheritedClass {
        // The kind is `.class` without inspecting the node: only a class
        // descriptor has a superclass slot, and only a class fits it.
        let typeName = TypeName(node: InternedNodeReferenceCache.shared.reference(interning: typeNode, in: machO), kind: .class)
        let mangledName = try? mangleAsString(typeNode)
        // `unboundNominal()` returns the tree's own nominal node when nothing
        // in it is bound, which most superclasses take: no second mangling.
        var nominalMangledName = mangledName
        if let nominalNode = typeNode.unboundNominal(), nominalNode !== typeNode.firstChild {
            nominalMangledName = try? mangleAsString(Node.createTransient(kind: .type, child: nominalNode))
        }
        return ClassInheritanceTable.InheritedClass(
            typeName: typeName,
            mangledName: mangledName,
            nominalMangledName: nominalMangledName ?? mangledName,
            qualifiedName: typeName.name,
            objcClassName: NodeTypeNaming.objCClassBareName(of: typeNode)
        )
    }
}
