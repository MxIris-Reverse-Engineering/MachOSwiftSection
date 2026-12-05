import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// The `.captureDescriptors` family: every `__swift5_capture` record.
    /// The section's records carry no symbols, so each is named by its place
    /// in the section.
    func walkCaptureDescriptors() -> [ABIRecord] {
        describeEach({ () throws -> [CaptureDescriptor] in
            let descriptors = try machO.swift.captureDescriptors
            for descriptor in descriptors {
                noteRecordStart(descriptor.offset, inSection: "__swift5_capture")
            }
            return descriptors
        }, describe)
    }
}
