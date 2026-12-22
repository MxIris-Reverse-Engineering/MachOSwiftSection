# `SwiftDeclarationPrinter`

> 类型参考文档（type reference），属于 [SwiftPrinting 模块](../SwiftPrinting.md)，随代码维护。读者：维护者。
> 文件：`Sources/Output/SwiftPrinting/SwiftDeclarationPrinter.swift` 与同目录下的 `SwiftDeclarationPrinter+*.swift`，以及它直接使用的 `ProtocolRequirementPartition.swift`、`InterfaceHeader.swift`、`MacroExpansionPart.swift`、`CImportedTypeSwiftNameTable.swift`、`CImportedTypeNameSpelling.swift`、`ObjCImplementingSwiftMembers.swift`、`ObjCRefinedForSwiftMember.swift`、`NodePrintables/TypeNameResolving.swift`。

## 它是什么

`SwiftDeclarationPrinter<MachO: MachOFieldLayoutRenderable>` 把声明模型里的一个定义印成 Swift 源码形态的 `SemanticString`：类型、协议、extension、ObjC 导入的声明，以及它们的成员。以 `@_spi(Support)` 公开；`SwiftInterface` 的三个 builder 与 RuntimeViewer 直接持有它；`SwiftSectionKit` 的 `interface` 请求经 `SwiftInterfaceBuilder` 用它。

泛型参数 `MachO` 决定字段注释引擎走哪条路：进程内读运行时 metadata，离线走 SwiftLayout 的静态布局（[FieldLayoutRendererReaderSpecialization.md](../../FieldLayoutRendererReaderSpecialization.md)）。打印器本身不做新的推断：要印的事实大多在索引期算进了模型，它负责按配置挑写法、排版、发事件。

## 用法与生命周期

```swift
let printer = SwiftDeclarationPrinter(
    configuration: configuration,
    eventHandlers: [ConsoleEventHandler()],
    in: machO
)
printer.addTypeNameResolver(typeNameProvider)
printer.installExportFilterScope(
    types: indexer.allTypeDefinitions.values,
    protocols: indexer.allProtocolDefinitions.values
)

let printed = try await printer.printTypeDefinition(typeDefinition)
```

一个打印器服务一个镜像，可以长期持有、反复打印；配置在两次打印之间用 `updateConfiguration(_:)` 换。`SwiftDiffableInterfaceRenderer` 这类已经持有 indexer 事件分发器的调用方用 `package` 的 `init(configuration:eventDispatcher:in:)`，索引与打印的事件落到同一组处理器。

打印一个 `TypeDefinition` 的调用链：

```text
printTypeDefinition(_:level:displayParentName:)
├─ exportFilterVisibility(excluded: isExcludedByExportFilter(_:))   // filtered: empty, no events
└─ LargeStackTaskExecution.run
   └─ printIncludedTypeDefinition
      ├─ dispatch definitionPrintStarted
      ├─ typeDefinition.index(in:)                 // a definition indexes itself on first print
      ├─ local-type note, private source-file comments
      ├─ TypeAttributeInferrer().infer(for:)       // kept local
      ├─ @Observable / @_rawLayout attribute lines
      ├─ typeDefinition.materializedTypeContext(in:)   // once per print
      ├─ DeclarationBlock header: renderTypeDeclarationHeader(for:…)
      └─ body
         ├─ for each nested child: printCatchedThrowing
         │  └─ NestedDeclaration → nestedDefinition(named:printing:)
         │     └─ printTypeDefinition(child, level: level + 1)
         ├─ renderModelFields → modelFieldBlock → FieldLayoutRenderer
         └─ printDefinition → printDefinitionContents
            └─ printMembersByCategory / printMembersByOffset
               └─ renderMember → printFunction / printVariable / printSubscript
                  └─ Semantic…NodePrinter.printRoot(node)   // see NodePrintable
      dispatch definitionPrintCompleted
```

协议走 `printProtocolDefinition`，extension 走 `printExtensionDefinition`，形状相同。

## 入口与状态

公开入口有两组。定义级的 `printTypeDefinition`、`printProtocolDefinition`、`printExtensionDefinition`、`printDefinition`（以及 ObjC 一侧的几个）各自包一层 `LargeStackTaskExecution.run`：RuntimeViewer 按类型逐个导出时绕过了 `printRoot`，没有这层就每打印一个符号跳一次线程（[LargeStackTaskExecutorAdoption.md](../../LargeStackTaskExecutorAdoption.md)）。从 `printRoot` 或父定义的循环进来时已经在执行器上，这层不做事。成员级的 `printVariable` / `printFunction` / `printSubscript` / `printType` 吞掉错误并发事件，`printThrowing…` 那组把错误抛给调用方，diff 渲染器按需挑用。

导出过滤在发 start 事件**之前**判，所以被滤掉的定义不会留下一个没有配对的 `definitionPrintStarted`；协议的 materialize 会抛错，所以放在 start 事件**之后**，失败时调用方发的 `definitionPrintFailed` 才有配对。事件的 `PrintingContext` 用 `DefinitionName.name`（带模块的全名），不用描述符上的裸名，否则 start 与 failure 两个事件对不上同一个协议。

所有可变状态（配置、resolver 表、导出过滤范围、几份按需建的缓存）都在 `@Mutex` 后面，打印器是 `Sendable` 的。缓存三份：静态布局 provider（只有 `MachOFile` 读者在开了布局类选项时才建，配置换了也只在 provider 的输入变了时才丢弃，见 [`SwiftDeclarationPrintConfiguration`](SwiftDeclarationPrintConfiguration.md#用法与生命周期)）、`__swift5_builtin` 查表、本镜像 C 导入类型的 Swift 名字表。`typeDemangleResolver` 是一个回到本打印器类型打印器的闭包，交给 `DeclarationRenderConfiguration`，所以 SwiftDeclarationRendering 印出的字段类型与布局注释里的类型名，和声明里的写法是同一套。

## 声明头与字段

`+Headers` 从描述符直接印**未绑定**的 interface 头部，不经 SwiftDump 的 dumper；dump 那一侧保留自己带地址、可绑定泛型的头部，两条路是故意分开的。diff 专用的无 body 头部在 SwiftInterface 的 `SwiftDeclarationPrinter+DiffRendering`，要和这里的头部保持同步。特化出来的定义例外：`boundTypeNode(of:)` 让头部印 `Box<Int>` 而不是 `Box<A> where …`，在进程内取运行时 metadata，离线取 instantiation 的名字（[OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md)）。

`ProtocolRequirementPartition` 把协议的 requirement signature 一次分好，头部的继承子句、`where` 子句和每行 `associatedtype` 读同一份划分：每条要求恰好落在一处、用词相同，两种 `ProtocolRequirementPlacement` 说的是同一组要求。只有恰好是 `Self.Item` 的 conformance / superclass / layout 要求进 `Item` 的继承子句；编译器自己的打印器把 `Self.Child.Leaf: Hashable` 写成 `associatedtype Leaf: Hashable`，是更强的要求，这里不照抄（[0073-protocol-requirement-placement](../../../Evolutions/0073-protocol-requirement-placement.md)）。

字段由 `renderModelFields` 经 `modelFieldBlock` 印出，偏移、布局注释交给 SwiftDeclarationRendering 的 `FieldLayoutRenderer`；特化的定义把字段里的泛型参数换成实参。`+Members` 的 `printField` / `printEnumCase` 是单个字段的入口，diff 渲染器要逐行加 `+` / `-` 时用它们。

`InterfaceHeaderInfo` 是文件头注释块（`InterfaceHeaderBlock`）的纯值输入，`generatedDate` 默认没有：有日期就破坏快照与基线的逐字节稳定（[InterfaceHeaderAndExportStatusAnnotations.md](../../InterfaceHeaderAndExportStatusAnnotations.md)）。

## 源码形态的还原

这几处都是「模型里已有事实，打印时换一种读法」，每次打印现算，不存回定义：

- **property wrapper**（`+PropertyWrapperSynthesis`）：按 `TypeDefinition.wrappedProperties` 藏掉 `_x` / `$x`，给 `x` 加 `@Wrapper`；`x` 的 accessor 被 strip 时在 `_x` 的位置合成它的声明（[0041-interface-hides-compiler-synthesized-members](../../../Evolutions/0041-interface-hides-compiler-synthesized-members.md)）。dump 不受影响。
- **`@Observable` 折叠**（`+ObservableMacro`）：每次打印从 `TypeDefinition.observableMacroExpansion` 算一份 `ObservableMacroFolding`，接在字段块、两种成员排序、导出过滤与 extension 入口上；`printMacroExpansion(of:attachedTo:level:)` 与 `printMacroExpansionParts(of:attachedTo:)`（返回 `MacroExpansionPart`）给宿主做内联展开。行为细节已在 [SwiftInterface.md](../SwiftInterface.md)「子系统 1」写全，提案 [0093](../../../Evolutions/0093-observable-macro-folding.md)、[0095](../../../Evolutions/0095-observable-nested-expansion.md)。
- **`@_rawLayout`**（`+RawLayoutBuiltinStorage`）：`like:` 写法留下一个人工字段，其余写法只留 `__swift5_builtin` 描述符，从那里印 `size:alignment:` 并加 note（[0040-raw-layout-artificial-field-handling](../../../Evolutions/0040-raw-layout-artificial-field-handling.md)）。
- **class 的 vtable 成员**按槽号排在最前（`OrderedMember.vtableOrdered`），其余按类别分组（[DescriptorOnlyVTableMembers.md](../../DescriptorOnlyVTableMembers.md)）。
- **类型头上的 `@objc(Name)`**：源码给类改过 ObjC 运行时名字时印出（[CustomObjCClassNames.md](../../CustomObjCClassNames.md)）。

## 类型名解析

打印器向外要的信息只有四类，各是一个角色协议，都 refine 空标记协议 `TypeNameResolving`：`ModuleNameResolving`（`__C.NSString` 的真实模块）、`CImportedNameResolving`（C 名到 Swift 名，按 `CImportedTypeNameCategory` 分：`NSObject` 类与协议同名，只有协议改了名）、`MovedTypeModuleResolving`（`@_originallyDefinedIn` 搬过家的类型现在的模块，[0107-moved-swift-type-modules](../../../Evolutions/0107-moved-swift-type-modules.md)）、`OpaqueTypeResolving`。`addTypeNameResolver(_:)` 注册时按角色分桶，打印热路径上不做协议 cast；角色协议故意没有默认实现，签名漂移时实现方编译失败，而不是悄悄断开（[0015-type-name-resolver-role-split](../../../Evolutions/0015-type-name-resolver-role-split.md)）。节点打印器那一侧只看见 `NodePrintableDelegate`，唯一实现者就是本类型。

C 导入类型有两个名字：描述符上是 Swift 用的名字，所有 mangled 引用里是 C 名。`CImportedTypeSwiftNameTable` 从本镜像自己的 C 导入描述符建出「C 名 → Swift 名」的表，不需要 SDK，私有框架也适用；作为成员导入的类型（`NSAttributedString.Key`）描述符里只剩叶子名，这种名字不信。importer 为 `NS_ERROR_ENUM` 合成的错误结构体在 mangling 里借枚举名包成 `relatedEntityDeclName`（`related decl 'e' for CKErrorCode`），表里记它描述符的名字（`CKError`）；拼 C 名或表里没有时，类型打印器照 Demangling 打印器写出整个 `related decl …`。用哪个名字由配置的 `cImportedTypeNameSpelling` 决定（[0106](../../../Evolutions/0106-c-imported-type-name-spelling.md)、[0109](../../../Evolutions/0109-consistent-c-imported-type-spelling.md)）。

## 导出过滤

类型与协议按模型上构造时就定好的 `exportStatus.isDefinitelyNotExported` 判，`nil` 的结论一律保留。extension 没有自己的描述符符号：它的目标或遵循的协议是本镜像里明确未导出的声明时才滤掉。这要靠宿主先装好 `installExportFilterScope(types:protocols:)`（`ExportFilterScope`），因为剥过符号的镜像里未导出类型连一个符号都没有，从符号表推不出「这个类型在本镜像里」；没装范围时 extension 全部保留。被过滤清空的非 conformance extension 要等 `index(in:)` 后才知道成员，所以这条判据（`isEmptiedByExportFilter`）在 start 事件之后判，仍然发配对的 completion。

`override` 与 `@objc` 成员不标 `// not exported`，也不被过滤：它们分别经父类的 dispatch thunk 和 `objc_msgSend` 链接，自己往往一个导出符号都没有。标记模式下被滤掉的内容照印，只在过滤关着时可见（`exportFilterVisibility(excluded:)`）。细节与已知降级见 [ExportedOnlyInterfaceFiltering.md](../../ExportedOnlyInterfaceFiltering.md)，过滤进入标记模式见 [0083-exported-only-marking-mode](../../../Evolutions/0083-exported-only-marking-mode.md)。

## ObjC 一侧

- `+ObjCProtocols`：Swift 声明的 `@objc` 协议（`ObjCProtocolDefinition`）与 category 上的 ObjC 协议遵循，模型侧见 [SwiftDeclaredObjCProtocols.md](../../SwiftDeclaredObjCProtocols.md)。
- `+ObjCImplementation`：`@objc @implementation` 类的存储属性用 ivar 表里的真实偏移，没有成员定义代表的 ivar 从 ivar 表补印（[ObjCImplementationClassRecognition.md](../../ObjCImplementationClassRecognition.md)）。
- `+ObjCImportedDefinitions`：ObjC 类、category、协议按 Swift 导入的样子打印；有 Swift 实现的类印成它的 Swift 一侧（[0090](../../../Evolutions/0090-objc-imported-declarations.md)、[0096](../../../Evolutions/0096-swift-first-imported-declarations.md)）。ObjC 成员与 Swift 成员的配对由 `ObjCImplementingSwiftMembers` 在打印时做，三档依次是索引期按符号的配对、索引期按名字的 override 配对、这里按名字的配对，模型不记录。`objcMembersRefinedForSwift(in:)` 给出头文件可能标了 `NS_REFINED_FOR_SWIFT` 的成员（`ObjCRefinedForSwiftMember`）。
- 成员上的 `@objc`、`override`、`class`、`final` 一律经 `resolvedObjCMemberFacts(trustingSelectorNameEvidence:)` 读，裁决取自配置的 `infersObjCOverridesFromSelectorNames`，整组关键字一起变（[ObjCMemberRecovery.md](../../ObjCMemberRecovery.md)）。

## 契约与陷阱

### 错误契约按层级反转

- **定义内部，字段失败就整个类型失败**：`renderModelFields` 不吞错，字段的记录读取、注释渲染或类型打印抛错时整个类型的打印抛错，而不是留一行空的。diff 渲染器自己用 `printField` / `printEnumCase` 逐个兜。成员是另一回事：`renderMember` 调的是吞错版的 `printFunction` 等，一个成员失败只丢它自己并发 `definitionPrintFailed`。
- **顶层与嵌套循环，按定义兜**：`printIncludedTypeDefinition` 的两个子定义循环、`printExtensionBodyContents` 与协议尾随的默认实现 extension，每个子项都单独包在 `printCatchedThrowing` 里。曾经子定义的错误逃到外层，顶层的 catch 把整个父类型丢了；更早还有一个块级 catch 把一个老二进制 interface 里的所有类型清空。
- **失败只走事件，绝不写进程流**：`printCatchedThrowing` 的 dispatcher 是必填参数，没有定义身份时报成 `renderingDegraded`。`interface` / `dump` 的产物在 stdout 上，库往那里写会混进生成的 Swift（issue #102：一次运行丢了 8,375 个定义却一个失败事件都没有）。

### nested definition 的打印只能通过缩进依赖 `level`

`marksNestedDefinitions` 的契约是：父定义在 `level` 1 打印、冻结后取出深度为 `d` 的区域，去掉 `d + 1` 层缩进，等于该定义单独打印的结果，文本、span、标识符都一样。所以子定义的打印除了缩进不能读 `level`：写死的层级、或某个渲染器没按给定缩进起行，都会悄悄破坏宿主（RuntimeViewer）的取出。同理，嵌套定义上方的私有源文件注释按 `parent` 判断该不该省略，而不是按打印时的上下文，单独打印与从父定义里取出才一致。

### 带模块的名字不许当文本写

任何类型名都作为节点经类型打印器或调用方的 `DemangleResolver` 印出，不拼 `"Swift.Copyable"` 或 `module + "." + name`：SE-0491 的模块选择器（`Swift::Int`，[0064-module-selectors](../../../Evolutions/0064-module-selectors.md)）和存在类型的 `any`（默认开，[0092-existential-any](../../../Evolutions/0092-existential-any.md)）只有这样才能到达每个名字。交给上游 `NodePrinter` 或 opaque resolver 去拼的名字带上 `spellingOptions`；固定预设（`.default`、`.interface`）两样都不带。已经写了关键字的位置（`any P.Type`、`any P<Int>`）怎么处理见 [`NodePrintable`](NodePrintable.md#委托给上游与拼写选项)。查表用的 key 是例外，保持点号与固定预设。

### 注释一律用 `StructuredComment`

interface 印的每条注释都由 SwiftDeclarationRendering 的 `StructuredComment` 工厂构造，再经 `comment(_:as:)`（带 `AnnotationRegion.Kind`）印出。直接写 `Comment(` / `InlineComment(` 能印对，但不带结构，标记注释结构的宿主会把它画成一行没有标签的文本；绕过 `comment(_:as:)` 直接 append 则不进任何区域（[0084-comment-structure](../../../Evolutions/0084-comment-structure.md)）。

### 打印不写定义

类型级属性每次打印推断成局部变量，materialize 的结果用局部变量往下传，`ObservableMacroFolding`、`SynthesizedPropertyWrapperMembers` 都是每次现算。正因为打印不写定义、而 `index(in:)` 只在锁后跑一次，`MachOImage` 读者下，一个打印器可以被多个任务同时调用，包括同时打印同一个定义、或一个类型和它的嵌套类型（[0066-concurrent-definition-printing](../../../Evolutions/0066-concurrent-definition-printing.md)）。不要往定义上缓存打印状态，也不要在索引里加 `await`。`MachOFile` 读者还没有按这些检查验证过并行打印。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `SwiftPrintingTests/ConcurrentDefinitionPrintingTests` | 多任务打印与串行打印逐字节相同，含同一定义、父子同时打印；CI 还在单线程协作池上重跑一遍 |
| `SwiftInterfaceTests/PrintFailureEventTests` | `droppedNestedChildDispatchesAPrintFailureEvent`（嵌套子定义失败只丢自己并发事件）、`protocolStartEventUsesTheQualifiedNameLikeEveryOtherContext`、`catchWithoutDefinitionIdentityReportsDegradation`、`libraryModulesWriteToNoProcessStream`（源码扫描，库不写进程流） |
| `SwiftInterfaceTests/DiffRendererHeaderFailureTests` | 头部印不出时 diff 渲染器丢掉整个声明 |
| `SwiftInterfaceTests/NestedDefinitionRegionContractTests` | 嵌套定义取出后等于单独打印 |
| `SwiftInterfaceTests/CommentConstructionScanTests` | 扫 SwiftDeclarationRendering、SwiftPrinting、SwiftInterface、SwiftDeclaration 的源码，找不经 `StructuredComment` 构造的注释 |
| `SwiftInterfaceTests/CommentStructureContractTests` | 标记后分离出的字符串等于不标记的打印，每条注释都在区域里 |
| `SwiftInterfaceTests/ModuleSelectorInterfaceTests.noNameKeepsItsDottedQualification` | 打开模块选择器后，整份 interface 里没有手写的点号限定名 |
| `SwiftInterfaceTests/ExportedOnlyInterfaceTests`、`ExportedOnlyLibraryEvolutionFixtureTests`、`ExportStatusAnnotationTests` | 导出过滤与标注的各条判据，含 `thunkExportedObjCAndOverrideMembersAreKept` |
| `SwiftInterfaceTests/ObservableMacroInterfaceTests`、`PropertyWrapperSynthesizedMemberTests`、`StrippedWrappedPropertyRenderingTests`、`RawLayoutBuiltinDescriptorRenderingTests` | 源码形态的还原 |
| `SwiftInterfaceTests/CImportedTypeNameSpellingTests`、`MovedTypeModuleTests` | 类型名解析 |
| `SwiftInterfaceTests/ObjCImportedDefinitionTests`、`ObjCImplementationClassRecognitionTests`、`SwiftDeclaredObjCProtocolInterfaceTests` | ObjC 一侧的打印 |
| `SwiftInterfaceTests/Snapshots/SwiftFixtureInterfaceSnapshotTests` | SwiftFixture 的整份 interface 快照 |

大改之后还要跑渲染 A/B 验证：真实系统框架上三条读取路径的 `dump` 与 `interface` 逐字节相同（[SystemFrameworkRenderingVerification.md](../../SystemFrameworkRenderingVerification.md)）。

## 相关文档

- [SwiftPrinting.md](../SwiftPrinting.md)：所属模块的总结。
- [`SwiftDeclarationPrintConfiguration`](SwiftDeclarationPrintConfiguration.md)、[`NodePrintable`](NodePrintable.md)：本类型的开关与它建的节点打印器。
- [SwiftInterface.md](../SwiftInterface.md)：持有打印器的编排层。
- [SwiftDeclaration.md](../SwiftDeclaration.md)：打印器读的模型，以及「每个定义只索引一次」的锁。
- [EventBasedDegradationReporting.md](../../EventBasedDegradationReporting.md)、[OpaqueReturnTypeResolution.md](../../OpaqueReturnTypeResolution.md)、[ExportedOnlyInterfaceFiltering.md](../../ExportedOnlyInterfaceFiltering.md)、[InterfaceHeaderAndExportStatusAnnotations.md](../../InterfaceHeaderAndExportStatusAnnotations.md)。
- 演进提案：[0014](../../../Evolutions/0014-unify-interface-renderers.md) 统一 diff / evolution 渲染器 · [0016](../../../Evolutions/0016-exported-only-interface.md) 只打印导出声明 · [0062](../../../Evolutions/0062-local-type-context-names.md) local type 的上下文名 · [0074](../../../Evolutions/0074-private-declaration-source-files.md) 私有声明的源文件注释。
