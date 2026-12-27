# SwiftDeclarationRendering 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`SwiftDeclarationRendering/`](SwiftDeclarationRendering/) 目录下。

## 模块定位

SwiftDeclarationRendering 是 dump 与 interface **共用的渲染引擎**：两条输出路径各自决定「打印什么声明、按什么顺序」，而声明旁边的注释（字段偏移、类型布局、enum 布局、成员地址、vtable 槽位……）、类型树的改写（opaque type 展开、kind-9 accessor 引用、特化实参替换）、以及输出完成后的长类型拆行，都在这里只写一份。它从 `SwiftDump` 里抽出来，就是为了让 `SwiftDump` 与 `SwiftPrinting` 互不依赖却说同一种话（[FieldMetadataRenderingMigration.md](../FieldMetadataRenderingMigration.md)）。

它不认识声明模型：`SwiftDeclaration` 依赖它，反过来不行。所以这里没有 `SwiftIndexEvents`，降级要么经调用方传进来的闭包上报（opaque 改写的 `OpaqueTypeDegradationReporter`），要么落到 `#log`。下游：`SwiftDump`（各 dumper）、`SwiftDeclaration`、`SwiftIndexing`、`SwiftPrivateDiscriminators`、`SwiftPrinting`（[SwiftPrinting.md](SwiftPrinting.md)）、`SwiftSpecialization`、`SwiftInterface`、`SwiftSectionKit` 与 `swift-section`。

## 从哪读起

1. 读 [`DeclarationRenderConfiguration`](SwiftDeclarationRendering/DeclarationRenderConfiguration.md)：一次渲染的全部开关都在它身上，每条注释也都经它的 `…Comment` 方法拼出来。
2. 读 [`FieldLayoutRenderer`](SwiftDeclarationRendering/FieldLayoutRenderer.md)：字段与 enum 注释怎么按读者类型分成进程内、离线两套后端。
3. 改注释文字先看 [`StructuredComment`](SwiftDeclarationRendering/StructuredComment.md)；改长类型的排版看 [`MultilineTypeFormatting`](SwiftDeclarationRendering/MultilineTypeFormatting.md)；改 `some` 怎么展开看下文「opaque type 改写」与 [OpaqueReturnTypeResolution.md](../OpaqueReturnTypeResolution.md)。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 渲染配置 | `DeclarationRenderConfiguration.swift`、`DemangleResolver.swift`、`SwiftVisibilityOption.swift`、`TransformerClosureFactory.swift` | 开关、transformer 闭包槽、静态布局 provider，以及每种注释的拼装方法 |
| 字段与 enum 布局注释 | `FieldLayoutRenderer.swift`、`RuntimeFieldLayoutBackend.swift`、`StaticFieldLayoutBackend.swift`、`StaticFieldLayoutProvider.swift`、`NestedFieldOffsetLevel.swift`、`FieldLayoutRenderable+MachOReaderWrapper.swift`、`MultiPayloadEnumDescriptorCache.swift` | 按读者类型在编译期选后端：进程内读 live metadata，离线经 SwiftLayout 计算 |
| 注释结构 | `StructuredComment.swift`、`StructuredComment+Factories.swift`、`StructuredComment+EnumLayoutCase.swift`、`AnnotationRegionKind+SwiftComments.swift`、`FieldRecordRendering.swift` | 每条注释的文字只在工厂里写一次，带上各段的角色与注释种类 |
| opaque type 改写 | `Extensions/Node+OpaqueType.swift`、`OpaqueReferenceSpelling.swift`、`DependentMemberProjection.swift`、`AccessorThunkResolution.swift`、`AccessorThunkReferenceReader.swift`、`LoadedImageThunkAnswers.swift`、`InProcessAccessorFunctionResolution.swift`、`ConditionalWitnessComment.swift` | 把 `some` 引用展开成底层类型，读不出的拼成 `@_opaqueReturnTypeOf` |
| 特化替换 | `SpecializedMetadataNodeSubstitution.swift`、`StaticSpecializationNodeSubstitution.swift`、`BoundDumpedTypeNameRenderer.swift`、`RuntimeTypeNameDemangling.swift` | 特化定义的名字与字段类型代入实参：进程内问 runtime，离线用 `GenericArgumentBinding` |
| 长类型拆行 | `MultilineTypeFormatting.swift`、`+Lines`、`+BracketTree`、`+Layout` | 对打印完成的 `SemanticString` 按括号结构把超宽的类型拆成多行 |
| dump 专用的事实 | `PrivateDeclarationSourceFiles.swift`、`WitnessImplementations.swift`、`ParentClassVTableCache.swift` | 私有声明的源文件名、witness 跑到哪段代码、override 的 vtable 槽位 |
| 跨镜像的 property wrapper 判定 | `PropertyWrapperTypeCatalog.swift` | 按别的镜像导出的 `wrappedValue` accessor 判断一个类型是不是 property wrapper。别的模块用 extension 给它加的不算（`WrappedValueAccessorSymbol`）：SwiftUICore 就给 `Swift.Optional` 加了一个（issue #139） |
| 小扩展 | `Extensions/` 其余文件、`SharedCacheEvictionGroup+SwiftDeclarationRendering.swift` | 描述符与 `Node` 的打印辅助、本模块三个缓存的清除组 |

## 重要类型

- [`DeclarationRenderConfiguration`](SwiftDeclarationRendering/DeclarationRenderConfiguration.md)：渲染配置（旧名 `DumperConfiguration` 留作 typealias）。开关决定注释出不出，`marksOptionalContent` / `marksCommentStructure` 决定怎么标记，transformer 槽决定用不用模板。
- [`FieldLayoutRenderer`](SwiftDeclarationRendering/FieldLayoutRenderer.md)：字段偏移、类型布局、嵌套偏移树、enum 布局与 spare bit 注释的统一入口，按 `FieldLayoutRenderable` 在编译期分到两个后端。
- [`StructuredComment`](SwiftDeclarationRendering/StructuredComment.md)：一条注释等于一串带角色的段，平时打印成一个 `.comment` atom，标记注释结构时打印成带区域的 annotated atom。
- [`MultilineTypeFormatting`](SwiftDeclarationRendering/MultilineTypeFormatting.md)：公开的长类型排版器，只在最终输出上用一次。
- `Node.resolveOpaqueType(in:spelling:reportingDegradationTo:)`：opaque type 改写的入口，见下一节。
- `RuntimeTypeNameDemangling.node(forMetatype:)`：把 runtime metatype 变成 node 的**唯一**办法，会把 runtime 按描述符地址拼的匿名上下文改写成局部类型或私有类型的真实名字（提案 [0062](../../Evolutions/0062-local-type-context-names.md)）。
- `PropertyWrapperTypeCatalog` / `PropertyWrapperTypeCatalogStore`：跨镜像的 property wrapper 判定，由 indexer 在 `prepare()` 时按配置的搜索路径注册；判定按前缀记忆，查 export trie 时不持锁。
- `PrivateDeclarationSourceFileProviding`、`WitnessImplementationProviding`：dump 的两个外挂事实来源。协议在这里，实现在上层或宿主（`SwiftPrivateDiscriminators` 的 `PrivateDiscriminatorSourceFileIndex`；witness 实现由宿主经 SwiftSectionKit 的 `DumpRequest.witnessImplementationProviderFactory` 提供，本库不带），每次问都要只是一次查表，所以宿主要在打印前把整个镜像算完（提案 [0074](../../Evolutions/0074-private-declaration-source-files.md)）。

## opaque type 改写

`Node.resolveOpaqueType(in:spelling:reportingDegradationTo:)` 用私有的 `OpaqueTypeRewriter` 自底向上改写一棵类型树：`opaqueType` 引用按 ordinal 取描述符里的底层类型，代入引用自带的实参（实参表按描述符的 `GenericParameterDepthLayout` 重新分到各 depth，不按位置），展开结果里新出现的 `some`（最多 8 层），把 kind-9 accessor 引用交给 `AccessorThunkResolution.effectiveResolver` 读 thunk，再把已经变具体的 `(some P).Element` 经 conformance 记录投影成 type witness（`DependentMemberProjection`）。描述符在别的镜像（按名字引用）时，换一个对那个镜像的 rewriter 来展开。仍展不开的引用最后由 `spellingUnexpandedOpaqueReferences(as:in:)` 拼成 `@_opaqueReturnTypeOf(...)`，interface 用 `.textualInterface`，dump 用带注释的 `.annotated`（提案 [0045](../../Evolutions/0045-opaque-reference-spelling-and-member-projection.md)）。

带 `witnessMangledName:conformingTypeName:` 的重载在进程内多走一步：碰到过 kind-9 引用时，把整个 witness 交给 runtime 解析（`InProcessAccessorFunctionResolution`），答得出就用它的类型。进程内的引用本身也读得出来：`AccessorThunkReferenceReader` 把它转给 `LoadedImageThunkAnswers`，到镜像的磁盘文件里用同一个离线读取器读，泛型 conformer 的类型、`if #available` 的另一支和字段记录都靠它。`resolveOpaqueTypeCollectingConditionalCandidates` 还会交出每个 availability 条件 thunk 的其他分支，`ConditionalWitnessComment` 把它们印成注释。来龙去脉见 [AccessorThunkResolutionExplained.md](../AccessorThunkResolutionExplained.md)、[AccessorFunctionReferenceRendering.md](../AccessorFunctionReferenceRendering.md)、[OpaqueTypeResolutionProgress.md](../OpaqueTypeResolutionProgress.md)，提案 [0028](../../Evolutions/0028-offline-opaque-accessor-thunk-resolution.md)、[0033](../../Evolutions/0033-by-name-opaque-reference-expansion.md)。

## 关键契约

- **读者类型在编译期选后端，不做运行时转换**：`MachOImage` 走 runtime，`MachOFile` 走 SwiftLayout，包装类型经 `MachOReaderWrapper` 跟随 `Base`。见 [`FieldLayoutRenderer`](SwiftDeclarationRendering/FieldLayoutRenderer.md#两个后端)。
- **离线布局要先注入 provider**：没有 `staticFieldLayoutProvider` 的 `MachOFile` 一条布局注释都不出，而且不报错。见 [`FieldLayoutRenderer`](SwiftDeclarationRendering/FieldLayoutRenderer.md#契约与陷阱)。
- **注释只经 `StructuredComment` 工厂构造，经 `comment(_:as:)` 打印**：裸 `Comment(` 能打印但不带结构。见 [`StructuredComment`](SwiftDeclarationRendering/StructuredComment.md#契约与陷阱)。
- **打印出的内容只能经缩进依赖层级**：注释的缩进来自配置的 `indentation`，嵌套定义被宿主单独取出时要能去掉缩进还原。见 [`DeclarationRenderConfiguration`](SwiftDeclarationRendering/DeclarationRenderConfiguration.md#契约与陷阱)。
- **类型名经 `DemangleResolver` 打印，不拼文本**：模块选择器和 `any` 只有走 resolver 才能到达注释里的类型名。
- **长类型拆行只在最终输出上做一次**，不在打印器内部做。见 [`MultilineTypeFormatting`](SwiftDeclarationRendering/MultilineTypeFormatting.md#契约与陷阱)。
- **runtime metatype 只经 `RuntimeTypeNameDemangling.node(forMetatype:)` 变成 node**，不直接 demangle `_mangledTypeName`。
- **进程内借用文件读取器只经 `LoadedImageThunkAnswers`**：同一个镜像可以并行打印，`MachOFile` 不行，所以读文件都在它那把全进程的锁里，换大栈线程在拿锁之前。它读出的树不带文件的坐标。
- **本模块的四个每镜像缓存都是 `SharedCache`**，清除组在 `SharedCacheEvictionGroup+SwiftDeclarationRendering.swift`：`propertyWrapperCatalog`、`multiPayloadEnumDescriptors`、`dependentMemberProjection` 不 `follows` 别的组；`loadedImageThunkAnswers` 跟着 `swiftSymbolStore`，因为它在碰到第一个 thunk 时才注册，晚于 indexer 认领的时刻。进程内嵌套偏移树的记忆（`RuntimeFieldLayoutMemo`）是全进程的，不按镜像清。

## 测试锚点

`Tests/SwiftDeclarationRenderingTests/` 里各套件按类型列在类型文档的「测试」一节。不属于某个类型文档的：

- `OpaqueTypeArgumentDepthTests`、`OpaqueTypeGenericParameterSubstitutionTests`、`OpaqueTypeOrdinalTests`：opaque 引用的实参按 depth 归位、按 ordinal 取底层类型。
- `AccessorFunctionReferenceRewriterTests`、`InProcessAccessorFunctionResolutionTests`：kind-9 引用的离线改写（分支选择、读不出时原样保留）与进程内由 runtime 作答。
- `CrossImageOpaqueReferenceTests`（SwiftInterfaceTests）：按名字引用别的镜像的 opaque 描述符。
- `RuntimeTypeNameLocalTypeTests`、`RuntimeTypeNamePrivateDiscriminatorTests`：runtime 名字里的匿名上下文还原成局部类型与私有类型的名字。
- `PropertyWrapperTypeCatalogLockTests`：已知判定不排在别人的搜索后面，「不是 wrapper」也被记住。
- `PrivateDeclarationSourceFileCommentsTests`、`ConditionalWitnessCommentTests`、`ConformanceWitnessSitesTests`：dump 专用事实的行文与 witness 位置。

## 相关文档

- [SwiftPrinting.md](SwiftPrinting.md)：interface 打印器怎么把这些注释排进声明。
- [SwiftLayout.md](SwiftLayout.md)、[SwiftThunkAnalysis.md](SwiftThunkAnalysis.md)、[SwiftPrivateDiscriminators.md](SwiftPrivateDiscriminators.md)、[SwiftDeclaration.md](SwiftDeclaration.md)：本模块调用或服务的邻居。
- [FieldMetadataRenderingMigration.md](../FieldMetadataRenderingMigration.md)：从 `SwiftDump` 抽出本模块的迁移记录。
- [OpaqueReturnTypeResolution.md](../OpaqueReturnTypeResolution.md)、[AccessorThunkResolutionExplained.md](../AccessorThunkResolutionExplained.md)、[OpaqueTypeResolutionProgress.md](../OpaqueTypeResolutionProgress.md)。
- [CLITransformerTemplateInterface.md](../CLITransformerTemplateInterface.md)、[OutputTransformerMigration.md](../OutputTransformerMigration.md)：注释模板。
