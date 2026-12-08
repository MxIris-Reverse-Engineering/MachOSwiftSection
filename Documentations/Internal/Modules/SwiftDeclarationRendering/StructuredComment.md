# `StructuredComment`

> 类型参考文档（type reference），属于 [SwiftDeclarationRendering 模块](../SwiftDeclarationRendering.md)，随代码维护。读者：维护者。
> 文件：`Sources/Output/SwiftDeclarationRendering/StructuredComment.swift`、`StructuredComment+Factories.swift`、`StructuredComment+EnumLayoutCase.swift`、`AnnotationRegionKind+SwiftComments.swift`。

## 它是什么

`StructuredComment` 是打印器输出的一条注释，表示成一串**段**（`Segment`），每段是一截文字加上它在注释里的**角色**：`marker`（`// `、`/* `）、`label`（`Address`）、`qualifier`（`getter`）、`separator`（`: `）、`key`、`value`（`0x135DC`）、`name`、`type`、`treePrefix`（`│   ├── `）、`text`（散文），以及不扮演任何角色的 `plain`（多行注释里的换行与缩进）。角色类型就是 swift-semantic-string 定义的 `AnnotationSegment.Role`，宿主那边用同一套。

它是 `PlainAtomicSemanticComponent`，平时打印成**一个** `.comment` atom，文字是各段拼起来，和以前的 `Comment(...)` / `InlineComment(...)` 逐字、逐 atom 相同，所以引入它没有改变任何输出。多出来的只有各段的角色：打印器标记注释结构时，同样的文字会变成带角色的 annotated atom，放进这条注释那一种的区域里，RuntimeViewer 据此画标签和折叠（提案 [0084](../../../Evolutions/0084-comment-structure.md)）。它是 `package` 的，宿主看到的是区域与段，不是这个类型。

## 用法与生命周期

每条注释的文字只在 `StructuredComment+Factories.swift` 的工厂里写一次（每个工厂的文档注释写着它印出的样子），用的地方只挑工厂、给数值，再经配置或打印器的 `comment(_:as:)` 打印：

```swift
// In DeclarationRenderConfiguration: the factory supplies the text, the
// kind says which region a print marking comment structure puts it in.
comment(.memberAddress(addressString: addressString, qualifier: label), as: .memberAddress)

// A comment that is part of a larger region its caller marks takes no kind.
comment(.fieldOffset(startOffset), as: nil)
```

工厂按主题分组：地址与偏移（`memberAddress`、`vtableOffset`、`fieldOffset`、`pwtOffset`、`unknownFieldOffset`、`fieldLayoutNode`）、类型布局（`typeLayout`、元组的 `tupleElementType`）、enum 布局（`enumLayoutSummary`、`enumLayoutCaseBlock`、`spareBits`）、成员事实（`exportStatus`、`initAccessorInitializedFields`、`refinedForSwiftMember`……）。纯散文的注释用 `note(_:)` / `inlineNote(_:)`，开头的空格算作 marker，用来和上一行对齐。

## 注释的种类：`AnnotationRegion.Kind`

`AnnotationRegionKind+SwiftComments.swift` 给 `AnnotationRegion.Kind` 加上每种 interface 注释的种类，比如 `memberAddress`、`vtableOffset`、`fieldOffset`、`fieldLayoutNode`、`typeLayout`、`enumLayoutSummary`、`enumLayoutCase` 及其下的五种行、`exportStatus`、`privateDeclarationSource`、`conditionalWitness`、`refinedForSwiftMember`。没单列种类的解释性注释用 swift-semantic-string 自带的 `note`。宿主遇到不认识的种类按 `note` 画，所以新增种类不会弄坏旧宿主。

只有 dump 印的三种（`deletedMethodSlot`、`ambiguousAttribution`、`spareBits`）是 `package` 的：dump 不标记注释结构，这几种不会出现在宿主收到的区域里。

## 区域怎么嵌套

一种注释不一定是一个区域，有的区域包着好几条注释：

- `fieldOffset` 区域包着 `// Field offset:` 这一行和它下面的整棵展开树；树的每一行是一个 `fieldLayoutNode` 区域，包着它自己的子行，树的形状就是区域的嵌套。这些行自己的 `comment(_:as:)` 传 `nil`，外层区域由 `DeclarationRenderConfiguration.commentRegion(_:content:)` 加。
- `enumLayoutCase` 区域包着 `/* Enum Layout */` 和一个 case 的整块；块里每一行各是 `enumLayoutCaseHeader`、`enumLayoutCaseEncoding`、`enumLayoutCaseNote`、`enumLayoutCaseFixedBytes`、`enumLayoutCaseByte` 区域（`annotatedEnumLayoutCaseBlock(_:indentation:)` 造的一个 annotated atom）。行的缩进和换行在行区域之外。
- `pieces(of:)` 把相邻同角色的段合并（续行的 `// ` 和对齐空格是一个 marker），空段丢掉：两个同角色的段紧挨着，宿主读回来会是两段。

装了 transformer 的注释没有段结构可言，`printedTemplate(_:markingStructure:as:)` 把模板的整段输出当成一个 `text` 段。

## 契约与陷阱

- **interface 会印的注释只经工厂构造。** 在 SwiftDeclarationRendering、SwiftPrinting、SwiftInterface、SwiftDeclaration 里写裸的 `Comment(`、`InlineComment(`、`MultipleLineComment(` 或 `type: .comment`，`CommentConstructionScanTests` 会失败：这样的注释能正常打印，但不带结构，宿主会把它画成无标签的行。工厂文件本身（`StructuredComment*`）是唯一允许造 `.comment` atom 的地方。SwiftDump 不在扫描范围内，dumper 里仍有裸 `Comment(`，因为 dump 从不标记注释结构。
- **经 `comment(_:as:)` 打印，不要把值直接追加进去。** 直接追加的注释在标记模式下不进任何区域，`CommentStructureContractTests` 会报出「不在区域里的注释」。
- **改注释文字就是改宿主的契约。** 各工厂的段划分是和 RuntimeViewer 约定的（`StructuredCommentTests` 逐条钉住文字和段），改之前先想宿主怎么画。
- 注释里出现的类型名不要用模块名拼文本，经 `DemangleResolver` 打印再交给工厂（见 [`DeclarationRenderConfiguration`](DeclarationRenderConfiguration.md) 的「类型名」一节）。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `StructuredCommentTests`（SwiftDeclarationRenderingTests） | 每个工厂印出的文字与以前相同、段与 RuntimeViewer 约定的一致；打印成一个 atom；标记后的 atom 拆开等于未标记的；模板输出是一个 `text` 段；case 块每行一个区域 |
| `CommentConstructionScanTests`（SwiftInterfaceTests） | 四个 interface 模块里没有裸注释构造；扫描本身能分辨裸注释与工厂调用 |
| `CommentStructureContractTests`（SwiftInterfaceTests） | 标记后的 SwiftFixture interface 去掉标记与普通打印逐字相同，每条注释都在区域里；进程内与文件两种读者，带模板、带可选内容标记、带私有声明源文件 |
| `CommentStructureShapeTests`（SwiftInterfaceTests） | 宿主依赖的区域形状：字段偏移与树、enum 摘要与 case 块、元组类型布局、accessor 的地址与槽位带 qualifier |
| `ConditionalWitnessCommentStructureTests`（SwiftInterfaceTests） | 条件 witness 注释的区域与段 |

## 相关文档

- [SwiftDeclarationRendering.md](../SwiftDeclarationRendering.md)：所属模块的总结。
- [`DeclarationRenderConfiguration`](DeclarationRenderConfiguration.md)：`comment(_:as:)`、`commentRegion(_:content:)` 与各 `…Comment` 方法。
- [SwiftPrinting.md](../SwiftPrinting.md)：interface 打印器的 `marksCommentStructure` 开关。
- 提案 [0084](../../../Evolutions/0084-comment-structure.md)：种类与段的完整对照表。
