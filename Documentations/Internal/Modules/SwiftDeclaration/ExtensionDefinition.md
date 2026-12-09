# `ExtensionDefinition`

> 类型参考文档（type reference），属于 [SwiftDeclaration 模块](../SwiftDeclaration.md)，随代码维护。读者：维护者。
> 文件：本体 `Sources/Declaration/SwiftDeclaration/Model/Definitions/ExtensionDefinition.swift`；索引代码 `Indexing/ExtensionDefinition/` 下的 `+Indexing`、`+ObjCMembers`、`+ThunkAttributes`。

## 它是什么

`ExtensionDefinition` 是镜像里的一个 extension 块：一个 conformance、一个成员 extension、或只有 typealias 的块。它挂在 `SwiftDeclarationIndexer` 的四个 extension 桶里（`typeExtensionDefinitions`、`protocolExtensionDefinitions`、`typeAliasExtensionDefinitions`、`conformanceExtensionDefinitions`），按 `extensionName` 分组。extension 在二进制里没有描述符，它们怎么被发现、同一源码容器怎么合并，是 indexer 的事，见 [`SwiftDeclarationIndexer`](../SwiftIndexing/SwiftDeclarationIndexer.md#extensionindexextensions) 与 [ExtensionContainerUnification.md](../../ExtensionContainerUnification.md)。

身份字段在构造时定死：`extensionName`、`genericSignature`、`conformingProtocolName`（只有 conformance extension 非空，是 Mach-O-free 的名字，diff 层靠它把变化归到某一条遵循上）与 `protocolConformanceDescriptor`。

## 持有描述符引用

`protocolConformanceDescriptor` 存的是 conformance 描述符的**引用**，member extension 与 typealias-only 块是 `nil`；完整的 `ProtocolConformance`（resilient witnesses 与其余 trailing objects）按需经 `materializedProtocolConformance(in:)` 重建，纪律与 [`TypeDefinition`](TypeDefinition.md#持有描述符引用不持有解析好的-wrapper) 相同：一次操作至多一次，不缓存。唯一的例外是 `missingSymbolWitnesses`：`index(in:)` 解析不到实现符号的 resilient witness 被复制下来，有这种 witness 的 extension 会一直持有这一小部分。它是留给 SPI 消费者检查剥过符号的遵循的，包内目前没人读；`index(in:)` 往里追加前不清空，有人开始读它时要先在 `index(in:)` 开头清空。

索引期用的 section wrapper 数组（`types`、`protocols`、`protocolConformances`、`associatedTypes` 以及按解析值做 key 的 conformance 映射）是**索引期临时物**，`prepare()` 结束就释放，没有公开投影。索引后还留着的 conformance 事实是名字级的映射（`conformingProtocolNamesByTypeName` / `conformingTypesByProtocolName` 及其合并变体），后续消费者要的就是这些。

## 成员装在按需分配的盒子里

八个成员数组（`allocators`、`constructors`、`variables`、`functions`、`subscripts`、三个 `static…`）、`missingSymbolWitnesses`、`orderedMembers`、`generatingMacro` 与 `objcImplementation` 装在一个私有 `final class MemberStorage` 里，第一次写入非空值时才分配；对外仍是同名的 `public package(set)` 计算属性，没有盒子时读成空值（RuntimeViewer 提案 `draft-index-memory-slimming`「索引瘦身」）。`types`、`protocols` 在构建时就写，留在定义本身。

判据是「写入过成员」，不是「`index(in:)` 过」：`SwiftDeclarationIndexer` 在 `prepare()` 阶段就会往一部分扩展里写成员（不只 conformance 扩展的 `index(in:)`），这些扩展没被打印也有盒子。实测全部索引的 SwiftUI 上约 32% 的扩展没有盒子；省下的主要来自没被打印过的依赖镜像。

写入空值不分配盒子；修改（`append` 之类）经 `_modify` 加 key path 下标落到盒子自己的数组上，不复制整个数组。`_modify` 带下划线，是因为正式的 coroutine accessor 在 Swift 6.4 里还是实验特性。`DefinitionMemberStorageTests` 钉住「没写过就没有盒子、读写如前」（测试经 `package` 的 `hasAllocatedMemberStorageForTesting` 查有没有盒子），`DeclarationModelInstanceSizeTests` 的上限随之收紧到 `TypeDefinition` 336、`ExtensionDefinition` 176 字节。**新加的成员数组放进盒子**，除非它在构建时就总会写入。

## `index(in:)`

conformance extension 的 `index(in:)` 把每个 resilient witness 对到实现符号上、建出成员，最后按偏移排 `orderedMembers`。没有描述符的块、或 conformance 没有 resilient witness 的块，直接算作完成的一趟（返回即标记已索引），这样打印器的几次探测不会每次都重新 materialize；materialize 抛错则保持未索引，下次重试。

在一个地址的众多符号里找「属于这条遵循的那个」，走 `SwiftSymbolIndexStore.symbols(for:ownedBy:ownerKind:printedWith:in:)`（见 [`SwiftSymbolIndexStore`](../SwiftSymbols/SwiftSymbolIndexStore.md#同一地址上的符号按归属分组)）：identical code folding 会把上千个名字放在一个地址上，逐个比较是平方级的。已认领的实现按 `StructuralNodeReferenceKey` 记，两条 witness 不会认领同一个符号。经协议要求的默认实现解析出来的成员标 `isProtocolExtensionDefault`。

成员 extension 的成员由 indexer 从符号建好后交给它；其中只剩 `@objc` thunk 或 initializing entry point 的成员，由 `StandInMemberSymbolBuilder.supplementingExtensionMembers` 造替身补上，规则见 [`TypeDefinition`](TypeDefinition.md#成员从符号建替身补上缺席的那些)。`+ThunkAttributes` 给它们打 `@objc` / `@nonobjc` / `distributed`；`+ObjCMembers` 把类的 ObjC 方法表 join 到成员上（`applyObjCMembers(_:)`，由 indexer 对 `__C` 类的 extension 与本镜像 Swift 类的 extension 调用），事实与三档证据见 [`TypeDefinition`](TypeDefinition.md#objc-方法表给出的成员事实)。

## 由索引器写上的标记

- **`generatingMacro`**：宏展开出来的 extension。`@Observable` 写出 `extension Model: Observation.Observable {}`，于是 `.observable` 类对这个协议的 conformance extension 带 `.observable`（提案 [0093-observable-macro-folding](../../../Evolutions/0093-observable-macro-folding.md)）。indexer 在所有 `TypeDefinition`（连同它们的 `attachedMacros`）都造好之后建 conformance extension 时写上。折叠形态的 interface 在原位印宏属性；把 extension 当独立对象展示的宿主，在 interface 折叠宏展开时要藏起带宏的那个。
- **`isAttachedToProtocolDefinition`**：容器统一那一趟把协议的符号扫描 extension 挂到 `ProtocolDefinition.defaultImplementationExtensions` 后置位（提案 [0007](../../../Evolutions/0007-extension-container-dedup-and-default-impl-attribution.md)）。顶层 interface 因此把它印在协议声明后面、在 extension 块里跳过。它**仍留在 indexer 的桶里**：ABI diff 从桶里给容器拍快照，从桶里拿掉会让容器悄悄从快照里消失。
- **`isRetroactive`**、**`resolvedAssociatedTypeWitnesses`**：后者是 indexer 在建 conformance extension 时就把 associated type witness 打印成文本冻进模型，下游没有 Mach-O 也能读。

## `@objc @implementation` 类挂在 extension 上

SE-0436 的类在 `__swift5_*` 里没有身影，模型里它就是那个 `__C.X` 的 `ExtensionDefinition`：`objcImplementation` 装 `SwiftObjCInterop.ObjCImplementationClassFacts`（证据档位、ivar 与 `Wvd` 的 join、方法表），`VariableDefinition.objcImplementationStorage` 标出由访问器符号建出来却是存储属性的成员（`lazy var` 的存储只能凭 ObjC ivar 名 join）。ivar 表里有、却没有任何成员对上的存储，经 `unrepresentedObjCImplementationInstanceVariables` 交给打印器。这个事实**不进** ABI 快照的容器 key。详见 [ObjCImplementationClassRecognition.md](../../ObjCImplementationClassRecognition.md)。

## 什么不会成为 extension

- **同一模块里 extension 的成员在 mangling 里就是类型自己的成员**（extension 没有约束时不带 extension 上下文），所以它们已经在 `TypeDefinition` 里，`typeExtensionDefinitions` 里没有对应的 extension。按 Swift 导入的样子给 ObjC 类配 Swift 成员（见模块总结的 [ObjC 声明按 Swift 导入的样子](../SwiftDeclaration.md#其余定义)）时最容易踩到。
- **本镜像给别的模块的类加的 extension 采纳的 ObjC 协议没有遵循记录**：这种 category 遵循是 indexer 的 `objcCategoryConformances`（`ObjCCategoryConformance`），不是一个 conformance extension；与 `TypeDefinition.objcProtocolNames` 一样去掉了某个 Swift 遵循隐含的 ObjC 协议，不进 ABI 快照。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `ObjCImplementationClassRecognitionTests`（SwiftInterfaceTests） | `@objc @implementation` 类的识别与存储属性 join |
| `ObjCWrittenCategoryConformanceTests`（SwiftIndexingTests） | 纯 ObjC 镜像的 category 不产生 conformance extension |
| `ResolvedAssociatedTypeWitnessTests`（SwiftIndexingTests） | 冻进模型的 associated type witness 文本 |
| `ThunkOnlyObjCMemberTests`、`ObjCMemberRecoveryTests`（SwiftInterfaceTests） | extension 成员的替身与 ObjC 方法表事实 |
| `DefinitionMemberStorageTests`、`DeclarationModelInstanceSizeTests`（SwiftIndexingTests） | 成员盒子按需分配、读写如前；实例尺寸上限 |

## 相关文档

- [SwiftDeclaration.md](../SwiftDeclaration.md)：所属模块的总结。
- [ExtensionContainerUnification.md](../../ExtensionContainerUnification.md)、[PerConformanceAttribution.md](../../PerConformanceAttribution.md)：extension 容器归并与逐 conformance 的归属。
- [ObjCImplementationClassRecognition.md](../../ObjCImplementationClassRecognition.md)、[SwiftDeclaredObjCProtocols.md](../../SwiftDeclaredObjCProtocols.md)。
