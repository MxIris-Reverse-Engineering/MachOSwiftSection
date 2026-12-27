# SwiftSpecialization 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`SwiftSpecialization/`](SwiftSpecialization/) 目录下。

## 模块定位

SwiftSpecialization 给一个泛型类型挑实参、造出它的一个实例化：`Box<A>` 选 `Int` 得到 `Box<Swift.Int>`，并把结果挂回声明模型，让打印器印出绑定后的头部、代换后的字段类型和布局注释。它有两条执行路径，共用同一份「参数与候选」的请求：

- **进程内**（`MachO == MachOImage`）：调用类型自己的 metadata accessor，向运行时要真实的特化 metadata 和 witness table，结果是 `SpecializationResult`。
- **离线**（`MachO == MachOFile`）：不运行目标镜像里的任何代码，每个实参只是一个类型节点，结果是实例化的名字加按层分组的实参（`StaticSpecializationResult`），由打印器和静态布局引擎渲染。设计见 [OfflineGenericSpecialization.md](../OfflineGenericSpecialization.md)。

上游：`SwiftIndexing`（`IndexerConformanceProvider` 从 indexer 及其子 indexer 读遵循关系，类层级由各镜像的 `ClassInheritanceTable` 合并而来）、`SwiftInspection`（`GenericParameterDepthLayout`、`GenericArgumentBinding`、`SymbolicDemangler`）、`SwiftDeclaration`（被特化的 `TypeDefinition`）。下游：`SwiftInterface`（`SwiftInterfaceBuilder` 打印每个定义的 `specializedChildren`）和 RuntimeViewer（交互式特化的主要用户）。整个模块的入口都标着 `@_spi(Support)`，CLI 没有特化入口。

## 从哪读起

1. 读 [`GenericSpecializer`](SwiftSpecialization/GenericSpecializer.md) 的「用法与生命周期」：两步 API（`makeRequest` → `specialize`）就是整个模块的骨架。
2. 想知道候选从哪来、为什么有时一个都没有，读 [`ConformanceProvider`](SwiftSpecialization/ConformanceProvider.md)：候选和 witness table 都要靠子 indexer 把标准库、Foundation 挂进来。
3. 想知道特化结果怎么进入声明模型和打印，读 [`TypeDefinition` 的特化扩展](SwiftSpecialization/TypeDefinition+Specialization.md)；离线路径的打印细节在 [OfflineGenericSpecialization.md](../OfflineGenericSpecialization.md)。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 请求与校验 | `GenericSpecializer.swift`（Request Creation、Validation 两节）、`SpecializationRequest.swift`、`SpecializationSelection.swift`、`SpecializationValidation.swift` | 从 generic context 读出参数、需求、候选；静态检查选择是否完整 |
| 进程内执行 | `GenericSpecializer.swift`（Runtime Preflight 之后各节）、`SpecializationResult.swift` | 运行时预检，按二进制顺序拼 metadata 与 witness table，调 accessor |
| 离线执行 | `GenericSpecializer+StaticSpecialization.swift`、`StaticSpecializationResult.swift`、`GenericInstantiation.swift` | 实参变成类型节点，按离线证据检查需求，补齐被 same-type 钉死的参数，拼实例化类型名 |
| 遵循与类层级 | `ConformanceProvider.swift` | 候选从哪来：协议遵循、子类、父类链、遵循是否带条件 |
| 嫁接到模型 | `TypeDefinition+Specialization.swift` | `TypeDefinition.specialize(...)` 四个重载，`specializedChildren`，嵌套类型的派生特化 |

## 重要类型

- [`GenericSpecializer`](SwiftSpecialization/GenericSpecializer.md)：模块入口。`makeRequest(for:)` 对任何 reader 都能用；`specialize` 按 reader 分成进程内与离线两个版本，返回类型不同。
- [`ConformanceProvider`](SwiftSpecialization/ConformanceProvider.md)：候选与约束检查读的遵循事实。`IndexerConformanceProvider` 是基于 indexer 的实现，`CompositeConformanceProvider` 合并多个，`EmptyConformanceProvider` 什么都不知道。
- [`TypeDefinition` 的特化扩展](SwiftSpecialization/TypeDefinition+Specialization.md)：把 `SpecializationResult` / `StaticSpecializationResult` 变成一个 `isSpecialized` 的 `TypeDefinition`，挂进原定义的 `specializedChildren`。
- `SpecializationRequest` / `SpecializationSelection` / `SpecializationValidation`：请求、用户选择、校验结果三个值类型。`SpecializationValidation` 的 `Error` / `Warning` case 被 RuntimeViewer 穷尽 `switch`，新增 case 是破坏性改动。
- `GenericInstantiation`（`package`）：两条路径共用的实例化命名，保证同一个实例化在两边叫同一个名字（`Outer<Swift.Int>.Inner<Swift.String>`）。

## 关键契约

- **只有协议需求要 witness table**，按需求在 request 里的顺序传；`baseClass`、`layout`、`sameType` 只做校验，不占 key argument。见 [`GenericSpecializer`](SwiftSpecialization/GenericSpecializer.md#进程内执行)。
- **参数名由层号和序号推出（`A`、`B`、`A1`……），层号只从 `GenericParameterDepthLayout` 取**，不数父链，也不用 `TargetGenericContext.depth`。见 [`GenericSpecializer`](SwiftSpecialization/GenericSpecializer.md#请求怎么建)。
- **specializer 要 indexer 先 `prepare()` 完**，且标准库、Foundation 等要作为子 indexer 挂上，否则候选和 witness table 都找不到。见 [`ConformanceProvider`](SwiftSpecialization/ConformanceProvider.md#契约与陷阱)。
- **离线检查分错误与警告两档**：能证明违反的是错误，证明不了的只是警告，不阻止特化。见 [OfflineGenericSpecialization.md](../OfflineGenericSpecialization.md#离线执行与约束检查)。
- **`specialize(...)` 可以和读同一定义的 `specializedChildren` 并发**：读写都在一把锁下。见 [`TypeDefinition` 的特化扩展](SwiftSpecialization/TypeDefinition+Specialization.md#契约与陷阱)。

## 测试锚点

`Tests/SwiftSpecializationTests/` 的主力是 `GenericSpecializationTests`（进程内两步 API 的全部分支）、`OfflineSpecializationTests`（离线 request、结果与每一档约束检查）和 `OfflineSpecializationParityTests`（同一个 dylib 离线与进程内特化后打印逐字节相同）。按类型分的锚点列在各类型文档的「测试」一节。

## 相关文档

- [OfflineGenericSpecialization.md](../OfflineGenericSpecialization.md)：离线特化与层号修复的实现说明，提案 [0069](../../Evolutions/0069-offline-generic-specialization.md)。
- [SpecializedInterfaceBoundRenderingRestoration.md](../SpecializedInterfaceBoundRenderingRestoration.md)：特化后的定义怎么印出绑定头部与代换字段，私有类型的运行时名字。
- [2026-05-06-generic-specializer-bug-review.md](../Reviews/2026-05-06-generic-specializer-bug-review.md)：`GenericSpecializer` 的一次审查，含撤回的修复及原因。
- [GenericArgumentSubstitution.md](../GenericArgumentSubstitution.md)：嵌套字段里的泛型实参代换（布局一侧）。
- [SwiftIndexing.md](SwiftIndexing.md)、[SwiftDeclaration.md](SwiftDeclaration.md)：本模块读的 indexer 与模型。
