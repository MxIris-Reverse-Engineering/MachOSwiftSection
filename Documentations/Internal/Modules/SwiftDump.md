# SwiftDump 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`SwiftDump/`](SwiftDump/) 目录下。

## 模块定位

SwiftDump 是 `dump` 的输出路径：给 ABI 层读出的顶层实体（`Struct`、`Enum`、`Class`、`Protocol`、`ProtocolConformance`、`AssociatedType`，以及没有 `__swift5_*` 描述符的 `ObjCImplementationClass`、`SwiftDeclaredObjCProtocol`、`ObjCCategoryProtocolAdoption`）各配一个 dumper，把描述符和符号索引里的事实直接拼成 `SemanticString`。

**它不经过声明模型。** `interface` 走 `SwiftIndexing` 建模型、`SwiftPrinting` 从模型打印；dump 每个实体当场读描述符、当场向 `SwiftSymbolIndexStore` 要成员符号，打印「记录上写着什么」：带地址、vtable 槽位、`Tq` 符号这类证据注释，成员按符号原样列出、按 `MemberKind` 分组，不还原源码形态。dump 的类型头也是自己的：拿到特化后的进程内 metadata 时，头部打印绑定后的名字（`Box<Int>`），字段类型同步代入。两条路共享的部分（渲染配置 `DumperConfiguration`、字段布局注释 `FieldLayoutRenderer`、泛型签名与 opaque type 的辅助、`BoundDumpedTypeNameRenderer`）在下一层的 `SwiftDeclarationRendering`；这条分界的来历见 [LeafMigrationPlan.md](../LeafMigrationPlan.md)，它造成的回归与修复见 [LeafMigrationRegressionAudit.md](../LeafMigrationRegressionAudit.md)、[LeafMigrationRegressionFixes.md](../LeafMigrationRegressionFixes.md)。

它是叶子模块：`Sources/` 里只有 `SwiftSectionKit` 的 `DumpRequest`、`swift-section` 的 `DemangleOptionGroup` 和测试支持（`SwiftSectionFixtureSupport`）import 它。哪个实体按什么顺序 dump、失败怎么报、名字怎么交给宿主（提案 [0059](../../Evolutions/0059-dump-declaration-identity.md)），都在 `DumpRequest`，见 [SwiftSectionKit.md](SwiftSectionKit.md)。

## 从哪读起

1. `Protocols/` 下的几个协议，然后读 [`TypedDumper`](SwiftDump/TypedDumper.md)：公开入口 `Dumpable` 和内部 `Dumper` 的分工、特化 metadata 怎么进来。
2. 改类型的输出读 `StructDumper`（最短，是三个类型 dumper 的样板），再读 [`ClassDumper`](SwiftDump/ClassDumper.md)；改遵循的输出读 [`ProtocolConformanceDumper`](SwiftDump/ProtocolConformanceDumper.md)。
3. 写测试照 `Tests/SwiftDumpTests/Snapshots/SwiftFixtureDumpSnapshotTests.swift`：对 SwiftFixture 逐类别 dump，和 `__Snapshots__/` 里的文本比。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 协议 | `Protocols/Dumpable.swift`、`NamedDumpable.swift`、`ConformedDumpable.swift`、`Dumper.swift`、`NamedDumper.swift`、`ConformedDumper.swift`、`TypedDumper.swift`、`TypedDumper+InitAccessors.swift` | 公开的 `…Dumpable` 给调用方，`package` 的 `…Dumper` 给实现；`TypedDumper` 带特化代入与字段关键字 |
| 公开入口 | `Dumpable/*+Dumpable.swift` | 每种实体的 `dump(using:in:)` 与 `dumpName…`，在大栈执行器上建对应 dumper |
| 类型 dumper | `Dumper/StructDumper.swift`、`EnumDumper.swift`、`ClassDumper.swift`、`Extensions/TypeWrapper+Dumper.swift`、`Utils/DumperMetadataContext.swift` | 头部、字段、成员符号；`TypeContextWrapper.dumper(using:metadata:in:)` 是带特化 metadata 的入口 |
| 协议与遵循 | `Dumper/ProtocolDumper.swift`、`ProtocolConformanceDumper.swift`、`AssociatedTypeDumper.swift`、`WitnessImplementationLines.swift` | 协议要求与默认实现、遵循的 witness、associated type 的 witness |
| ObjC 一侧 | `Dumper/ObjCImplementationClassDumper.swift`、`SwiftDeclaredObjCProtocolDumper.swift`、`ObjCMemberRendering.swift`、`Dumpable/ObjCCategoryProtocolAdoption+Dumpable.swift` | `@objc @implementation` 类、Swift 声明的 `@objc` 协议、category 采纳的协议，以及成员上的 ObjC 注释文案 |
| 占位 | `Dumper/ExtensionDumper.swift` | `ExtensionDumper` / `GlobalDumper` 是空壳，没有调用方；extension 与全局声明 dump 不输出 |

## 重要类型

- [`TypedDumper`](SwiftDump/TypedDumper.md)：三个类型 dumper 的共同协议，连同 `Dumper` 协议族、`DumperMetadataContext`。决定特化 metadata 怎么把泛型参数代入头部和字段，以及 `var` / `let` / `weak` / `lazy` 关键字怎么从字段记录推出来。
- [`ClassDumper`](SwiftDump/ClassDumper.md)：最大的 dumper。vtable 槽位的成员归属（先 `Tq` 符号、后实现地址）、`override` 与 default override、`final` 字段还原、`distributed`、ObjC 祖先链与 selector 注释、只剩 `@objc` thunk 的成员。
- [`ProtocolConformanceDumper`](SwiftDump/ProtocolConformanceDumper.md)：一条遵循记录的 `extension T: P`。resilient witness 的符号归属、默认实现标注、`--emit-witness-implementations` 的 witness 行。
- `ObjCImplementationClassDumper`：`@objc @implementation` 类没有 Swift 描述符，事实全来自 ObjC 类列表与符号表；先印 ObjC 一侧（类对象、ivar、方法、属性、协议），再按 `ClassDumper` 的方式列 Swift 成员符号。不猜：没符号的 IMP 印地址（提案 [0046](../../Evolutions/0046-objc-implementation-class-recognition.md)、[0112](../../Evolutions/0112-objc-ivar-type-recovery.md)，实现说明 [ObjCImplementationClassRecognition.md](../ObjCImplementationClassRecognition.md)）。
- `WitnessImplementationLines`：witness 行的问答与拼写，provider 由宿主经 `DumperConfiguration.witnessImplementationProvider` 给（提案 [0116](../../Evolutions/0116-witness-implementation-references.md)）。

## 关键契约

- **dump 打印记录，不打印模型**：成员来自符号索引的 `memberSymbols`，新推断要同时接 interface 时写在 `SwiftDeclaration` 的 `index(in:)`，dump 这边另行读同一份证据。
- **每个公开 `dump(using:in:)` 都包在 `LargeStackTaskExecution.run` 里**：直接构造 `package` 的 dumper 的调用方（测试）自己负责大栈。
- **按名字查成员一律带上下文节点**：`memberSymbols(of:for:node:in:)`，节点 demangle 失败才退回只按名字的合并桶（issue #115，同名 private 类型共用一个打印名）。
- **按地址挑符号走 `SwiftSymbolIndexStore.symbols(for:ownedBy:ownerKind:printedWith:in:)`**：`ProtocolDumper` 和 `ProtocolConformanceDumper` 曾在循环里逐个 demangle、打印，被 identical code folding 放大成平方级热点（提案 [0065](../../Evolutions/0065-faster-lazy-definition-indexing.md)）。
- **已认领的节点按 `StructuralNodeReferenceKey` 去重**：节点来自不同 store，裸 `NodeReference` 做 key 会漏判。
- **没有 metadataContext 就不跑 accessor**：结构体和类的字段注释用 `autoResolveAccessorMetadata: false`，离线的布局注释靠 `DumperConfiguration.staticFieldLayoutProvider`（[FieldLayoutRendererReaderSpecialization.md](../FieldLayoutRendererReaderSpecialization.md)）。
- **注释直接用 `Comment(…)`**：`CommentConstructionScanTests` 扫的四个模块不含 SwiftDump，dump 的注释不带 `StructuredComment` 的结构。

## 测试锚点

`Tests/SwiftDumpTests/` 里：`SwiftFixtureDumpSnapshotTests` 按 SwiftFixture 的每个源文件类别比整段 dump 文本（`.snapshots(record: .missing)`，重录要删 `.txt`），`SwiftFixtureCoverageInvariantTests` 保证每个类别都有快照测试；`PrivateTypeMemberAttributionTests` 钉住同名 private 类型各自的成员，`LocalTypeDumpTests` 钉住两个方法里的同名局部类型各在自己的方法下；`GenericParameterDepthDumpTests` 钉住泛型参数按 `GenericParameterDepthLayout` 命名；`ModuleSelectorDumpTests`、`ExistentialAnyDumpTests` 钉住 dump 跟随拼写选项；`ObjCImplementationClassDumpTests`、`SwiftDeclaredObjCProtocolDumpTests`、`CustomObjCClassNameDumpTests` 钉住 ObjC 一侧的实体。各 dumper 专属的套件列在对应类型文档里。

## 相关文档

- [SwiftSectionKit.md](SwiftSectionKit.md)：`DumpRequest` 的编排与输出端。
- [SwiftDeclaration.md](SwiftDeclaration.md)、[SwiftPrinting.md](SwiftPrinting.md)：interface 那条路。
- [SwiftSymbols.md](SwiftSymbols.md)：`memberSymbols`、`symbols(for:ownedBy:…)`。
- [LeafMigrationPlan.md](../LeafMigrationPlan.md)、[SpecializedInterfaceBoundRenderingRestoration.md](../SpecializedInterfaceBoundRenderingRestoration.md)、[InterfaceHeaderAndExportStatusAnnotations.md](../InterfaceHeaderAndExportStatusAnnotations.md)。
