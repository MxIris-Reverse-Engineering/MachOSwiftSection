import Testing
@testable import TypeRelationships

/// `RecordedNameIndex` on names of its own: the graph's tests cover which names
/// the tables hand it.
@Suite
struct RecordedNameIndexTests {
    @Test("a name leads to its images, sorted by path, whatever order they came in", arguments: [["/A", "/B", "/C"], ["/C", "/A", "/B"], ["/B", "/C", "/A"]])
    func imagesOfAName(imagePaths: [String]) {
        var index = RecordedNameIndex()
        for imagePath in imagePaths {
            index.insert(["Shared", "Only\(imagePath)"], ofImageAt: imagePath)
        }

        #expect(index.imagePaths(recordingAnyOf: ["Shared"]) == ["/A", "/B", "/C"])
        #expect(index.imagePaths(recordingAnyOf: ["Only/B"]) == ["/B"])
        #expect(index.imagePaths(recordingAnyOf: ["Only/C", "Only/A"]) == ["/A", "/C"])
        #expect(index.imagePaths(recordingAnyOf: ["Only/C", "Shared"]) == ["/A", "/B", "/C"])
        #expect(index.imagePaths(recordingAnyOf: []).isEmpty)
        #expect(index.imagePaths(recordingAnyOf: ["Unknown"]).isEmpty)
    }

    @Test("the images left of a name stay when another is removed", arguments: ["/A", "/B", "/C"])
    func removal(removedImagePath: String) {
        let allImagePaths = ["/A", "/B", "/C"]
        var index = RecordedNameIndex()
        for imagePath in allImagePaths {
            index.insert(["Shared"], ofImageAt: imagePath)
        }
        var remainingImagePaths = allImagePaths.filter { $0 != removedImagePath }

        index.remove(["Shared", "Unknown"], ofImageAt: removedImagePath)
        #expect(index.imagePaths(recordingAnyOf: ["Shared"]) == remainingImagePaths)

        index.remove(["Shared"], ofImageAt: remainingImagePaths.removeFirst())
        #expect(index.imagePaths(recordingAnyOf: ["Shared"]) == remainingImagePaths)

        index.insert(["Shared"], ofImageAt: removedImagePath)
        #expect(index.imagePaths(recordingAnyOf: ["Shared"]) == (remainingImagePaths + [removedImagePath]).sorted())

        for imagePath in allImagePaths {
            index.remove(["Shared"], ofImageAt: imagePath)
        }
        #expect(index.isEmpty)
    }

    /// Both tables of an image can have a name.
    @Test("an image inserted twice under a name is there once", arguments: [[], ["/A"], ["/A", "/C"]])
    func repeatedInsertion(otherImagePaths: [String]) {
        var index = RecordedNameIndex()
        for imagePath in otherImagePaths + ["/B", "/B"] {
            index.insert(["Shared"], ofImageAt: imagePath)
        }
        #expect(index.imagePaths(recordingAnyOf: ["Shared"]) == (otherImagePaths + ["/B"]).sorted())

        index.remove(["Shared"], ofImageAt: "/B")
        #expect(index.imagePaths(recordingAnyOf: ["Shared"]) == otherImagePaths)
    }

    /// The index may name an image too many, never one too few.
    @Test("two names of one key lead to the images of both")
    func namesOfOneKey() throws {
        let (firstName, secondName) = try #require(Self.namesOfOneKey())
        var index = RecordedNameIndex()
        index.insert([firstName], ofImageAt: "/A")
        index.insert([secondName], ofImageAt: "/B")
        #expect(index.imagePaths(recordingAnyOf: [firstName]).contains("/A"))
        #expect(index.imagePaths(recordingAnyOf: [secondName]).contains("/B"))

        index.remove([firstName], ofImageAt: "/A")
        #expect(index.imagePaths(recordingAnyOf: [secondName]) == ["/B"])

        // As a graph does it when one of an image's two tables goes.
        index.insert([firstName], ofImageAt: "/B")
        index.remove([firstName], ofImageAt: "/B")
        index.insert([secondName], ofImageAt: "/B")
        #expect(index.imagePaths(recordingAnyOf: [secondName]) == ["/B"])
    }

    /// Hashes are seeded anew in every process, so the names are looked for:
    /// among 400,000 there are about 19 pairs.
    private static func namesOfOneKey() -> (String, String)? {
        var namesByKey: [UInt32: String] = [:]
        for number in 0 ..< 400_000 {
            let name = "Name\(number)"
            if let otherName = namesByKey.updateValue(name, forKey: UInt32(truncatingIfNeeded: name.hashValue)) {
                return (otherName, name)
            }
        }
        return nil
    }
}
