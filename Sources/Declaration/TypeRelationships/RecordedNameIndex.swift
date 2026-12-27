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
    /// Half of a name's hash, in place of the name.
    ///
    /// Two names can share it, and then an image is asked in vain about the
    /// one it does not have. A key takes a quarter of the room of a string.
    private struct NameKey: Hashable {
        let rawValue: UInt32

        init(_ name: String) {
            rawValue = UInt32(truncatingIfNeeded: name.hashValue)
        }
    }

    /// An image's number is its place here. It keeps the number when its
    /// tables are removed.
    private var imagePaths: [String] = []

    private var imageNumbersByPath: [String: Int32] = [:]

    /// The names of one image only, which are most: an array for each would
    /// take several times the room of the rest of the index.
    private var soleImageNumbersByName: [NameKey: Int32] = [:]

    /// The names of two images and more, the images sorted by path.
    private var imageNumbersByName: [NameKey: [Int32]] = [:]

    var isEmpty: Bool { soleImageNumbersByName.isEmpty && imageNumbersByName.isEmpty }

    /// The images with something under any of `names`, sorted, each once.
    func imagePaths(recordingAnyOf names: [String]) -> [String] {
        // Mostly one of the names is recorded at all, and its images are sorted.
        let imagePathsByName = names.map(imagePaths(recording:)).filter { !$0.isEmpty }
        guard let firstImagePaths = imagePathsByName.first else { return [] }
        if imagePathsByName.dropFirst().allSatisfy({ $0 == firstImagePaths }) {
            return firstImagePaths
        }
        return Set(imagePathsByName.joined()).sorted()
    }

    private func imagePaths(recording name: String) -> [String] {
        let nameKey = NameKey(name)
        if let imageNumber = soleImageNumbersByName[nameKey] {
            return [imagePaths[Int(imageNumber)]]
        }
        return imageNumbersByName[nameKey]?.map { imagePaths[Int($0)] } ?? []
    }

    /// Adds the names of one of the image's tables. The image's other table can
    /// have some of them as well; the index does not count how many do.
    mutating func insert(_ names: Set<String>, ofImageAt imagePath: String) {
        let imageNumber = number(ofImageAt: imagePath)
        let imagePaths = imagePaths
        for name in names {
            let nameKey = NameKey(name)
            if let imageNumbers = imageNumbersByName[nameKey] {
                let index = imageNumbers.lazy.map { imagePaths[Int($0)] }.sortedInsertionIndex(of: imagePath)
                if index == imageNumbers.endIndex || imageNumbers[index] != imageNumber {
                    imageNumbersByName[nameKey]?.insert(imageNumber, at: index)
                }
            } else if let otherImageNumber = soleImageNumbersByName.updateValue(imageNumber, forKey: nameKey), otherImageNumber != imageNumber {
                soleImageNumbersByName[nameKey] = nil
                imageNumbersByName[nameKey] = imagePaths[Int(otherImageNumber)] < imagePath ? [otherImageNumber, imageNumber] : [imageNumber, otherImageNumber]
            }
        }
    }

    /// Takes the image out from under `names`, and from under any name sharing
    /// a key with one of them: the names of a table the image keeps have to be
    /// inserted again afterwards.
    mutating func remove(_ names: Set<String>, ofImageAt imagePath: String) {
        guard let imageNumber = imageNumbersByPath[imagePath] else { return }
        for name in names {
            let nameKey = NameKey(name)
            if soleImageNumbersByName[nameKey] == imageNumber {
                soleImageNumbersByName[nameKey] = nil
            } else if var imageNumbers = imageNumbersByName.removeValue(forKey: nameKey) {
                imageNumbers.removeAll { $0 == imageNumber }
                if imageNumbers.count == 1 {
                    soleImageNumbersByName[nameKey] = imageNumbers[0]
                } else {
                    imageNumbersByName[nameKey] = imageNumbers
                }
            }
        }
    }

    private mutating func number(ofImageAt imagePath: String) -> Int32 {
        if let imageNumber = imageNumbersByPath[imagePath] {
            return imageNumber
        }
        let imageNumber = Int32(imagePaths.count)
        imagePaths.append(imagePath)
        imageNumbersByPath[imagePath] = imageNumber
        return imageNumber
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
