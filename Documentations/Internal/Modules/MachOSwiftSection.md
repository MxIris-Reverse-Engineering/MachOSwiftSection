# MachOSwiftSection 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`MachOSwiftSection/`](MachOSwiftSection/) 目录下。

## 模块定位

MachOSwiftSection 是 ABI 模型：把 `__swift5_*` section 里的记录、它们指向的 descriptor、运行时才有的 metadata，照 Swift 运行时 C++ 头文件（`swift/ABI/Metadata.h`、`MetadataValues.h`）一一建成 Swift 类型，并提供读它们的方法。它只回答「这几个字节是什么、指向哪里」，不回答「这是谁的符号、叫什么名字」。

它是**自包含**的：`Package.swift` 里只依赖 `MachOKit`、`MachOBase`（MachOKitExtensions 的伞模块：reading / resolving / pointers）、`SwiftSectionUtilities`、`MachOSwiftSectionC` 和 `SwiftSectionMacros`，看不到符号索引与 demangler。descriptor 给出实现的**偏移**（`implementationOffset`），给偏移配符号名是上一层 `SwiftInspection` 的事。边界的来历见 [SelfContainedABILayer.md](../SelfContainedABILayer.md)。`Exported.swift` 再导出 `MachOBase`，下游 `import MachOSwiftSection` 就能拿到指针和 reader 类型；`SwiftSectionUtilities` 不再导出，全部是 `package`，只给本包用（见 [SwiftSectionUtilities.md](SwiftSectionUtilities.md)）。

下游是整个 Swift 一侧：`SwiftInspection`、`SwiftObjCInterop`、`SwiftLayout`、`SwiftThunkAnalysis`、`SwiftIndexing`、`SwiftDump`、`CrossReferenceAnalysis` 等都从 `machO.swift` 或某个 descriptor 出发读数据。

## 从哪读起

1. 读 [`SwiftSectionRepresentable`](MachOSwiftSection/SwiftSectionRepresentable.md)：`machO.swift` 背后的入口，每个 section 怎么切成记录、偏移是哪种口径。
2. 读 [`ContextDescriptorWrapper`](MachOSwiftSection/ContextDescriptorWrapper.md)：descriptor 的 wrapper 家族与 trailing objects 的读法，本模块大半文件都是这个形状。要碰运行时 metadata 再读 [`MetadataWrapper`](MachOSwiftSection/MetadataWrapper.md)，碰泛型参数与需求读 [`TargetGenericContext`](MachOSwiftSection/TargetGenericContext.md)。
3. 加一个公开成员：在 `Models/` 里加，再到 `Sources/TestSupport/SwiftSectionFixtureSupport/ABIRecordWalk/Describers/` 对应的 `describe…(_:)` 里读它，重录快照（步骤见下文「关键契约」最后一条）。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 入口 | `MachOFile+Swift.swift`、`MachOImage+Swift.swift`、`Protocols/`、`Extensions/MachORepresentable+.swift` | `machO.swift` 找 section、算起点、把 section 切成记录 |
| 上下文描述符 | `Models/ContextDescriptor/`、`Module/`、`Extension/`、`Anonymous/`、`OpaqueType/`、`Type/` | 六种 context descriptor、按 kind 分派的 wrapper 枚举、读 trailing objects 的高层类型 |
| 类的附加表 | `Type/Class/`（`Method/`、`Resilient/`、`Metadata/`） | vtable、override table、resilient superclass、类 metadata 的几种布局 |
| 协议与遵循 | `Protocol/`、`ProtocolConformance/`、`AssociatedType/` | 协议 descriptor 与需求、遵循 descriptor 与它的 trailing objects、associated type 记录 |
| 泛型 | `Generic/`、`Generic/Pattern/` | generic context（参数、需求、pack、value）与实例化 pattern |
| 字段与反射 | `FieldDescriptor/`、`FieldRecord/`、`BuiltinType/`、`Capture/`、`Type/Enum/MultiPayloadEnumDescriptor.swift` | `__swift5_fieldmd` 等反射 section 的变长记录 |
| 名字 | `Mangling/` | `MangledName`（带 symbolic reference 的 mangled name 的原始形态）、`CImportedModuleNames` |
| 运行时 metadata | `Metadata/`、`Type/*/Metadata/`、`TupleType/`、`Function/`、`ExistentialType/`、`ForeignType/`、`Heap/`、`DispatchClass/`、`ValueWitnessTable/` | 各种 metadata 的布局、header、value witness table，按 kind 分派的 `MetadataWrapper` |
| 运行时调用 | `Runtime/RuntimeFunctions.swift`、`Metadata/MetadataAccessorFunction.swift` | 经 `MachOSwiftSectionC` 调运行时函数与 metadata accessor，只在进程内可用 |
| 其余记录 | `KeyPath/`、`FunctionPointer/`、`AccessibleFunction/`、`Misc/` | property descriptor、async / coroutine 函数指针记录、`__swift5_acfuncs` |
| 指针与工具 | `Pointer/`、`Utils/` | 相对指针的类型别名、`ContextDescriptorParentChain`、`MachOSwiftSectionError`、`MachOSwiftSectionName`、宏声明 |

## 重要类型

- [`SwiftSectionRepresentable`](MachOSwiftSection/SwiftSectionRepresentable.md)：`MachOFile.Swift` 与 `MachOImage.Swift` 共同遵循的协议，即 `machO.swift`。一个镜像所有 Swift 记录的起点。
- [`ContextDescriptorWrapper`](MachOSwiftSection/ContextDescriptorWrapper.md)：六种 context descriptor 的枚举，连同 `ContextDescriptorProtocol` 协议链、`TypeContextDescriptorWrapper`，以及 `Struct` / `Class` / `Enum` / `Protocol` 这些读完 trailing objects 的高层类型。
- [`MetadataWrapper`](MachOSwiftSection/MetadataWrapper.md)：按 metadata kind 分派的枚举（21 个 case），连同 `MetadataProtocol`、`FullMetadata`、`MetadataAccessorFunction` 与 `RuntimeFunctions`。
- [`TargetGenericContext`](MachOSwiftSection/TargetGenericContext.md)：泛型 context 的读取结果（别名 `GenericContext` / `TypeGenericContext`）。参数与需求是累计的，`depth` 不是参数的层号。
- `ProtocolConformance`：`__swift5_proto` 的一条遵循，`init(descriptor:in:)` 读出协议、遵循类型、retroactive context、条件需求、resilient witness、generic witness table 与 global actor，读法与 [`ContextDescriptorWrapper`](MachOSwiftSection/ContextDescriptorWrapper.md#trailing-objects-的读法) 里的 trailing objects 相同。`typeReference` 在 kind 认不得时是 `nil`，`resolvedTypeReference(in:)` 抛 `unknownTypeReferenceKind`。
- `MangledName`：一段带 symbolic reference 的 mangled name，保留每个引用的位置，给上层的 `SymbolicDemangler` 解。
- `MachOSwiftSectionError`：本模块自己的错误，包括 `parentChainTooLong`、`unknownGenericRequirement` 等读坏数据时的报法。

## 关键契约

- **ABI 层不碰符号与名字**：不 import `SwiftSymbols`、`MachOSymbols`、`Demangling`，回归就是编译错误。需要名字的成员只给偏移（`implementationOffset`、`implementationAddress(in:)`）。
- **偏移的口径因 reader 而异**：独立文件是文件偏移，dyld cache 里的镜像是 `unslidVirtualAddress - sharedRegionStart`，进程内镜像是到 mach header 的距离。见 [`SwiftSectionRepresentable`](MachOSwiftSection/SwiftSectionRepresentable.md#偏移的口径)。
- **wrapper 用 `@ResolvableLocatableLayoutWrapper`，只写 `Layout`**，文件必须 `import MachOKit`；不要写只转发 `layout` 字段的属性。见 [SwiftSectionMacros.md](SwiftSectionMacros.md)。
- **`resolvedDirectOffset(from:)` 只接受具体 `Layout` 上存储属性的 key path**，给的是直接读法；relative-indirectable 字段要先排除 `isIndirect`。见 [`ContextDescriptorWrapper`](MachOSwiftSection/ContextDescriptorWrapper.md#契约与陷阱)。
- **泛型读取的结果落进 Optional 会多读一个 tag byte**：先读进标注了非可选类型的局部变量再包。见 [`MetadataWrapper`](MachOSwiftSection/MetadataWrapper.md#契约与陷阱)。
- **读取接口只写一份，签名是 `in context: some ReadingContext`**：调用方传 `machO.context` 或 `InProcessContext.shared`，不要加回 `in machO:` 或无参的指针形态（提案 [0057](../../Evolutions/0057-reading-context-migration.md)）。bind / rebase 判断走 `context.bindRebaseResolver`。
- **flag word 的访问器写 `@BitField`**，会随编译器增长的 kind 声明成 Optional（提案 [0085](../../Evolutions/0085-abi-flag-words-bit-field.md)）。唯一的手写例外是要 setter 的 `MetadataRequest`。
- **descriptor 的 trailing objects 紧排**，只在运行时也对齐的地方 `align(to: 4)`；运行时分配的 metadata 才按自然对齐。
- **父链有上限**：沿 parent 走的循环都数步，超过 `ContextDescriptorParentChain.maximumLength`（256）抛 `parentChainTooLong`，坏数据里的环不会无限走下去。
- **加公开成员要进遍历快照**：在 describer 的参数上读它（覆盖扫描读源码，不跟局部别名），`SNAPSHOT_TESTING_RECORD=all swift test --filter ABIModelSnapshotTests --skip IntegrationTests`，看 diff，再不带变量跑一遍。测不了的进 `CoverageAllowlistEntries.swift` 并带 `SentinelReason`。

## 测试锚点

| 套件（`Tests/MachOSwiftSectionTests/`） | 钉住什么 |
|---|---|
| `ABIModelSnapshotTests` | 文件与镜像两种 reader 遍历 SwiftFixture 的每个记录族，结果逐字相同且等于快照 |
| `ABIModelCoverageTests` | `Models/` 的每个公开成员要么被 describer 读到、要么有手写套件声明、要么在白名单里 |
| `MalformedDescriptorTests` | 认不得的 kind、溢出的计数、越界的 symbolic reference 读成「没有」或错误，不让进程停下 |
| `FlagWordDecodingTests` | 迁到 `@BitField` 时修掉的三个读错位的访问器 |
| `OptionalAccessorReadTests` | 返回 Optional 的访问器只按字段宽度读 |
| `ReadingContextRelocationTests`、`BoundTypeMetadataRecordTests` | 文件里的指针槽按 rebase 目标读；bind 出去的类型记录读成 `nil` |
| `ManglingPrefixTests` | 本模块自己的 mangling 前缀判断与 `CImportedModuleNames` 和 demangler 一致 |
| `Semantics/` 下各套件 | 快照表达不了的关系：记录大小、实现地址等于实现偏移、进程内读法与文件一致 |

## 相关文档

- [SelfContainedABILayer.md](../SelfContainedABILayer.md)：为什么 ABI 层不依赖符号索引。
- [ReadingContextAbstraction.md](../ReadingContextAbstraction.md)：`ReadingContext` 与包装类型 reader。
- [FixtureTestingAndContinuousIntegration.md](../FixtureTestingAndContinuousIntegration.md)「ABI 覆盖层：遍历快照」，提案 [0117-fixture-walk-snapshots](../../Evolutions/0117-fixture-walk-snapshots.md)。
- 提案 [0018](../../Evolutions/0018-self-contained-abi-layer.md)（ABI 层自包含）、[0025](../../Evolutions/0025-key-path-component-and-property-descriptor.md)（key path 与 property descriptor）、[0026](../../Evolutions/0026-missing-abi-structures.md)（补齐五组 ABI 结构）、[0087](../../Evolutions/0087-resolvable-locatable-layout-wrapper-macro.md)（样板宏）。
- [MachOSwiftSectionC.md](MachOSwiftSectionC.md)、[SwiftSectionMacros.md](SwiftSectionMacros.md)：本模块依赖的两个小模块。
