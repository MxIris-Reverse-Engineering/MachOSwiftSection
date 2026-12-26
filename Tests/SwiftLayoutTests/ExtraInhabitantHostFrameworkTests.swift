import Foundation
import Testing
import MachOKit
import MachOFoundation
import Demangling
@testable import MachOSwiftSection
@_spi(Internals) import SwiftInspection
@testable import SwiftLayout
import SwiftSectionFixtureSupport

/// Every struct and enum of the host's own frameworks, asked for the bytes of its
/// first two extra inhabitants: the static engine may not know them, but what it
/// answers is what the type's value witness writes.
@Suite(.serialized)
struct ExtraInhabitantHostFrameworkTests {
    private struct Tally: CustomStringConvertible {
        var answered = 0
        var wrongAnswers: [String] = []
        var refusals: [String: Int] = [:]

        var description: String {
            "\(answered) answered; refused: " + refusals.sorted { $0.value > $1.value }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
        }

        mutating func refuse(_ error: ExtraInhabitantError) {
            // The reason without the type it names.
            refusals[String(String(describing: error).prefix { $0 != "\"" }), default: 0] += 1
        }
    }

    private static func tally(of machOImage: MachOImage) throws -> Tally {
        let calculator = try StaticLayoutCalculator(imageUniverse: .dependencyClosure(root: machOImage))
        let context = machOImage.context
        var tally = Tally()
        for descriptor in try machOImage.swift.typeContextDescriptors where descriptor.isStruct || descriptor.isEnum {
            guard !descriptor.typeContextDescriptor.layout.flags.isGeneric,
                  let accessor = try descriptor.typeContextDescriptor.metadataAccessorFunction(in: context)
            else { continue }
            let metadata = try accessor(request: .init()).value.resolve(in: context).anyMetadata
            // Wrapping: the metadata of an imported type may lie in an image below.
            let witness = try ExtraInhabitantWitness(of: unsafeBitCast(UInt(bitPattern: machOImage.ptr) &+ UInt(bitPattern: metadata.offset), to: Any.Type.self))
            let typeNode = try SymbolicDemangler.demangleContext(for: descriptor.asContextDescriptorWrapper, in: context)
            for index in 0 ..< 2 where index < witness.count {
                do {
                    let pattern = try calculator.extraInhabitantPattern(at: index, ofTypeNode: typeNode)
                    tally.answered += 1
                    if pattern.valuesByOffset != witness.bytes(at: index) {
                        tally.wrongAnswers.append("\(typeNode.print(using: .default)) #\(index): \(pattern.valuesByOffset.sorted { $0.key < $1.key }), witness \(witness.bytes(at: index).sorted { $0.key < $1.key })")
                    }
                } catch {
                    tally.refuse(error)
                }
            }
        }
        return tally
    }

    @Test(arguments: [("libswiftCore", 100), ("Foundation", 800)])
    func noAnswerIsWrong(imageName: String, leastAnswered: Int) throws {
        let tally = try Self.tally(of: #require(MachOImage(name: imageName)))
        #expect(tally.wrongAnswers.isEmpty, "\(tally.wrongAnswers.count) wrong:\n\(tally.wrongAnswers.joined(separator: "\n"))")
        #expect(tally.answered >= leastAnswered, "\(tally)")
    }

    /// `URL` is resilient: another module's code stores `nil` through the value
    /// witness, which leaves the second word as it was, so only the tested bytes
    /// can be compared.
    @Test func onlyTheFirstWordOfAURLIsTested() throws {
        let foundation = try #require(MachOImage(name: "Foundation"))
        let calculator = try StaticLayoutCalculator(imageUniverse: .dependencyClosure(root: foundation))
        let typeNode = try SymbolicDemangler.demangleContext(for: calculator.descriptor(named: "URL").asContextDescriptorWrapper, in: foundation.context)
        let optionalLayout = try calculator.optionalLayout(forWrappedTypeNode: typeNode)
        #expect(optionalLayout.layout.size == MemoryLayout<URL?>.size)
        #expect(try optionalLayout.testedNonePattern?.valuesByOffset == ExtraInhabitantWitness(of: URL.self).bytes(at: 0))
        #expect(optionalLayout.testedNonePattern?.bytes.map(\.offset) == Array(0 ..< 8))
    }
}
