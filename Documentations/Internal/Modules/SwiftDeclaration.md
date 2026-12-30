# SwiftDeclaration 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`SwiftDeclaration/`](SwiftDeclaration/) 目录下。

## 模块定位

SwiftDeclaration 是**共享声明模型**：`SwiftIndexing` 往里填，`SwiftPrinting` / `SwiftDiffing` / `SwiftSpecialization` / `SwiftAttributeInference` 从里读。索引与打印是平级的，谁也不依赖谁，能这样是因为中间隔着这份模型。它同时是**降级上报的类型入口**（`SwiftIndexEvents`），虽然事件的分发和落点是宿主的事。

模型的设计张力只有一句：**它要既够用来打印一份完整接口，又不能钉住 Mach-O**。所以定义持有描述符引用而不是解析好的 wrapper，存进来的符号先 detach，成员要等定义第一次被打印时才由它自己的 `index(in:)` 补上。

## 从哪读起

1. 读 [`TypeDefinition`](SwiftDeclaration/TypeDefinition.md) 的「`index(in:)` 的十一个扩展」：`index(in:)` → `DefinitionIndexing.index` → `runIndexingPass(in:)` 的调用顺序就是一个定义被填满的全过程。
2. 改成员怎么从符号建，去 `Indexing/Building/MemberDefinitionBuilder.swift` 与 `TypeDefinition+MemberIndexing.swift`；加一种从二进制交叉推出的源码事实，在 `Indexing/TypeDefinition/` 新开一个 `TypeDefinition+…` 文件，再按依赖插进主干。
3. 写测试照 `Tests/SwiftIndexingTests/SwiftFixtureIndexingTests.swift`：对 SwiftFixture 建 indexer、按名字取定义、手动调 `index(in:)`，再读模型。

## 子系统一览

模块分成两棵树，判据是可见性（提案 [0114-swift-declaration-model-indexing-layout](../../Evolutions/0114-swift-declaration-model-indexing-layout.md)）：`Model/` 是下游读的公开模型，索引结束后还留着；`Indexing/` 是把模型填满的代码，里面每个声明都是 `package` 或 `internal`，只在 `index(in:)` 与 `SwiftDeclarationIndexer.prepare()` 期间有人调用。新文件按这条判据归位；将来要把索引代码整体挪到 `SwiftIndexing`，边界已经画好了。

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 声明本体 | `Model/Definitions/` | `Definition` / `MutableDefinition` 协议与七个定义；只有存储属性、`init` 与 materialize 方法 |
| 成员 | `Model/Members/` | 成员定义（`FunctionDefinition`、`VariableDefinition`、`SubscriptDefinition`、`FieldDefinition`、`WrappedPropertyDefinition`、`ObjCProtocolRequirementDefinition`、`ObjCImportedMemberDefinition`）、`ObservableMacroExpansion`、成员构件（`Accessor`、`OrderedMember`、`MemberCategory`、`StrippedSymbolicRequirement`）、`ResolvedObjCMemberFacts` |
| 名字 | `Model/Names/` | `DefinitionName` 协议与 `TypeName`、`ProtocolName`、`ExtensionName`，局部类型的显示名 |
| 种类枚举 | `Model/Kinds/` | `TypeKind`、`ExtensionKind`、`FunctionKind`、`AccessorKind` |
| 挂在声明上的独立概念 | `Model/` 根下 | `ExportStatus`、`SwiftAttribute`、`SwiftAttachedMacro`、`ResolvedAssociatedTypeWitness`、`ObjCCategoryConformance` |
| 各声明的索引 | `Indexing/` | `DefinitionIndexing`、`TypeDefinition/` 下的十一个扩展、`ExtensionDefinition/` 下的三个、`ProtocolDefinition+Indexing`、`ObjCProtocolDefinition+Indexing`、`ObjCImportedDefinitions+Indexing` |
| 构建期构件 | `Indexing/Building/` | 各索引扩展调用的 `…Builder` / `…Matcher` / `…Recovery`（命名规则见提案 [0115-swift-declaration-type-naming](../../Evolutions/0115-swift-declaration-type-naming.md)） |
| 对上游类型的扩展 | `Extensions/` | 按被扩展的类型分文件：`ProtocolConformance+Names`、`TypeContext+Names`、`FieldRecord+DemangledType`、`Node+TypeKind`、`Node+UnboundNominal`、`DemanglingNode+MemberSubtree`…… |
| 事件 | `Events/SwiftIndexEvents.swift` | 降级上报的载荷、handler 与 dispatcher |

## 重要类型

- [`TypeDefinition`](SwiftDeclaration/TypeDefinition.md)：nominal type 的定义，也是新人最常改的类型。描述符引用与 materialization 纪律、成员装在按需分配的盒子里（`ExtensionDefinition` 同样）、构造时定死的事实、每个定义只索引一次（`DefinitionIndexing`，七个定义共用）、十一个索引扩展的顺序约束、替身成员、ObjC 方法表事实、property wrapper、`@Observable`、init accessor。
- [`ExtensionDefinition`](SwiftDeclaration/ExtensionDefinition.md)：extension 块。conformance 的描述符引用与 witness 认领、索引器写上的标记、`@objc @implementation` 类挂在这里、哪些东西不会成为 extension。
- [`ExportStatus`](SwiftDeclaration/ExportStatus.md)：声明在不在 export trie 里。六个值、四种「没有结论」的作用域、三条判定腿、只能按 `isDefinitelyNotExported` 过滤。
- [`SwiftIndexEvents`](SwiftDeclaration/SwiftIndexEvents.md)：降级上报。库代码不写进程流、穷举的 failure 判定、进程级串行投递、handler 不许阻塞。

### 名字按结构比较

`TypeName`、`ProtocolName`、`ExtensionName` 把 `Hashable` 定制成结构语义（`structurallyEquals` + `structuralHash`）：`NodeReference` 自带的 `Hashable` 是 store 身份的，会把放进不同 store 的相等 key 劈成两个。

`kind` **不参与相等判定**：节点本身已经标识了类型，而 `kind` 是各生产者各自推导的（描述符的 kind，或在 demangle 树上走一遍），两者对 C 导入类型必然打架——C tag 枚举在描述符看来是 enum，在所有 mangling 里都是 structure；被提升的 C typedef 是 typeAlias。这个分歧曾经把一个 conformance 和它的 `__swift5_assocty` 记录、witness 符号劈开（提案 [0023](../../Evolutions/0023-type-import-info-identity.md)）。

这几个类型**故意不是 `Codable`**：上游取消了 `Node: Codable`（一个 mangled symbol 本身就是这棵树的序列化形式，更小、跨工具链稳定、还保留共享结构），而且没有任何东西需要持久化它们。真需要时持久化 `mangleAsString(node)`，读回来用 `demangleAsNode(_:)`，不要重新引入节点编码。

`name` 用 `.interfaceTypeBuilderOnly` 打印，会剥掉 private discriminator，只能当显示与粗分组用；`currentName` 是 `name` 的最后一段，局部类型的会是所在函数签名的尾巴，不要拿它查定义。局部类型给人看的名字是 `localTypeDisplayName`。

### 其余定义

- **`ProtocolDefinition`**：除成员外，`suppressedInvertibleProtocolsByAssociatedTypeName` 记 `associatedtype Element: ~Copyable`（SE-0503）。二进制本身不记录这个声明，这里只装 SwiftInspection 的 `SuppressedAssociatedTypeInference` 从本镜像里该协议的 extension 签名证明出来的部分，而且只有主关联类型留得下证据；没有条目不代表关联类型是 Copyable。它**不进** ABI 快照：证据有无随版本里写没写 extension 变化（提案 [0070](../../Evolutions/0070-borrow-accessors-and-suppressed-associated-types.md)）。
- **`ObjCProtocolDefinition`**：Swift 声明的 `@objc` 协议没有 protocol descriptor，所以不是 `ProtocolDefinition`（把它的 `protocolDescriptor` 改成可选会破坏下游）。名字是 `Type > Protocol`，与 Swift 协议同形，本镜像对它的 extension 因此落进它的 `defaultImplementationExtensions`；`index(in:)` 只读成员表、不索引实现者的 `TypeDefinition`，读出继承的协议与要求（`ObjCProtocolRequirementDefinition`：selector、setter selector、实例还是类、required 还是 optional、类型编码、声明的 node、签名来源）。签名来源是 `.selector`（按 importer 规则推出名字，打印时钉住 selector）或 `.conformer(className:)`（实现它的类的成员，声明的上下文已换成协议）。不进 ABI 快照。详见 [SwiftDeclaredObjCProtocols.md](../SwiftDeclaredObjCProtocols.md)。
- **ObjC 声明按 Swift 导入的样子**：镜像里的 ObjC 类、category 与协议建成 `ObjCImportedClassDefinition`、`ObjCImportedCategoryDefinition`、`ObjCImportedProtocolDefinition`（提案 [0090-objc-imported-declarations](../../Evolutions/0090-objc-imported-declarations.md)）。一个镜像的 ObjC 类动辄上千，它们不随 `prepare()` 建，而由 `SwiftDeclarationIndexer.objcImportedClassDefinition(named:)` 等方法按名字现建，第一次打印时索引自己：从 SwiftObjCInterop 的记录建出成员（`ObjCImportedMemberDefinition`）、父类与协议的名字。名字保持 `__C` 下的 ObjC 名，与 mangling 一致，Swift 里改了名的交给打印时的类型名提供者。类与 category 定义带着实现它们的 Swift 定义：桥接出去的 Swift 类带 `swiftClassDefinition`，`swiftExtensions` 是本镜像里这个类的 Swift extension。成员与 Swift 成员的配对在打印器里做（SwiftPrinting 的 `ObjCImplementingSwiftMembers`），模型不记：先认索引期按符号记下的 `objcMember`，再认按名字记下的 override，剩下的在打印时按名字配——系统框架剥掉 thunk 符号、`-O` 把函数体内联进 thunk，前两档配不上多少（提案 [0096](../../Evolutions/0096-swift-first-imported-declarations.md)）。属性成员带着 ObjC 属性表里的名字（`objcPropertyName`），宿主按它给头文件的 `@property` 标注。建这两样时的两个坑见 [`ExtensionDefinition`](SwiftDeclaration/ExtensionDefinition.md#什么不会成为-extension) 与 [`TypeDefinition`](SwiftDeclaration/TypeDefinition.md#陷阱)。

## 关键契约

- **持有描述符引用，一次操作至多 materialize 一次，不缓存回定义**（[`TypeDefinition`](SwiftDeclaration/TypeDefinition.md#持有描述符引用不持有解析好的-wrapper)）。
- **旧访问器读成新的**：`materializeForSet`（Swift 4.2 及更早）在 `accessorKind` 里当作 `modify`；读成 `.none` 会让可写属性变成存储属性。`.dispatchThunk` 与 `.methodDescriptor` 一样只是外壳，取声明时剥掉：4.2 用派发函数的符号指名别的镜像的协议要求。
- **字段的类型可能没有记录**：`FieldFlags.hasUnrecordedType` 表示存储属性有类型、或 case 有负载，而文件没说是什么，这时 `typeNode` 是空的，打印与比较都要先看这一位（[LegacySwiftMetadata](LegacySwiftMetadata.md#印出来是什么样)）。
- **索引体同步、不索引别的定义；打印不写定义**，这是并发打印成立的前提（[`TypeDefinition`](SwiftDeclaration/TypeDefinition.md#每个定义只索引一次可以被并发打印)）。
- **`index(in:)` 主干的步骤顺序有依赖，不能随手调**（[`TypeDefinition`](SwiftDeclaration/TypeDefinition.md#indexin-的十一个扩展)）。
- **名字按结构比较，`kind` 不参与相等**（上文「名字按结构比较」）。
- **过滤与标注只看 `isDefinitelyNotExported`**；`imageHasNoExportInformation` 是镜像级的（[`ExportStatus`](SwiftDeclaration/ExportStatus.md#六个值)）。
- **库代码不写进程流，新增 failure case 要登记进 `unhandledFailureDescription`**（[`SwiftIndexEvents`](SwiftDeclaration/SwiftIndexEvents.md#库代码不写进程流)）。
- **交叉推出的源码事实不进 ABI 快照**：ObjC 方法表事实、`@implementation`（不进容器 key）、ObjC 协议与遵循、init accessor 初始化的字段、被抑制的 associated type 都是；wrapped property 与 `@Observable` 只改 interface 的渲染，快照读的字段与成员原样保留。

## 测试锚点

逐定义索引的套件大多在 `Tests/SwiftIndexingTests/`（`SwiftFixtureIndexingTests` 是样板），跨模块的端到端断言在 `Tests/SwiftInterfaceTests/`；每篇类型文档末尾列了与它直接相关的套件。`DeclarationModelInstanceSizeTests` 盯实例尺寸，`SymbolTableRetentionTests` 盯 detach，`LocalTypeDisplayNameTests` 盯局部类型的显示名。

## 相关文档

- [SwiftIndexing.md](SwiftIndexing.md)、[SwiftSymbols.md](SwiftSymbols.md)、[SwiftPrinting.md](SwiftPrinting.md)：往模型里填的、模型读的符号、从模型里读的。
- [DeclarationModelMemoryFootprint.md](../DeclarationModelMemoryFootprint.md)——模型内存占用与瘦身。
- [EventBasedDegradationReporting.md](../EventBasedDegradationReporting.md)——事件层设计。
- [SharedNodeStoreMigration.md](../SharedNodeStoreMigration.md)——声明值持有 `NodeReference` 之后的规则。
- [ExtensionContainerUnification.md](../ExtensionContainerUnification.md)、[PerConformanceAttribution.md](../PerConformanceAttribution.md)——extension 容器归并与逐 conformance 的归属。
- [ExportedOnlyInterfaceFiltering.md](../ExportedOnlyInterfaceFiltering.md)、[InterfaceHeaderAndExportStatusAnnotations.md](../InterfaceHeaderAndExportStatusAnnotations.md)——导出状态的两种消费方式。
- [DescriptorOnlyVTableMembers.md](../DescriptorOnlyVTableMembers.md)、[ThunkOnlyObjCMembers.md](../ThunkOnlyObjCMembers.md)——两类替身成员。
- [SwiftDeclaredObjCProtocols.md](../SwiftDeclaredObjCProtocols.md)、[ObjCImplementationClassRecognition.md](../ObjCImplementationClassRecognition.md)、[ObjCMemberRecovery.md](../ObjCMemberRecovery.md)。
- 演进提案：[0002](../../Evolutions/0002-declaration-model-descriptor-slimming.md) 描述符化瘦身 · [0005](../../Evolutions/0005-event-based-degradation-reporting.md) 事件化上报 · [0023](../../Evolutions/0023-type-import-info-identity.md) C 导入类型的身份 · [0024](../../Evolutions/0024-exported-declaration-flag.md) 导出标志 · [0066](../../Evolutions/0066-concurrent-definition-printing.md) 并发打印。
