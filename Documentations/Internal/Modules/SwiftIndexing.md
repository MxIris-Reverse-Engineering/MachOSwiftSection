# SwiftIndexing 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`SwiftIndexing/`](SwiftIndexing/) 目录下。

## 模块定位

SwiftIndexing 把**一个镜像**变成声明模型：从 Swift section 和符号索引里找出有哪些类型、协议、extension、全局声明，它们怎么嵌套、哪些 extension 属于谁，交给下游打印、比较、特化。入口只有 `SwiftDeclarationIndexer`。

它只做镜像级的一半。每个定义的成员、字段、`@objc` 事实，是定义第一次被打印时由它自己的 `index(in:)` 补上的，那部分在 `SwiftDeclaration` 的 `Indexing/`（[SwiftDeclaration.md](SwiftDeclaration.md)）。`SwiftPrinting` 与本模块平级、互不依赖，中间只隔着声明模型。

下游：`SwiftInterface`（`SwiftInterfaceBuilder` 持有 indexer）、`SwiftSpecialization`（`IndexerConformanceProvider` 从它读遵循关系与父类表）、`TypeRelationships`（从 `prepare()` 过的 indexer 建一个镜像的关系表）、`SwiftSectionKit` 的 `dump`（只在 `--emit-private-source-files` 时建一个，给 `SwiftPrivateDiscriminators` 提供候选名字），以及直接持有 indexer 的 RuntimeViewer。

## 从哪读起

1. 读 [`SwiftDeclarationIndexer`](SwiftIndexing/SwiftDeclarationIndexer.md) 的「用法与生命周期」：`prepare()` 的调用链就是整个模块的骨架。
2. 改某一类声明怎么被发现，去对应的 `index…()`；改一个声明内部的成员怎么读，去 `SwiftDeclaration` 的 `TypeDefinition+…` / `ExtensionDefinition+…`。
3. 写测试照 `Tests/SwiftIndexingTests/SwiftFixtureIndexingTests.swift`：对 SwiftFixture 建 indexer、按名字取定义、手动调 `index(in:)`。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 镜像索引 | `SwiftDeclarationIndexer.swift`、`SwiftDeclarationIndexConfiguration.swift`、`SymbolIndexStoreKind+TypeKind.swift` | 读 section 与符号，造定义、挂嵌套、从符号建 extension、合并同一源码容器 |
| 按镜像的惰性表 | `ClassInheritanceTable.swift`、`MangledNameTable.swift`、`ImageTableStorage.swift` | 本镜像每个类的父类、每个声明的 mangled 名；第一次用到才建，重新索引就换新 |
| ObjC 导入声明 | `SwiftDeclarationIndexer+ObjCImportedDefinitions.swift` | 镜像里的 ObjC 类、category、协议按 Swift 导入的样子，按需造定义 |
| 与 ObjC indexer 的衔接 | `ObjCClassHierarchy+ClassInfoChain.swift`、`ObjCSuppliedClass+SwiftClassesWithoutClassObjects.swift` | 把 MachOObjCSection 解析出的 info 链转成 `override` 还原用的类层级；把没有 class object 的 Swift 类交给 ObjC indexer |
| 事件处理器 | `SwiftIndexEventsHandlers.swift`、`SwiftIndexEventReporter.swift` | 三个现成的 `SwiftIndexEvents.Handler`：控制台、系统日志、给界面用的 `AsyncStream` |

## 重要类型

- [`SwiftDeclarationIndexer`](SwiftIndexing/SwiftDeclarationIndexer.md)：模块的全部入口。`prepare()` 一趟建好镜像级模型，`all…` 属性合并子 indexer，自己的生命周期决定镜像缓存的生命周期。
- `ClassInheritanceTable` 与 `MangledNameTable`（`package`）：indexer 上的两张惰性表，只说本镜像。要知道一个类的父类就读前者，不要另走一遍全部类：读一个父类要物化 class wrapper、demangle 一个名字。见 [`SwiftDeclarationIndexer`](SwiftIndexing/SwiftDeclarationIndexer.md#按镜像的惰性表)。
- `ObjCClassHierarchy.init(classInfoChain:categoryInfos:isAncestorChainComplete:)`：宿主自己实现 `ObjCClassHierarchyProviding`、手里有 MachOObjCSection 索引器时，用它把 `ObjCInterfaceIndexer.classInfoChain(forName:in:)` 解析出的 info 链转成类层级；祖先链完不完整由调用方判断，ObjC indexer 在跟不过去的父类处默默停下（提案 [0047](../../Evolutions/0047-objc-ancestor-override-recovery.md)）。原来这里还有现成的适配器 `ObjCInterfaceIndexerClassHierarchyProvider` 与登记入口 `registerObjCClassHierarchyProvider(_:)`，都没有调用方；ObjC 索引器改为只留记录、成员按需解析之后（RuntimeViewer 提案 `0127-index-memory-slimming`「索引瘦身」），适配器每问一个类都要现解析整条父类链，两者一起删除，本模块也不再依赖 `ObjCMetadataSource`。
- `ObjCSuppliedClass.swiftClassesWithoutClassObjects(in:)`：泛型类与 `__objc_stublist` 登记的类在 `__objc_classlist` 里没有 class object，由这里作为补充类交给 ObjC indexer（提案 [0078](../../Evolutions/0078-objc-classes-without-class-objects.md)）。
- `ConsoleEventHandler`：CLI 挂的处理器，**只写 stderr**（stdout 留给生成的 Swift / JSON，issue #102 里诊断混进 stdout 弄坏了一份 interface），用 `fputs` 而不是会抛 ObjC 异常的 `FileHandle.standardError.write(_:)`；`label` 区分并发索引的多个输入。
- `SwiftIndexEventReporter`：把事件转成适合界面显示的 `Report`，经 `AsyncStream` 交出。
- `OSLogEventHandler`：经 `os.Logger` 写系统日志。默认的 subsystem / category 是模块拆分前的名字，宿主按它们过滤日志，不要改。

## 关键契约

- **indexer 活多久，镜像缓存就活多久**：最后一个活着的 indexer deinit 才清缓存；用完即弃的调用方要把 indexer 留到输出完成。详见 [`SwiftDeclarationIndexer`](SwiftIndexing/SwiftDeclarationIndexer.md#用法与生命周期)。
- **镜像级索引不等于定义已索引**：读成员前定义要先 `index(in:)`。
- **分桶一律按结构相等的名字做 key**，不用打印名，打印名会丢 private discriminator。
- **源码层面的推断写在定义的 `index(in:)`，不挂在 `SwiftInterfaceBuilder` 上**：RuntimeViewer 不经过 builder。
- **事件只是事件**：索引里的降级都以 `SwiftIndexEvents.Payload` 发出，落到哪由宿主挂的处理器决定（[EventBasedDegradationReporting.md](../EventBasedDegradationReporting.md)）。

## 测试锚点

`Tests/SwiftIndexingTests/` 里与 indexer 直接相关的套件列在 [`SwiftDeclarationIndexer`](SwiftIndexing/SwiftDeclarationIndexer.md#测试)；`ConsoleEventHandlerLineTests` 钉住控制台行的格式与 label 位置。同目录的 `WrappedPropertyRecoveryTests`、`ObservableMacro…Tests`、`InitAccessorIndexingTests`、`LocalTypeDisplayNameTests` 测的是 `SwiftDeclaration` 里的逐定义索引。

## 相关文档

- [SwiftDeclaration.md](SwiftDeclaration.md)、[SwiftSymbols.md](SwiftSymbols.md)、[SwiftObjCInterop.md](SwiftObjCInterop.md)：本模块读写的模型、符号与 ObjC 事实。
- [ExtensionContainerUnification.md](../ExtensionContainerUnification.md)、[EventBasedDegradationReporting.md](../EventBasedDegradationReporting.md)、[ClassesWithoutClassObjects.md](../ClassesWithoutClassObjects.md)。
