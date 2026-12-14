# `SymbolicDemangler`

> 类型参考文档（type reference），属于 [SwiftInspection 模块](../SwiftInspection.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/SwiftInspection/SymbolicDemangler.swift`。

## 它是什么

编译器写进 metadata 的 mangled name（字段类型、extension 的被扩展类型、泛型需求的主语）里嵌着 **symbolic reference**：一个控制字节加四字节相对偏移，指向镜像里的 context descriptor、opaque type descriptor、protocol descriptor 或 existential shape。普通 demangler 只认字符串，遇到它们无从下手。`SymbolicDemangler` 是能读这类名字的 demangler：读出被引用的描述符，建出编译器本来会在那里 mangle 的子树，做法照搬 runtime 的 `ResolveAsSymbolicReference` + `_swift_buildDemanglingForContext`。context descriptor、泛型需求列表这类根本没有字符串形式的东西，它也直接建出名字树。

它只走「mangled name / 描述符 → 节点」这个方向，从不读 `Metadata` 记录；「metadata 指针 → 类型」那个方向是 `RuntimeMetadataTypeBuilder` 的事。旧名 `MetadataReader` 借自 `swift/Remote/MetadataReader.h`，那个类主要干的恰好是另一个方向，所以改了名（提案 [0022](../../../Evolutions/0022-rename-metadata-reader-to-symbolic-demangler.md)）；`MetadataReader` 还留着一个 deprecated typealias。

它是一个无实例的 `enum`，标着 `@_spi(Internals)`，用它要写 `@_spi(Internals) import SwiftInspection`。

## 用法与生命周期

```swift
// A field's type: the mangled name carries symbolic references.
let fieldTypeNode = try SymbolicDemangler.demangleType(
    for: fieldRecord.mangledTypeName(in: machO.context),
    in: machO.context
)

// A context descriptor has no string form at all.
let typeNameNode = try SymbolicDemangler.demangleContext(
    for: .type(typeContextDescriptorWrapper),
    in: machO.context
)
```

入口一览：

| 入口 | 输入 | 说明 |
|---|---|---|
| `demangleType(for: MangledName, in:)` | 带 symbolic reference 的类型名 | 走 memo |
| `demangleTypeUncached(for:in:)` | 同上 | 不读也不写 memo，给深度递归的调用方 |
| `demangleContext(for:in:)` | `ContextDescriptorWrapper` | 走 memo |
| `demangleType(for: Symbol, in:)` | 描述符符号（`…Mn`、`…Mp`、`…MQ`） | 剥成它命名的上下文，走 memo |
| `buildGenericSignature(for:in:)` | `GenericRequirementDescriptor` 列表 | 建 `dependentGenericSignature`，任一需求读不出就整体返回 `nil` |
| `demangleSymbol(for:in:)` / `demangleSymbolReference(for:in:)` | 普通符号 | 直接转给 `SwiftSymbolIndexStore`，后者给 `NodeReference` 不物化 |
| `extendedTypeContextDescriptor(forExtendedContext:in:)` | extension 的 extended context | 被扩展类型的描述符，`SwiftIndexing` 用它给 C typedef 的 extension 定 kind |
| `instantiatedTypeNode(for:binding:in:)` | 描述符 + `GenericArgumentBinding` | 一次实例化的名字，见下文 |

调用链（以 `demangleType` 为例）：

```text
demangleType(for:in:)
└─ SymbolicDemanglerCache.demangleType          // memo by the context's cacheScope
   └─ demangle(for:kind: .type, in:)
      ├─ demangleAsNodeTransient(…, symbolicReferenceResolver:)
      │  └─ resolver(kind, directness, index)    // one call per symbolic reference
      │     ├─ .context → buildContextMangling → buildContextDescriptorMangling (recursion limit 50)
      │     ├─ .accessorFunctionReference → node carrying the target's offset
      │     ├─ .(non)uniqueExtendedExistentialTypeShape → the shape's existential type
      │     └─ .objectiveCProtocol → objectiveCProtocolReferenceNode
      └─ ExtendedExistentialTypeResolution        // only if the name refers to a shape
```

**解析失败不抛错，留成未解析。** resolver 里任何一步抛错都吞掉、返回 `nil`，demangler 把这个引用留成未解析的节点；整个名字只有在 demangle 本身失败时才抛。

## 各类 symbolic reference

- **context**（直接或经一个指针槽间接）：读出描述符后照 `buildContextDescriptorMangling` 建树。间接引用落在 bind 符号上时，用 `_buildContextManglingForSymbol` 从符号名里剥出它命名的上下文。描述符是 opaque type 时不建树，而是造一个 `opaqueTypeDescriptorSymbolicReference`，它的 `index` 是：读取器映射在本进程（`InProcessContext`、进程内的 `MachOImage` 或包着它的读取器）时为描述符的**绝对地址**，和 runtime 的约定一致；离线时为偏移本身。读回 `index` 的一方问自己的读取器 `asMachOImage` 来区分两者。偏移为负（只有读本进程内存却没声明的读取器会产生）时引用留成未解析，不 trap。
- **accessor function**：指向一个解析函数，离线没法执行，只记下目标的偏移。真正去读这类引用的是 `SwiftThunkAnalysis`（[SwiftThunkAnalysis.md](../SwiftThunkAnalysis.md)）。
- **extended existential shape**：换成 shape 的 existential 类型；整个名字建完后再由 `ExtendedExistentialTypeResolution` 把泛化实参代换回去，`any Boxed<Int>` 才不会读成 `Swift.Int`（提案 [0092](../../../Evolutions/0092-existential-any.md)）。
- **Objective-C protocol**：IRGen 把协议的类型平铺成 `So9NSCopying_p`，demangle 出来恰好四层 `Type → ProtocolList → TypeList → Type(Protocol)`。`objectiveCProtocolReferenceNode(fromExistential:)` 只按这四层取，形状不对就返回 `nil`，绝不在树里搜（提案 [0021](../../../Evolutions/0021-metadata-reader-deterministic-node-extraction.md)，「去搜索化」）。

## 从 context descriptor 建名字

`buildContextDescriptorMangling` 是 runtime `_buildDemanglingForContext` 与 Remote Mirror `buildContextDescriptorMangling` 的移植：先建父上下文，再按自身 kind 拼节点，递归最多 50 层。

- **类型与协议**：名字是描述符里的标识符，再过 `cImportedTypeIdentity`（下一节）。
- **extension**：被扩展类型从 extended context 的 mangling demangle 出来，经 `extendedNominalNode(fromExtendedContext:)` 剥掉 `BoundGeneric*` 外壳只留 nominal（IRGen 写的是 `Array<A>`，符号里的 `Extension` 节点只带裸 nominal）；有需求就挂上 generic signature。协议 extension 的 `Self` 剥不出 nominal，答 `nil`，runtime 也不解析它。
- **module**：只有模块名；模块上面还有父上下文时答 `nil`。
- **opaque type**：父上下文是匿名上下文时，名字是那个函数（`opaqueReturnTypeOf(<function>)`），**按描述符判断**，不看父上下文 demangle 成了什么——不带 discriminator 的匿名上下文 demangle 成它自己的父上下文，看结果会丢掉所有非 private 函数的 opaque type 名字。父上下文是模块时名字挂在模块上。
- **anonymous**：见下下节。

### C 导入类型的身份

`cImportedTypeIdentity(descriptorKind:nameNode:importInfo:isCImportedContext:)` 照 runtime 与 AST mangler 的 `tryAppendClangName` 给 C 导入类型定名字和 kind，让描述符建出的树与符号 demangle 出的树一致（提案 [0023](../../../Evolutions/0023-type-import-info-identity.md)）：

1. import info 有 ABI 名就用 ABI 名（`NSRange` 叫 `_NSRange`）。
2. 被提升成 nominal 的 C typedef 一律是 `typeAlias`，不管描述符的 kind。
3. 否则 `__C` / `__C_Synthesized` 里的 C tag 类型一律是 `structure`，即使描述符说 enum、即使没有 import info——Remote Mirror 的移植在这一点上落后于 runtime。
4. importer 合成的关联实体包成 `relatedEntityDeclName`（`related decl 'e' for CKErrorCode`）。

名字已经不是普通标识符（从匿名上下文领来的私有名）时不动它，C 类型不会住在匿名上下文里。

## 匿名上下文：局部类型与私有类型

匿名上下文代表描述符说不出名字的东西：一个函数、一个闭包，或者函数体里声明的类型、`private` / `fileprivate` 类型各自包着的一层。**它的名字是编译器对它所代表的那个东西的完整 mangling**，来源依次是（提案 [0062](../../../Evolutions/0062-local-type-context-names.md)）：

1. 描述符自己的 mangled name。只有 `-enable-anonymous-context-mangled-names` 才写，driver 只给 `-g -Onone` 加这个选项，也就是 debug 构建才有。
2. 描述符地址上的 `$s<上下文>MXX` 符号（`anonymousContextName(ofDescriptorSymbolNamed:)`），镜像保留了 local 符号时才有。
3. `_symbolic` 符号记下的局部类型全名（`AnonymousContextNameIndex`，见 [`SymbolicManglingIndex`](SymbolicManglingIndex.md#anonymouscontextnameindex)）。dyld shared cache 里的 OS 框架前两样都没有，只剩这一样。

后两样经私有协议 `SymbolLookupContext` 取，`MachOContext` 和 `InProcessContext` 各实现一份；不实现它的 `ReadingContext` 只能用第一样。

**名字怎么用**，分三种情况：

- **领名（adopt）**：类型或协议的父上下文是匿名上下文、匿名上下文的名字第二个子节点是 `privateDeclName` 或 `localDeclName`、且其中的标识符等于描述符自己的名字时，`adoptAnonymousContextName` 把这个名字整个拿来当类型的名字，父上下文跳过匿名上下文，名字自己的上下文（外层函数或闭包，或私有类型所在的模块、类型、extension）当父节点。局部类型的父上下文仍是匿名上下文（函数的），这时**直接用领来的上下文代表上面整条匿名链**，不再逐层建——非 private 函数的匿名上下文没有 discriminator，逐层建会 demangle 成它的父上下文，函数就丢了。
- **只贡献 discriminator**：没被领名的匿名上下文，只有包着私有类型时才产出 `anonymousContext(<discriminator>, <parent>)`，下一层把它变成 `privateDeclName`；否则它被跳过，里面的类型 demangle 成 internal 的样子。**discriminator 只从被包住的类型自己名字里的 `privateDeclName` 读**（`privateDiscriminatorIdentifier(ofPrivateTypeNamed:)`，名字不是私有类型的就答 `nil`），读不到再问 `AnonymousContextNameIndex`。以前取上下文名字里第一个 `privateDeclName`，会借到外层私有函数的 discriminator，伪造出不存在的私有类型。
- **位置名**：三个来源都没有、类型名是普通标识符、父上下文是匿名上下文且它的父上下文也是匿名上下文（说明是函数体里的局部类型，不是最外层私有类型的那一层）时，`positionNameOfUnnamedLocalType` 用匿名上下文的地址起名 `Holder.(Visitor in $1a2b3c)`，挂在最近的有名上下文下，这是 runtime 和 Remote Mirror 的约定；否则两个方法里同名的局部类型会合成一个。地址取镜像自己的地址空间：cache 里的镜像是 unslid 地址，文件是文件自己的地址，进程内按镜像相对地址折算，**三条读取路径给出同一个名字**。这个名字形状和私有类型一样，下游只能用 `LocalTypeNaming` 区分，见 [SwiftInspection.md](../SwiftInspection.md#重要类型)。

进程内的三个 `package` 入口 `anonymousContextName(forAnonymousContextAt:)`、`privateDiscriminator(forAnonymousContextAt:)`、`positionName(forAnonymousContextAt:)` 给 `SwiftDeclarationRendering` 的 `RuntimeTypeNameDemangling` 用：runtime 把匿名上下文拼成 `$<地址>`，靠这三个入口把它换成与描述符建出的同一个名字。

## 实例化的名字：`instantiatedTypeNode(for:binding:in:)`

离线特化要一个和 runtime 给同一实例化起的一样的名字：`Outer<Swift.Int>.Inner<Swift.String>`、`Outer<Swift.Int>.Middle`。它就是 `buildContextDescriptorMangling` 多带一个 `ContextInstantiation`，照 runtime `_buildDemanglingForContext` 的 `usedDemangledGenerics` 从外往里分配实参：一层类型上下文的累计参数数超过外层已用的数量，中间那段实参就成它自己的 `boundGeneric*` 层；不声明参数的层保持普通 nominal。实参来自 [`GenericArgumentBinding`](GenericParameterDepthLayout.md#genericargumentbinding)，必须包括被 same-type 需求固定的非 key 参数（提案 [0069](../../../Evolutions/0069-offline-generic-specialization.md)）。

**一处故意与 runtime 不同**：extension 上下文把实参代换进它的被扩展类型，每一层都绑。runtime 只绑最外层，对 `extension Outer.SecondMiddle where …` 会把所有实参塞进 `SecondMiddle` 一层而 `Outer<A>` 不绑，那不是任何实例化的名字。和 runtime 一样，extension 节点不带 generic signature。

调用方：`SwiftSpecialization` 的 `GenericInstantiation` 与 `SwiftThunkAnalysis` 的 `ThunkTypeNodeBuilder`。

## memo

`SymbolicDemanglerCache` 记下三类昂贵的工作：按 mangled name 的字节元素、按 context descriptor 的偏移、按描述符符号名（`nil` 结论也记，不再重试）。**存在哪一层看读取上下文的 `cacheScope`**（术语见 [Glossary.md](../../../Glossary.md)）：

| `cacheScope` | 存到 | 何时清 |
|---|---|---|
| `.image(identifier:)`（`MachOContext`） | 该镜像的 `SharedCache` 条目，驱逐组 `.demangleMemo`，follows `.internedNames` | 随镜像缓存由 `SharedCacheRegistry` 驱逐；`removeCache(for:)` 是显式形式 |
| `.process`（`InProcessContext`） | 进程级静态 `processScopedStorage` | 从不清，大小受进程内 demangle 过的不同名字数限制 |
| `.uncached`（没有身份的上下文） | 不存 | — |

**memo 里存的是 `NodeReference`，不是 `Node`。** 值经 `InternedNodeReferenceCache` 驻留进按镜像的 scope store，与声明模型的名字树共享存储；命中时现物化一棵新树。所以 memo 不持有 class `Node`，返回的节点**从不跨调用共享**，长期状态必须按结构做 key，不能按返回节点的 `ObjectIdentifier`。背景见 [MetadataReaderCacheRetirement.md](../../MetadataReaderCacheRetirement.md)。memo 的值指向驻留存储，所以驱逐组 follows `.internedNames`，驻留 store 被清时 memo 一起清。

`isCacheEnabled` 是常量 `true`：打印会从多个任务同时调用这里（提案 [0066](../../../Evolutions/0066-concurrent-definition-printing.md)），可设置的开关就得在最热的入口上加锁。进程内另有两张按地址的表，记匿名上下文的名字和 discriminator（提案 [0067](../../../Evolutions/0067-nested-field-offset-memoization.md)）：进程内解析一个匿名上下文要重建所属镜像并扫它的符号表，而 cache 里的镜像符号几乎都剥光了，扫也是白扫。

## 契约与陷阱

- **不想往 memo 里留东西就用 `demangleTypeUncached`。** 进程级 memo 从不驱逐；已移出本仓库的交叉引用分析（`CrossReferenceAnalyzer.swiftTypeKeys(in:)`）这类只要一个 key 的调用方不能在里面留树，测试用 `processScopedMemoHoldsType(for:)` 检查。
- **形状固定的节点按层取，不搜索。** ObjC 协议引用、extension 的被扩展 nominal 都按 IRGen 写下的固定层数取，形状不符就返回 `nil`。新加的提取也照此写。
- **描述符建出的树要和符号 demangle 出的树一致。** 两条产线的名字会在声明模型里相遇、做 key 比较；改建树规则时用 `CImportedTypeIdentityFixtureTests.descriptorDerivedTreesMangleTheWayTheCompilerDoes` 和 `SymbolicManglingIndexTests.descriptorBuiltNamesAgreeWithTheCompilersSpelling` 两类测试对照编译器的拼法。
- **匿名上下文的名字整取，discriminator 只从被包住的类型读**，见上文；局部类型与私有类型用 `localTypeNaming` 区分，不按字符串。
- **父链有长度上限。** 建树递归 50 层，畸形二进制的父链成环时读成不可读，不会崩溃或卡死（`ParentChainCycleTests`）。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `SymbolicDemanglerImageTests`、`SymbolicDemanglerFileTests`（`Tests/SwiftInspectionTests/SymbolicDemanglerTests.swift`） | 文件与进程内镜像上 demangle 类型、上下文、协议、遵循、关联类型 |
| `BuildGenericSignatureTests`、`SymbolicDemanglerNodeStructureTests` | 空需求答 `nil`；conformance / same-type / layout 需求的节点形状 |
| `SymbolicDemanglerFixedShapeExtractionTests` | ObjC 协议引用按四层取、其它形状拒绝；extension 被扩展类型剥 bound generic，协议 extension 不解析 |
| `CImportedTypeIdentityRuleTests`、`CImportedTypeIdentityFixtureTests` | C 导入类型四条规则；描述符建的树按编译器的方式 mangle、按 runtime 的方式打印 |
| `LocalTypeContextNameTests` | 文件、镜像、进程内描述符都给局部类型编译器的拼法；私有方法不把 discriminator 借给局部类型；剥光符号时位置名互不相同、文件与进程内一致 |
| `AnonymousContextPrivateDiscriminatorTests` | 系统 cache 与进程内的私有类保住 discriminator；每个 Swift 类 demangle 出它的 ObjC runtime 名；进程内 memo 前后一致 |
| `ReadingContextCacheScopeTests` | memo 按 `cacheScope` 落层，没有身份的上下文不缓存 |
| `WrappedReaderDemanglingTests` | 包装读取器与底下镜像 demangle 一致，未声明的包装不 trap |
| `PerImageCacheEvictionTests`（SwiftIndexingTests） | 驻留 store 被清时 memo 一起清；最后一个 indexer 清 memo |
| `InstantiatedTypeNameTests`（SwiftSpecializationTests） | 离线实例化名与 runtime 一致，含 extension 逐层绑定 |
| `RuntimeTypeNamePrivateDiscriminatorTests`（SwiftDeclarationRenderingTests） | runtime 名里的 discriminator 与描述符建的名字一致 |

## 相关文档

- [SwiftInspection.md](../SwiftInspection.md)：所属模块的总结。
- [`SymbolicManglingIndex`](SymbolicManglingIndex.md)：匿名上下文名字的第三个来源。
- [`GenericParameterDepthLayout`](GenericParameterDepthLayout.md)：实例化名字用的实参绑定。
- [SymbolicManglingSymbols.md](../../SymbolicManglingSymbols.md)、[MetadataReaderCacheRetirement.md](../../MetadataReaderCacheRetirement.md)、[OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md)。
- 提案：[0021](../../../Evolutions/0021-metadata-reader-deterministic-node-extraction.md)、[0022](../../../Evolutions/0022-rename-metadata-reader-to-symbolic-demangler.md)、[0023](../../../Evolutions/0023-type-import-info-identity.md)、[0062](../../../Evolutions/0062-local-type-context-names.md)、[0069](../../../Evolutions/0069-offline-generic-specialization.md)。
