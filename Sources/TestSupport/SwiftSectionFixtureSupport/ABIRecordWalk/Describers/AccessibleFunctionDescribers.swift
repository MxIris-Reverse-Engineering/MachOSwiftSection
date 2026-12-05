import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// An `__swift5_acfuncs` record: a function the runtime finds again by
    /// its name (a distributed actor target), its type, its generic
    /// environment and the entry point it calls.
    func describe(_ functionRecord: AccessibleFunctionRecord) -> ABIRecord {
        makeRecord("AccessibleFunctionRecord", at: functionRecord.offset) { record in
            record.position("offset") { functionRecord.offset }
            record.layout { functionRecord.layout }
            record.value("isDistributed") { functionRecord.isDistributed }
            record.value("name") { try functionRecord.name(in: context) }
            record.value("functionType") { describe(try functionRecord.functionType(in: context)) }
            record.position("functionAddress") { try functionRecord.functionAddress(in: context) }
            record.child { try functionRecord.genericEnvironment(in: context).map { describe($0) } }
        }
    }

    /// The generic environment of an accessible function: how many generic
    /// parameter levels and requirements its signature has.
    func describe(_ environment: GenericEnvironment) -> ABIRecord {
        makeRecord("GenericEnvironment", at: environment.offset) { record in
            record.position("offset") { environment.offset }
            record.layout { environment.layout }
            record.child { describe(environment.layout.flags) }
        }
    }

    func describe(_ flags: GenericEnvironmentFlags) -> ABIRecord {
        makeRecord("GenericEnvironmentFlags", at: nil) { record in
            record.bits("rawValue") { flags.rawValue }
            record.value("numberOfGenericParameterLevels") { flags.numberOfGenericParameterLevels }
            record.value("numberOfGenericRequirements") { flags.numberOfGenericRequirements }
            record.value("rebuildsFromRawValue") { GenericEnvironmentFlags(rawValue: flags.rawValue) == flags }
        }
    }
}
