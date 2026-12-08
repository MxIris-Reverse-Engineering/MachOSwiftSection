# Utilities 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。

## 模块定位

Utilities 是本包最底层的通用小工具：对齐、并发 map、`Optional` 的异步兜底、带首尾标记的遍历、替换链、抛错版的 `init(bitPattern:)`，以及 `@Layout` 宏的声明。它不认识 Mach-O，也不认识 Swift 元数据，只依赖 `SwiftSectionMacros`（宏实现）和 `FrameworkToolbox` 的 `FoundationToolbox`（日志）。

谁能拿到它：`Package.swift` 里有十五个 target 直接声明依赖它（从 `SwiftSymbols`、`MachOSwiftSection` 一直到 `SwiftSectionKit`）；ABI 模块 `MachOSwiftSection` 还在 `Sources/ABI/MachOSwiftSection/Exported.swift` 里 `@_exported import Utilities`，所以 `import MachOSwiftSection` 的代码，包括 RuntimeViewer 这样的下游，都看得到它的 `public` 成员。原因是 `MachOBase` 搬去 MachOKitExtensions 时没有带走 Utilities，以前经 `MachOBase` 拿到它的下游改由 ABI 模块再导出。Utilities 自己不是 product。

## 从哪读起

1. 先看要用的工具在下表里是 `public` 还是 `package`：`package` 的只在本包内可见，下游拿不到。
2. 改 ABI 模型的布局协议，读 `Macros/Layout.swift` 与 `Sources/Support/SwiftSectionMacros/LayoutMacro.swift`，再看任意一个 `…Layout.swift`（例如 `ExtensionContextDescriptorLayout`）怎么用它。
3. 做多版本并行，读 `BoundedConcurrentMap.swift` 的文档注释：取消与失败的语义都写在那里。

## 子系统一览

| 工具 | 文件 | 一句话 |
|---|---|---|
| 对齐 | `Alignment.swift` | `FixedWidthInteger` 的 `aligned(to:)` / `align(to:)`（`package`，`@inline(always)`，对齐值必须是 2 的幂，debug 下 assert）；ABI 层读 trailing objects 时把游标对齐到 4 |
| 顺序的异步 map | `AsyncExtensions.swift` | `Optional.asyncMap` 与 `Sequence.asyncMap`（`package`，typed throws），一个接一个跑，不并行；dump 与 `SwiftDeclarationRendering` 用 |
| 有窗口的并发 map | `BoundedConcurrentMap.swift` | `Collection.concurrentMap(maximumConcurrency:_:)`（`public`，async）：同时最多跑 N 个，结果保持原顺序；多版本 evolution、两侧 diff 的并行准备用它 |
| 同步的并发 map | `ConcurrentMap.swift` | `Array.concurrentMap(_:)`（`public`）经 `DispatchQueue.concurrentPerform` 并行，另有返回 `[Result?]` 的重载；目前包内没有调用方 |
| 带首尾标记的遍历 | `OffsetEnumeratedSequence.swift` | `offsetEnumerated()`（`public`）在下标之外给出 `isStart` / `isEnd`，打印器用它决定分隔符 |
| 异步兜底 | `OrFunctions.swift` | `or(_:_:)`（`public`）：`Optional` 为 `nil` 时才求值 async autoclosure；`NodePrintable` 查模块名时用 |
| 字符串 result builder | `StringBuilder.swift` | `@resultBuilder StringBuilder`（`package`）；目前包内没有调用方，打印走的是 Semantic 的 `SemanticStringBuilder` |
| 替换链 | `SubstitutionMap.swift` | `SubstitutionMap`（`package`）：有向的「原值 → 替换值」链，可正向找最终替换、反向找根；`SwiftInterfaceBuilderOpaqueTypeProvider` 恢复 opaque type 的同类型约束时用 |
| 抛错的 `init(bitPattern:)` | `ThrowingBitPatternInitializers.swift` | `UnsafeRawPointer` / `UnsafePointer` 的抛错版初始化器（`package`）；`RuntimeFunctions` 用 |
| `@Layout` 宏 | `Macros/Layout.swift` | 宏声明，实现在 `SwiftSectionMacros` 的 `LayoutMacro`；ABI 模型的 30 个布局协议用它 |

## 重要类型

- `concurrentMap(maximumConcurrency:_:)`：前 N 个元素一起启动，每完成一个才放下一个进来；`maximumConcurrency` 小于 1 按 1 算，等于 1 时严格按顺序一个接一个。第一个失败会被重新抛出，调用方被取消时抛 `CancellationError`，两种情况下还没启动的元素都不再启动，已在跑的跑完后结果丢弃；永远不返回残缺数组。提交用 `addTaskUnlessCancelled` 而不是 `addTask`：被取消的 task group 仍然接受 `addTask`，以前取消一次多版本准备，剩下的版本照样全部索引完。子任务继承调用方的 task executor 偏好，所以在 `LargeStackTaskExecution.run` 里每个 transform 都跑在大栈执行器上（提案 [0019](../../Evolutions/0019-large-stack-executor-and-cross-version-parallelism.md)）。
- `@Layout`：贴在布局协议上，按协议里声明的字段生成 `<协议名>Field` 枚举，以及 `offset(of:)` 与 `pointer(from:of:)` 的实例版和静态版。偏移按字段声明顺序累加 `MemoryLayout<字段类型>.size`，**不补对齐**；父协议也是 `@Layout` 的，从父协议的结束偏移接着算。这与 context descriptor 紧排的事实一致，不要往里加对齐。`LayoutTests`（MachOSwiftSectionTests）钉住了几个基础偏移。它和 ABI 层自己的 `@ResolvableLocatableLayoutWrapper`（声明在 `Sources/ABI/MachOSwiftSection/Utils/`）是两个宏：后者给 wrapper 生成 `layout` / `offset` 存储，前者给布局协议算字段偏移。
- `SubstitutionMap`：一个替换值只能有一个原值，`add(original:substitution:)` 遇到第二个会 `precondition` 失败（崩溃），因为反向找根要求链不分叉。正反两个方向的遍历都检测环，遇到环就停在当前元素并经 `#log` 记一条错误。它是泛型类型，`@Loggable` 用的是协议形式（类型上展开出的静态存储属性在泛型类型里不合法）。
- 抛错的 `init(bitPattern:)`：以前在 MachOKitExtensions 里是 `public`。Swift 让被 import 模块的 extension 成员在 import 方整个模块可见，于是它在每个 import 那个包的模块里遮住了标准库的可失败版本，MachOObjCSection 的核心 target 也受影响。本包是唯一的调用方，所以搬到这里并改成 `package`。`Package.swift` 的注释记着：早于 1.0.0 的 MachOKitExtensions 还导出它，配上它每个调用都会二义。

## 关键契约

- **什么放这里**：只有本包用、与 Mach-O 无关的通用工具。读 Mach-O、或 MachOObjCSection 等兄弟包也要用的东西，放 MachOKitExtensions。
- **待在 ABI 层下面**：Utilities 被 `MachOSwiftSection` 依赖并再导出（ABI 层的依赖边界见 [SelfContainedABILayer.md](../SelfContainedABILayer.md)），依赖 `MachOSwiftSection` 或更上层的模块会成环。目前它只依赖本仓库的宏 target `SwiftSectionMacros` 与几个第三方工具包。
- **标准库类型上的扩展默认写 `package`**：经 `MachOSwiftSection` 再导出，`public` 成员会进到每个下游模块的名字空间，抛错版 `init(bitPattern:)` 就是这样出的事。
- **日志走 `@Loggable` + `#log`**，subsystem 是 `com.machoswiftsection.utilities`。
- **`@Layout` 算出的偏移不含对齐**：字段之间真有对齐空隙的结构不能用它描述。

## 测试锚点

- `BoundedConcurrentMapTests`（`Tests/SwiftInterfaceTests/`）：原顺序、窗口不超、窗口为 1 时严格串行、小于 1 按 1、取消后不再提交、第一个失败被抛出、空输入。
- `LayoutTests`（`Tests/MachOSwiftSectionTests/`）：`@Layout` 生成的几个偏移。
- 其余工具没有专门的测试，靠调用它们的模块的测试间接覆盖。

## 相关文档

- [SelfContainedABILayer.md](../SelfContainedABILayer.md)：ABI 层为什么只能看到 `MachOBase` 与 Utilities。
- [LargeStackTaskExecutorAdoption.md](../LargeStackTaskExecutorAdoption.md)：`concurrentMap(maximumConcurrency:_:)` 的子任务为什么跑在大栈执行器上。
- [0055-group-sources-by-layer](../../Evolutions/0055-group-sources-by-layer.md)：`Sources/Support/` 分组的来历。
