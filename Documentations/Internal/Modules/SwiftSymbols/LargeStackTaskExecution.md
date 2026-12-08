# `LargeStackTaskExecution`

> 类型参考文档（type reference），属于 [SwiftSymbols 模块](../SwiftSymbols.md)，随代码维护。读者：维护者。
> 文件：`Sources/Symbols/SwiftSymbols/LargeStackTaskExecution.swift`。

## 它是什么

`LargeStackTaskExecution.run(_:)` 是库入口用来把整条调用链搬到大栈执行器上的开关（提案 [0019](../../../Evolutions/0019-large-stack-executor-and-cross-version-parallelism.md)）。它跟符号无关，放在 SwiftSymbols 是因为 demangler 是它唯一的服务对象，而本模块是所有需要它的模块共同的下层。

```swift
public func prepare() async throws {
    try await LargeStackTaskExecution.run {
        try await prepareIndexes()
    }
}
```

## 为什么需要它

swift-demangling 的 `StackSafeExecutor` 在每次 demangle、打印、remangle 时拿**调用线程**的剩余栈跟 2 MB 下限比一下，决定要不要跳到自己 8 MB 的线程池。看的是剩余栈，不是线程身份。协作线程和 libdispatch 线程只有 512 KB，在它们上面这个探测永远不过，于是异步打印循环每打印一个符号就要付一次线程往返加信号量等待：release 下实测每次 8–21 µs，是工作本身的 1.14–2.28 倍。同步的索引那一趟可以用一次 `withLargeStack` 把整批包住（`SwiftSymbolIndexStore.Storage.demangledIndex`），异步的打印循环包不进同步的批里。

上游的答案（swift-demangling 提案 0014，0.6.3 发布）是一个线程带 16 MB 栈的 `TaskExecutor`：跑在它上面的 task 在每个入口都过得了探测，同步的被调用方也一样，整条流水线就地跑完、一次都不跳。`run(_:)` 就是本库采用它的唯一位置：用 `withTaskExecutorPreference(StackSafeExecutor.taskExecutor, operation:)` 把 body 包起来。异步入口——indexer 的准备、interface 的构建与打印、打印器的逐定义入口、diff / evolution 的准备与渲染、dump 一族——都包了一层，宿主一行不用改就用上执行器。输出两边一致，只有跑在哪个线程上不同。

## 契约与陷阱

- **嵌套是 no-op**：已经在执行器上的 task 不切换，从一个包过的入口走到另一个包过的入口不付任何代价。
- **非结构化的 `Task {}` 不继承这个偏好**（SE-0417），所以绝不要在被包裹的入口里起一个；child task 与 default actor 会继承。main actor 保留自己的执行器。
- **一个 job 阻塞自己的线程去等同一 QoS 的另一个 job，会耗尽那一档的 worker**，和耗尽协作线程池一样。所以跨版本并行把窗口限在处理器个数以内。
- **低版本原样执行**：macOS 15 / iOS 18 / tvOS 18 / watchOS 11 / visionOS 2 以下，或非 Darwin 平台，没有 task executor，body 在调用方的执行器上原样执行，跳转照旧（`isSupported` 答这一问）。
- **进程级关闭开关 `isEnabled`**：自己管执行器的宿主设成 `false`。它由环境变量 `MACHO_SWIFT_SECTION_LARGE_STACK_EXECUTOR` 播种，给没法重新编译的进程用——渲染 A/B 与计时就是这样拿同一个二进制比较开和关：`0` / `false` / `no` / `off`（不分大小写，忽略首尾空白）关掉，其余任何值（包括空串）和没设都是开。
- **「测试通过了」不说明用上了执行器**：Swift Testing 的测试体跑在 512 KB 的协作线程上，直接驱动 demangler 或打印器做深递归的测试要自己包一层 `run(_:)`。

## 测试

`LargeStackTaskExecutionTests`（SwiftSymbolsTests）；`SpecializationEntryPointExecutorTests`（SwiftSpecializationTests）检查特化入口确实跑在执行器上。

## 相关文档

- [SwiftSymbols.md](../SwiftSymbols.md)：所属模块的总结。
- [LargeStackTaskExecutorAdoption.md](../../LargeStackTaskExecutorAdoption.md)：执行器接入与实测数据，以及版本内并行为什么不做。
