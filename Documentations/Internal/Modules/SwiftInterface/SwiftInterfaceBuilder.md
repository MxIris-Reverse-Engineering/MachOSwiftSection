# `SwiftInterfaceBuilder`

> 类型参考文档（type reference），属于 [SwiftInterface 模块](../SwiftInterface.md)，随代码维护。读者：维护者。
> 文件：`Sources/Output/SwiftInterface/SwiftInterfaceBuilder.swift`、`SwiftInterfaceBuilderConfiguration.swift`、`SwiftInterfaceBuilderExtraDataProvider.swift`、`SwiftInterfaceBuilderDependencies.swift`、`DependencyPath.swift`，以及 opaque 返回类型的四个文件 `SwiftInterfaceBuilderOpaqueTypeProvider.swift`、`ProtocolFactsResolver.swift`、`BuiltinStandardLibraryProtocolFacts.swift`、`OpaqueSameTypeConstraint.swift`。

## 它是什么

`SwiftInterfaceBuilder<MachO: MachOFieldLayoutRenderable>` 生成**单版本完整 interface**：`swift-section interface`（经 SwiftSectionKit 的 `InterfaceRequest`）与 RuntimeViewer 的主路径。它持有一对 `SwiftDeclarationIndexer` + `SwiftDeclarationPrinter`，两者都以 `@_spi(Support)` 暴露，宿主可以直接拿来用；它自己不索引、不打印，只决定顺序、段落和失败怎么处理。

## 用法与生命周期

```swift
let builder = try SwiftInterfaceBuilder(
    configuration: configuration,
    eventHandlers: [ConsoleEventHandler()],
    in: machOFile
)
builder.addExtraDataProvider(SwiftInterfaceBuilderOpaqueTypeProvider(machO: machOFile))
try await builder.prepare()
let interface = try await builder.printRoot()
```

生命周期是两步：`prepare()` 然后 `printRoot()`。配置 `SwiftInterfaceBuilderConfiguration` 只有三项：indexer 的配置、printer 的配置，以及可选的 `interfaceHeaderInfo`（文件头，见下文）。

**`prepare()` 的顺序与失败语义**：

1. 逐个 `extraDataProvider.setup()`。失败**降级**为 `renderingDegraded` 事件，不阻断：外挂数据源坏了不该毁掉整份接口。
2. `indexer.prepare()`。失败**抛出**。
3. `collectModules()`。失败**抛出**。

全程用 `phaseTransition` 事件汇报阶段。

**运行线程**：`prepare()` 与 `printRoot()` 的函数体都包在 `LargeStackTaskExecution.run` 里（提案 [0019](../../../Evolutions/0019-large-stack-executor-and-cross-version-parallelism.md)，大栈执行器与跨版本并行），整段 task 跑在 demangler 的 16 MB 大栈执行器上，打印路径不再每个符号付一次线程往返；输出与执行器无关。见 [LargeStackTaskExecutorAdoption.md](../../LargeStackTaskExecutorAdoption.md)。

## import 列表：`collectModules()`

import 列表不来自 load command，而是扫全部符号的 demangle 树收 `.module` 节点，binary 里真正被引用的模块才进 import。扫描交给 `SwiftSymbolIndexStore.moduleNamesInAllSymbols(in:)`：在节点池里沿各符号的根做一次前序遍历，共享的子树只进一次，名字与首次出现的顺序同逐棵树遍历一致（提案 [0088](../../../Evolutions/0088-machofile-performance.md)，离线 `MachOFile` 提速；逐棵树遍历让 SwiftUI 的准备阶段多花约 450 亿条指令）。过滤 `__C` / `__ObjC` / 标准库三个伪模块；`internalModules`（`Swift`、`_Concurrency`、`_StringProcessing`、`_SwiftConcurrencyShims`）恒定并入，最后排序输出。

## `printRoot()` 的段落与 catch 契约

`printRoot()` 是一个普通函数壳：需要时先装 export filter scope（见下一节），再进入 builder 体 `printRootContents()`。段落顺序：

1. 文件头 `InterfaceHeaderBlock`：提案 [0008](../../../Evolutions/0008-interface-header-and-export-status-annotations.md)（接口头部与导出状态标注），只在设了 `interfaceHeaderInfo` 时出现，默认缺席。
2. imports。
3. 全局变量、全局函数。
4. 根类型。
5. 特化变体：`specializedChildren` 挂在各 `TypeDefinition` 上，indexer 对用户驱动的特化保持无知，所以这里全量走查 `allTypeDefinitions`。
6. 根协议。
7. Swift 声明的 `@objc` 协议（`indexer.objcProtocolDefinitions`），各自带着默认实现扩展；嵌套在类型里的打进 `extension 父类型 { … }`。
8. **嵌套**协议的 default-implementation 扩展块。extension 不能嵌进父体，只能在顶层补印；循环取的正是 `printsDefaultImplementationExtensionsAfterDeclaration` 排除掉的协议，与 printer 读同一个属性，所以每块只印一次。这个循环在提案 [0007](../../../Evolutions/0007-extension-container-dedup-and-default-impl-attribution.md)（extension 容器去重与默认实现归属）之前是死代码。列表在协议被索引之后才完整，所以这里先对协议调 `index(in:)` 再读。
9. 四桶 extension。`isAttachedToProtocolDefinition` 的已附着定义被过滤：它们跟在协议声明后面印，再印一次就是 issue #106 §5 报告的重复 `extension P` 块。
10. category 的 ObjC 协议遵循（`indexer.objcCategoryConformances`），每个 category 一个 `extension X: P {}`；类被 exported-only 过滤掉时跟着不打。

第 7 段、第 10 段与类头部的 ObjC 协议都只在单版本接口里打，diff 与 evolution 不打，ABI 快照也不记（提案 [0079](../../../Evolutions/0079-swift-declared-objc-protocols.md)，实现说明 [SwiftDeclaredObjCProtocols.md](../../SwiftDeclaredObjCProtocols.md)）。

`InterfaceHeaderBlock` 是独立组件：RuntimeViewer 这类按类型导出、不走 `printRoot` 的宿主可以单独拿它印文件头。

贯穿全部段落的契约是**逐定义 catch**：一个定义打印抛错只丢它自己，绝不空掉整块。历史上块级 catch 让一个旧 binary 的全部类型被抹白（来历见 [LeafMigrationRegressionFixes.md](../../LeafMigrationRegressionFixes.md)），现在由 `LegacyDyldInfoBindTests` 与 `corruptNestedChildDropsOnlyItself` 钉住。两个全局块例外地不带定义上下文：`printVariable` / `printFunction` 本身不抛，各自已经逐成员派发过失败事件，块级包裹只是保险带，失败按 `.definitionBlock` 降级报告。

只印几个条目时用 `printEntries(_:of:)`：同样的逐定义 catch 与导出过滤，配置了头部就先印头部，不印 import 与全局量。条目从哪来见 [`SwiftInterfaceEntryCatalog`](SwiftInterfaceEntryCatalog.md)。

## exported-only 过滤的接线

提案 [0016](../../../Evolutions/0016-exported-only-interface.md)（只印导出声明）。开关 `printExportedDeclarationsOnly` 或标记模式 `marksOptionalContent` 打开时，`printRoot()` 先用 `indexer.allTypeDefinitions` / `allProtocolDefinitions` 调 `printer.installExportFilterScope(types:protocols:)`，再进入 `printRootContents()`。每次打印都装一次，两次打印之间改了配置也能生效。

类型、协议、成员由 printer 自行裁决；扩展的「目标是不是本镜像内未导出的声明」只有 indexer 的表能回答（strip 过的镜像里未导出类型零符号），所以 scope 在这里装。两个全局块与 ObjC category conformance 块逐项问 `printer.exportFilterVisibility(excluded:)`：过滤掉的项普通打印时略过，标记模式下包进只在过滤关着时可见的区域（提案 [0083](../../../Evolutions/0083-exported-only-marking-mode.md)）。一个 category conformance 的协议全是本镜像未导出的 Swift 声明 `@objc` 协议时也被过滤，和 Swift 类型对未导出协议的遵循一样（提案 [0091](../../../Evolutions/0091-export-verdict-without-local-symbols.md)）；它还采纳了导出的或判不了的协议时整条保留。

**绕过 `printRoot` 的宿主要自己装 scope**，标记打印也一样，否则扩展一腿 fail-open。详见 [ExportedOnlyInterfaceFiltering.md](../../ExportedOnlyInterfaceFiltering.md)。

## 私有声明的源文件注释

提案 [0074](../../../Evolutions/0074-private-declaration-source-files.md)。printer 经 `setPrivateDeclarationSourceFileProvider(_:)` 拿 provider，不放进 `SwiftDeclarationPrintConfiguration`（它是 `Equatable`，放不进一个 provider），builder 本身不动。

打印点有五处：类型、协议、扩展的声明头，`renderMember` 里每种成员的第一行，以及 `printRootContents()` 的两个全局块。全局块是 `BlockList`，每行注释单独做一项，列表会在每项前换行。嵌套的类型与协议跟它的父定义比，打在哪一层都一样：`marksNestedDefinitions` 要求单独打印与从父定义里摘出来的逐字相同（`NestedDefinitionRegionContractTests` 有打开注释的变体）。也不跟名字里的上下文比：局部类型名字的上下文是声明它的函数，函数不打印在它上方。

## 注释结构标记

提案 [0084](../../../Evolutions/0084-comment-structure.md)。`marksCommentStructure` 打开时，每条注释包进 swift-semantic-string 的 `AnnotationRegion`，种类是 SwiftDeclarationRendering 在 `AnnotationRegion.Kind` 上扩展的常量，各段是 `AnnotationSegment`。每条注释的文字只在 `StructuredComment` 的工厂里写一次（见 [`StructuredComment`](../SwiftDeclarationRendering/StructuredComment.md)）：关着时打印成原来那一个 `.comment` 原子；打开时同一段文字拆成一个 `AnnotatedAtom` 的几片，分离时并回那一个原子，所以分离后与关着时逐个相同。

打印点经 printer 的 `comment(_:as:)` 或渲染配置的同名方法决定标不标，跨几行的区域（字段偏移与它的树、枚举 case 块、元组 Type Layout、条件 witness）由调用点用 `commentRegion(_:content:)` 包住。`printRoot()` 里的文件头由 `InterfaceHeaderBlock(_:marksCommentStructure:)` 标成 `note`，两个全局块照常经 printer 标记。漏标与写走样由 `CommentStructureContractTests` 抓（分离后与关着时的打印比较，并要求每个注释字节落在某个区域里），`CommentConstructionScanTests` 禁止 SwiftDeclarationRendering、SwiftPrinting、SwiftInterface、SwiftDeclaration 四个模块里再直接构造注释原子。

## 宏展开的折叠

提案 [0093](../../../Evolutions/0093-observable-macro-folding.md)（`@Observable` 折叠）与 [0095](../../../Evolutions/0095-observable-nested-expansion.md)（嵌套展开）。实现在打印器（`SwiftDeclarationPrinter+ObservableMacro.swift`），这里记它在 interface 上的效果，因为 builder 是它最常见的出口。

`@Observable` 展开的类默认按源码的样子打印：

- 类型头上一行 `@Observation.Observable`。
- 被跟踪的属性在它存储字段 `_x` 的位置印成 `var x: T`，字段的偏移与布局注释照旧；`declaredMember` 来源带上 computed `x` 的 vtable 与地址注释，`synthesized` 来源在上方加 note 写明是从哪个存储字段合成的。
- 宏不跟踪的存储 `var` 上方加一行 `@Observation.ObservationIgnored`，单独占一行、与声明同样缩进；property wrapper 的属性也各占一行，`lazy` 留在声明行。
- registrar、computed `x`、生成的方法与生成的 conformance 都不印。

`expandsMacros` 打开时逐字节回到折叠之前的样子。打印器每次打印从 `TypeDefinition.observableMacroExpansion` 算一份视图，接在字段块、两种成员排序、导出过滤、类型头与 `printExtensionDefinition` 上。`marksOptionalContent` 打开时两种形态都印，各自在 `SwiftVisibilityOption.expandsMacros` 的区域里，`VisibilityRegionProjectionTests` 对 fixture 的四个变体与进程内镜像验证投影。

给宿主做内联展开的两个入口：`printMacroExpansion(of:attachedTo:level:)` 用同一套逐字段、逐成员的渲染把展开单独印成一块；`printMacroExpansionParts(of:attachedTo:)` 按 Xcode 放 attached macro 展开的位置拆成几块，照宏自己的分层分两层：

- 展开 `@Observable` 得到每个被跟踪属性一块 `@Observation.ObservationTracked`（`.trackedPropertyAttribute`，放在折叠声明上方），加上闭合括号上方的成员块与下方的 conformance 块。
- 属性块的 `nestedExpansions` 给出这个属性在块里的 UTF-8 范围与展开它的分块，也就是 accessor 块加存储的 `.trackedProperty`，放在折叠声明下方。
- 两层的 `anchorKind` 都是那个折叠声明的区域。

两者里被跟踪属性的 computed `x` 与 accessor 块都照宏的写法印 `@storageRestrictions(initializes: _x) init`、`get`、`set` 三行（`init` 那一行与别处的 accessor 块共用 `AccessorBlockKeywords.InitAccessorLine`，提案 [0094](../../../Evolutions/0094-init-accessor-recovery.md)），不看镜像里还剩哪些 accessor（AppKit 剥光、SwiftUI 只剩 getter 的都有）。`marksAttachedMacros` 把宏属性包进 `AnnotationRegion.Kind.attachedMacro(_:)` 的区域、把每个被跟踪属性折叠出的声明包进 `attachedMacroTrackedProperty(_:named:)` 的区域，配合 `marksNestedDefinitions`，最内层的 `DefinitionRegion` 指明是哪个类型的宏。diff 与 evolution 渲染器不走这条路，始终印展开。

## 外挂数据源：`SwiftInterfaceBuilderExtraDataProvider`

外部数据源的注入缝，纯生命周期钩子：`Sendable` 加一个默认为空的 `setup()`。提案 [0015](../../../Evolutions/0015-type-name-resolver-role-split.md)（类型名解析角色拆分）之前它还继承 printer 的 resolver 协议，强迫所有 provider 都是类型名解析器。

「会不会回答 printer 查询」是正交能力：provider 按需另行声明 `SwiftPrinting` 的角色协议（`ModuleNameResolving` / `CImportedNameResolving` / `MovedTypeModuleResolving` / `OpaqueTypeResolving`，均 refine 空标记协议 `TypeNameResolving`），`addExtraDataProvider(_:)` 用 `as? any TypeNameResolving` 命中才把它转发给 printer。所以一个 resolver 型 provider 一头挂在 builder 的 prepare 生命周期上，一头挂在打印热路径上；只预热缓存之类的纯 setup 型 provider 也是合法形态。`removeAllExtraDataProviders()` 同时清掉 printer 上的 resolver。

两个已知实现：

- `SwiftTypeNameResolution` 的 `SwiftInterfaceBuilderTypeNameProvider`：经 SDK 解析类型名，跨模块，声明三个名字角色：`__C` 类型的模块归属与 Swift 名，以及被 SDK 搬过家的 Swift 类型现在的声明模块（见术语表 [moved type](../../../Glossary.md#moved-type搬家的类型_originallydefinedin)）。`SDKTypeNameResolutions` 决定开哪几样，只开搬家时 `setup()` 不生成任何模块接口。见 [SwiftTypeNameResolution.md](../SwiftTypeNameResolution.md)。
- 本模块的 `SwiftInterfaceBuilderOpaqueTypeProvider`：声明 `OpaqueTypeResolving`，见下一节。

## Opaque 返回类型 provider

把 `some P` 的占位还原成带 primary associated type 实参的完整拼写（`some Collection<Int> & Sendable`）。领域细节在两篇专文：[OpaqueReturnTypeResolution.md](../../OpaqueReturnTypeResolution.md)（descriptor 编码、anchor 与塌缩机制、字节级调试）与 [OpaquePrimaryAssociatedTypeAttribution.md](../../OpaquePrimaryAssociatedTypeAttribution.md)（提案 [0011](../../../Evolutions/0011-opaque-primary-associated-type-attribution.md) 的实现说明）。本节只给文件分工与几条代码里不显眼的规则。

**`SwiftInterfaceBuilderOpaqueTypeProvider`** 是入口，挂到 builder 上，printer 打印 `some` 返回类型时经 `opaqueType(forNode:index:spellingOptions:)` 回查。

- 最后一个参数是打印配置打开的拼写选项（`DemangleOptions.interfaceSpellingOptions` 里的 `useModuleSelectors` 与 `useExistentialAny`），交回的文字随之写成 `some Swift::Collection<Swift::Int>`、`some Swift.Sequence<any P>`；用来匹配协议事实的名字始终是 `opaqueTypeBuilderOnly` 的点号写法，协议名本身也只认模块选择器（提案 [0064](../../../Evolutions/0064-module-selectors.md) 与 [0092](../../../Evolutions/0092-existential-any.md)）。
- 从符号表定位 opaque type descriptor，把 generic requirements 拆成 superclass 项、协议项与 same-type 项。`some Base & P` 的父类排在组合最前，与编译器 `.swiftinterface` 同形；2026-09-18 之前 superclass 项被 `OpaqueType.requirements(in:)` 与 provider 双双丢弃，`some Base` 打成裸 `some`。
- 逐协议调用归属判定：anchor 直接命中 → refine 闭包 → 名字兜底。兜底四个条件缺一不可，宁可少一个实参也不捏造一个。
- 参数按坐标（深度 + 序号）定位而不是按位置。深度是 descriptor 自己层布局的最内一层（`GenericParameterDepthLayout.make(forOpaqueType:genericContext:in:)`，连 Debug 构建把属性的 opaque 类型挂上的匿名上下文一起数）。
- 没有运行时可见约束的参数（`some Sendable` / `some Any` / `some AnyObject`）返回 nil、渲染为裸 `some`，层数算不出时也一样。走不到的状态 `#log(.fault)` 加 debug 断言，读取失败与层数算不出 `#log(.error)`（见专文 §1.3、§1.4）。
- 实参与父类这类**完整类型**用去掉 `removeBoundGeneric` 的选项打印，并先剥掉关联类型的协议限定（`Node.strippingAssociatedTypeProtocolQualifiers()`，在 `SwiftDeclarationRendering`）。上游 `NodePrinter` 的 `*BuilderOnly` 选项是给类型名用的，直接拿来打类型会丢泛型实参、多出 `A.Probe.N.A` 这样的限定（专文 §2.3、§4.7）。

其余三个文件：

- **`OpaqueSameTypeConstraint`** / **`OpaqueDependentMemberProjection`**：从 requirement 节点里挖出来的单条 same-type 约束及其解析器。区分正向 pin `τ.Name == X` 与反向 pin `outer == τ.Name`，后者渲染期经 `SubstitutionMap` 回溯。
- **`ProtocolFactsResolver`**：按「可达 descriptor 优先、内置表兜底」的链条解析协议事实（自声明的 associated type 名、refine 闭包）。`refineClosureContainsAnchor` 对不完整闭包返回三态：命中、完整排除、`nil` 不可证。
- **`BuiltinStandardLibraryProtocolFacts`**：冻结的标准库协议表，是 **primary associated type 名单与顺序的唯一来源**（SE-0346 不留运行时痕迹），也是离线 bind-only 外部协议的兜底。没有 associated type 的协议也登记空条目，让归属能说「确定不附着」而不是降级。

## 依赖镜像：`SwiftInterfaceBuilderDependencies`

把「主 binary + 它的**直接**依赖」凑成一组，给 `SwiftInterfaceBuilderTypeNameProvider` 这类 provider 用；本模块里没有别的消费者，调用方是 SwiftSectionKit 的 `InterfaceRequest`。只取直接依赖是有意的：TypeIndexing 每个依赖模块生成一份 SourceKit 模块接口，代价随清单线性增长，OS framework 的传递闭包有几百个镜像，会把曾经让那个 target 不可用的全 SDK 生成带回来（提案 [0009](../../../Evolutions/0009-type-indexing-revival.md)）。真要传递闭包的调用方自己建 `.transitive` 的 `DependencyClosure`，交给 `init(closure:)`。

按 reader 分特化：

- `MachOFile` 版 `init(machO:searchPaths:eventHandlers:)` 经 `FileDependencyLocator` 解析（先精确 install path，再按名字排序匹配）；打不开的搜索路径走 `renderingDegraded` 事件，没挂 handler 时落到 `Dispatcher` 的 os_log 地板。
- `MachOImage` 版 `init(machO:)` 经 `InProcessDependencyLocator` 向 dyld 要已加载镜像，先把 load name 规整成 `MachOImage(name:)` 认的裸镜像名。
- `unresolvedLoadNames` 恰好是 `dependencies` 的补集，宿主能说出哪些镜像的归属会缺，而不是从空列表去猜。

`DependencyPath` 已被 MachODependencies 的 `DependencySearchPath` 取代（提案 [0017](../../../Evolutions/0017-macho-dependencies-module.md)，依赖解析拆成独立模块），标了 `deprecated`，只为源码兼容保留一个版本，经 `searchPath` 转换；接受它的 `init(machO:paths:eventHandlers:)` 同样已废弃。

## 契约与陷阱

- 先 `prepare()` 再 `printRoot()`；`prepare()` 里只有 provider 的 `setup()` 失败会降级，indexer 与模块收集失败都抛出。
- 顶层逐定义 catch，不要改回块级 catch。
- 绕过 `printRoot` 的宿主要自己调 `installExportFilterScope(types:protocols:)`。
- 源码层面的推断不要挂在 builder 上：RuntimeViewer 不经过 builder，挂在这里的推断在它那边永远是空的。推断写在定义的 `index(in:)`（见 [`SwiftDeclarationIndexer`](../SwiftIndexing/SwiftDeclarationIndexer.md#契约与陷阱)）。
- provider 要回答 printer 查询，就声明对应的角色协议；只实现 `SwiftInterfaceBuilderExtraDataProvider` 的 provider 只会被 `setup()`。

## 测试

| 套件（`Tests/SwiftInterfaceTests/`，另注明的除外） | 钉住什么 |
|---|---|
| `SwiftFixtureEndToEndTests` | SwiftFixture 的完整 interface |
| `LegacyDyldInfoBindTests`、`corruptNestedChildDropsOnlyItself`（SwiftIndexingTests） | 逐定义 catch：一个定义失败只丢它自己 |
| `ExportedOnlyInterfaceTests`、`ExportedOnlyLibraryEvolutionFixtureTests`、`VisibilityRegionProjectionTests` | exported-only 过滤与标记模式的投影 |
| `CommentStructureContractTests`、`CommentConstructionScanTests` | 注释结构标记不漏、不走样；不直接构造注释原子 |
| `NestedDefinitionRegionContractTests` | 嵌套定义的打印只经缩进依赖 level |
| `ObservableMacroInterfaceTests` | `@Observable` 的折叠与展开 |
| `InterfaceHeaderTests`、`SwiftDeclaredObjCProtocolInterfaceTests` | 文件头；Swift 声明的 `@objc` 协议与 category 遵循的段落 |
| `Opaque…Tests`（`OpaqueAttributionImageE2ETests`、`OpaqueParameterDepthTests` 等） | opaque 返回类型的归属、深度与约束渲染 |
| `SwiftInterfaceBuilderDependenciesTests` | 依赖镜像的解析与未解析清单 |

## 相关文档

- [SwiftInterface.md](../SwiftInterface.md)：所属模块的总结。
- [SwiftPrinting.md](../SwiftPrinting.md)、[`SwiftDeclarationPrinter`](../SwiftPrinting/SwiftDeclarationPrinter.md)：builder 驱动的打印器。
- [`SwiftDeclarationIndexer`](../SwiftIndexing/SwiftDeclarationIndexer.md)：builder 驱动的 indexer。
- [InterfaceHeaderAndExportStatusAnnotations.md](../../InterfaceHeaderAndExportStatusAnnotations.md)、[ExportedOnlyInterfaceFiltering.md](../../ExportedOnlyInterfaceFiltering.md)、[OpaqueReturnTypeResolution.md](../../OpaqueReturnTypeResolution.md)、[OpaquePrimaryAssociatedTypeAttribution.md](../../OpaquePrimaryAssociatedTypeAttribution.md)。
