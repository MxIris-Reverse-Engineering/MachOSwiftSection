# `StructuralNodeReferenceKey` 与 `InternedNodeReferenceCache`

> 类型参考文档（type reference），属于 [SwiftSymbols 模块](../SwiftSymbols.md)，随代码维护。读者：维护者。
> 文件：`Sources/Symbols/SwiftSymbols/StructuralNodeReferenceKey.swift`、`InternedNodeReferenceCache.swift`。

两个类型合起来管「节点引用的共享与跨 store 对账」：`InternedNodeReferenceCache` 决定一棵树放进哪个 store，`StructuralNodeReferenceKey` 让来自不同 store 的引用在字典里还能对上。

## 为什么跨 store 是常态

`NodeReference` 自带的 `Hashable` 是 **store 身份**语义：按 `(store, index)` 比较，结构相等的两个节点放在不同 store 里就是两个 key。一个镜像内部同时存在好几个 store——冻结的主符号 store、迟到名字的旁路 store、`InternedNodeReferenceCache` 的各作用域 store，按镜像驱逐还会把某个作用域重建到新 store 上，而旧引用仍然钉着旧的（2026-09-28 之前内存压力也会）。`NodeReference(interning:)`（`SymbolicDemangler` 给每棵 metadata 派生的树用）按设计每次都造一个私有 store。所以跨 store 是常态，不是例外。

## `StructuralNodeReferenceKey`

> **任何 key 与查询可能来自不同 store 的 `Dictionary` / `Set`，必须以 `StructuralNodeReferenceKey` 为 key，不能用裸 `NodeReference`。**

用裸 key 会静默失败，而且各处的失败形态还不一样：override / vtable 查找会丢掉 `override` 关键字和 vtable 偏移注释（最先暴露问题的就是这里：key 来自 override 描述符的实现符号，查询用的是镜像 store 的引用）；下标的 getter 和 setter 分进两个桶，只有 setter 的那个被丢弃；合并的 thunk 会把 `func` / `init` 印两遍；witness 会被认领两次。只有在**一批** `memberSymbols` 内部做分组或去重（单一 hash-consed store，结构相等与索引相等重合）时，裸 key 才是安全的。声明模型的名字类型（`TypeName` 等）做的是同一件事，见 [SwiftDeclaration.md](../SwiftDeclaration.md#名字按结构比较)。

两种构造：

```swift
// A stored key holds a NodeReference.
let storedKey = StructuralNodeReferenceKey(memberReference)

// A lookup-only key may hold a bare Node the caller just demangled.
let lookupKey = StructuralNodeReferenceKey(querying: demangledNode)
let rows = rowsByMemberNode[lookupKey]
```

两种都经 `Node` 与 `NodeReference` 共用的结构哈希（`NodeReference.structuralHash(into:)` 与 `Node.hash(into:)` 保持一致），所以拿一棵现 demangle 的 `Node` 查，不必 materialize 存着的树、也不必把查询的树 intern 进去，一次探测就命中；`opaqueTypeDescriptorSymbol(for:in:)` 这种打印时的查询因此不再是对结构比较的线性扫描。`querying:` 构造的 key 只当查询参数用，不存进集合。

它是 SPI public 的，与 `SwiftSymbolIndexStore` 同级：store 的批量查询（`memberSymbols(of:excluding:in:)` 等）返回以它为 key 的字典，SPI 消费者要拿自己 demangle 的树去查，就得能写出这个 key 类型。以前这些字典用裸 `NodeReference` 做 key，每次这样的探测都静默落空：key 住在冻结的镜像 arena 里，store 身份相等永远对不上调用方自己的 store。

## `InternedNodeReferenceCache`

按作用域共享的 intern arena，给 metadata 派生的名字树用：`SymbolicDemangler` 树建出的 `TypeName` / `ProtocolName` / `ExtensionName`，以及 `TypeDefinition` 的字段类型树。每个作用域一个 `SharedNodeStore`，作用域内结构相等的树在任何时刻都拿到**同一个**引用（store 身份也相同），名字相等因此走 `structurallyEquals` 的同 store 快路径（比索引，不遍历树）。这些构造点按每次出现 intern 一次，而出现次数很多：每个 conformance 都重新 intern 它的协议名，每个嵌套类型重新 intern 父类型的名字。

它管的是 `SharedNodeStore` 自己**不知道**的那部分：按 Mach-O 作用域分区和驱逐。

- **每镜像**（`reference(interning:in:)`）：store 随镜像生死，放在 eviction group `.internedNames` 的 `SharedCache` 里，按 `SharedCacheRegistry` 的规则清除：认领了它的 `SwiftDeclarationIndexer` 中最后一个释放时一起清掉。SwiftInspection 里 `SymbolicDemangler` 的 demangle memo（`.demangleMemo`）声明 `follows: [.internedNames]`，因为它的条目指进这里的 store，跟着一起清。
- **每进程**（`reference(interning:)`）：给没有 Mach-O 句柄的进程内读取路径。一个进程级 store，从不驱逐，大小以进程实际碰到的不同名字为界。
- **按读取上下文**（`reference(interning:in:)` 收 `ReadingContext`）：由上下文的 `cacheScope` 决定走镜像、进程，或在上下文没有身份（或镜像 store 建不起来）时退回 `NodeReference(interning:)` 的私有 store。

驱逐在外部引用还活着时什么也回收不了：`NodeReference` 在作用域丢掉后仍让它的存储活着（读照常，只是不再 intern 进去）。

> 批量路径上不要裸调 `NodeReference(interning:)`，走这个缓存。

历史：这个类型原先是 `NodeReference(interning:)` 之上的一层结构哈希分桶（每棵唯一的树一个私有小 store），因为冻结的 `NodeStoreBuilder` 在 `freeze()` 之前给不出引用。上游的 `SharedNodeStore`（swift-demangling 演进 0010）去掉了这个障碍，分桶层随之退役。

## 测试

`StructuralNodeReferenceKeyTests`（裸 key 跨 store 分裂、结构 key 合并、字典跨 store 命中）与 `InternedNodeReferenceCacheTests`（重复 intern 共用一个 store、并发 intern 只有一个赢家、移除丢掉镜像桶、进程级去重），都在 `Tests/SwiftSymbolsTests/`。

## 相关文档

- [SwiftSymbols.md](../SwiftSymbols.md)：所属模块的总结。
- [SharedNodeStoreMigration.md](../../SharedNodeStoreMigration.md)、[NodeStoreMigrationPlan.md](../../NodeStoreMigrationPlan.md)、[NodeStoreMigrationOpenIssues.md](../../NodeStoreMigrationOpenIssues.md)。
- [MetadataReaderCacheRetirement.md](../../MetadataReaderCacheRetirement.md)：`SymbolicDemangler` 的 demangle memo。
