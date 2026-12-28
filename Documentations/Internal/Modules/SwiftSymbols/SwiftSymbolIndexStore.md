# `SwiftSymbolIndexStore`

> 类型参考文档（type reference），属于 [SwiftSymbols 模块](../SwiftSymbols.md)，随代码维护。读者：维护者。
> 文件：`Sources/Symbols/SwiftSymbols/SwiftSymbolIndexStore.swift`、`SwiftSymbolTableRouting.swift`、`SymbolLanguage+Swift.swift`、`SymbolicManglingSymbols.swift`、`SharedCacheEvictionGroup+SwiftSymbols.swift`，以及 C target `Sources/Symbols/SwiftSymbolsRegistration/`。

## 它是什么

`SwiftSymbolIndexStore` 是一个镜像的 **Swift 符号索引**：在 MachOKitExtensions `MachOSymbols` 的一趟采集上取出 Swift 符号，把每个 demangle 成节点树存起来，按成员、类型、witness、thunk 归类，供上层按偏移、按名字、按类型成员反查。每个镜像一份 `Storage`，放在 eviction group 为 `.swiftSymbolStore` 的 `SharedCache` 里，get-or-build；上层经 `@Dependency(\.swiftSymbolIndexStore)` 拿到它。标着 `@_spi(Internals)` 的查询要写 `@_spi(Internals) import SwiftSymbols`。

```swift
@Dependency(\.swiftSymbolIndexStore)
var symbolIndexStore

let memberSymbols = symbolIndexStore.memberSymbols(
    of: .function(inExtension: false, isStatic: false),
    for: typeName.name,
    node: typeName.node,
    in: machO
)
```

**不要写裸的 `SymbolIndexStore`**：那是 MachOKitExtensions 里只收 C 与 C++ 名字的 store（已注册语言的符号只留偏移作边界），查询方法与本类型同名，写错会照样编译、却查不到任何 Swift 名字。真要指那个 store 时写 `MachOSymbols.SymbolIndexStore`。对应的名字：eviction group 是 `.swiftSymbolStore`（C/C++ store 用 `.symbolStore`），`DependencyValues` 的键是 `swiftSymbolIndexStore`。`SymbolIndexStoreNamingScanTests` 扫 `Sources/` 与 `Tests/` 钉住。

## Swift 名字的识别与加载时注册

`SymbolLanguage.swift` 这个语言定义在本模块（`SymbolLanguage+Swift.swift`），不在 MachOKitExtensions：Swift 名字怎么认归本包管（MachOKitExtensions 提案 [split-symbol-language](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Evolutions/0004-split-symbol-language.md)）。

- **识别**：`SwiftSymbolNameRecognition.recognizes` 只看名字开头的字节，不为每个名字造 `String`——`$s` `_$s` `$S` `_$S` `$e` `_$e` `_T0` `@__swiftmacro_`，以及链接器去重名 `_symbolic `、`_default assoc type `。前缀集合必须与 swift-demangling 的 `isSwiftSymbol` 一致，`SymbolTableEquivalenceTests.swiftRecognitionMatchesDemanglingIsSwiftSymbol` 在真实符号表上钉住。
- **注册**：C target `SwiftSymbolsRegistration` 里的 `__attribute__((constructor))` 在镜像加载时调用本模块用 `@c` 导出的 `swift_symbols_register_symbol_language`，向 `SymbolLanguageRegistry.shared` 登记 `.swift`。Swift 自己没有加载时初始化：SE-0492 的 `@section` 写进 `__mod_init_func` 在 Swift 6.4.2 上链接失败，所以用 C target。导出函数是 `public` 的（藏在没人 import 的 SPI 后面）：`internal` 的符号是 hidden，Xcode 先把每个 package target 链接成一个 relocatable object（`ld -r`），hidden 符号随之变成 local，Release 构建里另一个 target 的 constructor 就链接不上。
- **静态归档的锚点**：SwiftPM 与 Xcode 自带的包集成整块链接每个 target，constructor 总会带上；从静态归档链接时（Tuist 的静态 framework、静态库），链接器只拉被符号引用到的成员，而 constructor 是 `static` 的。所以这个 C 文件另外导出一个什么都不做的锚点 `swift_symbols_registration_anchor`，由 `SymbolLanguage+Swift.swift` 的注册函数调用：用到 Swift 索引、或带 `-ObjC` 的链接会拉进那个 Swift 文件，它对锚点的引用再把 C 文件连同 constructor 拉进来。调用方什么都不用做，**这个调用不能删**；`SwiftSymbolLanguageRegistrationTests.languageFileRefersToTheRegistrationAnchor` 钉住引用的两端。
- **效果**：注册之后，MachOKitExtensions 的 C/C++ 索引不再收 Swift 名字，只留它们的偏移，地址落在 Swift 函数里时 `closestSymbols` 答 `nil`。`SwiftSymbolLanguageRegistrationTests` 钉住。

## 采集：交给 MachOKitExtensions

建索引的第一段由 `SymbolSweep(sweeping:routing: SwiftSymbolTableRouting())` 一趟扫完符号表与导出表。`SwiftSymbolTableRouting` 直接用 `SwiftSymbolNameRecognition` 认名字，不看注册表给的语言，Swift 索引不会因为注册没发生而变空：`_symbolic ` / `_default assoc type ` 开头的进 `.symbolicMangling` 表（`.nameOnly`，不建偏移索引），其余 Swift 名字进 `.swift` 表（`.byOffset`），非 Swift 名字不收。routing 声明了 `mayReferenceStringTablesOfLoadedImages`（dyld 不卸载带 Swift 内容的镜像），所以 `MachOImage` 的行直接指进镜像的字符串表。

采集的通用规则——每个唯一名字一行 16 字节、名字的两种来源（零拷贝的字符串表或私有缓冲）、规范化偏移的口径与 `SymbolValueOffsetConverter`、STABS 调试条目只占行不定偏移、导出事实与本地符号事实的采集——都写在 MachOKitExtensions 的 [SymbolIndex.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/SymbolIndex.md)。对本类型要记住的两条后果：

- MachOKit 给 `MachOFile` 符号的 `offset` 是原始 `n_value`（虚拟地址，不是它文档注释说的文件偏移），进索引一律经换算。主可执行文件（`__TEXT` 在 0x100000000）上弄错会让每个成员地址都高出一个基址（`ExecutableImageSymbolOffsetTests` 钉住）。
- 调试条目保留占位行是为了让行序跟着调试映射走，即源码顺序。打印器按行序列成员，丢掉它们会让 SwiftFixture 的 42 个快照变化。

## 建索引分两段

`Storage` 里**不驻留 `Node` 类树，也不驻留符号名 `String`**。建索引时每个符号 demangle 到一棵临时树上，分类完就 intern 进这个镜像的 `NodeStoreBuilder`；全局 `NodeCache` 全程不参与，`Storage` 一放，整个镜像的内存占用就跟着走（提案 [0001](../../../Evolutions/0001-symbol-name-offsetization.md) 符号名 offset 化、[0003](../../../Evolutions/0003-symbol-row-bucket-flattening.md) 行号桶扁平化）。

`storage(in:)` 建出来的只有**第一段**：符号表、按偏移的行索引（`symbolRowsByOffset`，一张平铺的 `SymbolRowOffsetTable`，见[紧凑存放](#紧凑存放)）、`_symbolic` 符号表、导出事实与 `hasLocalSwiftSymbols`，一个名字也不 demangle。**第二段** `Storage.DemangledIndex`——每一行的节点树和按树分类的各个索引——在第一次有查询要用到树时才建（提案 [0088-machofile-performance](../../../Evolutions/0088-machofile-performance.md)）：在锁外先跳到大栈，再持锁只建一次，并发的第一批读者等同一次构建。`symbols(for:in:)`、`containsSymbol(named:)`、`offset(ofSymbolNamed:)`、导出判定、`hasLocalSwiftSymbols(in:)` 与 `symbolicManglingSymbols(in:)` 只读第一段。原因是只为别的镜像而读的镜像：静态布局引擎经匿名上下文描述符上的符号给依赖镜像的私有类型起名，以前这一查就把整个依赖镜像的名字全部 demangle 一遍，生成 SwiftUI 的 interface 27.8 秒里有 7.7 秒花在这上面。

`prepare(in:)`、`prepareWithProgress(in:)` 与 `buildStorage(for:)` 照旧把两段都建好，进度只报第二段（第一段太快，不值得报）。字段仍以原名从 `Storage` 上读，第二段的字段经转发属性取；逐行的循环先取一次 `demangledIndex` 再读，不要每行都经转发属性。

### 第二段的 demangle 分到多个线程

建第二段的线程按行号顺序一批一批地驻留、分类，`DemanglingWave` 提前一批把下一批的名字分给机器上同时运行的线程去还原成树（每批 512 行，一波最多 16 批，每批跳一次大栈），两波在内存里交替。驻留和分类仍只在建索引的线程上按行号顺序做，节点池与各个索引因此和单线程建出来的逐位相同；一行的树只由它的名字决定，哪个线程还原的不影响结果（`everyRowHoldsTheTreeOfItsOwnName` 钉住）。**不要把驻留挪进线程里，也不要让线程按别的顺序交回结果**：节点序号就是驻留顺序，打印与快照都依赖它。

每一波由一个私有串行队列起头、在里面 `concurrentPerform`，**不交给 `DispatchQueue.global()`**：建索引的线程要同步等这一波，而当协作线程池的线程全都同步阻塞在读索引的大栈跳转上时，它们仍占着同一 QoS 的并发额度，全局队列（以及挂在同一根队列上的私有并发队列）分不到线程，整个进程就停住了——2026-11-16 在 10 核机器的并行全量测试里两次卡死（代码体检第 10 条）。私有串行队列挂在 overcommit 根队列上，总能拿到线程；`concurrentPerform` 的调用线程自己也执行迭代，没有别的线程加入时照样做完，正常时仍用满所有核（`firstReadersOnEveryCooperativeThreadAllFinish` 钉住）。

本机 SwiftUI 的第二段墙钟时间减半。CPU 时间的代价取决于 demangler 自己的引用计数开销：swift-demangling 0.7.2 的 `Demangler` 在 `require(pop())` 这类写法上会整份复制自身，多线程同时复制节点栈时互相抢引用计数，CPU 时间约为单线程的 2.3 倍；修掉这处复制后只多约四分之一。

### interface 的 import 列表从节点池里收

`moduleNamesInAllSymbols(in:)` 沿每个符号的根节点在节点池里做前序遍历，每个节点只进一次：同样的子树在池里是同一个节点，第二次遇到时它能贡献的模块名第一次都已收过，所以名字和它们第一次出现的顺序都与逐棵树完整遍历相同（`moduleNamesMatchAWalkOfEveryTree` 钉住）。以前 `SwiftInterfaceBuilder.collectModules()` 对 `allSymbols(in:)` 的每棵树做一次泛型的整树遍历，SwiftUI 的 interface 准备阶段因此多出约 450 亿条指令。

### 迟到的名字

不在建索引那一趟里的名字（`demangledNodeReference(for:in:)` 被问到表外的符号时）demangle 进 `Storage` 自己持有的一个可追加的 `SharedNodeStore`（`lateNameStore`），结果按名字缓存，demangler 拒绝的名字也缓存成 `nil`、不重试。这个 store 故意不和 `InternedNodeReferenceCache` 的镜像 store 共用：两者的驱逐时机不同，共用会让驱逐之后两边引用不同的 store。**demangle 跑在锁外面**，锁里只做「不存在才插入」：竞争的 misser 各自 demangle 进同一个 store，结构化去重让它们拿到同一个引用。

## 紧凑存放

2026-12-09 起（RuntimeViewer 提案 `0127-index-memory-slimming`「索引瘦身」），`Storage` 里三样逐行的东西改成更紧的形态。三样都不改任何查询的结果，只改它们在内存里的样子：

- **按偏移的行索引是平铺的 `SymbolRowOffsetTable`**（MachOKitExtensions `MachOSymbols`，`@_spi(Internals)`），不再是 `[Int: SymbolRowBucket]` 字典。采集时照旧用字典累积，冻结时一次转成三个数组：排好序的偏移、每个偏移的行在哪里结束、首尾相接的行号，查找按偏移二分（`rows(atOffset:)`）。字典每项 12 字节，槽位与哈希表的空槽另付约三倍；平铺之后只剩数组本身。每个偏移下的行保持采集时的插入顺序（含「最后一次为准」后仍留在旧偏移下的行），文件的行照旧登记在原始值与换算后的偏移两处，所以 `symbols(for:in:)` 与同一地址的分组读到的行序列和原来逐行相同。规则与证据在 MachOKitExtensions 的 [SymbolIndex.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/SymbolIndex.md)。
- **每行的根节点下标是 `RootNodeIndexTable`**（`RootNodeIndexTable.swift`），内部一行一个 `UInt32`：节点下标的原始值，`UInt32.max` 表示 demangler 拒绝了这一行的名字（没有 store 会发到这个位置）。原来的 `[NodeStore.NodeIndex?]` 因为可选值的标签把每行撑到 8 字节，现在是一半。它遵循元素为 `NodeStore.NodeIndex?` 的 `RandomAccessCollection`，读的地方照旧按可选下标取；下标从原始值还原，靠 swift-demangling 以 `@_spi(Storage)` 公开的 `NodeIndex(rawValue:)` 与 `rawValue`。代价只在 Debug：原始值放不下下标的来源标签，从它还原的下标只查越界、不查来自哪个 store，与 Release 相同。
- **`symbolRowsByKind` 的每个数组在冻结时按元素数重建**（`compactedToCount()`）。这张表列出几乎每一行，追加留下的余量最多是元素数的一倍，原来会跟着索引活一辈子。别的行表按成员种类分桶、或已经是单行形态，没有收。

拆表（`DemangledSymbol(symbol:)` 存进声明模型前的 detach）产出的单行表由 MachOKitExtensions 的 `SymbolTable(standaloneSymbol:)` 造，那里已改成行与名字字节一次分配，本模块的调用点不用改。`SymbolIndexCompactStorageTests` 钉住三样的等价与尺寸。

## 成员索引

成员与全局变量按入口节点归类：getter、setter，SE-0507 的 `borrow` / `mutate` 访问器（`vb` / `vz`），以及 SE-0400 的 init accessor（`vi`）都算属性或下标的成员符号——只声明 `borrow` / `mutate` 的属性没有 getter 符号，漏了它们整个成员就不见了。`_read` / `_modify` 及其新 ABI 版本不收进成员桶。**新加一种进成员桶的 accessor 要改两处名单**：分桶的 switch 之前还有一道 `Node.Kind.isMember`（文件末尾），不在名单里的入口节点直接被丢掉，什么错误也不报。按 kind 的索引（`symbols(of:in:)`）不受这两处影响，每个符号都记一行。

第二段有五个成员索引，键相同（成员种类 → 打印出的类型名 → 类型的上下文节点）：

| 索引 | 查询 | 存的是 |
|---|---|---|
| `memberSymbolRowsByKind` | `memberSymbols(of:…)` | 实现符号 |
| `methodDescriptorMemberSymbolRowsByKind` | `methodDescriptorMemberSymbols(of:…)` | `Tq` method descriptor 符号 |
| `protocolWitnessMemberSymbolRowsByKind` | `protocolWitnessMemberSymbols(of:…)` | protocol witness 符号 |
| `objcThunkMemberSymbolRowsByKind` | `objcThunkMemberSymbols(of:…)` | `@objc` thunk（`$s…To`）自己的行 |
| `specializedInitializerSymbolRowsByKind` | `specializedInitializerSymbols(of:…)` | initializing entry point 的函数签名特化副本（`$s…fcTf…`），只收 `constructor` |

`@objc` thunk 不是成员符号，成员索引不收它；它照旧进 thunk 属性的标记表（只记成员名，供 `applyThunkAttributes` 打 `@objc`），此外按它进入的成员归进 `objcThunkMemberSymbolRowsByKind`。后两个索引是给优化构建用的：成员的 Swift 函数体被内联进 thunk、Swift entry point 被删掉之后，thunk 或特化副本是这个成员仅剩的符号，声明模型从它造替身成员（[ThunkOnlyObjCMembers.md](../../ThunkOnlyObjCMembers.md)）。`…ToTm`（合并后的 thunk 函数体）以 `mergedFunction` 开头，不进 thunk 索引。

### 解析某一个类型必须用带 node 的重载

成员、`typeInfo`、thunk 属性这几个索引的 key **不是单射的**：第一层是打印出来的类型名，用 `.interfaceTypeBuilderOnly` 打印，会剥掉 private discriminator，于是不同文件里同名的 private 类型共用一个名字桶（issue #115：dump 路径按名字查，把两个类型的成员混进了同一个声明；见 [PrivateTypeMemberAttribution.md](../../PrivateTypeMemberAttribution.md)）。所以：

> 解析**某一个**类型的成员、信息、属性，必须用带 node 的重载：`memberSymbols(of:for:node:in:)`、`methodDescriptorMemberSymbols(of:for:node:in:)`、`objcThunkMemberSymbols(of:for:node:in:)`、`specializedInitializerSymbols(of:for:node:in:)`、`typeInfo(for:node:in:)`、`thunkAttributeMembers(of:for:node:in:)`。只带名字的那几个重载会故意把所有子桶摊平，只用于「所有打印成这个名字的类型」这种聚合查询。

**带 node 的重载按「是不是同一个声明」找，不按结构相等。** 约束 extension 里声明的类型，符号和描述符对外层 extension 的写法有七种不同（提案 [0124](../../../Evolutions/0124-members-of-types-in-constrained-extensions.md)）：

| 情形 | 符号 | 描述符 |
|---|---|---|
| 类型只有一个无约束的泛型参数 | 完整签名，多一个参数个数 | 只有约束 |
| extension 在类型已有约束上再加一条 | 只写新加的 | 全部列出 |
| 约束是 `Sendable` 这类标记协议 | 有这条约束 | 不记 |
| 被扩展的类型嵌在另一个泛型类型里（`extension Outer.Middle where Value == Int`） | 外层是裸名 `Outer.Middle` | 外层带实参 `Outer<Int>.Middle` |
| 约束落在关联类型上 | `A.Stride` | `A.Strideable.Stride` |
| 参数是 `~Copyable`，extension 写了 `where Value: ~Copyable` | 在 extension 里 | 直接挂在类型下 |
| 同上，extension 没写 | 直接挂在类型下 | 在 extension 里 |

按结构比，这样的类型一个成员都查不到，而且不报错：查询返回空数组，输出里只剩存储字段。所以比较走 `NodeReference.namesSameDeclaration(as:)`：去掉每层的泛型实参；extension 所在的模块就是声明被扩展类型的模块时，把它当成那个类型本身，否则比模块名、不比签名；名字、private discriminator、种类逐字比较；函数、闭包这类上下文按结构比较。忽略签名不会认错类型：同一个模块不能在两个约束不同的 extension 里声明同名类型，编译器报重复声明。

查找只写在 `entries(for:named:in:bucket:)` 一处：桶里只有一项且结构相等时直接返回，否则取桶里所有同一声明的项。外层是 `Array`、`Optional`、`Dictionary` 时，描述符一侧带着实参的名字印成语法糖（`[A].Segment.X`），和键 `Swift.Array.Segment.X` 不同，第一次没查到、外层又确实绑着实参时，去掉语法糖再查。**在别处拿类型节点对应类型，也用 `namesSameDeclaration(as:)`，不要写 `structurallyEquals`**；`OverrideSymbolMatcher`、`@Observable` 的识别和合成 `==` 的判断都是这样。它不看泛型实参：要比的是带实参的类型时（字段记录的类型对访问器的类型，`MemberDefinitionBuilder.storedPropertyIdentities`），先看结构相等，再看逐个比较实参的 `namesSameType(as:)`。

去掉实参也意味着 `Box<Int>` 与 `Box` 是同一个声明。特化出来的定义因此不能拿自己的名字来查：成员是按泛型参数写的。`TypeDefinition.namesDeclaredType(in:)` 挡住这一条，绑了实参的特化定义不查成员符号。

还有一种对不上：带 `@_originallyDefinedIn` 的类型，约束 extension 也标了这个属性时，符号里 extension 的模块是旧的，描述符里是新的。光看两棵树分不清它和别的模块声明的同名类型，所以没有放宽，这样的类型仍然没有成员。

`protocolWitnessMemberSymbols` 没有带 node 的重载。批量消费者用 `…(of:excluding:in:)` 一次拿全部类型，结果按 `StructuralNodeReferenceKey` 分组（见 [`StructuralNodeReferenceKey`](StructuralNodeReferenceKey.md)）。

## 同一地址上的符号按归属分组

identical code folding 会把许多 conformance 内容相同的 witness 实现合并到一个地址上——SwiftUI 里一个 `_destroySelf` 或值 witness 的实现挂着上千个名字。要在这样的地址上找「属于某个 conformance 的那个」或「属于某个协议的那个」，用 `symbols(for:ownedBy:ownerKind:printedWith:in:)`（提案 [0065-faster-lazy-definition-indexing](../../../Evolutions/0065-faster-lazy-definition-indexing.md)）：

- `SymbolOwnerKind.conformingType` 是符号树里第一个 `protocolConformance` 的第一个子节点，`.protocol` 是第一个 `protocol` 节点，按调用方给的打印预设打印后比较。
- 结果按 `symbols(for:in:)` 的顺序排列，带查询偏移。
- 每个「地址 + 规则 + 预设」第一次被问到时在 `Storage` 上分组一次（锁外计算、锁内先到者胜），之后每次是两次字典查找。

以前 `ExtensionDefinition`、`ProtocolDefinition`、`ProtocolConformanceDumper`、`ProtocolDumper` 都是把这个地址的名字逐个 demangle、搜索、打印再比较，每个 conformance 来一次，对别名组大小是平方级：SwiftUI 一个镜像检查 365 万次、只涉及 17,852 个不同的名字。**新的「在别名里找归属」的代码走这个查询，不要再逐个比较。** `ClassDumper.validNode` 与 `OverrideSymbolMatcher` 按声明上下文结构相等来认领，规则不同、实测开销可以忽略，没有改。`SymbolOwnerGroupingTests` 钉住。

## 导出事实与本地符号

`Storage` 带着 `.swift` 表的**导出事实**（`SymbolExportFacts`，采集方式见 MachOKitExtensions 的 [SymbolIndex.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/SymbolIndex.md)），撑起三态的 `isExported(name:in:)`：`nil` 表示这个镜像没有导出信息，**此时绝不标注**。注意 `NlistProtocol.isExternal` 只指**未定义的导入**（`N_EXT` 加 `N_UNDF`），导出的定义同样带 `N_EXT`，不要拿它当「是否导出」。成员级的判定走 `isExportedIncludingDerivedSymbols(names:in:)`：成员任一入口（自身或 `Tj` / `Tq` / `Tu` 派生形式）导出即为导出，interface 的 `// not exported` 注释和 ABI 快照的 `MemberRecord.isExported` 都问这一处。声明级的判定见 SwiftDeclaration 的 [`ExportStatus`](../SwiftDeclaration/ExportStatus.md)。

同一趟还记下镜像**有没有 local Swift 符号**（`hasLocalSwiftSymbols(in:)`，取自 `.swift` 表的 `hasLocalSymbols`，提案 [0081-evolution-unobservable-presence](../../../Evolutions/0081-evolution-unobservable-presence.md)）：收到的 Swift 符号里只要有一个 `N_EXT` 位为 0（`NlistProtocol.isLocal`，调试用的 STABS 条目不算）就是 `true`。被剥掉 local 符号的镜像——macOS 13.0–14.8 dyld shared cache 里的 SwiftUI——只剩导出的 Swift 名字，非导出的声明在这里根本没有名字，evolution 与 diff 据此把它们记为看不见而不是删除。判据不能用 `!isExternal`：导出符号同样过得了那道过滤。

**按名字问很多次用 `SymbolExportLookup`**（`exportLookup(in:)`）：它拿着镜像的 `Storage`，对一个名字答「没有这个符号 / 有但不导出 / 导出」（`SymbolPresence`）。`hidesVisibleDeclarations` 说链接器有没有藏掉编译器给模块外看的东西：有 property descriptor 或类方法的 dispatch thunk 存在却不导出，或者一个 Swift 符号都不导出。协议要求的 dispatch thunk 不算，开了 library evolution 的模块给 `internal` 协议也发。两者都给访问级别的恢复用，见 [`AccessLevelRecovery`](../SwiftInspection/AccessLevelRecovery.md)。`hasDispatchThunks(ofModuleNamed:)` 说镜像里的这个模块开没开 library evolution，`isForeign(moduleNamed:)` 说一个声明是不是从别的模块复制进来的。`storedPropertySymbols(for:node:in:)` 给出一个类型留下的字段偏移符号、`read` 访问器与 property descriptor，泛型参数可以是 `~Copyable` 的类型写在 extension 里的也算（`DemanglingNode.typeDeclaringMember`）。

## `_symbolic` 符号表

编译器给每条带 symbolic reference 的 mangled name 生成一个链接器去重用的符号（`_symbolic ` / `_default assoc type ` 开头），名字里按引用顺序写出每个被引用者的完整 mangling。`SwiftSymbolTableRouting` 把它们分进采集的 `.symbolicMangling` 表，存为 `Storage.symbolicManglingSymbolTable`——同一个 `SymbolTable` 结构、同样的名字来源与偏移换算，但**不进任何索引**：`symbols(for:in:)`、`containsSymbol(named:)`、导出事实都看不到它们，这些名字也从不 demangle。唯一的出口是 `symbolicManglingSymbols(in:)`（`SymbolicManglingSymbols`，按名字找位置的集合；名字的拆分在 `SymbolicManglingSymbolName`），解码在 SwiftInspection 的 [`SymbolicManglingIndex`](../SwiftInspection/SymbolicManglingIndex.md)：它要读 mangled name 的字节，本模块够不到 ABI 模型。

> 被引用者不能单独 demangle：同一个 mangler 依次写出它们，后面的会用 substitution 借用前面的。一律经 `SymbolicManglingIndex.referentNode(of:in:)` 拿节点。

细节与实测：[SymbolicManglingSymbols.md](../../SymbolicManglingSymbols.md)。

## 契约与陷阱

- **不要重新引入带缓存的 demangle**。全模块（以及上层）用 `demangleAsNodeTransient` + `Node.createTransient`；一棵用完即弃的树必须是 transient 的，否则全局 `NodeCache` 会随浏览一路涨。
- **不要在锁里做可能阻塞的大栈跳转**：在 512 KB 线程上每次 demangle 都要跳到大栈 worker 并阻塞等它，持锁跳转会让等锁的线程全排在跳转后面。要么先跳到大栈再加锁（第二段的构建就是这样），要么在锁外 demangle、锁里只插入（迟到的名字）。
- **改本模块的结构布局要先 `swift package clean`**。SwiftPM 增量构建被观察到链接了陈旧的下游目标文件，症状是运行时在 `outlined destroy` 里 SIGSEGV。公开类型跨模块搬家或翻转依赖边同样会触发（2026-09-12 有一次实例）——先 clean，再诊断。

## 测试

| 套件（`Tests/SwiftSymbolsTests/`） | 钉住什么 |
|---|---|
| `SymbolIndexStoreFixtureTests` | SwiftFixture 上的查询结果；`compactValueLayouts` 钉住值类型尺寸 |
| `SymbolIndexDemangledIndexTests` | 两段式构建、`DemanglingWave` 的结果与不卡死 |
| `SymbolIndexModuleNameTests` | 节点池收模块名与逐树遍历相同 |
| `SymbolOwnerGroupingTests` | 同一地址按归属分组 |
| `ExportedSymbolFactsTests` | 导出事实与本地符号判定 |
| `SymbolTableEquivalenceTests`、`SwiftSymbolTableRoutingTests` | 识别前缀与 demangler 一致、routing 的分表 |
| `SwiftSymbolLanguageRegistrationTests` | 加载时注册与静态归档锚点 |
| `SymbolicManglingSymbolCollectionTests` | `_symbolic` 符号表的收集 |
| `SymbolIndexStoreNamingScanTests` | 源码里没有裸的 `SymbolIndexStore` |
| `SymbolIndexCompactStorageTests` | 平铺的偏移表就是采集冻结出的那张、按名字查偏移与逐行遍历一致；根节点下标经原始值往返、每行 4 字节、存的树与行名一致；`symbolRowsByKind` 与采集的分类相同且不留余量 |

另有 `ExecutableImageSymbolOffsetTests`（SwiftInterfaceTests）：主可执行文件的符号偏移。

## 相关文档

- [SwiftSymbols.md](../SwiftSymbols.md)：所属模块的总结。
- MachOKitExtensions [SymbolIndex.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/SymbolIndex.md)：符号表、采集与 C/C++ 符号索引。
- [SymbolIndexStoreMemoryOptimization.md](../../SymbolIndexStoreMemoryOptimization.md)、[NodeStoreMigrationPlan.md](../../NodeStoreMigrationPlan.md)、[NodeStoreMigrationOpenIssues.md](../../NodeStoreMigrationOpenIssues.md)。
- [PrivateTypeMemberAttribution.md](../../PrivateTypeMemberAttribution.md)、[SymbolicManglingSymbols.md](../../SymbolicManglingSymbols.md)、[ThunkOnlyObjCMembers.md](../../ThunkOnlyObjCMembers.md)。
