# SwiftInspection 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`SwiftInspection/`](SwiftInspection/) 目录下。

## 模块定位

SwiftInspection 是 ABI 模型（`MachOSwiftSection`）之上的第一层，干两件 ABI 层不肯干的事：**给东西起名字**，和**对 runtime metadata 做分析**。ABI 层是自包含的，只依赖 `MachOBase`，没有符号索引也没有 demangler（[SelfContainedABILayer.md](../SelfContainedABILayer.md)）；凡是要把一个偏移、一个 symbolic reference、一个 context descriptor 变成 Swift 名字的地方，都在这里。

具体分四块：带镜像上下文的 demangler `SymbolicDemangler`，以及它读匿名上下文名字时依赖的两张按镜像索引；泛型参数的层号与实参绑定；enum 的布局公式和进程内的 case 图样投影；一批给上层推断用的节点工具（私有声明、`@Observable`、init accessor、`~Copyable` 关联类型、vtable 槽位归属）。

它**不读 Objective-C metadata**。Swift 类型的 ObjC 一侧在上一层的 `SwiftObjCInterop`（[SwiftObjCInterop.md](SwiftObjCInterop.md)）。下游几乎是整个 Swift 栈：`SwiftObjCInterop`、`SwiftDump`、`SwiftDeclaration`、`SwiftLayout`、`SwiftThunkAnalysis`、`SwiftSpecialization`、`SwiftDeclarationRendering`、`SwiftPrinting` 都直接 import 它。

## 从哪读起

1. 读 [`SymbolicDemangler`](SwiftInspection/SymbolicDemangler.md) 的「用法与生命周期」：几乎所有从描述符得到名字的路径都过这里。
2. 碰到局部类型、私有类型名字不对，接着读 [`SymbolicManglingIndex`](SwiftInspection/SymbolicManglingIndex.md)：OS 框架里这两类名字唯一的来源是 `_symbolic` 符号。
3. 碰到泛型参数叫 `A1` 还是 `A2`、实参挂错层，读 [`GenericParameterDepthLayout`](SwiftInspection/GenericParameterDepthLayout.md)；enum 布局注释读 [`EnumLayoutCalculator`](SwiftInspection/EnumLayoutCalculator.md)。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 带上下文的 demangle | `SymbolicDemangler.swift` | 解析 mangled name 里的 symbolic reference，从 context descriptor 直接建名字树，按镜像或按进程 memo |
| 匿名上下文的名字来源 | `SymbolicManglingIndex.swift`、`AnonymousContextNameIndex.swift`、`SharedCacheEvictionGroup+SwiftInspection.swift` | 把 `_symbolic` 符号里编译器写全的被引用者配回引用位置，给匿名上下文找回函数名与 discriminator |
| 名字的形状 | `LocalTypeNaming.swift`、`PrivateDeclarations.swift`、`NodeTypeNaming.swift`、`Extensions/Node+DeclarationContext.swift` | 局部类型怎么命名、名字里读到哪些私有声明、类型节点到限定名 key、成员符号声明在哪个类型里 |
| 泛型层号与实参 | `GenericParameterDepthLayout.swift`、`GenericArgumentBinding.swift`、`ParameterPackIndex.swift` | 一个泛型上下文的参数怎么分层；一次实例化的实参按层存放并代换进节点；镜像里哪些类型的哪些参数是 pack（符号里的约束多半不说，见 [PrinterNodeKindParity](../PrinterNodeKindParity.md)） |
| 进程内 metadata | `RuntimeMetadataTypeBuilder.swift`、`ExtendedExistentialTypeResolution.swift` | 节点树 → 进程内活的 metadata；constrained existential 的 shape 还原成 existential 类型 |
| enum 布局 | `EnumLayoutCalculator.swift`、`RuntimeEnumCaseProjector.swift`、`SpareBitAnalyzer.swift`、`BitMask.swift`、`Transformer+EnumLayoutProjection.swift` | 三种策略的 case 图样公式；进程内用 value witness 求精确图样；spare bit 分析；接 OutputTransformer 模板 |
| 符号归属 | `Extensions/Descriptor+ImplementationSymbols.swift`、`Extensions/Descriptor+MethodDescriptorSymbols.swift` | ABI 层只给实现的偏移，这里查偏移上的符号；vtable 槽位按描述符自己的 `Tq` 符号归属 |
| 访问级别 | `AccessLevelRecovery.swift`、`RecoveredAccessLevel.swift`、`DescriptorExportVerdict.swift` | 从符号读出 `public` / `internal` / `fileprivate`；类型与协议的描述符在不在 export trie 里 |
| 给推断用的识别 | `ObservableMacroRecognition.swift`、`InitAccessorFieldInference.swift`、`StoredTypeMatching.swift`、`SuppressedAssociatedTypeInference.swift`、`LazyStorageName.swift` | `@Observable` 展开的识别、`lazy` 属性的存储名换回属性名（5.1 前后两种拼法）、init accessor 初始化哪些字段、声明类型与存储类型比对、`~Copyable` 关联类型的推断 |
| 没有记录的信息 | `Extensions/MachOSwiftSectionRepresentableWithCache+UnrecordedSwiftFacts.swift`、`FinalMemberEvidence.swift` | 5.0 之前的编译器写的文件缺哪几类信息；没有方法描述符的成员能不能算 `final` |
| 读取器换型 | `Extensions/MachORepresentableWithCache+ReaderKinds.swift` | `swiftSectionReader`：按镜像索引的构建闭包把读取器换成能读描述符的类型 |

## 重要类型

- [`SymbolicDemangler`](SwiftInspection/SymbolicDemangler.md)：模块的核心。mangled name 里的 symbolic reference 只是相对指针，它读出被引用的描述符、建出编译器本来会写的子树；也直接从 context descriptor、泛型需求列表建名字。旧名 `MetadataReader`（提案 [0022](../../Evolutions/0022-rename-metadata-reader-to-symbolic-demangler.md)）。
- [`SymbolicManglingIndex`](SwiftInspection/SymbolicManglingIndex.md)（附 `AnonymousContextNameIndex`）：镜像的 `_symbolic` 符号把每个被引用者写全了名字；这里把它们配回 mangled name 里的引用位置，OS 框架的私有类型 discriminator 和局部类型的函数名由此找回。
- [`GenericParameterDepthLayout`](SwiftInspection/GenericParameterDepthLayout.md)（附 `GenericArgumentBinding`）：泛型参数的层号只数声明了参数的上下文，全仓唯一的来源。
- [`EnumLayoutCalculator`](SwiftInspection/EnumLayoutCalculator.md)（附 `RuntimeEnumCaseProjector`）：enum 每个 case 在内存里的字节图样，公式推算，进程内再用 value witness 补精确值。
- [`AccessLevelRecovery`](SwiftInspection/AccessLevelRecovery.md)（附 `DescriptorExportVerdict`）：声明的访问级别从哪些符号读出来，哪些情况只能说「不公开」，哪些不判断。
- `RuntimeMetadataTypeBuilder`：`TypeBuilder` 的进程内实现，把节点树解码成活的 metadata，走与 runtime 的 `DecodedMetadataBuilder` 相同的入口（metadata accessor、`swift_conformsToProtocol` 等），不会把节点 remangle 回字符串（提案 [0012](../../Evolutions/0012-in-process-metadata-type-builder.md)）。不支持的形状（参数包、value generic、opaque 返回类型、constrained / extended existential、SIL 类型）一律抛带类型的 `TypeLookupError`，不造假值。泛型实参按 `GenericParameterDepthLayout` 绑定。本仓库 `Sources/` 里没有调用方，是给宿主用的公开 API。
- `LocalTypeNaming` / `Node.localTypeNaming`：区分局部类型名的两种来源，`compilerSpelled`（`Visitor #1 in Holder.countValues()`）与 `positionBased`（`Holder.(Visitor in $1a2b3c)`）。后者形状和私有类型名一样，只能靠这个属性区分，不要按字符串判断。
- `PrivateDeclaration` / `privateDeclarations`：一个名字里读到的私有声明及其 discriminator，按阅读顺序去重；跳过函数、闭包、变量等的签名部分，也跳过 `$` 开头的位置名（提案 [0063](../../Evolutions/0063-private-declarations.md)）。`SwiftPrivateDiscriminators` 拿它反推源文件。
- `NodeTypeNaming`：类型节点到不带泛型实参的限定名 key，建索引和查索引用同一套规则。读 Swift 类的 ObjC 一侧名字必须经 `swiftClassNode(fromRuntimeName:)`，它同时认 `_Tt…`、`$s…` 和类 metadata 符号 `_$s…CN`；更早的编译器写的 `$S…`、`_$S…CN`（4.2）、`__T0…CN`（4.0）、`__TMC…`（3.x）也认。
- `unrecordedSwiftFacts`（读取器上的 `package` 属性）：这个镜像因为布局太旧而没有记录哪几类信息，5.x 的文件与进程内镜像一律是空的。放在本模块，是因为声明模型与 dump 都要问，而这是它们共用的最低一层。`recordsEnclosingTypes`、`recordsProtocolRequirements`、`mayLackFieldTypes` 是它的常用问法。答案是整个镜像一个，按类型问一次即可，不要逐成员问。类别的含义见 [LegacySwiftMetadata](LegacySwiftMetadata.md#没有记录的信息)。
- `Class.canRecoverFinalMembers(in:)`：`final` 恢复的证据门，声明模型与 `ClassDumper` 都问它，不要在别处重写这几个条件。除了非 actor、有自己的方法表之外，5.0 之前的文件还要求这个类没有父类：没有 override table，缺描述符的成员也可能是重写。有些父类读不出的文件，没有一个类算没有父类；3.0–4.0 没有方法表，一律不判断。
- `MethodDescriptorAttribution`：vtable 槽位属于哪个成员，看方法描述符自己的 `Tq` 符号，不看实现地址上的符号——identical code folding 会把上千个同体函数折到一个地址。override 描述符故意不走这条路。
- `OverrideAttribution`：类的哪些成员重写了父类的，以及每条 override 描述符指向哪一个。声明模型与 `ClassDumper` 都问它，不要在别处按地址上的符号自己认。能证明才算（vtable thunk、签名、排除法），证明不了的另列为 `possiblyOverridingMembers`，规则见 [FinalKeywordAndLazyAccessorTypeRecovery.md](../FinalKeywordAndLazyAccessorTypeRecovery.md)。拥挤地址上的符号由 `ClassMemberSymbolIndex` 按类分一次，整个镜像共用。
- `OverrideSymbolMatcher`：描述符一侧与成员一侧对上的键。`memberJoinKey(for:)` 剥掉 async function pointer（`Tu`）与合并函数（`Tm`）的标记，穿过 vtable thunk（`TV`）；部分函数（`TY0_` 之类）保持原样，不会当成成员。

## 关键契约

- **ABI 层只给偏移，名字在这里取**：描述符暴露实现的偏移，`implementationSymbols(in:)` 一族才查符号，详见 [SelfContainedABILayer.md](../SelfContainedABILayer.md)。
- **匿名上下文的名字取编译器的整个 mangling，discriminator 只从被包住的类型自己的 `privateDeclName` 读**，详见 [`SymbolicDemangler`](SwiftInspection/SymbolicDemangler.md#匿名上下文局部类型与私有类型)。
- **`_symbolic` 符号的 referent 是一个 mangling，只能一起 demangle**，详见 [`SymbolicManglingIndex`](SwiftInspection/SymbolicManglingIndex.md#referent-是一个-mangling)。
- **泛型层号只从 `GenericParameterDepthLayout` 取**，不数父链、不用 `TargetGenericContext.depth`；opaque type 用 `make(forOpaqueType:genericContext:in:)`，详见 [`GenericParameterDepthLayout`](SwiftInspection/GenericParameterDepthLayout.md#契约与陷阱)。
- **memo 里不存活的 `Node`**：命中时从 `NodeReference` 重新物化，返回的节点从不跨调用共享，长期状态不能按节点的 `ObjectIdentifier` 做 key，详见 [`SymbolicDemangler`](SwiftInspection/SymbolicDemangler.md#memo)。
- **运行时 metatype 不在这里变节点**：要经 `SwiftDeclarationRendering` 的 `RuntimeTypeNameDemangling.node(forMetatype:)`，它借本模块的 `SymbolicDemangler.anonymousContextName(forAnonymousContextAt:)` 等三个进程内入口给匿名上下文起名。
- **本模块在事件层之下**：配不上对的符号只 `#log` 并计数（`unpairedSymbolCount(in:)`），不发 `SwiftIndexEvents`。

## 测试锚点

各类型文档的「测试」一节列出钉住它的套件。此外，`Tests/SwiftInspectionTests/` 里：`PrivateDeclarationsTests` 钉住 `privateDeclarations` 跳过签名与位置名；`CImportedTypeIdentityRuleTests` / `CImportedTypeIdentityFixtureTests` 钉住 C 导入类型的名字与 kind 规则（提案 [0023](../../Evolutions/0023-type-import-info-identity.md)）；`RuntimeMetadataTypeBuilderTests` 钉住进程内解码，含 `nestedGenericBehindNonDeclaringLevelResolvesItsRequirement`（不声明参数的中间层不开新层）；`ReadingContextCacheScopeTests` 钉住 memo 按 `cacheScope` 落层；`WrappedReaderDemanglingTests` 钉住包装读取器与它底下的镜像 demangle 结果一致；`ParentChainCycleTests` 钉住父链成环的畸形二进制读成不可读而不是崩溃或卡死；`Arm64eSignedVWTPointerTests` 用真正的 arm64e 子进程验证带签名的 value witness table 指针先 strip 再用。

## 相关文档

- [SwiftSymbols.md](SwiftSymbols.md)：符号索引，`_symbolic` 符号的收集，节点 store。
- [SwiftObjCInterop.md](SwiftObjCInterop.md)：Swift 类型的 ObjC 一侧，从本模块拆出去的部分。
- [SwiftLayout.md](SwiftLayout.md)：离线布局引擎，enum 公式的另一个调用方。
- [SelfContainedABILayer.md](../SelfContainedABILayer.md)、[MetadataReaderCacheRetirement.md](../MetadataReaderCacheRetirement.md)、[ReadingContextAbstraction.md](../ReadingContextAbstraction.md)。
- 历史：[MetadataReaderRefactoring.md](../MetadataReaderRefactoring.md)（改名前 `MetadataReader` 去重的计划）。
