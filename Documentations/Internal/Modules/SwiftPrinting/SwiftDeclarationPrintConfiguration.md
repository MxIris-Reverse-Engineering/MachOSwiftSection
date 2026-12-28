# `SwiftDeclarationPrintConfiguration`

> 类型参考文档（type reference），属于 [SwiftPrinting 模块](../SwiftPrinting.md)，随代码维护。读者：维护者。
> 文件：`Sources/Output/SwiftPrinting/SwiftDeclarationPrintConfiguration.swift`、`SwiftDeclarationPrintConfiguration+Spelling.swift`、`SwiftDeclarationPrintConfiguration+Transformers.swift`；打印器一侧的落点在 `SwiftDeclarationPrinter+VisibilityRegions.swift`、`SwiftDeclarationPrinter+DefinitionRegions.swift`、`SemanticExtensions/SemanticComponents.swift`。

## 它是什么

`SwiftDeclarationPrintConfiguration` 是 `SwiftDeclarationPrinter` 的全部开关，一个 `Equatable`、`Sendable` 的值类型。CLI 的 flag、`SwiftSectionKit` 的请求字段和 RuntimeViewer 的设置界面最后都落到它上面。

它的选项分三种，改一个选项之前先弄清它属于哪种：

1. **决定印不印的**：偏移、地址、布局注释、stripped symbolic item、导出过滤、访问级别、宏展开、按 selector 名推断 `@objc override`。每一个都对应 SwiftDeclarationRendering 里的一个 `SwiftVisibilityOption`，标记模式靠这个对应关系工作。
2. **决定怎么拼写的**：`usesModuleSelectors`、`usesExistentialAny`、`cImportedTypeNameSpelling`、`protocolRequirementPlacement`、`memberSortOrder`。
3. **给宿主做标记的**：五个 `marks…` 开关。关着时输出逐字节不变。

另有一组 transformer 闭包（成员地址、vtable 偏移、字段偏移、展开的字段偏移树、类型布局、enum 布局）和 `cTypeReplacements`，以及离线布局要用的 `staticLayoutDependencyResolution`。

## 用法与生命周期

```swift
var configuration = SwiftDeclarationPrintConfiguration()
configuration.printFieldOffset = true
configuration.usesModuleSelectors = true
configuration.marksOptionalContent = true

let printer = SwiftDeclarationPrinter(configuration: configuration, in: machO)
// later, before another print
printer.updateConfiguration(configuration)
```

打印器把配置放在 `@Mutex` 后面，可以在两次打印之间整体换掉。`updateConfiguration(_:)` 只在静态布局 provider 的输入（要不要 provider、按哪种依赖解析）变了时才丢弃已建好的 provider：RuntimeViewer 每次打印前都塞一份多半没变的配置，每次重建都要重新打开依赖闭包。`StaticFieldLayoutProviderReuseTests` 钉住这一点。

## 决定印不印的选项

`isEnabled(_:resolvesOpaqueTypes:)` 把每个 `SwiftVisibilityOption` 映射到配置里的一个布尔值。`opaqueTypeResolution` 是例外：它不是配置项，而是「打印器上有没有注册 opaque resolver」，所以由调用方传进来。`isVisibilityOptionEnabled(_:resolvesOpaqueTypes:)` 是同一个判断的字符串版本，宿主投影标记过的打印时用。

打印器里每一处「看选项决定印不印」都走 `SwiftDeclarationPrinter.optionalContent(_:content:)`，而不是直接读配置：不标记时它照选项决定，标记时它永远印、包进按选项取条件的 `VisibilityRegion`。新加一个这样的选项，要同时加 `SwiftVisibilityOption` 的 case、`isEnabled` 的分支和所有落点的 `optionalContent`，否则标记模式下投影不回原样。

几个选项的语义要留意：

- `printExportStatus` 是 `// not exported` 标注，`printExportedDeclarationsOnly` 是同一事实的过滤形态；两者都只在有确定的否定结论时动手，没有证据就保留（见 [`SwiftDeclarationPrinter`](SwiftDeclarationPrinter.md#导出过滤)）。
- `printAccessLevel` 写出恢复的访问级别：关键字在声明前，只知道「不公开」或 setter 更窄时在上一行加注释。它读声明模型里已经算好的 `accessLevel`，与前两个选项互不影响（规则见 [`AccessLevelRecovery`](../SwiftInspection/AccessLevelRecovery.md)）。
- `infersObjCOverridesFromSelectorNames` 默认关：interface 没有地方说明哪个关键字只凭名字推断，而 dump 会标出这种推断，所以总是印。它只会补 `override`，不会凭空造出 `@objc(name)`。
- `expandsMacros` 打开时 `@Observable` 的类逐字节回到折叠之前的样子；diff 与 evolution 渲染器始终印展开，因为它们比较的是二进制里有什么。

## 决定怎么拼写的选项

`usesModuleSelectors`（SE-0491，`Swift::Int`，默认关，[0064-module-selectors](../../../Evolutions/0064-module-selectors.md)）和 `usesExistentialAny`（SE-0335，默认开，[0092-existential-any](../../../Evolutions/0092-existential-any.md)）要到达每一个名字，包括交给别的打印器去拼的那些。`+Spelling` 为此定义了 `DemangleOptions.interfaceSpellingOptions`（只改拼写、不改内容的那几项上游选项），配置的 `spellingOptions` 与节点打印器的 `spellingOptions` 都换算成它：委托给上游 `NodePrinter` 的节点、问 opaque resolver 要的约束文本都带上它，同一个声明里不会混用两种拼写。固定预设 `.default`、`.interface` 两项都不带，用在显示上就会漏。

`cImportedTypeNameSpelling` 决定 C 导入类型用 Swift 名还是 C 名，声明、成员类型、extension 头与布局注释一致；`.cName` 不问任何 resolver（[0106](../../../Evolutions/0106-c-imported-type-name-spelling.md)、[0109](../../../Evolutions/0109-consistent-c-imported-type-spelling.md)）。`protocolRequirementPlacement` 决定协议要求写在协议的 `where` 里还是对应的 `associatedtype` 上，两种写法表达同一组要求（[0073-protocol-requirement-placement](../../../Evolutions/0073-protocol-requirement-placement.md)）。`memberSortOrder` 的默认 `.byCategory` 让 class 的 vtable 成员按槽号排在最前，其余按类别分组。

## 六个 `marks…` 开关

| 开关 | 打印器做什么 | 提案 |
|---|---|---|
| `marksOptionalContent`（标记模式） | 受选项控制的内容全部印出，各自包进 `VisibilityRegion`；冻结后按任一配置投影，结果与用那份配置直接打印逐字节相同 | [0056](../../../Evolutions/0056-visibility-regions.md)、[0083](../../../Evolutions/0083-exported-only-marking-mode.md) |
| `marksNestedDefinitions` | 每个嵌套类型或协议包进以 `mangleAsString(name)` 为身份的 `DefinitionRegion` | [0068](../../../Evolutions/0068-nested-definition-regions.md) |
| `marksCommentStructure` | 每条注释带上种类（`AnnotationRegion`）和各段角色（`AnnotationSegment`） | [0084](../../../Evolutions/0084-comment-structure.md) |
| `marksAttachedMacros` | 宏属性与被跟踪属性折叠出的声明各包一个区域，宿主据此放置内联展开 | [0093](../../../Evolutions/0093-observable-macro-folding.md) |
| `marksMembers` | 每个成员连同它上面的注释包进 `AnnotationRegion.Kind.member(_:)`，种类里带成员的键，与 `SwiftInterfaceMember.identifier` 相同，宿主据此在文本与成员列表之间来回找；键的写法与哪些不标见 [`SwiftInterfaceEntryCatalog`](../SwiftInterface/SwiftInterfaceEntryCatalog.md#成员的键) | [draft](../../../Evolutions/draft-member-addresses-and-type-interface.md) |
| `marksCImportedTypeNames` | Swift 名与 C 名不同的 C 导入类型名包进带两个名字的区域 | [0106](../../../Evolutions/0106-c-imported-type-name-spelling.md) |

标记模式有两处容易漏的配合：opaque 类型的约束要先注册 opaque resolver 才有东西可标；导出过滤要先装 `installExportFilterScope(types:protocols:)` 才能对 extension 下结论（`SwiftInterfaceBuilder.printRoot()` 在标记模式下也会装）。按 selector 名推断的两种裁决会差出 `final`，所以两者不同时 `printUnderObjCVerdicts` 各印一份，各自挂在该选项开或关的区域里。

`marksNestedDefinitions` 的契约写在配置的 doc comment 里：父定义在 `level` 1 打印并冻结后，取出深度为 `d` 的区域、去掉 `d + 1` 层缩进，等于该定义单独打印的结果。这条契约对打印器的约束见 [`SwiftDeclarationPrinter`](SwiftDeclarationPrinter.md#nested-definition-的打印只能通过缩进依赖-level)。例外是 exported-only 过滤下「未导出父类型里嵌着一个导出的子类型」（Foundation 有这种），宿主要单独打印那个子定义。

`marksCommentStructure` 下大多数注释各是一个区域，三种是区域树：`fieldOffset` 下挂展开的偏移树，`enumLayoutCase` 每行一个子区域，`conditionalWitness` 每个分支一个子区域。transformer 印出的注释只有一段 `text`，模板之外没人知道它由什么组成。`FrozenSemanticString.separatingAnnotationRegions()` 分离后得到的字符串与不标记时逐字节相同。

## 成员注释构件

`SemanticComponents.swift` 里的 `OffsetComment`、`AddressComment`、`VTableOffsetComment`、`ExportStatusComment` 是成员上方那几行注释的构件，都带 `marksStructure` 参数，`marksCommentStructure` 由此到达它们。`ExportStatusComment` 没有 `emit` 参数：调用方在跑导出查询之前就按配置判过了。`ImportsBlock` 是 interface 开头的 import 列表。

## Transformer 与 `cTypeReplacements`

`+Transformers` 的 `applyTransformers(_:)` 把 OutputTransformer 模块里启用的模板装进对应的闭包槽，禁用的模块把槽清回内置渲染；手工赋过的闭包会被覆盖。transformer 的模板语言与 CLI 接口见 [CLITransformerTemplateInterface.md](../../CLITransformerTemplateInterface.md)。手写的 transformer 闭包要用给定的缩进开始它写的每一行，否则 `marksNestedDefinitions` 的契约不成立。

`cTypeReplacements` 只用在 interface 从 ObjC 一侧读出的类型上（`@objc @implementation` 类从 ivar 恢复的存储属性，[0112-objc-ivar-type-recovery](../../../Evolutions/0112-objc-ivar-type-recovery.md)），只替换属性类型本身，不替换指针所指或元素类型；原样印出，所以写 Swift 代码里的名字、不带模块。

## 契约与陷阱

- **新的「印不印」选项必须进 `SwiftVisibilityOption`**，并在每个落点走 `optionalContent`，否则标记模式投影不回原样。
- **新的拼写选项必须进 `interfaceSpellingOptions`**，否则委托给上游或 resolver 的名字拼写不一致。
- **`marks…` 开关关着时输出逐字节不变**，加新开关也要守住这条，并由对应的契约测试检查。
- **Transformer 闭包对缩进负责**。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `SwiftPrintingTests/StaticFieldLayoutProviderReuseTests` | 配置相等或只改不相干的选项时保留布局 provider，provider 的输入变了才重建，标记模式也需要 provider |
| `SwiftInterfaceTests/VisibilityRegionProjectionTests` | 标记模式的打印投影到每种配置都等于直接打印，含 `@Observable` fixture 与 exported-only fixture |
| `SwiftInterfaceTests/NestedDefinitionRegionContractTests` | 嵌套定义取出后等于单独打印；`unmarkedPrintsAreUnchanged` 钉住关闭时不变 |
| `SwiftInterfaceTests/CommentStructureContractTests`、`CommentStructureShapeTests`、`ConditionalWitnessCommentStructureTests` | 分离后的字符串等于不标记的打印；区域树的形状 |
| `SwiftInterfaceTests/ModuleSelectorInterfaceTests`、`ExistentialAnyInterfaceTests` | 两个拼写选项到达每个名字；`any` 默认开 |
| `SwiftInterfaceTests/ProtocolRequirementPlacementInterfaceTests` | 两种放置方式印出的协议编译回同一个 requirement signature |
| `SwiftInterfaceTests/CImportedTypeNameSpellingTests` | C 导入类型名的两种拼写 |

## 相关文档

- [SwiftPrinting.md](../SwiftPrinting.md)：所属模块的总结。
- [`SwiftDeclarationPrinter`](SwiftDeclarationPrinter.md)：这些开关的落点。
- [`NodePrintable`](NodePrintable.md)：拼写选项在节点打印器里怎么用。
- 术语表 [marking mode](../../../Glossary.md)。
- [CLITransformerTemplateInterface.md](../../CLITransformerTemplateInterface.md)、[OutputTransformerMigration.md](../../OutputTransformerMigration.md)、[ExportedOnlyInterfaceFiltering.md](../../ExportedOnlyInterfaceFiltering.md)。
