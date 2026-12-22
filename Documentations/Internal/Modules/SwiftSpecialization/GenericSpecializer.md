# `GenericSpecializer`

> 类型参考文档（type reference），属于 [SwiftSpecialization 模块](../SwiftSpecialization.md)，随代码维护。读者：维护者。
> 文件：`Sources/Declaration/SwiftSpecialization/GenericSpecializer.swift`、`GenericSpecializer+StaticSpecialization.swift`，以及它读写的 `SpecializationRequest.swift`、`SpecializationSelection.swift`、`SpecializationResult.swift`、`SpecializationValidation.swift`、`StaticSpecializationResult.swift`。

## 它是什么

`GenericSpecializer<MachO>` 是交互式泛型特化的入口：先告诉调用方一个泛型类型有哪些参数、每个参数有什么需求、哪些类型可选，再按调用方的选择造出实例化。标着 `@_spi(Support)`，用它要写 `@_spi(Support) import SwiftSpecialization`。

它对 reader 的要求分三层：

- `makeRequest(for:candidateOptions:)` 与 `validate(selection:for:)` 对任何 reader 都能用，只读描述符和 indexer。
- `MachO == MachOImage` 时有 `runtimePreflight(selection:for:)` 和返回 `SpecializationResult` 的 `specialize(_:with:metadataRequest:)`：调用 `swift_getGenericMetadata`、`swift_conformsToProtocol` 等运行时函数，类型所在镜像必须已加载进当前进程。
- `MachO == MachOFile` 时有 `staticPreflight(selection:for:)` 和返回 `StaticSpecializationResult` 的 `specialize(_:with:)`：不运行目标镜像的任何代码（提案 [0069](../../../Evolutions/0069-offline-generic-specialization.md)）。

## 用法与生命周期

```swift
let indexer = SwiftDeclarationIndexer(in: machOImage)
try indexer.addSubIndexer(SwiftDeclarationIndexer(in: libswiftCoreImage))
try await indexer.prepare()

let specializer = GenericSpecializer(indexer: indexer)

// Step 1: parameters, requirements and candidates.
let request = try specializer.makeRequest(for: typeDefinition.typeContextDescriptorWrapper)
let candidatesOfFirstParameter = request.parameters.first?.candidates ?? []

// Step 2: the caller's choice, then the instantiation.
let selection: SpecializationSelection = ["A": .metatype(Int.self)]
let validation = specializer.validate(selection: selection, for: request)
let result = try specializer.specialize(request, with: selection)
let specializedDefinition = try await typeDefinition.specialize(with: result, in: machOImage)
```

离线路径的写法相同，reader 换成 `MachOFile`、预检换成 `staticPreflight`，示例见 [OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md#一句话)。

**specializer 本身几乎无状态**：只持有 reader、`conformanceProvider`、可选的 indexer 和 `maxBindingDepth`（默认 16）。`init(indexer:)` 是推荐的构造方式，它用 indexer 造一个 `IndexerConformanceProvider`；`init(machO:conformanceProvider:indexer:)` 用于自带 provider 的场合，但没有 indexer 时 `.candidate` 解析不了、witness table 也找不到（`candidateResolutionFailed` / `witnessTableNotFound`）。indexer 必须先 `prepare()` 完，provider 不防准备过程中的并发读。

## 请求怎么建

`makeRequest` 读类型的 generic context，遇到 type pack 或 value 参数直接抛 `unsupportedGenericParameter`：这两类参数没有实现，悄悄跳过会让 accessor 的参数个数在 `specialize` 深处对不上（[审查记录](../../Reviews/2026-05-06-generic-specializer-bug-review.md) 的 P3）。

**参数名由层号和序号推出，层号只从 `GenericParameterDepthLayout` 取。** `buildParameters` 沿累计参数列表走，每个参数的 `(depth, index)` 来自 `GenericParameterDepthLayout.make(for:ownedBy:in:)`，名字由此得出（`A`、`B`、`A1`……），与 demangler 在需求和字段记录里用的坐标一致；需求按这个名字收集。层号只数声明了参数的上下文：`Outer<A>.Middle.Inner<B>` 里 `B` 是 `A1`，不是数父链得出的 `A2`。数错的后果是按名字收集需求时漏掉需求、候选不过滤、witness table 少算一个，最后在 key argument 个数检查处失败。来龙去脉见 [OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md#参数的层号depth只数声明了参数的上下文)。

需求的读法：

- 只收 LHS 直接是这个参数的需求；`A.Element: Hashable` 这类关联类型需求按 `(参数, 路径)` 聚合进 `associatedTypeRequirements`。
- 没有 key argument 的 `.protocol` 需求（ObjC 协议、`Copyable` 这类 marker 协议）跳过：它们不占 witness table 槽。
- `sameConformance`、`sameShape` 不暴露；`invertedProtocols`（`~Copyable` / `~Escapable`）不算需求，放进 `Parameter.invertibleProtocols`。读不懂的 kind 也不暴露。
- 需求列表来自 `mergedRequirements(from:)`：generic context 的需求本身已经是累计的（含父层），只额外拼上条件 invertible 协议那一段；再按父层展开一次会重复计算。
- 读文件时，别的镜像声明的协议落在一个 bind 符号上（`Hashable` 是 `$sSHMp`），`buildRequirement` 按符号名还原协议名；以前只认已解析的描述符，离线 request 会丢掉全部跨镜像协议需求。

**候选**由 `findCandidates` 从 `conformanceProvider` 取：满足全部协议需求的类型，再按 `baseClass` 需求缩到基类及其子类；provider 没有类层级信息（`subclasses(of:)` 返回空）时不缩。`sameType` 不用来过滤候选，交给校验。`CandidateOptions.excludeGenerics` 去掉本身是泛型的候选，否则它们带着 `isGeneric == true` 出现。

## 选择与校验

`SpecializationSelection` 是「参数名 → `Argument`」的字典，可以用字面量或 `Builder` 构造。`Argument` 五种：`.metatype(Any.Type)`、`.metadata(Metadata)`、`.candidate(Candidate)`、`.specialized(SpecializationResult)`、`.boundGeneric(baseCandidate:innerArguments:)`。泛型候选只能经 `.boundGeneric` 递归特化；直接当 `.candidate` 传会在 `specialize` 时抛 `candidateRequiresNestedSpecialization`，`validate` 故意不提前拦，下游依赖这个错误。

三层校验：

| 方法 | 适用 reader | 查什么 |
|---|---|---|
| `validate` | 任何 | 缺实参（错误）；多余的键（警告），其中写成关联类型路径（`A.Element`）的单独报 `associatedTypePathInSelection`；`.boundGeneric` 递归校验，诊断用点号路径命名（`A.B`），超过 `maxBindingDepth` 报错 |
| `runtimePreflight` | `MachOImage` | 协议遵循经 `swift_conformsToProtocol`；`AnyObject` 看 metadata kind；`sameType` / `baseClass` 两侧经 `swift_getTypeByMangledNameInContext` 解析后比较。协议不在 indexer 里时给 `protocolNotInIndexer` 警告。`.candidate` 实参不在这里解析：它自己的检查跳过，选择里只要有一个 `.candidate`，`sameType` / `baseClass` 这一趟就整个跳过 |
| `staticPreflight` | `MachOFile` | 能证明违反的报错误，证明不了的报警告，分档见 [OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md#离线执行与约束检查) |

`specialize` 自己会先跑静态校验和预检，有错误就抛 `specializationFailed`，所以单独调预检只是为了提前给用户看诊断。

## 进程内执行

`specialize` 先把每个 `.boundGeneric` 从叶子往上换成 `.specialized`（`preResolveBoundGenerics`）。不这样做，每一层的绑定会在预检和拼参数时各特化一次，嵌套 N 层就是 2^N 次。

然后 `buildKeyArgumentsBuffer` 按二进制顺序拼 accessor 的参数：先是每个参数的 metadata；再是每个参数的协议需求的 witness table，按 `Parameter.requirements` 的顺序；最后是关联类型需求的 witness table，按二进制里需求的顺序（`resolveAssociatedTypeWitnesses` 沿 `A.Iterator.Element` 这样的路径一步步向运行时要关联类型，再查叶子类型的遵循）。**只有协议需求有 witness table**，`baseClass`、`layout`、`sameType` 不占位置。拼完要和 generic context 头部的 `numKeyArguments` 相等，否则在调用 accessor 之前抛错：个数错了，运行时的失败难以归因。

witness table 来自 `swift_conformsToProtocol`，协议描述符从 indexer 的 `allAllProtocolDefinitions` 取。所以协议的定义镜像必须在 indexer 树里：`Hashable` 要挂 libswiftCore 的子 indexer。

结果 `SpecializationResult` 的 metadata 在运行时自己的堆里，不属于任何 Mach-O 镜像，所有读取都走 `.inProcess`；它不提供文件版本的重载：`valueWitnessTable()` 若走文件 reader 会 SIGBUS。

## 离线执行

`specialize(_:with:)`（`MachOFile`）按同样的静态校验和泛型候选检查开头，然后：

1. `resolveStaticArguments` 把每个实参变成一个类型节点：`.candidate` 取候选名，`.boundGeneric` 用绑定到候选所在镜像的内层 specializer 递归离线特化，`.metatype` / `.metadata` / `.specialized` 取本进程运行时给的名字（`RuntimeTypeNameDemangling.node(forMetatype:)`）。每层只解析一次。
2. `checkStaticRequirements` 对签名里根参数有实参的每条需求做离线检查。
3. `GenericInstantiation` 补齐被 same-type 约束钉死、不接受 key argument 的参数，按层分组成 `GenericArgumentBinding`，拼出与运行时同形的实例化类型名。

`StaticSpecializationResult` 带着这三样：`typeName`、`binding`、`resolvedArguments`，另外保存原来的 `selection`，嵌套类型的派生特化要用它。

## 契约与陷阱

- 层号只从 `GenericParameterDepthLayout` 取。不要从父链、列表位置或 `TargetGenericContext.depth` 推，那个字段保留「泛型祖先个数」的原义。
- 只有带 key argument 的协议需求进 witness table，顺序是二进制顺序；改 `collectRequirements` 或关联类型解析时，`numKeyArguments` 检查是最后一道闸。
- 进程内的三个方法要求类型所在镜像已加载；`MachOImage` 之外的 reader 只能建请求、做静态校验和离线特化。
- `SpecializationValidation` 的 `Error` / `Warning` 不要随意加 case：RuntimeViewer 对它们穷尽 `switch`。离线路径的诊断沿用既有 case。
- `maxBindingDepth` 是 `.boundGeneric` 递归的软上限，内层 specializer 继承它。

## 测试

| 套件（`Tests/SwiftSpecializationTests/`） | 钉住什么 |
|---|---|
| `GenericSpecializationTests` | 进程内两步 API 的全部分支：请求、特化、嵌套泛型、校验、预检（含 `baseClass` / `sameType`）、错误路径、`.boundGeneric`；`associatedWitnessOrderingPreservesBinaryOrder` 与 `specializeMatchesManualBinaryOrder` 钉住 witness table 顺序，`specializeRejectsMismatchedKeyArgumentCount` 钉住个数检查 |
| `CanonicalParameterDepthTests` | 不声明参数的中间层不开新层；约束 extension 跨层时参数仍按层命名；进程内能特化这样的类型 |
| `OfflineSpecializationTests` | 离线 request 保留跨镜像协议需求、按层绑定、各种实参，以及约束检查每一档的正反例 |
| `OfflineConditionalConformanceTests` | 带条件的遵循记录不当作证明 |
| `OfflineObjectiveCBaseClassTests` | ObjC 中间父类下面的 Swift 类不算违反基类需求，并能离线特化 |
| `TiedParameterInstantiationTests` | `First == Second` 这样两边都是参数的约束：右边的参数取左边的实参，离线特化与进程内命名都是 |
| `InstantiatedTypeNameTests` | 离线实例化名与运行时名字按结构相同（嵌套、固定参数、跨模块 extension、约束 extension） |

## 相关文档

- [SwiftSpecialization.md](../SwiftSpecialization.md)：所属模块的总结。
- [ConformanceProvider.md](ConformanceProvider.md)：候选与约束检查读的遵循事实。
- [TypeDefinition+Specialization.md](TypeDefinition+Specialization.md)：结果怎么进入声明模型。
- [OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md)、[2026-05-06-generic-specializer-bug-review.md](../../Reviews/2026-05-06-generic-specializer-bug-review.md)。
