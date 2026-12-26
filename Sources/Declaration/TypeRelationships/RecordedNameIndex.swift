import ObjCIndexing

/// Which images' tables have anything under a name.
///
/// Without it a query asks every image about every type it meets, and a walk
/// over the subclasses of `NSObject` grows with the square of the images: both
/// the types and the images to ask about each are more. Most names are in one
/// image only.
///
/// One index for every kind of name: a runtime name can be a class's and a
/// protocol's, and an image listed for the one has nothing to answer about the
/// other. What the index leaves out is what no table could answer.
struct RecordedNameIndex: Sendable {
    /// Sorted, with an image once for each of its tables that has the name.
    private var imagePathsByName: [String: [String]] = [:]

    var isEmpty: Bool { imagePathsByName.isEmpty }

    /// The images with something under any of `names`, sorted, each once.
    func imagePaths(recordingAnyOf names: [String]) -> [String] {
        if names.count == 1, let name = names.first {
            var imagePaths = imagePathsByName[name] ?? []
            // Sorted, so the two tables of one image are neighbors.
            var previousImagePath: String?
            imagePaths.removeAll { imagePath in
                defer { previousImagePath = imagePath }
                return imagePath == previousImagePath
            }
            return imagePaths
        }
        return Set(names.flatMap { imagePathsByName[$0] ?? [] }).sorted()
    }

    /// Adds one table's names.
    mutating func insert(_ names: Set<String>, ofImageAt imagePath: String) {
        for name in names {
            let index = imagePathsByName[name]?.sortedInsertionIndex(of: imagePath) ?? 0
            imagePathsByName[name, default: []].insert(imagePath, at: index)
        }
    }

    /// Takes out the names ``insert(_:ofImageAt:)`` added for the same table.
    mutating func remove(_ names: Set<String>, ofImageAt imagePath: String) {
        for name in names {
            guard var imagePaths = imagePathsByName.removeValue(forKey: name) else { continue }
            let index = imagePaths.sortedInsertionIndex(of: imagePath)
            if imagePaths.indices.contains(index), imagePaths[index] == imagePath {
                imagePaths.remove(at: index)
            }
            if !imagePaths.isEmpty {
                imagePathsByName[name] = imagePaths
            }
        }
    }
}

extension RandomAccessCollection<String> {
    /// Where `element` belongs among the sorted elements: before one equal to
    /// it.
    func sortedInsertionIndex(of element: String) -> Index {
        var lowerBound = startIndex
        var remainingCount = count
        while remainingCount > 0 {
            let halfCount = remainingCount / 2
            let middleIndex = index(lowerBound, offsetBy: halfCount)
            if self[middleIndex] < element {
                lowerBound = index(after: middleIndex)
                remainingCount -= halfCount + 1
            } else {
                remainingCount = halfCount
            }
        }
        return lowerBound
    }
}

extension ObjCRelationshipTable {
    /// Every name the table has an answer about.
    var recordedNames: Set<String> {
        var names = Set(classNames).union(protocolNames).union(categoryAdopterNames)
        for className in classNames {
            if let superclassName = superclassName(ofClassNamed: className) {
                names.insert(superclassName)
            }
            names.formUnion(adoptedProtocolNames(ofClassNamed: className))
        }
        for className in categoryAdopterNames {
            names.formUnion(categoryAdoptedProtocolNames(ofClassNamed: className))
        }
        for protocolName in protocolNames {
            names.formUnion(adoptedProtocolNames(ofProtocolNamed: protocolName) ?? [])
        }
        return names
    }
}
