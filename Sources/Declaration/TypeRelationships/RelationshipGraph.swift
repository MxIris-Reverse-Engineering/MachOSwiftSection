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
    }

    /// Sorted by image path. Where several images could answer for a type, the
    /// first of them does.
    private(set) var tablesByImagePath: OrderedDictionary<String, ImageTables> = [:]

    public init() {}

    // MARK: - Images

    /// The paths of the images the graph has a table of, sorted.
    public var imagePaths: [String] {
        Array(tablesByImagePath.keys)
    }

    /// Files a table under its image path, in place of the one already there.
    public mutating func insert(_ table: ObjCRelationshipTable) {
        updateTables(ofImageAt: table.imagePath) { $0.objcTable = table }
    }

    /// Files a table under its image path, in place of the one already there.
    public mutating func insert(_ table: SwiftRelationshipTable) {
        updateTables(ofImageAt: table.imagePath) { $0.swiftTable = table }
    }

    /// Removes the image's Objective-C table and leaves its Swift one.
    public mutating func removeObjCTable(forImagePath imagePath: String) {
        guard tablesByImagePath[imagePath] != nil else { return }
        updateTables(ofImageAt: imagePath) { $0.objcTable = nil }
    }

    /// Removes the image's Swift table and leaves its Objective-C one.
    public mutating func removeSwiftTable(forImagePath imagePath: String) {
        guard tablesByImagePath[imagePath] != nil else { return }
        updateTables(ofImageAt: imagePath) { $0.swiftTable = nil }
    }

    private mutating func updateTables(ofImageAt imagePath: String, _ update: (inout ImageTables) -> Void) {
        var tables = tablesByImagePath[imagePath] ?? ImageTables()
        update(&tables)
        if tables.objcTable == nil, tables.swiftTable == nil {
            tablesByImagePath.removeValue(forKey: imagePath)
        } else if tablesByImagePath[imagePath] != nil {
            tablesByImagePath[imagePath] = tables
        } else {
            tablesByImagePath.updateValue(tables, forKey: imagePath, insertingAt: insertionIndex(ofImagePath: imagePath))
        }
    }

    /// Where a path the graph does not hold yet belongs among the sorted ones.
    private func insertionIndex(ofImagePath imagePath: String) -> Int {
        let sortedImagePaths = tablesByImagePath.keys
        var lowerBound = sortedImagePaths.startIndex
        var upperBound = sortedImagePaths.endIndex
        while lowerBound < upperBound {
            let middleIndex = lowerBound + (upperBound - lowerBound) / 2
            if sortedImagePaths[middleIndex] < imagePath {
                lowerBound = middleIndex + 1
            } else {
                upperBound = middleIndex
            }
        }
        return lowerBound
    }
}
