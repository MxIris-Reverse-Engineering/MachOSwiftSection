# `DemangledSymbol`

> 类型参考文档（type reference），属于 [SwiftSymbols 模块](../SwiftSymbols.md)，随代码维护。读者：维护者。
> 文件：`Sources/Symbols/SwiftSymbols/DemangledSymbol.swift`。

## 它是什么

`DemangledSymbol` 是一个符号加上它 demangle 出的树的句柄：`demangledNode` 是 `NodeReference`，`symbol`、`name`、`offset`、`isExternal` 按需从符号表取。它是 `@dynamicMemberLookup` 的，`Symbol` 与 `NodeReference` 的属性都能直接点出来。[`SwiftSymbolIndexStore`](SwiftSymbolIndexStore.md) 的查询在出口处构造它，声明模型的成员定义（`FunctionDefinition.symbol`、`Accessor.symbol`）也从它建。

它是紧凑的：值里不存 `Symbol` 的副本，而存镜像那张 `SymbolTable` 的引用和行号，查询吐出的几十万个值共享一张表，每个 32 字节（表引用 + 行号 + `NodeReference`；`SymbolIndexStoreFixtureTests.compactValueLayouts` 钉住）。从提案 [0001](../../../Evolutions/0001-symbol-name-offsetization.md) 起，共享的表里也不存名字 `String`，`symbol` 按需从表的名字来源取出名字。

独立构造（`init(symbol:demangledNode:)`）时把符号包进一张单行表。这是有意的取舍：把 `Symbol` 直接存进值里（一个两 case 的 payload enum）能省掉这次分配，但 `Symbol` 本身就是 32 字节，每个 `DemangledSymbol`——包括走共享表的那几十万个——都会超出 32 字节的预算。独立构造的路径少见，付一次小分配比加宽常见路径便宜。

## 存进模型前必须 detach

共享一张表对一次查询吐出又丢弃的值是对的交换，对存进声明模型、活得比查询长的那几个值是错的：一个存活的值就钉住整张表和表里的每个名字字节——镜像表还会把它对映射进来的字符串表的读取连在镜像的加载状态上——`SwiftDeclarationIndexer.removeSubIndexer(_:)` 想回收的按镜像内存就白回收了。

> **但凡要存进声明模型的 `DemangledSymbol`，必须先 `detachedFromSharedTable()`**：它把引用的那一行复制进一张独立的单行表。查询路径上**不要** detach。

实测（SwiftUI，iOS 18.5）：9,872 个被存下来的值只引用了 9,506 个不同的行，是 185,988 行的表的 5.1%，detach 是拿约 0.6 MB 的小分配换掉整张表的驻留。

detach 只解开**符号表**这一层（行、名字字节，以及镜像表对字符串表的连带）。`demangledNode` 故意仍指向镜像的节点 store：拥有它的定义自己的 `node` 字段就是同一个 store 里的引用，活着的定义本来就让 store 活着，把树复制出来在模型活着时什么也回收不了，只会给每个存下来的符号多一次分配。

存的地方一共六处，都在 SwiftDeclaration：`MemberDefinitionBuilder` 的四处（变量与下标的 accessor、allocator、函数），以及 `TypeDefinition+MemberIndexing` 的 `deallocatorSymbol` 与 `destructorSymbol`。`retainedSymbolTableRowCount` 暴露了背后的表有几行（直接查询得到的是整张表，detach 之后是 1），`SymbolTableRetentionTests`（SwiftInterfaceTests）用它同时钉住两层契约，有人新增第七处却忘了 detach 时立刻变红。

## 相关的符号类型

`Symbol.swift` 与 `MachO+Symbol.swift` 给 MachOKitExtensions 的值类型补上查询，值类型本身不在这里：

- **`Symbol`、`Symbols`、`SymbolOrElement` 住在 `MachOResolving`**（MachOKitExtensions）。「这个偏移上有哪些符号」是一次针对索引的**查询**，不是一次读取，所以 `Symbols` 故意不是 `Resolvable`，查询放在本模块（提案 [0018](../../../Evolutions/0018-self-contained-abi-layer.md)，ABI 层自包含）。
- `Symbol.resolve(from:in:)` 查某个偏移上的符号：进程级开关 `Symbol.resolvesSymbolUsingIndexStore`（默认 `true`）决定是从 `SwiftSymbolIndexStore` 取（该偏移上的全部名字，首次使用时建索引），还是从 MachOKit 自己的符号表取（一个名字，不建索引）。
- `MachORepresentableWithCache.symbols(offset:)` 是 `SwiftSymbolIndexStore.symbols(for:in:)` 的简写；`MachORepresentable.swiftSymbols` 列出镜像的 Swift 符号，偏移经 `SymbolValueOffsetConverter` 换算，调试条目不算。
- `SymbolProtocol` 统一 MachOKit 的几种符号，给它们一个 transient 的 `demangledNode`。

## 相关文档

- [SwiftSymbols.md](../SwiftSymbols.md)：所属模块的总结。
- [SharedNodeStoreMigration.md](../../SharedNodeStoreMigration.md)：声明模型持有 `NodeReference` 的那一步。
- [SymbolIndexStoreMemoryOptimization.md](../../SymbolIndexStoreMemoryOptimization.md)、[DeclarationModelMemoryFootprint.md](../../DeclarationModelMemoryFootprint.md)。
