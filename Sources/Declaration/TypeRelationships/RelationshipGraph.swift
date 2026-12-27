import ObjCIndexing
import OrderedCollections

/// The type relationships of a set of images, across images and across the
/// boundary between Objective-C and Swift.
///
/// A value: copy it and query the copy, and images added meanwhile change
/// nothing about the answer. The images are kept in the order of their paths,
/// so an answer does not depend on the order they were added in either.
public struct RelationshipGraph: Sendable {
    /// What the graph holds of one image: either table, or both.
    struct ImageTables: Sendable {
        var objcTable: ObjCRelationshipTable?

        var swiftTable: SwiftRelationshipTable?

        /// Whether the image has a class the runtime knows by this name, on
        /// either side of the language boundary.
        func declaresClass(withRuntimeName runtimeName: String) -> Bool {
            objcTable?.containsClass(named: runtimeName) == true || swiftTable?.swiftClass(onObjCSideNamed: runtimeName) != nil
        }

        /// Whether the image declares the type these are the names of, or
        /// another one by them.
        func declaresType(namedAnyOf names: TypeNames) -> Bool {
            names.mangledName.map { swiftTable?.declaresType(named: $0) == true } == true
                || names.runtimeName.map(declaresClass(withRuntimeName:)) == true
        }

        /// Whether the Objective-C table's record of a class of the image is the
        /// one to go by. For a class without a class object the Swift table's
        /// is: the Objective-C table has one only when the host told it of the
        /// class, and calls a Swift superclass by a name that is no runtime name.
        func isRecordedInObjC(classNamed className: String) -> Bool {
            swiftTable?.classesWithoutClassObject(named: className).isEmpty ?? true
        }
    }

    /// Sorted by image path. Where several images could answer for a type, the
    /// first of them does.
    private(set) var tablesByImagePath: OrderedDictionary<String, ImageTables> = [:]

    /// Where to look a name up among them.
    private(set) var nameIndex = RecordedNameIndex()

    public init() {}

    // MARK: - Images

    /// The paths of the images the graph has a table of, sorted.
    public var imagePaths: [String] {
        Array(tablesByImagePath.keys)
    }

    /// Files a table under its image path, in place of the one already there.
    public mutating func insert(_ table: ObjCRelationshipTable) {
        removeObjCTable(forImagePath: table.imagePath)
        updateTables(ofImageAt: table.imagePath) { $0.objcTable = table }
        nameIndex.insert(table.recordedNames, ofImageAt: table.imagePath)
    }

    /// Files a table under its image path, in place of the one already there.
    public mutating func insert(_ table: SwiftRelationshipTable) {
        removeSwiftTable(forImagePath: table.imagePath)
        updateTables(ofImageAt: table.imagePath) { $0.swiftTable = table }
        nameIndex.insert(table.recordedNames, ofImageAt: table.imagePath)
    }

    /// Removes the image's Objective-C table and leaves its Swift one.
    public mutating func removeObjCTable(forImagePath imagePath: String) {
        guard let table = tablesByImagePath[imagePath]?.objcTable else { return }
        updateTables(ofImageAt: imagePath) { $0.objcTable = nil }
        nameIndex.remove(table.recordedNames, ofImageAt: imagePath)
        if let swiftTable = tablesByImagePath[imagePath]?.swiftTable {
            // Some of its names were removed along with the other table's.
            nameIndex.insert(swiftTable.recordedNames, ofImageAt: imagePath)
        }
    }

    /// Removes the image's Swift table and leaves its Objective-C one.
    public mutating func removeSwiftTable(forImagePath imagePath: String) {
        guard let table = tablesByImagePath[imagePath]?.swiftTable else { return }
        updateTables(ofImageAt: imagePath) { $0.swiftTable = nil }
        nameIndex.remove(table.recordedNames, ofImageAt: imagePath)
        if let objcTable = tablesByImagePath[imagePath]?.objcTable {
            // Some of its names were removed along with the other table's.
            nameIndex.insert(objcTable.recordedNames, ofImageAt: imagePath)
        }
    }

    private mutating func updateTables(ofImageAt imagePath: String, _ update: (inout ImageTables) -> Void) {
        var tables = tablesByImagePath[imagePath] ?? ImageTables()
        update(&tables)
        if tables.objcTable == nil, tables.swiftTable == nil {
            tablesByImagePath.removeValue(forKey: imagePath)
        } else if tablesByImagePath[imagePath] != nil {
            tablesByImagePath[imagePath] = tables
        } else {
            tablesByImagePath.updateValue(tables, forKey: imagePath, insertingAt: tablesByImagePath.keys.elements.sortedInsertionIndex(of: imagePath))
        }
    }

    /// The tables of the images that have anything under one of `names`, by
    /// image path. A query about a name asks these and no others.
    func tables(recordingAnyOf names: [String]) -> some Sequence<(imagePath: String, tables: ImageTables)> {
        nameIndex.imagePaths(recordingAnyOf: names).lazy.compactMap { imagePath in
            tablesByImagePath[imagePath].map { (imagePath, $0) }
        }
    }
}
