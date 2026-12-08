# SwiftPrinting 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`SwiftPrinting/`](SwiftPrinting/) 目录下。

## 模块定位

SwiftPrinting 把 `SwiftDeclaration` 的声明模型渲染成 Swift 源码形态的 `SemanticString`：interface 的每一个类型、协议、extension 与成员都从这里印出来。入口类型是 `SwiftDeclarationPrinter<MachO: MachOFieldLayoutRenderable>`，以 `@_spi(Support)` 公开；`SwiftInterface` 的三个 builder 与 RuntimeViewer 直接持有它；`SwiftSectionKit` 的 `interface` 请求经 `SwiftInterfaceBuilder` 用它。

它和 `SwiftIndexing` 平级、互不依赖，中间隔着声明模型（[SwiftDeclaration.md](SwiftDeclaration.md)）。它在 `SwiftDeclarationRendering` 之上：字段偏移、类型布局、opaque 类型改写、`StructuredComment` 这些 dump 与 interface 共用的注释引擎在下面那层，本模块负责把它们排进声明里。打印器回答的是二进制不直接记录的「源码会怎么写」（`class` 与 `static`、宏折叠、property wrapper、协议要求的位置），这些事实大多在索引期算进了模型，打印器按配置挑一种写法印出来。

不在这里的：多行类型折行（`MultilineTypeFormatting`，在 SwiftDeclarationRendering，[0102](../../Evolutions/0102-multiline-type-formatting.md)）；diff 专用的无 body 头部（SwiftInterface 的 `SwiftDeclarationPrinter+DiffRendering`）；整镜像编排 `printRoot()`（`SwiftInterfaceBuilder`）。

## 从哪读起

1. 读 [`SwiftDeclarationPrinter`](SwiftPrinting/SwiftDeclarationPrinter.md) 的「用法与生命周期」：打印一个 `TypeDefinition` 的调用链就是整个模块的骨架。
2. 改某个成员或类型的写法，顺着调用链落到 [`NodePrintable`](SwiftPrinting/NodePrintable.md) 的哪一层；加一个开关，先读 [`SwiftDeclarationPrintConfiguration`](SwiftPrinting/SwiftDeclarationPrintConfiguration.md) 的三种选项。
3. 写测试照 `Tests/SwiftPrintingTests/NodePrinterTests.swift`（直接从 mangled 名打印一个成员）或 `Tests/SwiftInterfaceTests/` 里对 SwiftFixture 打印整份 interface 的套件。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 定义级打印 | `SwiftDeclarationPrinter.swift`、`+Headers`、`+Members`、`ProtocolRequirementPartition`、`InterfaceHeader` | 定义的入口、头部、字段与成员循环、事件 |
| 源码形态的还原 | `+PropertyWrapperSynthesis`、`+ObservableMacro`、`MacroExpansionPart`、`+RawLayoutBuiltinStorage` | 把模型里已有的事实换成源码的写法 |
| 节点打印器 | `NodePrintables/`、`NodePrinter/` | 把 `Node` 树按层印成 interface 写法 |
| 类型名解析 | `NodePrintables/TypeNameResolving`、`CImportedTypeNameSpelling`、`CImportedTypeSwiftNameTable` | 按角色分的 resolver 与 C 导入类型的两个名字 |
| 配置与标记 | `SwiftDeclarationPrintConfiguration*`、`+VisibilityRegions`、`+DefinitionRegions`、`AnnotationRegionKind+*`、`SemanticExtensions/` | 全部开关，以及给宿主的区域标记 |
| 导出过滤 | `+ExportFilter` | 只打印镜像导出的声明，或标出过滤会删掉什么 |
| ObjC 一侧 | `+ObjCProtocols`、`+ObjCImportedDefinitions`、`+ObjCImplementation`、`ObjCImplementingSwiftMembers`、`ObjCRefinedForSwiftMember` | `@objc` 协议、ObjC 声明按 Swift 导入的样子、`@objc @implementation` |

## 重要类型

- [`SwiftDeclarationPrinter`](SwiftPrinting/SwiftDeclarationPrinter.md)：模块入口。每个镜像一个，`Sendable`，可被多个任务同时调用；也是节点打印器唯一的 `NodePrintableDelegate`。
- [`SwiftDeclarationPrintConfiguration`](SwiftPrinting/SwiftDeclarationPrintConfiguration.md)：决定印不印、怎么拼写、给宿主做哪些标记的全部开关。
- [`NodePrintable`](SwiftPrinting/NodePrintable.md)：按层拆开的节点打印协议，与 `TypeNodePrinter`、`FunctionNodePrinter`、`VariableNodePrinter`、`SubscriptNodePrinter` 四个具体打印器。
- `TypeNameResolving` 与四个角色协议：宿主向打印器提供模块名、C 名到 Swift 名、搬家类型的模块、opaque 类型约束的接口，注册时按角色分桶（[0015](../../Evolutions/0015-type-name-resolver-role-split.md)）。
- `MacroExpansionPart`：`printMacroExpansionParts(of:attachedTo:)` 的返回值，一块宏展开及它在折叠形态里的位置，供宿主做内联展开。
- `InterfaceHeaderInfo` / `InterfaceHeaderBlock`：interface 文件头注释块，默认不带日期以保持快照稳定。

## 关键契约

- **错误契约按层级反转**：定义内字段失败让整个类型失败；成员和每个嵌套定义各自兜错，只丢自己；失败只走事件，不写进程流。见 [错误契约按层级反转](SwiftPrinting/SwiftDeclarationPrinter.md#错误契约按层级反转)。
- **nested definition 的打印只能通过缩进依赖 `level`**，否则宿主从父定义里取不出与单独打印一致的子定义。见 [对应小节](SwiftPrinting/SwiftDeclarationPrinter.md#nested-definition-的打印只能通过缩进依赖-level)。
- **带模块的名字不许当文本写**，一律作为节点经类型打印器印出。见 [对应小节](SwiftPrinting/SwiftDeclarationPrinter.md#带模块的名字不许当文本写)。
- **注释一律用 `StructuredComment` 构造、经 `comment(_:as:)` 印出**。见 [对应小节](SwiftPrinting/SwiftDeclarationPrinter.md#注释一律用-structuredcomment)。
- **打印不写定义**，这是并发打印成立的前提。见 [对应小节](SwiftPrinting/SwiftDeclarationPrinter.md#打印不写定义)。
- **交给节点打印器的节点要活过整次打印**：片段按节点身份缓存。见 [`NodePrintable`](SwiftPrinting/NodePrintable.md#按节点身份缓存片段)。
- **新的「印不印」选项要进 `SwiftVisibilityOption` 并走 `optionalContent`**，否则标记模式投影不回原样。见 [`SwiftDeclarationPrintConfiguration`](SwiftPrinting/SwiftDeclarationPrintConfiguration.md#决定印不印的选项)。

## 测试锚点

`Tests/SwiftPrintingTests/` 测节点打印器、并发打印与布局 provider 的复用；打印器在整份 interface 上的契约测试在 `Tests/SwiftInterfaceTests/`。各套件钉住什么列在三篇类型文档的「测试」一节：[`SwiftDeclarationPrinter`](SwiftPrinting/SwiftDeclarationPrinter.md#测试)、[`SwiftDeclarationPrintConfiguration`](SwiftPrinting/SwiftDeclarationPrintConfiguration.md#测试)、[`NodePrintable`](SwiftPrinting/NodePrintable.md#测试)。整体输出由 `SwiftFixtureInterfaceSnapshotTests` 的快照钉住，大改后还要跑渲染 A/B 验证（[SystemFrameworkRenderingVerification.md](../SystemFrameworkRenderingVerification.md)）。

## 相关文档

- [SwiftInterface.md](SwiftInterface.md)、[SwiftDeclaration.md](SwiftDeclaration.md)：持有打印器的编排层，与打印器读的模型。
- [FieldLayoutRendererReaderSpecialization.md](../FieldLayoutRendererReaderSpecialization.md)、[PrinterNodeKindParity.md](../PrinterNodeKindParity.md)、[ClassMemberKeywordRecovery.md](../ClassMemberKeywordRecovery.md)、[ExportedOnlyInterfaceFiltering.md](../ExportedOnlyInterfaceFiltering.md)、[EventBasedDegradationReporting.md](../EventBasedDegradationReporting.md)。
- 术语表 [marking mode](../../Glossary.md)。
