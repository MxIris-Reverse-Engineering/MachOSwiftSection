# `ExportStatus`

> 类型参考文档（type reference），属于 [SwiftDeclaration 模块](../SwiftDeclaration.md)，随代码维护。读者：维护者。
> 文件：`Sources/Declaration/SwiftDeclaration/Model/ExportStatus.swift`。

## 它是什么

`ExportStatus` 回答「这个声明在不在镜像的 export trie 里」。每个 `TypeDefinition` / `ProtocolDefinition` / `ObjCProtocolDefinition` 带一个，在构造时从声明自己的描述符解析一次，存成 `let`（提案 [0024](../../../Evolutions/0024-exported-declaration-flag.md)，导出标志）。所以 `SwiftDeclarationIndexer.prepare()` 一返回整张表就都有值，宿主可以逐行标注而不必抱着 Mach-O。消费它的有两种方式：`--exported-only` 过滤与 interface 的导出状态注释，见 [ExportedOnlyInterfaceFiltering.md](../../ExportedOnlyInterfaceFiltering.md) 与 [InterfaceHeaderAndExportStatusAnnotations.md](../../InterfaceHeaderAndExportStatusAnnotations.md)。

## 六个值

| 值 | 含义 | 作用域 |
|---|---|---|
| `exported` | 在 trie 里 | 声明级 |
| `notExported` | 不在 trie 里 | 声明级 |
| `imageHasNoExportInformation` | 镜像根本没有 export trie | 镜像级 |
| `descriptorSymbolNameUnresolvable` | trie 没问题，但这一个名字的 remangle 不可信 | 声明级 |
| `declarationHasNoSymbol` | 本来就没有可查的符号（Swift 声明的 `@objc` 协议） | 声明级 |
| `declarationIsCImported` | 符号倒是有，只是那是本镜像的一份副本，不是声明自己的 | 声明级 |

后四个是「没有结论」，**作用域不同，不要混**：`imageHasNoExportInformation` 是镜像级的，此时把它读成「未导出」会把一个 `.o` 文件的每个声明都报成未导出；其余三个只说这一个声明。

对外投影只有两个：`isExported: Bool?`（四个无结论的态都是 `nil`）和 `isDefinitelyNotExported`。**过滤和标注只能依据后者**。

## 怎么判

判定写在 `SwiftInspection` 的 `DescriptorExportVerdict`（dump 也要用它，而 dump 看不到声明模型），`ExportStatus` 只做换算。

类型看 nominal type descriptor 的符号（`…Mn`），协议看 protocol descriptor 的符号（`…Mp`），分三条腿：

1. **描述符所在位置上的符号**。导出的描述符在 trie 里一定有一行；没剥过符号的镜像对非导出的描述符也有一行本地符号。所以这条腿拿到的是编译器自己写出的名字，最可信：一个嵌在**带约束** extension 里的类型（`extension Foo where A: P { public struct Nested {} }`）只把 extension 自己的约束 mangle 进上下文，而模型的名字节点带着完整签名，remangle 出来的名字会查不到 trie、把导出的类型丢掉。
2. **只在描述符上没有符号时**（剥过符号的镜像里的非导出类型）：把描述符名字 remangle 出来去查 trie，trie 即使在符号表不全时也是完整的。名字牵涉带约束的 extension 时拒绝 remangle（正是第一条腿存在的原因），返回 `descriptorSymbolNameUnresolvable`；不带约束的（`extension NSView { struct Nested {} }`，每个嵌在 ObjC 类里的 Swift 类型都是这个形状）照编译器的写法 remangle。
3. **前两条腿没有结论时**，私有或局部声明判 `notExported`（镜像没有导出信息时是 `imageHasNoExportInformation`）。私有或局部由名字认（`isPrivateOrLocal(_:)`），或由包着描述符的匿名上下文认（`isEnclosedByAnonymousContext(_:in:)`）：后者在不给匿名上下文命名、私有类型的名字读出来不带 discriminator 的镜像里照样答得出。提案 [0091-export-verdict-without-local-symbols](../../../Evolutions/0091-export-verdict-without-local-symbols.md)。

**C 导入的描述符不判**。描述符属于 `__C` 或 `__C_Synthesized` 模块时直接是 `declarationIsCImported`，不查 trie：编译器给 Clang 声明的是非唯一链接，每个用到这个 C 类型的模块各自生成一份描述符、谁都不导出，它说明不了类型能不能被外部使用，而本镜像给它写的扩展可以是公开 API（提案 [0083-exported-only-marking-mode](../../../Evolutions/0083-exported-only-marking-mode.md)）。

**`ObjCProtocolDefinition` 只能看名字**：Swift 声明的 `@objc` 协议没有描述符，它的 ObjC 协议记录也从不导出，没有任何自己的符号。私有的（或嵌在私有类型里的）照第三条腿判 `notExported`，其余是 `declarationHasNoSymbol`。

特化出来的 `TypeDefinition` 沿用泛型定义的值：同一个描述符，同一个事实。

## 测试

`ExportStatusTests`、`ExtensionContextExportStatusTests`、`ExportStatusAnnotationTests`、`ExportedOnlyInterfaceTests`（SwiftInterfaceTests）；`ExportStatusDumpAnnotationTests`（SwiftDumpTests）。

## 相关文档

- [SwiftDeclaration.md](../SwiftDeclaration.md)：所属模块的总结。
- [`SwiftSymbolIndexStore`](../SwiftSymbols/SwiftSymbolIndexStore.md#导出事实与本地符号)：判定读的三态 `isExported(name:in:)` 与成员级的判定。
- [`AccessLevelRecovery`](../SwiftInspection/AccessLevelRecovery.md)：建立在这个事实之上的访问级别，存在同一批定义的 `accessLevel` 上。
- [ExportedOnlyInterfaceFiltering.md](../../ExportedOnlyInterfaceFiltering.md)、[InterfaceHeaderAndExportStatusAnnotations.md](../../InterfaceHeaderAndExportStatusAnnotations.md)。
