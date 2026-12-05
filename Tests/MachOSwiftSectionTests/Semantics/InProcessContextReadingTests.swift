import Foundation
import Testing
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection
@testable import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport

/// Reading a record through `InProcessContext` — the pointer form of a record
/// the loaded image holds (`asPointerWrapper(in:)`), dereferenced in this
/// process — agrees with reading it from the file.
///
/// The ABI model snapshots compare the file and the image readers; this leg
/// is the one they do not take. Its positions are pointers, so only values
/// are compared, never offsets.
@Suite
final class InProcessContextReadingTests: MachOSwiftSectionFixtureTests, @unchecked Sendable {
    // MARK: - Capture records

    @Test func captureRecordsReadInProcessMatchTheFile() throws {
        let fileDescriptors = try SemanticFixtureSubjects.CaptureDescriptors(in: machOFile).all
        let imageDescriptors = try SemanticFixtureSubjects.CaptureDescriptors(in: machOImage).all
        for ((label, fileDescriptor), (_, imageDescriptor)) in zip(fileDescriptors, imageDescriptors) {
            let pointerDescriptor = imageDescriptor.asPointerWrapper(in: machOImage)

            let fileCaptureTypes = try fileDescriptor.captureTypeRecords(in: fileContext)
            let inProcessCaptureTypes = try pointerDescriptor.captureTypeRecords(in: inProcessContext)
            #expect(inProcessCaptureTypes.count == fileCaptureTypes.count, "\(label)")
            for (fileRecord, inProcessRecord) in zip(fileCaptureTypes, inProcessCaptureTypes) {
                #expect(
                    try inProcessRecord.mangledTypeName(in: inProcessContext).rawString == fileRecord.mangledTypeName(in: fileContext).rawString,
                    "\(label)"
                )
            }

            let fileSources = try fileDescriptor.metadataSourceRecords(in: fileContext)
            let inProcessSources = try pointerDescriptor.metadataSourceRecords(in: inProcessContext)
            #expect(inProcessSources.count == fileSources.count, "\(label)")
            for (fileRecord, inProcessRecord) in zip(fileSources, inProcessSources) {
                #expect(
                    try inProcessRecord.mangledTypeName(in: inProcessContext).rawString == fileRecord.mangledTypeName(in: fileContext).rawString,
                    "\(label)"
                )
                #expect(
                    try inProcessRecord.mangledMetadataSource(in: inProcessContext).rawString == fileRecord.mangledMetadataSource(in: fileContext).rawString,
                    "\(label)"
                )
            }
        }
    }

    /// The same records reached one at a time through their own pointer form.
    @Test func captureTypeAndMetadataSourceRecordsReadInProcessMatchTheFile() throws {
        let fileDescriptors = try SemanticFixtureSubjects.CaptureDescriptors(in: machOFile)
        let imageDescriptors = try SemanticFixtureSubjects.CaptureDescriptors(in: machOImage)

        for ((label, fileDescriptor), (_, imageDescriptor)) in zip(fileDescriptors.all, imageDescriptors.all) {
            let fileRecord = try required(try fileDescriptor.captureTypeRecords(in: fileContext).first)
            let imageRecord = try required(try imageDescriptor.captureTypeRecords(in: imageContext).first)
            #expect(
                try imageRecord.asPointerWrapper(in: machOImage).mangledTypeName(in: inProcessContext).rawString
                    == fileRecord.mangledTypeName(in: fileContext).rawString,
                "\(label)"
            )
        }

        let fileSources = try fileDescriptors.withMultipleMetadataSources.metadataSourceRecords(in: fileContext)
        let imageSources = try imageDescriptors.withMultipleMetadataSources.metadataSourceRecords(in: imageContext)
        #expect(fileSources.count == imageSources.count)
        for (fileRecord, imageRecord) in zip(fileSources, imageSources) {
            let pointerRecord = imageRecord.asPointerWrapper(in: machOImage)
            #expect(try pointerRecord.mangledTypeName(in: inProcessContext).rawString == fileRecord.mangledTypeName(in: fileContext).rawString)
            #expect(try pointerRecord.mangledMetadataSource(in: inProcessContext).rawString == fileRecord.mangledMetadataSource(in: fileContext).rawString)
        }
    }

    // MARK: - Property descriptors

    /// The stored offset, read from the body word where the header carries
    /// only a sentinel, and the computed body's relative words.
    @Test func propertyDescriptorsReadInProcessMatchTheFile() throws {
        let fileDescriptors = try SemanticFixtureSubjects.PropertyDescriptors(in: machOFile).all
        let imageDescriptors = try SemanticFixtureSubjects.PropertyDescriptors(in: machOImage).all
        for ((label, fileDescriptor), (_, imageDescriptor)) in zip(fileDescriptors, imageDescriptors) {
            let pointerDescriptor = imageDescriptor.asPointerWrapper(in: machOImage)
            #expect(
                try pointerDescriptor.storedFieldOffset(in: inProcessContext)?.rawValue == fileDescriptor.storedFieldOffset(in: fileContext)?.rawValue,
                "\(label)"
            )

            let fileBody = try fileDescriptor.computedPropertyBody(in: fileContext)
            let inProcessBody = try pointerDescriptor.computedPropertyBody(in: inProcessContext)
            #expect((inProcessBody == nil) == (fileBody == nil), "\(label)")
            #expect(inProcessBody?.header == fileBody?.header, "\(label)")
            #expect(inProcessBody?.rawIdentifier == fileBody?.rawIdentifier, "\(label)")
            #expect(inProcessBody?.getter.relativeOffset == fileBody?.getter.relativeOffset, "\(label)")
            #expect(inProcessBody?.setter?.relativeOffset == fileBody?.setter?.relativeOffset, "\(label)")
        }
    }

    // MARK: - Accessible function records

    @Test func accessibleFunctionRecordsReadInProcessMatchTheFile() throws {
        let fileRecords = try SemanticFixtureSubjects.AccessibleFunctionRecords(in: machOFile).all
        let imageRecords = try SemanticFixtureSubjects.AccessibleFunctionRecords(in: machOImage).all
        for ((label, fileRecord), (_, imageRecord)) in zip(fileRecords, imageRecords) {
            let pointerRecord = imageRecord.asPointerWrapper(in: machOImage)
            #expect(try pointerRecord.name(in: inProcessContext) == fileRecord.name(in: fileContext), "\(label)")
            #expect(
                try pointerRecord.functionType(in: inProcessContext).rawString == fileRecord.functionType(in: fileContext).rawString,
                "\(label)"
            )
        }
    }

    // MARK: - Generic contexts

    @Test func aGenericContextReadInProcessMatchesTheFile() throws {
        let fileDescriptor = try SemanticFixtureSubjects.structDescriptor(named: "GenericStructLayoutRequirement", in: machOFile)
        let imageDescriptor = try SemanticFixtureSubjects.structDescriptor(named: "GenericStructLayoutRequirement", in: machOImage)
        let fileGenericContext = try TypeGenericContext(contextDescriptor: fileDescriptor, in: fileContext)
        let inProcessGenericContext = try TypeGenericContext(contextDescriptor: imageDescriptor.asPointerWrapper(in: machOImage), in: inProcessContext)
        #expect(inProcessGenericContext.parameters.count == fileGenericContext.parameters.count)
        #expect(inProcessGenericContext.requirements.count == fileGenericContext.requirements.count)
        #expect(inProcessGenericContext.header.layout.numParams == fileGenericContext.header.layout.numParams)

        let fileRequirement = try required(fileGenericContext.requirements.first)
        let pointerRequirement = try required(try TypeGenericContext(contextDescriptor: imageDescriptor, in: imageContext).requirements.first)
            .asPointerWrapper(in: machOImage)
        #expect(pointerRequirement.isContentEqual(to: pointerRequirement, in: inProcessContext))
        #expect(pointerRequirement.layout.flags == fileRequirement.layout.flags)
    }

    // MARK: - Metadata

    /// A fixture type's metadata, read once through the image's context and
    /// once through this process's pointers, describes the same type.
    @Test func structMetadataReadInProcessMatchesTheImage() throws {
        let descriptor = try SemanticFixtureSubjects.structDescriptor(named: "StructTest", in: machOImage)
        let accessor = try required(try descriptor.metadataAccessorFunction(in: imageContext))
        let response = try accessor(request: .init())
        let imageMetadata = try required(try response.value.resolve(in: imageContext).struct)
        let inProcessWrapper = try response.value.resolve(in: inProcessContext)
        let inProcessMetadata = try required(inProcessWrapper.struct)

        #expect(try imageMetadata.structDescriptor(in: inProcessContext).name(in: inProcessContext) == "StructTest")
        #expect(try required(try imageMetadata.descriptor(in: inProcessContext).struct).name(in: inProcessContext) == "StructTest")
        #expect(try imageMetadata.fieldOffsets(in: inProcessContext) == imageMetadata.fieldOffsets(in: imageContext))

        let imageTypeLayout = try imageMetadata.typeLayout(in: imageContext)
        let inProcessTypeLayout = try inProcessMetadata.typeLayout(in: inProcessContext)
        #expect(inProcessTypeLayout.size == imageTypeLayout.size)
        #expect(inProcessTypeLayout.stride == imageTypeLayout.stride)
        #expect(inProcessTypeLayout.flags == imageTypeLayout.flags)
        #expect(inProcessTypeLayout.extraInhabitantCount == imageTypeLayout.extraInhabitantCount)

        let inProcessValueWitnesses = try inProcessMetadata.valueWitnesses(in: inProcessContext)
        #expect(inProcessValueWitnesses.typeLayout.size == imageTypeLayout.size)
        #expect(try inProcessWrapper.valueWitnessTable(in: inProcessContext).typeLayout.stride == imageTypeLayout.stride)
    }

    @Test func enumMetadataReadInProcessMatchesTheImage() throws {
        let descriptor = try SemanticFixtureSubjects.enumDescriptor(named: "NoPayloadEnumTest", in: machOImage)
        let accessor = try required(try descriptor.metadataAccessorFunction(in: imageContext))
        let metadata = try required(try accessor(request: .init()).value.resolve(in: imageContext).enum)
        #expect(try metadata.enumDescriptor(in: inProcessContext).name(in: inProcessContext) == "NoPayloadEnumTest")
        #expect(try metadata.payloadSize(in: inProcessContext) == metadata.payloadSize(in: imageContext))
    }
}
