import Foundation

public struct MetadataRequest: MutableFlagSet {
    public typealias RawValue = Int

    public var rawValue: RawValue

    public init(rawValue: RawValue) {
        self.rawValue = rawValue
    }

    public init() {
        self.init(rawValue: 0)
    }

    public init(state: MetadataState, isBlocking: Bool) {
        self.init()
        self.state = state
        self.isBlocking = isBlocking
    }

    public static var completeAndBlocking: Self { .init(state: .complete, isBlocking: true) }
    
    private enum Bits {
        static let stateBit: RawValue = 0
        static let stateWidth: RawValue = 8
        static let nonBlockingBit: RawValue = 8
    }

    public var state: MetadataState {
        set {
            setField(newValue.rawValue, firstBit: Bits.stateBit, bitWidth: Bits.stateWidth)
        }
        get {
            MetadataState(rawValue: field(firstBit: Bits.stateBit, bitWidth: Bits.stateWidth, fieldType: MetadataState.RawValue.self))!
        }
    }

    /// Whether the runtime waits until it can produce metadata in `state`.
    /// Bit 8 is the runtime's `NonBlocking_bit` (`swift/ABI/MetadataValues.h`),
    /// so this reads and writes its negation: a raw value of 0 is a blocking
    /// request for complete metadata, the one compiled code passes for `T.self`.
    public var isBlocking: Bool {
        set {
            setFlag(!newValue, bit: Bits.nonBlockingBit)
        }
        get {
            !flag(bit: Bits.nonBlockingBit)
        }
    }
}
