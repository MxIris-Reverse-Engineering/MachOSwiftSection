# `SwiftDeclarationIndexer`

> 类型参考文档（type reference），属于 [SwiftIndexing 模块](../SwiftIndexing.md)，随代码维护。读者：维护者。
> 文件：`Sources/Declaration/SwiftIndexing/SwiftDeclarationIndexer.swift`、`SwiftDeclarationIndexer+ObjCImportedDefinitions.swift`；本文连带讲 `ClassInheritanceTable.swift`、`MangledNameTable.swift`、`ImageTableStorage.swift`。

## 它是什么

`SwiftDeclarationIndexer<MachO>` 把一个镜像变成声明模型：读四个 Swift section（`__swift5_types`、`__swift5_protos`、`__swift5_proto`、`__swift5_assocty`）和镜像的 Swift 符号索引，造出 `TypeDefinition`、`ProtocolDefinition`、`ExtensionDefinition`、全局变量与全局函数，按名字放进一组有序字典。标着 `@_spi(Support)`，用它要写 `@_spi(Support) import SwiftIndexing`。

它只做**镜像级**的一半：有哪些声明、怎么嵌套、哪些 extension 属于谁。每个定义自己的成员、字段、`@objc` 事实是定义第一次被打印时由它自己的 `index(in:)` 补上的（`SwiftDeclaration` 的 `Indexing/`，见 [SwiftDeclaration.md](../SwiftDeclaration.md)）。

## 用法与生命周期

```swift
let indexer = SwiftDeclarationIndexer(
    configuration: .init(dependencySearchPaths: searchPaths),
    eventHandlers: [ConsoleEventHandler()],
    in: machOFile
)
try await indexer.prepare()

for (typeName, typeDefinition) in indexer.rootTypeDefinitions {
    try typeDefinition.index(in: machOFile)   // the printer does this on first print
}
```

`prepare()` 的调用链：

```text
prepare()
└─ LargeStackTaskExecution.run                     // the whole chain on the large-stack executor
   └─ prepareIndexes()
      ├─ subIndexer.prepare()                      // sub-indexers first
      ├─ machO.swift.types / protocols / …         // four sections; a failed one reads as empty
      ├─ SharedCacheRegistry.registerLiveOwner     // become an owner of the image's caches
      ├─ swiftSymbolIndexStore.prepareWithProgress // build the symbol index, reporting progress
      ├─ index()
      │  ├─ registerDependencyClosureConsumers()   // cross-image lookups
      │  ├─ indexTypes()
      │  ├─ indexProtocols() + indexObjCProtocols()
      │  ├─ indexConformances()
      │  ├─ indexExtensions()
      │  ├─ unifyExtensionContainers()
      │  └─ indexGlobals()
      ├─ freeze PreparationStatistics
      └─ release the four section-wrapper arrays
```

**indexer 活多久，这个镜像的缓存就活多久。** `prepare()` 在 `SharedCacheRegistry` 登记为持有者，并认领这次新建的缓存组；**最后一个**活着的 indexer deinit 时才清掉它们。先释放的兄弟 indexer 绝不能清掉还活着那个的缓存，否则幸存者已建好的名字会钉住一个孤立的 store，新名字却落进新 store。不是 indexer 建的缓存不会被认领、也不会被它清。用完即弃的调用方要把 indexer 的生命周期延长到输出完成：`DumpRequest` 为私有声明建的那个就是这样做的，它的释放会清掉每行成员都要读的符号索引。机制见 MachOKitExtensions 的 [SharedCache.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/SharedCache.md) 与提案 [0053](../../../Evolutions/0053-shared-cache-composition-and-eviction-registry.md)（每镜像缓存改为组合加清除登记）。

**`prepare()` 之后当只读用。** 它可以重复调用（已准备就直接返回），但不防并发：`isPrepared` 在结束时才置位，两个任务同时调用会各跑一遍，调用方自己保证只调一次。整条链跑在大栈执行器上（提案 [0019](../../../Evolutions/0019-large-stack-executor-and-cross-version-parallelism.md)），里面不要起 unstructured `Task {}`，它不继承执行器偏好。

## 存储与配置

`Storage` 的每个字段都是 `@Mutex` 包着的有序字典，经同名计算属性读出：`root…` 只放顶层声明，`all…` 放全部，嵌套的类型挂在父定义的 `typeChildren` / `protocolChildren` 上。extension 分四个桶：`typeExtensionDefinitions`、`protocolExtensionDefinitions`、`typeAliasExtensionDefinitions`、`conformanceExtensionDefinitions`。

**准备完就把原料扔掉**（提案 [0002](../../../Evolutions/0002-declaration-model-descriptor-slimming.md)，声明模型瘦身）。四个 section 的 wrapper 数组只是输入，结束前清空；之后还要用的事实已冻进定义或名字级映射（`conformingProtocolNamesByTypeName` / `conformingTypesByProtocolName`）。六个统计属性（`numberOfTypes` 等）读清空前拍下的 `PreparationStatistics`，否则准备完之后一律答 0，和空镜像分不开。

**section 读失败不中止。** 四个 section 各自 `do/catch`，失败时发 `extractionFailed`、当成空的。单个类型、协议、遵循失败只发事件和计数；真正让 `prepare()` 抛错的只有 `index()` 某一步整体失败。

**配置两项**：`showCImportedTypes`（默认不收 C 导入类型的描述符）与 `dependencySearchPaths`（跨镜像查找去哪找，默认只有系统 dyld shared cache）。`updateConfiguration(_:)` 只在 `showCImportedTypes` 变了时重新准备：把 `isPrepared` 置回 `false` 重跑，`index()` 开头先清空四个 extension 桶，否则重跑会把追加进来的 extension 块再追加一遍（提案 [0007](../../../Evolutions/0007-extension-container-dedup-and-default-impl-attribution.md)）。

**跨镜像查找在索引类型之前装好。** `registerDependencyClosureConsumers()` 给镜像注册 `PropertyWrapperTypeCatalog`（字段类型是不是别的镜像定义的 property wrapper）和 `ObjCAncestorResolver`（独立文件的父类 bind 到哪个镜像，`override` 与显式 selector 的判定沿这条链走，提案 [0049](../../../Evolutions/0049-objc-ancestor-dependency-closure.md)）。对 `MachOFile`，两者共用**一个**惰性解析的 `SharedDependencyClosure`：解析两遍会把搜索路径里的每个 cache 索引两遍。搜索路径打不开时在第一次解析时发 `renderingDegraded`。进程内的 `MachOImage` 走已加载镜像。必须在 `indexTypes()` 之前装，否则 store 退回系统 cache。

## 各趟索引

### 类型与嵌套：`indexTypes()`

第一趟给每个类型描述符造 `TypeDefinition`（C 导入的按配置跳过）。第二趟沿父上下文链往上走，碰到第一个类型或 extension 上下文就停：父类型在本镜像就挂成 `parent` / `typeChildren`；父类型在别的镜像、父上下文是 extension、或父上下文只是一个 bind 符号，就造一个只装这个类型的 synthetic extension（`extension Parent { struct Child }`）。父链最多走 `ContextDescriptorParentChain.maximumLength` 步，读坏的数据可能成环。

synthetic extension 的键是**去掉泛型实参的被扩展类型**（`extendedTypeNode(forExtendedContext:)`，用 SwiftDeclaration 的 `Node.unboundNominal()`）。extension 描述符的 extended context 是 IRGen 按 `getSelfInterfaceType()` 写的：泛型类型带着自己的参数（`Optional<A>`），嵌在泛型类型里的类型是 `Outer<A>.Inner`，带同类型约束的是 `Box<Int?>`。成员符号和类型自己的描述符给的都是不带实参的名字，而 `ExtensionName` 按树结构比较，所以键留着实参就会把同一个类型拆成两组：SwiftUI 里 `extension Optional where Wrapped: Commands { struct Child }` 这类私有类型曾单列在名为 `A?` 的 extension 下（`Optional` 先套了语法糖，`removeBoundGeneric` 管不到它），本镜像泛型类型的约束 extension 里的类型也挂不到那个类型上。约束本身留在 extension 的泛型签名里，打印出的 `where` 子句不变。协议那一趟（下一节）对嵌在 extension 里的协议做同样处理。

synthetic extension 的 kind 由 `extendedTypeKind(of:extendedContext:)` 决定。一般看 demangle 出的树；被 ClangImporter 提升成 nominal type 的 C typedef 例外，它 demangle 出来总是 `typeAlias`，`Node.typeKind` 的 `.struct` 兜底分不清 CF class 和 typedef struct，于是改读 extended context 的描述符（提案 [0023](../../../Evolutions/0023-type-import-info-identity.md)）。RuntimeViewer 按这个 kind 给 extension 分组，SwiftUICore 的 `__C.AGSubgraphRef` 曾被归到 struct 下。`Node.typeKind` 只看树最外层的 nominal：它曾在整棵树里找第一个 enum，嵌在 enum 里的 struct（`Swift.Unicode.Scalar`）和泛型实参是 `Optional` 的 class（SwiftUI 的 `MutableBox`）都被归成 enum。

### 协议：`indexProtocols()`、`indexObjCProtocols()`

和类型一样沿父链找归属。Swift 声明的 `@objc` 协议**没有协议描述符**，前者看不到；后者从 `SwiftDeclaredObjCProtocolIndex` 取，造 `ObjCProtocolDefinition`，放进 `objcProtocolDefinitions`（提案 [0079](../../../Evolutions/0079-swift-declared-objc-protocols.md)）。

### 遵循：`indexConformances()`

按 (类型, 协议) 建表并填两张名字级映射，每条遵循造一个 conformance extension，带上同一 (类型, 协议) 的 associated type 记录；没有遵循记录的 associated type 记录单独造 typealias-only extension，同名的合成一个（一串相关协议各自一份 associated type 描述符，内容重叠）。这一趟还冻结两件下游没有 Mach-O 时要用的事：

- `resolvedAssociatedTypeWitnesses(of:)` 把 witness 打印成文本存进模型，打印前先展开 opaque type。直接打印原始 `opaqueType` 节点会把描述符偏移写进文本，diff 层拿这段文本当 payload key，于是两个系统版本之间每个 `Body` 都被报成修改。
- `generatingMacro(ofConformanceOf:to:)` 把 `@Observable` 展开出的遵循标成由宏生成，打印器据此折回宏属性（提案 [0093](../../../Evolutions/0093-observable-macro-folding.md)）。

最后写 `TypeDefinition.conformingProtocolNames`（`SwiftAttributeInference` 读），并收 `ObjCCategoryConformance.all(in:)`：本镜像给别的模块的类加的 extension 采纳的 ObjC 协议没有遵循记录，只能从 category 读。

### extension：`indexExtensions()`

extension 没有描述符，**只能从成员符号反推**：向 `SwiftSymbolIndexStore` 要所有「在 extension 里」的成员符号，按被扩展的类型分组。另外两路补充：

- **别的镜像定义的类型的成员**（提案 [0082](../../../Evolutions/0082-image-group-evolution.md)）。SwiftUI 给 SwiftUICore 里 `@_originallyDefinedIn(module: "SwiftUI", …)` 的类型加的成员没有 extension 上下文。只要它挂在本镜像某个 Swift 模块的 struct / class / enum 下、中间只隔着 nominal type、本镜像又没定义这个名字，就并进该类型的 extension 成员；标准库内联进来的代码、ClangImporter 合成的 `init?(rawValue:)` 因模块不对被挡住，存储实例属性不收。
- **只剩 thunk 的成员**（提案 [0077](../../../Evolutions/0077-thunk-only-objc-members.md)）：`StandInMemberSymbolBuilder` 用 `@objc` thunk 造替身符号补进来。

每个被扩展的类型用 `typeInfo(for:node:in:)` 查它是类型、协议还是别的，分进三个桶。**必须用带 node 的重载**：同名的 private 类型打印名相同，按名字查会拿到另一个的 kind（issue #115 一类问题）。有真实约束的 extension **变量**按 generic signature 单独成块（变量不能带成员级 `where`）；一个约束都没有的 signature 并回无约束块，否则会印出两个一样的头。

每个 extension 再补三样：thunk 符号给出的 `@objc` / `@nonobjc` / `distributed`；扩展的是 `__C` 类且本镜像把它定义成带 Swift 证据的纯 ObjC 类时，挂上 `@objc @implementation` 事实；类的 ObjC 方法表（`@implementation` 类与 extension 里 `@objc` 成员的 `override`、显式 selector 的唯一证据）。成员最后按偏移排序。符号被剥光时 `@implementation` 类可能一个成员符号都没有，末尾为 `ObjCImplementationClasses.all(in:)` 里还没有 extension 的类补一个空的，interface 至少印出类体和存储属性。

### 容器统一：`unifyExtensionContainers()`

同一个源码 extension 会被嵌套类型那一趟和符号扫描各发现一次（提案 [0007](../../../Evolutions/0007-extension-container-dedup-and-default-impl-attribution.md)，实现说明 [ExtensionContainerUnification.md](../../ExtensionContainerUnification.md)）：

1. **同身份合并**：同一 `ExtensionName` 下，(协议, generic signature, 是否 retroactive) 相同的并进第一个，身份按 `StructuralNodeReferenceKey` 比较（两条产线的节点来自不同 store）。**有遵循描述符的不合并**：它的成员打印时才惰性解析，合并掉就悄悄丢了。
2. **挂到协议上**：协议的符号扫描 extension 挂到 `ProtocolDefinition.defaultImplementationExtensions`，打印时跟在协议后面，标 `isAttachedToProtocolDefinition` 让顶层 extension 块跳过。它们**仍留在桶里**，ABI diff 从桶里给容器拍快照。

查协议的表按 `ExtensionName` 的结构相等做 key。打印名会剥掉 private discriminator，两个同名的 `private protocol` 会撞成一个 key；以前用字符串 key 时后写者覆盖前者，输家的成员整个消失，消失哪一个取决于遍历顺序。

## 子 indexer 与 `all…` 聚合

`addSubIndexer` 挂上的子 indexer 由 `prepare()` 先准备。`all` 前缀的属性（`allAllTypeDefinitions`、`allConformingTypesByProtocolName`……）合并整棵树，值包在 `MachOIndexedValue` 里标明来自哪个镜像；泛型特化靠它找标准库、Foundation 里的遵循。聚合结果缓存在 `AllStorageCache`，`prepare()`、`addSubIndexer`、`removeSubIndexer` 时清空（它们曾是「在每个类型的循环里读聚合属性」的平方级热点）。代价：父 indexer 读过一次后，原地改子 indexer 不会反映出来，重组层级要在第一次读之前。

`MachOIndexedValue` 的相等与哈希**只看 `value`，不看 `machO`**。

`removeSubIndexer(_:)` 是释放内存的手段：子 indexer 没人持有就 deinit，它建的缓存随之清掉。所以存进声明模型的 `DemangledSymbol` 必须先 detach，一个幸存的符号就能钉住整张 `SymbolTable`（`SymbolTableRetentionTests`）。

## 按镜像的惰性表

两张表从索引好的模型再推出来，`prepare()` 不建，第一次用到时各建一次：

| 表 | 内容 | 入口 | 谁在读 |
|---|---|---|---|
| `ClassInheritanceTable` | 每个类的父类，分三种：没有父类（`.root`）、读不出（`.unreadable`，什么也证明不了）、有父类（`.inherits`）。父类带泛型实参时，绑定后的 mangled 名与泛型类本身的都给；从 ObjC 导入的另给 runtime 名 | `classInheritanceTable`（`package`） | `IndexerConformanceProvider` 的类层级、`SwiftRelationshipTable` |
| `MangledNameTable` | 每个类型与协议的 mangled 名，两个方向都能查，没有描述符的 `@objc` 协议也在内 | `mangledNameTable`（`package`）；宿主用 SPI 的 `typeName(forMangledName:)`、`protocolName(forMangledName:)` | `SwiftRelationshipTable`、宿主 |

- **只说本镜像**，子 indexer 的不在里面，所以挂上、摘下子 indexer 都不重建。要跨镜像的读者拿 `allClassInheritanceTableSources`：自己的在前，再是各层子 indexer 的，次序与 `allAllTypeDefinitions` 合并时相同；收集它不建任何表。
- **一个 `ImageTableStorage` 代表索引的一个状态。** 重新 `prepare()` 换一个新的，从表里再推出东西的读者因此只比较存储的身份，就知道自己手里的还算不算数（[`ConformanceProvider`](../SwiftSpecialization/ConformanceProvider.md#类层级缓存) 就这样做）。
- **建表先换到大栈，再拿锁**：每个声明都要 demangle、打印或 mangle，宿主可能在 512 KB 的协作线程上问。命中只短暂拿锁，不换线程。
- mangled 名是 `mangleAsString(_:)` 的写法，不带 `$s`；remangler 不接受的名字两个方向都没有。
- 读不出 class wrapper 的类发 `renderingDegraded`（source 为 `.subclassMap`），由声明它的镜像自己的 indexer 发，每张表一次。

## ObjC 导入声明的入口

`+ObjCImportedDefinitions` 给出镜像里的 ObjC 类、category、协议「按 Swift 导入的样子」（提案 [0090](../../../Evolutions/0090-objc-imported-declarations.md)）。镜像可能定义上千个类，所以只给名字列表，定义按需造（`objcImportedClassDefinition(named:)` 等），每个第一次打印时索引自己；Swift 实现的类带上它的 Swift 定义和 extension。`objcClassRuntimeNamesExtendedInSwift` 列出本镜像 Swift 代码扩展过的 ObjC 类，宿主只需对这些类问 refined-for-Swift 成员（提案 [0096](../../../Evolutions/0096-swift-first-imported-declarations.md)）。

## 契约与陷阱

- 所有分桶都按结构相等的名字做 key（`TypeName` / `ProtocolName` / `ExtensionName`），不要用 `.name` 字符串，它丢 private discriminator。
- 源码层面的推断放在定义的 `index(in:)`，每镜像的缓存注册进 indexer 管的 store（如 `PropertyWrapperTypeCatalogStore`），不要挂在 `SwiftInterfaceBuilder` 上：RuntimeViewer 不经过 builder，挂在那里的推断在它那边永远是空的。
- 读成员前定义要先 `index(in:)`；测试里手动调，打印器第一次打印时自动调。

## 测试

| 套件（`Tests/SwiftIndexingTests/`） | 钉住什么 |
|---|---|
| `SwiftFixtureIndexingTests` | SwiftFixture 上的类型名、kind、协议、存储字段、遵循；写新测试的样板 |
| `PerImageCacheEvictionTests` | 最后一个 indexer 才清缓存、幸存者保住缓存、不清别人建的、反复建拆不留残余 |
| `CImportedExtensionKindTests` | C typedef 的 synthetic extension 按描述符归成 class 或 struct |
| `ExtendedTypeExtensionKeyTests` | 泛型类型约束 extension 里的类型归到不带实参的被扩展类型下，与成员符号建的 extension 同键；extension 的 kind 取最外层 nominal 的 |
| `MemberIdentityRecoveryTests` | 手写重载与合成成员分开、两个文件里同名的 private 全局变量保持两个 |
| `ObjCWrittenCategoryConformanceTests` | 纯 ObjC 镜像的 category 不产生 conformance extension；有 Swift 的镜像里两边采纳的协议在同一列表 |
| `ObjCProtocolDefinitionIndexingTests` | Swift 声明的 `@objc` 协议在文件、进程内镜像、剥过符号的文件上读出同一个模型 |
| `ClassInheritanceTableTests` | 父类的三种状态、父类的几个名字、表只含本镜像的类、重新索引后重建 |
| `MangledNameTableTests` | 按 mangled 名查回类型与协议（含 `@objc` 协议、同名私有类型）、次序与 indexer 相同、重新索引后重建 |

另有 `SymbolTableRetentionTests`（SwiftInterfaceTests）：存进模型的符号必须 detach。

## 相关文档

- [SwiftIndexing.md](../SwiftIndexing.md)：所属模块的总结。
- [SwiftDeclaration.md](../SwiftDeclaration.md)：声明模型与逐定义索引。
- [SwiftSymbols.md](../SwiftSymbols.md)：成员符号、`typeInfo`、node 重载。
- [ExtensionContainerUnification.md](../../ExtensionContainerUnification.md)、[DeclarationModelMemoryFootprint.md](../../DeclarationModelMemoryFootprint.md)。
- [ThunkOnlyObjCMembers.md](../../ThunkOnlyObjCMembers.md)、[ObjCImplementationClassRecognition.md](../../ObjCImplementationClassRecognition.md)、[ObjCMemberRecovery.md](../../ObjCMemberRecovery.md)、[SwiftDeclaredObjCProtocols.md](../../SwiftDeclaredObjCProtocols.md)。
