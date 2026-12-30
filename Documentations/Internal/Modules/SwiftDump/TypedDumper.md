# `TypedDumper`

> 类型参考文档（type reference），属于 [SwiftDump 模块](../SwiftDump.md)，随代码维护。读者：维护者。
> 文件：`Sources/Output/SwiftDump/Protocols/TypedDumper.swift`、`TypedDumper+InitAccessors.swift`、`Dumper.swift`、`NamedDumper.swift`、`ConformedDumper.swift`、`Dumpable.swift`、`NamedDumpable.swift`、`ConformedDumpable.swift`、`Utils/DumperMetadataContext.swift`、`Extensions/TypeWrapper+Dumper.swift`。

## 它是什么

`TypedDumper` 是 `StructDumper`、`EnumDumper`、`ClassDumper` 共同遵循的 `package` 协议，处在一个两层的协议族里：

- **对外**：`Dumpable`（`dump(using:in:)`）、`NamedDumpable`（加 `dumpName(using:in:)`）、`ConformedDumpable`（加 `dumpTypeName` / `dumpProtocolName`）。ABI 层的实体经扩展遵循它们，`DumpRequest` 和宿主只看这一层。
- **对内**：`Dumper<Dumped, MachO>`（`declaration`、`body`）、`NamedDumper`（加 `name`）、`ConformedDumper`（加 `typeName`、`protocolName`）、`TypedDumper`（加 `fields` 与特化 metadata）。全部是 `package`，属性都是 `@SemanticStringBuilder` 的 `async throws` getter。

`TypedDumper` 要求 `Dumped: TopLevelType` 且描述符是 `TypeContextDescriptorProtocol`，并带一个关联类型 `Metadata: MetadataProtocol` 和可选的 `metadataContext: DumperMetadataContext<Metadata>?`。有没有这份 metadata，决定了 dump 打印的是泛型定义本身还是某个特化。

## 用法与生命周期

普通 dump 走公开入口，dumper 不带 metadata：

```swift
let configuration: DumperConfiguration = .demangleOptions(.default)
let text = try await structValue.dump(using: configuration, in: machOFile).string
```

`Struct.dump(using:in:)` 的调用链：

```text
Struct.dump(using:in:)
└─ LargeStackTaskExecution.run
   └─ StructDumper(self, using:in:)          // metadataContext: nil
      └─ body
         ├─ privateDeclarationSourceFileComments
         ├─ declaration                      // keyword, name, generic signature
         ├─ fields                           // FieldLayoutRenderer + field records
         └─ memberSymbols(of:for:node:in:)   // one group per MemberKind
```

要打印特化，调用方自己带上 metadata：`TypeContextWrapper.dumper(using:metadata:in:)` 按类型种类建对应 dumper，或者像测试那样直接构造：

```swift
let specializedMetadata = try StructMetadata.createInProcess(Box<Int>.self)
let metadataContext = DumperMetadataContext(
    metadata: specializedMetadata,
    readingContext: InProcessContext.shared
)
let dumper = StructDumper(structValue, metadataContext: metadataContext, using: configuration, in: machOImage)
let fields = try await dumper.fields.string
```

dumper 是值类型，用完即弃，不缓存任何东西；每次读 `body` 都重新读描述符和符号索引。

## 特化 metadata 怎么进来

`DumperMetadataContext` 把 metadata 和**读它用的 reading context** 绑在一起。进程内特化出的 metadata（`createInProcess`）的 `offset` 是绝对地址，必须经 `InProcessContext` 解释；拿 dumper 的 `machO` 去解析，会把绝对地址当成镜像内偏移加上镜像基址，读到野指针，以 `SIGBUS` 崩溃，`try?` 接不住。所以解析一律走 `resolvedMetadataWrapper()`，不要走 `machO`。

`TypeContextWrapper.dumper(using:metadata:in:)` 按这条规则选 context：泛型类型的 metadata 配 `InProcessContext.shared`，非泛型配 `MachOContext(machO)`。没传 metadata 时，泛型类型得到 nil，非泛型类型调描述符的 metadata accessor 现取一份。`enum` 与 `optional` 两种 wrapper 都取 `EnumMetadata`，运行时只按 kind 区分它们。

有了 metadata，代入分三处：

- **头部的名字**：`boundDumpedMetatype()` 把 metadata 指针按位转成 `Any.Type`，`boundDumpedTypeNode()` 经 `RuntimeTypeNameDemangling.node(forMetatype:)` 得到绑定后的节点，交给 `BoundDumpedTypeNameRenderer`（在 `SwiftDeclarationRendering`）。它只把类型自己的骨架标成声明，`<…>` 里的类型参数保持引用样式。三个 dumper 的 `declaration` 在绑定时跳过泛型签名子句，否则会印出 `Foo<Int><A: Hashable>`。
- **字段类型**：`fieldDemangledTypeNode(for:)` 先试 `substitutedFieldNode`：仅在泛型、读取器是 `MachOImage`、`resolveFieldMetatype` 解得出时，用运行时的 `getTypeByMangledNameInContext` 带着特化 metadata 解析字段的 mangled name。否则退回 `SymbolicDemangler.demangleType` 读二进制里的原始字节；结果里有 kind-9 的 accessor function reference 时，再按本类型的 `GenericParameterDepthLayout` 离线读 thunk。
- **成员符号查找**不代入：按名字查符号用的 interface 名永远走未绑定的那条路，并且按索引的键印（`.interfaceTypeBuilderOnly`）。按 `.interface` 印会带上约束 extension 的签名、漏掉 `__C`，这两类类型在 `dump` 里就没有成员。

`resolveFieldMetatype` 与 `boundDumpedMetatype` 是**协议要求**而不只是扩展方法，默认实现返回 nil，`Metadata` 是值类型 metadata 或 `ClassMetadataObjCInterop` 的受约束扩展各给一份实现。做成要求是为了经 `Self` 调用时动态派发到受约束的实现；只写成扩展方法，`fieldDemangledTypeNode` 永远调到返回 nil 的默认版本，代入悄悄失效。

## 字段关键字

`fieldDeclarationKeywords(for:typeNode:fieldName:isFinal:)` 从字段记录和类型节点推出存储修饰与可变性：`weak`、`unowned(unsafe)`（节点里有 unmanaged）、`unowned`、`lazy var`（字段名是 lazy 存储的名字，由 `LazyStorageName` 识别：5.1 起的 `$__lazy_storage_$_x` 与之前的 `x.storage`，`lazy` 总是配 `var`），其余按记录的 `isVariadic` 标志出 `var` 或 `let`；`weak` / `unowned` 也可以配 `let`（Swift 5.9 起允许）。`isFinal` 只有 `ClassDumper` 传（提案 [0006](../../../Evolutions/0006-final-keyword-and-lazy-accessor-type-recovery.md)）。

`TypedDumper+InitAccessors` 在 SE-0400 init accessor 的符号上方加一行注释，写它初始化哪些字段：二进制不记录 `@storageRestrictions`，所以按 `InitAccessorFieldInference` 从本类型的字段记录推断，规则与声明模型索引时用的同一套（提案 [0094](../../../Evolutions/0094-init-accessor-recovery.md)）。

## 契约与陷阱

- 特化 metadata 只经 `DumperMetadataContext.resolvedMetadataWrapper()` 解析，不经 `machO`。
- 没有 metadataContext 时，结构体和类的 `FieldLayoutRenderer` 以 `autoResolveAccessorMetadata: false` 建，不自己跑 accessor：裸 dumper 不印运行时偏移。枚举的布局注释保持默认，会自己解析枚举的 metadata。
- 运行时类型变节点只走 `RuntimeTypeNameDemangling.node(forMetatype:)`：裸的 `_mangledTypeName` 加 demangle 会把 private 类型的匿名上下文拼成描述符地址，头部印出 `struct .WindowPortal<…>`。
- 公开入口都包在 `LargeStackTaskExecution.run` 里；直接构造 dumper 的调用方要自己保证大栈。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `SpecializedDumperFieldTypeTests`（MachOSwiftSectionTests） | 结构体、枚举、类的特化 dump 在字段里印出具体类型；同一结构体的两个特化互不串 |
| `BoundDumpedTypeNameRendererTests`（SwiftDumpTests） | 绑定名的骨架是声明、类型参数保持引用，含 `Foo<X>.Bar` 这种父类型绑定的形状 |
| `GenericParameterDepthDumpTests` | 中间层不声明参数、约束 extension 跨多层时，参数按规范深度命名 |
| `InitAccessorDumpTests` | init accessor 的字段注释在 debug、release、剥符号几种构建下的表现 |
| `ConstrainedExistentialFieldDumpTests` | 受约束 existential 字段印出协议名 |

## 相关文档

- [SwiftDump.md](../SwiftDump.md)：所属模块的总结。
- [ClassDumper](ClassDumper.md)、[ProtocolConformanceDumper](ProtocolConformanceDumper.md)。
- [SpecializedInterfaceBoundRenderingRestoration.md](../../SpecializedInterfaceBoundRenderingRestoration.md)：interface 那条路怎么用同一个绑定名渲染器。
- [FieldLayoutRendererReaderSpecialization.md](../../FieldLayoutRendererReaderSpecialization.md)：字段布局注释在进程内与离线两种读取器上的分工。
- [OfflineGenericSpecialization.md](../../OfflineGenericSpecialization.md)：`GenericParameterDepthLayout`。
