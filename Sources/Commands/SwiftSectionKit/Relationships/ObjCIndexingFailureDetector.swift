import Foundation
import MachOKit
import MachOObjCSection
import ObjCIndexing

/// Finds out what the Objective-C index of an image comes out short for.
///
/// `ObjCInterfaceIndexer` takes a list it cannot read for an empty one and
/// passes over a declaration it cannot read, and neither throws nor reports
/// either. So what it did read is counted here, by its progress events, and
/// compared with what the image lists.
///
/// Not found out: a declaration that was read, but not its superclass or the
/// protocols it adopts. The index has it without them, as it has one with
/// none.
///
/// `@unchecked Sendable`: every access to the counts goes through `lock`, since
/// the indexer does not promise what its handler is called from.
final class ObjCIndexingFailureDetector: @unchecked Sendable {
    /// How many declarations of one kind there are to read, and how many were.
    private struct ReadingProgress {
        var listedCount = 0
        var readCount = 0
    }

    private let lock = NSLock()
    private var classes = ReadingProgress()
    private var protocols = ReadingProgress()
    private var categories = ReadingProgress()

    /// Takes in what the indexer reports while it is prepared.
    func handle(_ event: ObjCIndexingEvent) {
        guard case .progress(let phase, let itemDescription, _, let totalCount) = event else { return }
        // A protocol whose name cannot be read is indexed all the same, under an
        // empty one no query can ask for.
        let readCount = itemDescription.isEmpty ? 0 : 1
        lock.withLock {
            switch phase {
            case .indexingSubclasses: classes.listedCount = totalCount
            case .loadingClasses: classes.readCount += readCount
            // No event announces the protocols.
            case .loadingProtocols: protocols.readCount += readCount
            case .indexingConformances: categories.listedCount = totalCount
            case .loadingCategories: categories.readCount += readCount
            }
        }
    }

    /// What of `machOFile` is missing from the index, once that is prepared.
    /// Empty when nothing is.
    func failureDescriptions(for machOFile: MachOFile) -> [String] {
        let lists = machOFile.objcListReadings()
        let categoryOfMissingClassCount = machOFile.numberOfCategoriesOfMissingClasses()
        lock.withLock {
            protocols.listedCount = lists.first { $0.sectionName == "__objc_protolist" }?.readEntryCount ?? 0
            categories.listedCount -= categoryOfMissingClassCount
        }
        let declarationFailures = lock.withLock {
            [(classes, "classes"), (protocols, "protocols"), (categories, "categories")]
        }
        .filter { progress, _ in progress.readCount < progress.listedCount }
        .map { progress, kind in "\(progress.listedCount - progress.readCount) of \(progress.listedCount) Objective-C \(kind) could not be read" }
        return lists.compactMap(\.failureDescription) + declarationFailures
    }
}

/// How much of one Objective-C list `MachOObjCSection` reads.
private struct ObjCListReading {
    let sectionName: String

    /// How many entries the section has room for.
    let entryCount: Int

    /// How many of them lead to a declaration. `nil` when the section could not
    /// be read at all.
    let readEntryCount: Int?

    var failureDescription: String? {
        guard let readEntryCount else { return entryCount > 0 ? "\(sectionName) could not be read" : nil }
        guard readEntryCount < entryCount else { return nil }
        return "\(entryCount - readEntryCount) of \(entryCount) entries of \(sectionName) could not be read"
    }
}

extension MachOFile {
    /// Every list a relationship is read from, as the indexer reads it.
    fileprivate func objcListReadings() -> [ObjCListReading] {
        let pointerSize = is64Bit ? MemoryLayout<UInt64>.size : MemoryLayout<UInt32>.size
        func reading(of sectionName: String, _ readEntryCount: Int?) -> ObjCListReading {
            let size = sections.filter { $0.sectionName == sectionName }.reduce(0) { $0 + $1.size }
            return ObjCListReading(sectionName: sectionName, entryCount: size / pointerSize, readEntryCount: readEntryCount)
        }
        // One of the two is always `nil`: a list is read at the pointer size of
        // the image alone.
        return [
            reading(of: "__objc_classlist", objc.classes64?.count ?? objc.classes32?.count),
            reading(of: "__objc_nlclslist", objc.nonLazyClasses64?.count ?? objc.nonLazyClasses32?.count),
            reading(of: "__objc_protolist", objc.protocols64?.count ?? objc.protocols32?.count),
            reading(of: "__objc_catlist", objc.categories64?.count ?? objc.categories32?.count),
            reading(of: "__objc_nlcatlist", objc.nonLazyCategories64?.count ?? objc.nonLazyCategories32?.count),
            reading(of: "__objc_catlist2", objc.categories2_64?.count ?? objc.categories2_32?.count),
        ]
    }

    /// How many categories are on no class at all. The indexer passes over them
    /// like one it cannot read, but there is nothing to read: the class was
    /// weakly linked and the system has none, as `RPBHost` that AudioDSPGraph
    /// of macOS 27.2 extends. The runtime ignores such a category too.
    fileprivate func numberOfCategoriesOfMissingClasses() -> Int {
        func offsets<Category: ObjCCategoryProtocol>(ofThoseIn categories: [Category]?) -> [Int] {
            // The slot of a class to be bound can be null in a file as well;
            // then there is a name for it.
            (categories ?? []).filter { $0.layout.cls == 0 && $0.className(in: self) == nil }.map(\.offset)
        }
        // By offset, since one with a `+load` is on two lists.
        return Set(
            offsets(ofThoseIn: objc.categories64) + offsets(ofThoseIn: objc.categories32)
                + offsets(ofThoseIn: objc.nonLazyCategories64) + offsets(ofThoseIn: objc.nonLazyCategories32)
                + offsets(ofThoseIn: objc.categories2_64) + offsets(ofThoseIn: objc.categories2_32)
        ).count
    }
}
