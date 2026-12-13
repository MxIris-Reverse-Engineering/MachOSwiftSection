// The layers below the facade: what they define publicly is part of this
// module's public face, as it was before the analysis was split into layers
// (`CodeLocation`, `CodeReferenceKind`, `IndirectCallEvidence`,
// `ReceiverClassHint`, `SwiftTypeName`). Their `@_spi(Internals)` and
// `package` interfaces are imported file by file, and are not re-exported.
@_exported import MachOCodeReferences
@_exported import ObjCCodeReferences
@_exported import SwiftCodeReferences
