# `DeclarationRenderConfiguration`

> 类型参考文档（type reference），属于 [SwiftDeclarationRendering 模块](../SwiftDeclarationRendering.md)，随代码维护。读者：维护者。
> 文件：`Sources/Output/SwiftDeclarationRendering/DeclarationRenderConfiguration.swift`、`DemangleResolver.swift`、`SwiftVisibilityOption.swift`、`TransformerClosureFactory.swift`。

## 它是什么

`DeclarationRenderConfiguration` 是一次渲染的全部设置，dump 与 interface 共用：怎么打印类型名（`demangleResolver`）、缩进几级、哪些注释要印（`print…` 开关）、注释用不用模板（transformer 闭包槽）、离线布局从哪来（`staticFieldLayoutProvider`），以及 dump 的两个外挂事实来源（`privateDeclarationSourceFileProvider`、`witnessImplementationProvider`）。它从 `SwiftDump` 抽出来时改了名，旧名 `DumperConfiguration` 作为 typealias 保留，老调用点照常编译。

它同时是**注释的拼装点**：每种注释都有一个 `package` 的 `…Comment` 方法（`fieldOffsetComment`、`memberAddressComment`、`enumLayoutComment`……），负责缩进、选模板还是内置格式、标不标结构、换行。后端和打印器只调这些方法，不自己拼注释文字。

## 用法与生命周期

`@MemberwiseInit(.public)` 生成的初始化器只要求 `demangleResolver`，其余都有默认值（缩进 1、所有开关关）。dump 由 `DumpRequest` 建一个用到底；interface 打印器为每个类型按它的嵌套层级现建一个：

```swift
let renderConfiguration = DeclarationRenderConfiguration(
    demangleResolver: typeDemangleResolver,   // the printer's own type printer
    indentation: level,
    printFieldOffset: configuration.printFieldOffset,
    printTypeLayout: configuration.printTypeLayout,
    staticFieldLayoutProvider: staticFieldLayoutProvider(),
    marksOptionalContent: configuration.marksOptionalContent
)
.markingCommentStructure(configuration.marksCommentStructure)
.spellingFieldLayoutTypeNamesThroughResolver(true)
```

两个 `package` 开关（`marksCommentStructure`、`spellsFieldLayoutTypeNamesThroughResolver`）标着 `@Init(.ignore)`，不进公开初始化器，只能经上面两个返回副本的方法设：它们是打印器的内部决定，dump 永远不设。

## 类型名：`DemangleResolver`

`DemangleResolver` 有两种：`.options(DemangleOptions)` 用固定选项打印 node，`.builder` 交给一个 async 闭包（interface 打印器传的是它自己的类型打印器）。泛型重载 `resolve(for: some DemanglingNode)` 在 `.options` 下直接从 node 的存储打印，不物化 node；只有 `.builder` 才物化，因为闭包签名吃的是 `Node`。

`.options` 的固定预设不带模块选择器和 `any`。注释里出现的类型名要跟声明里的一致，就得走 `.builder`：嵌套偏移树的行默认印建树时的 `.default` 拼写，打印器设了 `spellsFieldLayoutTypeNamesThroughResolver` 后改经 `fieldLayoutTypeName(printedName:typeNode:)` 用 resolver 重新拼；resolver 失败或拼出空串时退回原来的拼写，一行不会丢掉类型（提案 [0109](../../../Evolutions/0109-consistent-c-imported-type-spelling.md)）。

## 开关与两种标记

`print…` 开关一项对应一种注释。四个辅助方法决定一段内容出不出、怎么包：

| 方法 | 作用 |
|---|---|
| `isEnabled(_:)` | 某个 `SwiftVisibilityOption` 的开关是否打开；这个配置不管的选项（如 `printPWTOffset`）一律答关 |
| `producesContent(for:)` | 要不要把内容算出来：开关开着，或者正在标记可选内容 |
| `optionalContent(_:content:)` | 开关开着就输出内容；标记可选内容时总输出，但包进以该选项为条件的 `VisibilityRegion` |
| `commentRegion(_:content:)` | 标记注释结构时把一组注释包进一个 `AnnotationRegion`（字段偏移连同下面的树、树的一行连同它的子行、一个 case 的布局块） |

**标记可选内容**（`marksOptionalContent`，公开）：每条布局注释都算出来并输出，由宿主按 `SwiftVisibilityOption` 投影成「某组开关下会印什么」，开关一变不用重新打印（提案 [0056](../../../Evolutions/0056-visibility-regions.md)）。区域的条件名就是 `SwiftVisibilityOption` 的 raw value（`swift.printFieldOffset` 等）。

**标记注释结构**（`marksCommentStructure`，`package`）：每条注释放进它那一种的 `AnnotationRegion`，各段带上角色，宿主据此画标签、折叠（提案 [0084](../../../Evolutions/0084-comment-structure.md)）。细节见 [`StructuredComment`](StructuredComment.md)。

## transformer 槽

八个可选闭包槽（`memberAddressTransformer`、`fieldOffsetTransformer`、`typeLayoutTransformer`、`enumLayoutTransformer`、`enumLayoutCaseTransformer`……）有值时，对应注释改用闭包的输出。闭包包在 `IdentifiableClosure` 里，按创建时的 UUID 判等，不比较闭包本身。`applyTransformers(_:)`（`TransformerClosureFactory.swift`）把一份 `Transformer.SwiftConfiguration` 里启用的模块装进槽里、清掉停用的；这套接线以前在 RuntimeViewer 里，搬进库后宿主一次调用就装好；SwiftSectionKit 的 dump / interface 请求经 `applyTransformersEnablingCommentKinds(_:)` 调它，顺带打开启用模块对应的注释开关，CLI 的 `--transformer-config` 走这条路（[CLITransformerTemplateInterface.md](../../CLITransformerTemplateInterface.md)、[OutputTransformerMigration.md](../../OutputTransformerMigration.md)）。

模板的输出经 `templatedComment(_:as:)` 打印：标记注释结构时它是一整个 `text` 段，因为只有模板知道自己的文字由什么组成。

## 契约与陷阱

- **注释一律经这里的 `…Comment` 方法或 `comment(_:as:)` 输出。** 直接把 `StructuredComment` 追加进 `SemanticString`，标记注释结构时它不在任何区域里，`CommentStructureContractTests` 会报。
- **打印出的内容只能经缩进依赖层级。** interface 打印器用 `indentation: level` 让注释和字段对齐；宿主开 `marksNestedDefinitions` 时会把嵌套定义从父定义里取出、每层去掉一级缩进，得到的必须和单独打印那个定义逐字相同。注释里写死层级、或者某一行不经 `indentString` / `Indent(level:)` 缩进，宿主那边会悄悄错位（`NestedDefinitionRegionContractTests`）。
- **`typeLayoutTransformer` 只管进程内路径。** `staticTypeLayoutComment(_:)` 故意不经它，见 [`FieldLayoutRenderer`](FieldLayoutRenderer.md#契约与陷阱)。
- **开关之间有依赖**：展开的嵌套偏移树挂在字段偏移下面，只有 `printFieldOffset` 和 `printExpandedFieldOffsets` 都开才印。
- **dump 独有的注释种类是 `package` 的**（`deletedMethodSlot`、`ambiguousAttribution`、`spareBits`）：dump 不标记注释结构，这几种不会出现在宿主的区域里。
- 两个 provider 只被 dump 读，每次问都必须只是一次查表：宿主要在打印前把整个镜像算完。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `CommentStructureContractTests`（SwiftInterfaceTests） | 标记后的 interface 去掉标记与普通打印逐字相同，且每条注释都在某个区域里；不标记的打印不带任何标注 |
| `CommentStructureShapeTests`（SwiftInterfaceTests） | 字段偏移连同树、enum 摘要与每个 case 的块、元组类型布局、算不出的偏移说明原因 |
| `NestedDefinitionRegionContractTests`（SwiftInterfaceTests） | 嵌套定义取出、去缩进后与单独打印逐字相同 |
| `CImportedTypeNameSpellingTests`（SwiftInterfaceTests） | 嵌套偏移树的类型名跟声明里的拼写一致 |

## 相关文档

- [SwiftDeclarationRendering.md](../SwiftDeclarationRendering.md)：所属模块的总结。
- [SwiftPrinting.md](../SwiftPrinting.md)：interface 打印器自己的配置（`SwiftDeclarationPrintConfiguration`）怎么映射到这里。
- [`StructuredComment`](StructuredComment.md)、[`FieldLayoutRenderer`](FieldLayoutRenderer.md)。
- 提案 [0056](../../../Evolutions/0056-visibility-regions.md)（可见性区域）、[0084](../../../Evolutions/0084-comment-structure.md)（注释结构）、[0068](../../../Evolutions/0068-nested-definition-regions.md)（嵌套定义区域）。
