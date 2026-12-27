# SwiftSymbols 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`SwiftSymbols/`](SwiftSymbols/) 目录下。
> 2026-11 之前本模块叫 `MachOSymbols`，符号表与采集也在这里；与语言无关的那一半已迁到 MachOKitExtensions 的同名模块 `MachOSymbols`，本模块只留 Swift 部分（MachOKitExtensions 提案 move-macho-infrastructure-modules）。

## 模块定位

SwiftSymbols 是 **Swift 符号索引**层：在 MachOKitExtensions `MachOSymbols` 的一趟采集上取出一个镜像的 Swift 符号，把每个 Swift 符号 demangle 成节点树存起来，按成员、类型、witness、thunk 归类，供上层按偏移、按名字、按类型成员反查。入口类型是 `SwiftSymbolIndexStore`。

与语言无关的底层——16 字节的紧凑符号表、按偏移分桶、符号值到偏移的换算、对符号表与导出表的单趟采集（`SymbolSweep`）、语言判断与注册（`SymbolLanguage`、`SymbolLanguageRegistry`）——在 MachOKitExtensions 的 `MachOSymbols` 里，说明见它的 [SymbolIndex.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/SymbolIndex.md)。那边还有一个只收 C 与 C++ 名字的 `SymbolIndexStore`；它与本模块的 `SwiftSymbolIndexStore` 查询方法同名，但互不相干（见「关键契约」）。

它坐在 ABI 模型**上面一层**。`MachOSwiftSection` 够不到它（提案 [0018](../../Evolutions/0018-self-contained-abi-layer.md)，ABI 层自包含）：描述符只暴露实现偏移，把偏移归属到符号名是 `SwiftInspection` 的事。符号的值类型（`Symbol` / `Symbols` / `SymbolOrElement`）住在 MachOKitExtensions 的 `MachOResolving`，本模块只给它们补上查询。

模块另外托管一个跟符号无关的东西：`LargeStackTaskExecution`，库入口用来把整个调用链搬到大栈执行器上的开关。它放这儿是因为 demangler 是它唯一的服务对象。

## 从哪读起

1. 读 [`SwiftSymbolIndexStore`](SwiftSymbols/SwiftSymbolIndexStore.md) 的「建索引分两段」：`storage(in:)` → `buildSymbolTableStage(for:)`（`SymbolSweep` 采集）→ 第一次要树的查询触发 `Storage.demangledIndex` → `buildDemangledIndex(...)`（`DemanglingWave` 并行 demangle，建索引的线程按行驻留、分类）。
2. 改成员怎么归类，去 `buildDemangledIndex` 调用的 `processMemberSymbol(...)` 与文件末尾的 `Node.Kind.isMember`；加一种查询，照现有的 `memberSymbols(of:for:node:in:)` 同时给出带 node 的重载。
3. 写测试照 `Tests/SwiftSymbolsTests/SymbolIndexStoreFixtureTests.swift`：对 SwiftFixture 建 store，查成员、偏移、导出事实。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 索引本体 | `SwiftSymbolIndexStore.swift`、`RootNodeIndexTable.swift`、`SwiftSymbolTableRouting.swift`、`SharedCacheEvictionGroup+SwiftSymbols.swift` | 采集路由、两段式构建、成员 / 类型 / thunk 各索引与全部查询，每行根节点下标的 4 字节表；eviction group `.swiftSymbolStore`、`.internedNames` |
| Swift 语言注册 | `SymbolLanguage+Swift.swift`、C target `SwiftSymbolsRegistration` | 按前缀认 Swift 名字，镜像加载时向 MachOKitExtensions 登记 `.swift` |
| 符号值与查询出口 | `DemangledSymbol.swift`、`Symbol.swift`、`MachO+Symbol.swift` | 查询吐出的紧凑值、存进模型前的 detach、按偏移查符号的简写 |
| 节点引用的共享与跨 store 对账 | `InternedNodeReferenceCache.swift`、`StructuralNodeReferenceKey.swift` | 按镜像 / 进程分区的 intern arena；按结构比较的字典 key |
| 大栈执行器接入 | `LargeStackTaskExecution.swift` | 库入口的 task executor preference 开关 |
| `_symbolic` 符号表 | `SymbolicManglingSymbols.swift` | 链接器去重符号的单独一张表，只按名字读 |

## 重要类型

- [`SwiftSymbolIndexStore`](SwiftSymbols/SwiftSymbolIndexStore.md)：模块的入口。Swift 名字的识别与加载时注册、采集路由、两段式构建与并行 demangle、紧凑存放、五个成员索引与带 node 的重载、同一地址按归属分组、导出事实与本地符号、`_symbolic` 符号表。
- [`DemangledSymbol`](SwiftSymbols/DemangledSymbol.md)：查询吐出的 32 字节值，共享镜像的符号表；存进声明模型前必须 detach。也讲 `Symbol.resolve(from:in:)` 一族查询出口。
- [`StructuralNodeReferenceKey` 与 `InternedNodeReferenceCache`](SwiftSymbols/StructuralNodeReferenceKey.md)：跨 store 是常态时字典该用什么 key；metadata 派生的名字树放进哪个 store。
- [`LargeStackTaskExecution`](SwiftSymbols/LargeStackTaskExecution.md)：为什么异步入口要包一层、不能起 unstructured `Task {}`、环境变量开关。

## 关键契约

- **Swift 层不要写裸的 `SymbolIndexStore`**：那是 MachOKitExtensions 的 C/C++ store，同名方法照样编译、却查不到 Swift 名字；eviction group 是 `.swiftSymbolStore`，依赖键是 `swiftSymbolIndexStore`（[`SwiftSymbolIndexStore`](SwiftSymbols/SwiftSymbolIndexStore.md#它是什么)）。
- **解析某一个类型的成员、信息、属性必须用带 node 的重载**，只带名字的会把同名 private 类型摊在一起（[`SwiftSymbolIndexStore`](SwiftSymbols/SwiftSymbolIndexStore.md#解析某一个类型必须用带-node-的重载)）。
- **拿描述符的类型节点对应符号的类型节点用 `namesSameDeclaration(as:)`**，不用 `structurallyEquals`：约束 extension 里的类型，两边的写法不同，按结构比会静默丢掉全部成员（同上一节）。
- **在别名里找归属走 `symbols(for:ownedBy:ownerKind:printedWith:in:)`**，不逐个 demangle 比较（[`SwiftSymbolIndexStore`](SwiftSymbols/SwiftSymbolIndexStore.md#同一地址上的符号按归属分组)）。
- **存进声明模型的 `DemangledSymbol` 先 `detachedFromSharedTable()`**，查询路径上不 detach（[`DemangledSymbol`](SwiftSymbols/DemangledSymbol.md#存进模型前必须-detach)）。
- **key 与查询可能来自不同 store 的字典用 `StructuralNodeReferenceKey`**；批量路径不裸调 `NodeReference(interning:)`（[`StructuralNodeReferenceKey`](SwiftSymbols/StructuralNodeReferenceKey.md)）。
- **不要重新引入带缓存的 demangle**，用完即弃的树一律 transient；**不要在锁里做大栈跳转**（[`SwiftSymbolIndexStore`](SwiftSymbols/SwiftSymbolIndexStore.md#契约与陷阱)）。
- **第二段的驻留只在建索引的线程上按行号做**，并行 demangle 由私有串行队列起头，不交给 `DispatchQueue.global()`（[`SwiftSymbolIndexStore`](SwiftSymbols/SwiftSymbolIndexStore.md#第二段的-demangle-分到多个线程)）。
- **`SymbolLanguage+Swift.swift` 里对 `swift_symbols_registration_anchor()` 的调用不能删**，静态归档链接靠它拉进注册（[`SwiftSymbolIndexStore`](SwiftSymbols/SwiftSymbolIndexStore.md#swift-名字的识别与加载时注册)）。
- **改本模块的结构布局先 `swift package clean`**，增量构建会链接陈旧的下游目标文件。

## 测试锚点

`Tests/SwiftSymbolsTests/` 里的套件按类型列在各篇类型文档末尾；`SymbolIndexStoreFixtureTests` 是样板，`SymbolIndexStoreNamingScanTests` 是源码扫描。模块外还有两个：`SymbolTableRetentionTests`（SwiftInterfaceTests）钉 detach，`ExecutableImageSymbolOffsetTests`（SwiftInterfaceTests）钉主可执行文件的符号偏移。`NodeStoreMigrationInvariantTests` 扫源码，确认没有带缓存的 `demangleAsNode(` 调用；`PackedNameReferenceBudgetTests` 确认超出名字引用打包预算的名字降级而不 trap；`WrappedReaderSymbolTests` 检查宿主包装的 dyld shared cache 读取器把符号放在与裸读取器相同的偏移上。

## 相关文档

- MachOKitExtensions [SymbolIndex.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/SymbolIndex.md)——符号表、采集（`SymbolSweep` / `SymbolTableRouting`）与 C/C++ 符号索引。
- [SwiftDeclaration.md](SwiftDeclaration.md)、[SwiftInspection.md](SwiftInspection.md)——读索引最多的两个模块。
- [NodeStoreMigrationPlan.md](../NodeStoreMigrationPlan.md)——存储形态迁移的完整分阶段计划；[NodeStoreMigrationOpenIssues.md](../NodeStoreMigrationOpenIssues.md)——迁移遗留问题。
- [SharedNodeStoreMigration.md](../SharedNodeStoreMigration.md)——声明模型持有 `NodeReference` 的那一步。
- [SymbolIndexStoreMemoryOptimization.md](../SymbolIndexStoreMemoryOptimization.md)——内存优化。
- [PrivateTypeMemberAttribution.md](../PrivateTypeMemberAttribution.md)——同名 private 类型的成员归属（issue #115）。
- [LargeStackTaskExecutorAdoption.md](../LargeStackTaskExecutorAdoption.md)——执行器接入与实测数据。
- [MetadataReaderCacheRetirement.md](../MetadataReaderCacheRetirement.md)——`SymbolicDemangler` 的 demangle memo。
- [SymbolicManglingSymbols.md](../SymbolicManglingSymbols.md)——`_symbolic` 符号的格式、收集与解码。
- 演进提案：[0001](../../Evolutions/0001-symbol-name-offsetization.md) 符号名 offset 化 · [0003](../../Evolutions/0003-symbol-row-bucket-flattening.md) 行号桶扁平化 · [0018](../../Evolutions/0018-self-contained-abi-layer.md) ABI 层自包含 · [0019](../../Evolutions/0019-large-stack-executor-and-cross-version-parallelism.md) 大栈执行器 · [0065](../../Evolutions/0065-faster-lazy-definition-indexing.md) 按归属分组 · [0088](../../Evolutions/0088-machofile-performance.md) 两段式构建。
