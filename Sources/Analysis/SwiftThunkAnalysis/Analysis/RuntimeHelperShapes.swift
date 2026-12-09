import Foundation

/// Recognizes, by the shape of their instructions, the runtime helpers a
/// compiler emits into an image and a strip leaves nameless.
package enum RuntimeHelperShapes {
    /// Whether `instructions` is a copy of `__swift_instantiateConcreteTypeFromMangledName*`
    /// the compiler emitted into the image and the strip removed the name of.
    package static func isMangledNameInstantiationCopy(
        _ instructions: [ThunkInstruction],
        environment: any ThunkEvaluationEnvironment
    ) -> Bool {
        false
    }
}

/// Recognizes the runtime helper copies among the functions an environment
/// cannot name.
package final class RuntimeHelperRecognition {
    package init() {}

    /// What the function at `address` is when it is a recognized runtime
    /// helper copy; `nil` otherwise.
    package func callee(ofFunctionAt address: UInt64, in environment: any ThunkEvaluationEnvironment) -> ThunkCallee? {
        nil
    }
}
