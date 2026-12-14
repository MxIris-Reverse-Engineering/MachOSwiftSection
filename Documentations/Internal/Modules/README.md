# 模块参考文档（Modules/）

本目录是**按模块组织的参考文档**系列：每个库模块一篇，回答「这个模块是什么、内部分几个子系统、每个子系统的分工与关键契约是什么、细节去哪里看」。它是各模块的**权威入口**——专题文档（迁移记录、审计、提案实现说明）继续留在 `Internal/` 平铺层与 `Evolutions/`，模块文档负责把它们串起来。

第一次读这个仓库，先看 [上手指南](../GettingStarted.md) 与 [项目地图](../ProjectMap.md)，再按要改的模块读下面的文档。

写作约定：

- **模块文档写总结，重要类型单独成篇**（2026-12 起）。模块文档 `<模块名>.md` 只讲全貌：模块定位、从哪读起、子系统一览、重要类型、关键契约要点、测试锚点、相关文档，篇幅在一屏到两屏。一个类型的用法、内部结构、契约与陷阱写进类型文档 `<模块名>/<类型名>.md`，模块文档链过去。哪些类型值得单独成篇：模块的入口或门面类型、跨文件契约落在它身上的类型、新人最常改的类型；小模块可以一篇类型文档都没有。范例：[SwiftIndexing.md](SwiftIndexing.md) 与 [SwiftIndexing/SwiftDeclarationIndexer.md](SwiftIndexing/SwiftDeclarationIndexer.md)。2026-12 之前写的九篇（SwiftInterface、SwiftDeclaration、SwiftSymbols 等）原本一篇写全，已在同月拆成这种结构。
- 每篇的「从哪读起」给新人一条调用链：先看哪个类型的哪个入口函数，改什么去哪。
- 内容以「代码里看不出来的东西」为主：子系统边界、跨文件契约、决策的为什么、测试锚点。逐行复述源码注释的内容不写；已有专题文档覆盖的写导读并链接，不复述。引用类型名、函数名、文件名，不写行号。
- 与代码同批维护：模块的文件增删、子系统重组、类型的契约变化，对应的模块文档或类型文档在同一批次更新。
- 每新增一篇，同批更新本表与 [`Documentations/README.md`](../../README.md) 索引。

## 覆盖状态

### 本仓库的模块（按 `Sources/` 的分层排列）

| 模块 | 模块文档 | 类型文档 | 说明 |
|---|---|---|---|
| SwiftSectionUtilities | [SwiftSectionUtilities.md](SwiftSectionUtilities.md) | — | 支撑层：本包专用的小工具，全部 `package`，不再导出（2026-12-13 前叫 `Utilities`） |
| SwiftSectionMacros | [SwiftSectionMacros.md](SwiftSectionMacros.md) | — | 支撑层：`@ResolvableLocatableLayoutWrapper` 等宏的实现 |
| SwiftSymbols（含 SwiftSymbolsRegistration） | [SwiftSymbols.md](SwiftSymbols.md) | [`DemangledSymbol`](SwiftSymbols/DemangledSymbol.md)、[`LargeStackTaskExecution`](SwiftSymbols/LargeStackTaskExecution.md)、[`StructuralNodeReferenceKey`](SwiftSymbols/StructuralNodeReferenceKey.md)、[`SwiftSymbolIndexStore`](SwiftSymbols/SwiftSymbolIndexStore.md) | 符号层：Swift 符号索引 `SwiftSymbolIndexStore`（专题：[SymbolIndexStoreMemoryOptimization.md](../SymbolIndexStoreMemoryOptimization.md)） |
| MachOSwiftSection | [MachOSwiftSection.md](MachOSwiftSection.md) | [`ContextDescriptorWrapper`](MachOSwiftSection/ContextDescriptorWrapper.md)、[`MetadataWrapper`](MachOSwiftSection/MetadataWrapper.md)、[`SwiftSectionRepresentable`](MachOSwiftSection/SwiftSectionRepresentable.md)、[`TargetGenericContext`](MachOSwiftSection/TargetGenericContext.md) | ABI 层：`__swift5_*` section、descriptor、metadata |
| MachOSwiftSectionC | [MachOSwiftSectionC.md](MachOSwiftSectionC.md) | — | ABI 层的 C 部分：调用 metadata accessor 与 value witness |
| SwiftInspection | [SwiftInspection.md](SwiftInspection.md) | [`EnumLayoutCalculator`](SwiftInspection/EnumLayoutCalculator.md)、[`GenericParameterDepthLayout`](SwiftInspection/GenericParameterDepthLayout.md)、[`SymbolicDemangler`](SwiftInspection/SymbolicDemangler.md)、[`SymbolicManglingIndex`](SwiftInspection/SymbolicManglingIndex.md) | 分析层：运行时 metadata 分析与符号归属（ObjC 一侧已拆进 SwiftObjCInterop） |
| SwiftObjCInterop | [SwiftObjCInterop.md](SwiftObjCInterop.md) | [`ObjCClassHierarchy`](SwiftObjCInterop/ObjCClassHierarchy.md)、[`ObjCImportedContainerIndex`](SwiftObjCInterop/ObjCImportedContainerIndex.md)、[`ObjCMemberTable`](SwiftObjCInterop/ObjCMemberTable.md)、[`SwiftDeclaredObjCProtocolIndex`](SwiftObjCInterop/SwiftDeclaredObjCProtocolIndex.md) | 分析层（拆分来历：[0089-swift-objc-interop-module](../../Evolutions/0089-swift-objc-interop-module.md)） |
| SwiftLayout | [SwiftLayout.md](SwiftLayout.md) | [`ImageUniverse`](SwiftLayout/ImageUniverse.md)、[`StaticLayoutCalculator`](SwiftLayout/StaticLayoutCalculator.md)、[`StaticTypeLayoutResolver`](SwiftLayout/StaticTypeLayoutResolver.md) | 分析层（专题：[StaticLayoutEngine.md](../StaticLayoutEngine.md)、[StaticLayoutDependencyClosure.md](../StaticLayoutDependencyClosure.md)） |
| SwiftThunkAnalysis | [SwiftThunkAnalysis.md](SwiftThunkAnalysis.md) | [`AccessorThunkAnalyzer`](SwiftThunkAnalysis/AccessorThunkAnalyzer.md)、[`AccessorThunkReader`](SwiftThunkAnalysis/AccessorThunkReader.md)、[`CapstoneThunkDecoder`](SwiftThunkAnalysis/CapstoneThunkDecoder.md)、[`ObjCMembers`](SwiftThunkAnalysis/ObjCMembers.md) | 分析层（入门：[AccessorThunkResolutionExplained.md](../AccessorThunkResolutionExplained.md)） |
| SwiftCodeReferences | [SwiftCodeReferences.md](SwiftCodeReferences.md) | — | 分析层：交叉引用的 Swift 识别层，包内 target、没有 product |
| CrossReferenceAnalysis | [CrossReferenceAnalysis.md](CrossReferenceAnalysis.md) | [`AddressSymbolication`](CrossReferenceAnalysis/AddressSymbolication.md)、[`CodeReference`](CrossReferenceAnalysis/CodeReference.md)、[`CrossReferenceAnalyzer`](CrossReferenceAnalysis/CrossReferenceAnalyzer.md) | 分析层：交叉引用的门面，也是各层的总说明（提案 [0072-cross-reference-analysis](../../Evolutions/0072-cross-reference-analysis.md)） |
| AnnotatedDisassembly | [AnnotatedDisassembly.md](AnnotatedDisassembly.md) | [`FunctionDisassembly`](AnnotatedDisassembly/FunctionDisassembly.md) | 分析层：一个函数的 Capstone 反汇编、异常范围与注解文本，门面之上 |
| SwiftDeclaration | [SwiftDeclaration.md](SwiftDeclaration.md) | [`ExportStatus`](SwiftDeclaration/ExportStatus.md)、[`ExtensionDefinition`](SwiftDeclaration/ExtensionDefinition.md)、[`SwiftIndexEvents`](SwiftDeclaration/SwiftIndexEvents.md)、[`TypeDefinition`](SwiftDeclaration/TypeDefinition.md) | 声明层：共享声明模型与逐定义索引 |
| SwiftIndexing | [SwiftIndexing.md](SwiftIndexing.md) | [`SwiftDeclarationIndexer`](SwiftIndexing/SwiftDeclarationIndexer.md) | 声明层：镜像 → 声明模型 |
| SwiftPrivateDiscriminators | [SwiftPrivateDiscriminators.md](SwiftPrivateDiscriminators.md) | [`PrivateDiscriminatorSourceFileIndex`](SwiftPrivateDiscriminators/PrivateDiscriminatorSourceFileIndex.md)、[`PrivateDiscriminatorSourceFiles`](SwiftPrivateDiscriminators/PrivateDiscriminatorSourceFiles.md) | 声明层（提案 [0063-private-declarations](../../Evolutions/0063-private-declarations.md)） |
| SwiftAttributeInference | [SwiftAttributeInference.md](SwiftAttributeInference.md) | — | 声明层：推断源码级属性 |
| SwiftSpecialization | [SwiftSpecialization.md](SwiftSpecialization.md) | [`ConformanceProvider`](SwiftSpecialization/ConformanceProvider.md)、[`GenericSpecializer`](SwiftSpecialization/GenericSpecializer.md)、[`TypeDefinition+Specialization`](SwiftSpecialization/TypeDefinition+Specialization.md) | 声明层：泛型特化，进程内与离线 |
| SwiftDeclarationRendering | [SwiftDeclarationRendering.md](SwiftDeclarationRendering.md) | [`DeclarationRenderConfiguration`](SwiftDeclarationRendering/DeclarationRenderConfiguration.md)、[`FieldLayoutRenderer`](SwiftDeclarationRendering/FieldLayoutRenderer.md)、[`MultilineTypeFormatting`](SwiftDeclarationRendering/MultilineTypeFormatting.md)、[`StructuredComment`](SwiftDeclarationRendering/StructuredComment.md) | 输出层：dump 与 interface 共用的注释引擎 |
| SwiftPrinting | [SwiftPrinting.md](SwiftPrinting.md) | [`NodePrintable`](SwiftPrinting/NodePrintable.md)、[`SwiftDeclarationPrintConfiguration`](SwiftPrinting/SwiftDeclarationPrintConfiguration.md)、[`SwiftDeclarationPrinter`](SwiftPrinting/SwiftDeclarationPrinter.md) | 输出层：声明模型 → Swift 源码 |
| SwiftDump | [SwiftDump.md](SwiftDump.md) | [`ClassDumper`](SwiftDump/ClassDumper.md)、[`ProtocolConformanceDumper`](SwiftDump/ProtocolConformanceDumper.md)、[`TypedDumper`](SwiftDump/TypedDumper.md) | 输出层：`dump` 的输出路径 |
| SwiftDiffing | [SwiftDiffing.md](SwiftDiffing.md) | [`ABIDiffer`](SwiftDiffing/ABIDiffer.md)、[`ABIEvolutionBuilder`](SwiftDiffing/ABIEvolutionBuilder.md)、[`ABISnapshotDocument`](SwiftDiffing/ABISnapshotDocument.md) | 输出层：不碰 Mach-O 的 ABI 比较（专题：[ABIDiffDesignAndLimitations.md](../ABIDiffDesignAndLimitations.md)、[ABIEvolutionDesign.md](../ABIEvolutionDesign.md)） |
| SwiftInterface | [SwiftInterface.md](SwiftInterface.md) | [`AnySwiftEvolutionInterfaceBuilder`](SwiftInterface/AnySwiftEvolutionInterfaceBuilder.md)、[`InterfaceUnionWalker`](SwiftInterface/InterfaceUnionWalker.md)、[`SwiftDiffableInterfaceBuilder`](SwiftInterface/SwiftDiffableInterfaceBuilder.md)、[`SwiftInterfaceBuilder`](SwiftInterface/SwiftInterfaceBuilder.md) | 输出层：编排单版本 / diff / evolution 三种 interface |
| SwiftTypeNameResolution | [SwiftTypeNameResolution.md](SwiftTypeNameResolution.md) | — | 输出层：`__C` 类型名的模块，打印器与 swift-type-indexing 之间的适配层 |
| SwiftOutputTransformer | [SwiftOutputTransformer.md](SwiftOutputTransformer.md) | [`Transformer.SwiftEnumLayout`](SwiftOutputTransformer/Transformer.SwiftEnumLayout.md) | 输出层：注释的 token 模板（专题：[OutputTransformerMigration.md](../OutputTransformerMigration.md)） |
| SwiftSectionKit | [SwiftSectionKit.md](SwiftSectionKit.md) | [`DumpRequest`](SwiftSectionKit/DumpRequest.md)、[`MachOSource`](SwiftSectionKit/MachOSource.md)、[`ReferencesRequest`](SwiftSectionKit/ReferencesRequest.md)、[`SwiftSectionOutput`](SwiftSectionKit/SwiftSectionOutput.md) | 命令层：每个子命令一个请求类型（调用方指南：[SwiftSectionKit.md](../../SwiftSectionKit.md)） |
| swift-section (CLI) | [SwiftSectionKit.md](SwiftSectionKit.md) | — | 与 SwiftSectionKit 同篇：包装层只剩 flag 映射、错误翻译、流路由与退出码 |
| SwiftSectionFixtureSupport / SwiftSectionTestingSupport / SwiftSectionTestingSupportC / CrossReferenceTestingSupport | [TestSupport.md](TestSupport.md) | [`ABIRecordWalker`](TestSupport/ABIRecordWalker.md)、[`GenericSpecializationFixture`](TestSupport/GenericSpecializationFixture.md)、[`SwiftFixtureBuild`](TestSupport/SwiftFixtureBuild.md) | 测试支持，合写一篇；通用部分在 MachOKitExtensions 的 `MachOFixtureSupport` / `MachOTestingSupport` |
| reader-benchmark | [TestSupport.md](TestSupport.md) | — | 读取性能的基准可执行文件，写在 TestSupport.md 末尾一节 |
| swift-section-mcp（`MCP/` 子包） | — | — | 独立子包，2026-06 之后没有维护，现在能否编过未核对 |

### 搬去兄弟仓库的模块

| 模块 | 文档 | 说明 |
|---|---|---|
| ARM64InstructionDecoding | MachOKitExtensions 的 [ARM64InstructionDecoding.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/ARM64InstructionDecoding.md) | 已搬去 MachOKitExtensions（提案 `move-cross-reference-layers`）：手写的指令字读取与跳板形状，CrossReferenceAnalysis 与 SwiftThunkAnalysis 经 `@_spi(Internals)` 用 |
| MachOAddressResolution（原 CodeAddressResolution） | MachOKitExtensions 的 [MachOAddressResolution.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/MachOAddressResolution.md) | 已搬去 MachOKitExtensions：离线的地址空间、桩链、槽解析与 cache 镜像定位，线程读取与交叉引用文件模式共用 |
| MachOCodeReferences（原 CrossReferenceCore） | MachOKitExtensions 的 [MachOCodeReferences.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/MachOCodeReferences.md) | 已搬去 MachOKitExtensions：交叉引用与语言无关的核心层；总说明仍在 [CrossReferenceAnalysis.md](CrossReferenceAnalysis.md) |
| ObjCCodeReferences（原 CrossReferenceObjC） | MachOObjCSection 的 [ObjCCodeReferences.md](https://github.com/MxIris-Reverse-Engineering/MachOObjCSection/blob/next/Documentations/Internal/ObjCCodeReferences.md) | 已搬去 MachOObjCSection：交叉引用的 ObjC 层；总说明仍在 [CrossReferenceAnalysis.md](CrossReferenceAnalysis.md) |
| MachOFoundation | — | 由 MachOKitExtensions 提供（2.0.0 起，同名 product）：再导出 `MachOBase`、`MachOSymbols`、`MachODependencies` |
| MachOSymbols | — | 由 MachOKitExtensions 提供（2.0.0 起）：符号表、采集与 C/C++ 符号索引，实现说明 [SymbolIndex.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/SymbolIndex.md) |
| MachOBase | — | 由 MachOKitExtensions 提供（2.0.0 起）：伞模块，ABI 层允许看到的全部——reading / resolving / pointers，不再再导出本仓库的 `SwiftSectionUtilities`（当时叫 `Utilities`，`MachOSwiftSection` 也已不再导出它）；边界见 [SelfContainedABILayer.md](../SelfContainedABILayer.md) |
| MachOPointers | — | 由 MachOKitExtensions 提供（2.0.0 起）：相对 / 间接指针与 `SymbolOrElementPointer`（自 `MachOSymbolPointers` 并入的来历见 [SelfContainedABILayer.md](../SelfContainedABILayer.md)） |
| MachOReading / MachOResolving | — | 0.25.0 起是 MachOKitExtensions 包的模块（2.0.0 起，同名），实现说明在该包的 `Documentations/Internal/ReadingContextAbstraction.md`；本库怎么用它们见 [ReadingContextAbstraction.md](../ReadingContextAbstraction.md) |
| MachOCaches | — | 由 MachOKitExtensions 提供（2.0.0 起），实现说明 [SharedCache.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/SharedCache.md) |
| MachODependencies | — | 由 MachOKitExtensions 提供（2.0.0 起），实现说明 [DependencyResolution.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/DependencyResolution.md) |
| SwiftSectionFixtureSupport / SwiftSectionTestingSupport(C) | — | 待写（测试基础设施，可合并成一篇）；通用部分建在 MachOKitExtensions 的 `MachOFixtureSupport` / `MachOTestingSupport` 上，见 [FixtureTestingAndContinuousIntegration.md](../FixtureTestingAndContinuousIntegration.md)「测试支持的通用部分在 MachOKitExtensions」 |

（`Demangling` / `Semantic` 来自上游包 swift-demangling / swift-semantic-string，`MachOKitExtensions` / `MachOObjCSection` 是 sibling 外部包，文档归各自仓库——上表标「由 MachOKitExtensions 提供」的模块也一样。）
