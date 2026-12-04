import SwiftDeclarationRendering

/// A witness implementation provider that answers from fixed tables, for
/// testing how the dump asks and prints (evolution proposal
/// `witness-implementation-references`). An address it was not given has no
/// answer, as a slot the provider cannot decode or an address where no
/// function starts.
package struct WitnessImplementationProviderDouble: WitnessImplementationProviding {
    package var slotContents: [UInt64: WitnessTableSlotContent]
    package var implementations: [UInt64: WitnessImplementation]

    package init(slotContents: [UInt64: WitnessTableSlotContent] = [:], implementations: [UInt64: WitnessImplementation] = [:]) {
        self.slotContents = slotContents
        self.implementations = implementations
    }

    package func content(ofWitnessTableSlotAt slotAddress: UInt64) -> WitnessTableSlotContent? {
        slotContents[slotAddress]
    }

    package func implementation(ofWitnessAt entryAddress: UInt64) -> WitnessImplementation? {
        implementations[entryAddress]
    }
}
