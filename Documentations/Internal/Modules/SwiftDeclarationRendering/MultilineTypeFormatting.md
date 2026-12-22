# `MultilineTypeFormatting`

> 类型参考文档（type reference），属于 [SwiftDeclarationRendering 模块](../SwiftDeclarationRendering.md)，随代码维护。读者：维护者。
> 文件：`Sources/Output/SwiftDeclarationRendering/MultilineTypeFormatting.swift`、`MultilineTypeFormatting+Lines.swift`、`MultilineTypeFormatting+BracketTree.swift`、`MultilineTypeFormatting+Layout.swift`。

## 它是什么

`MultilineTypeFormatting` 是一个公开的值类型，把打印好的 Swift 源码里**放不下的类型**按括号结构拆成多行。SwiftUI 的 `Body` 一类 witness 动辄几百个字符挤在一行，拆开后每个泛型参数一行、按嵌套缩进。它只有一个设置 `maximumLineWidth`（默认 100，必须为正）和一个方法 `format(_:)`，不依赖任何打印器，对一个 `SemanticString` 做纯变换（提案 [0102](../../../Evolutions/0102-multiline-type-formatting.md)）。

拆不拆的规则写在类型的文档注释和提案的「提议方案」里，这里只记要点：只有**泛型参数列表**越过宽度会触发拆行，有两个及以上参数的泛型参数列表一律拆；单参数列表、元组、参数列表、`[…]` 语法糖只在某个元素已经是多行时才跟着拆；一行因为别的原因超宽（参数多、行尾注释长）不动。

## 用法与生命周期

对**打印完成**的结果调一次：

```swift
let formatting = MultilineTypeFormatting(maximumLineWidth: 100)
let printedInterface = try await interfaceBuilder.printRoot()
let interface = formatting.format(printedInterface)
```

库里调用它的地方只有输出端：`InterfaceRequest` 格式化整份 interface，`DumpRequest` 逐条格式化每个打印好的声明，两者都只在请求的 `multilineTypeFormatting` 不为 `nil` 时才做。CLI 的 `--multiline-types` 与 `--maximum-line-width` 映射到这个字段（`MultilineTypeOptionGroup`）。宿主对自己拼装好的打印结果也在输出端调一次。

## 内部结构

`format(_:)` 逐行处理，一行内依次经过三步：

1. **切行**（`+Lines`）：`SourceLine.lines(in:)` 在每个 `"\n"` 处切开，包括 component 内部的换行。每一行由若干 `SourceFragment` 组成，fragment 记着自己来自哪个 component。宽度按 `contentWidth` 算，不计行首缩进。
2. **建括号树**（`+BracketTree`）：只在 `.standard` component 里找括号和逗号；类型名、声明名（运算符也算）、关键字、注释这些 component 整体当文字。`.standard` 里的字符串字面量、反引号名字、`//` 之后的内容也是文字，`->` 里的 `>` 不闭合任何括号。`<` 跟在声明名后面算泛型参数子句，跟在类型后面算泛型实参；一个 `<…>` 里出现 `where`、`A: P`、`A == B` 就当作泛型签名而不是类型列表。括号配不上对（dump 把运算符写成 `< infix`）时整行原样保留，不猜。
3. **决定与输出**（`+Layout`）：`LineLayout` 自底向上决定每个列表拆不拆，拆开的列表开括号留在行末、每个元素一行（缩进为行首缩进加 4 × 嵌套层数）、元素间的 `, ` 变成 `,`、闭括号单独一行回到上一层。没有列表需要拆时返回 `nil`，这一行原样输出。

输出经 `FormattedComponentBuilder` 组装：同一个 component 里相邻的 fragment 拼回成原来的 component，整段没被切开的 component 原样放回；插入的换行和缩进带上旁边那个 component 的 `identifier`，因此落在同样的区域里。

## 契约与陷阱

- **只格式化最终结果，不在打印器内部用。** 一行有改动时，结果按 component 重新组装，不再保留源 `SemanticString` 的元素边界；对一段还要被拼进容器的片段做格式化，会打乱外层的结构。所以它不进 `SwiftDeclarationPrinter`，只在请求和宿主的输出端调一次。
- **除了换行、缩进和 `, ` 的空格，什么都不变**：文字、每个 component 的语义类型与 `identifier`，以及由它们决定的可见性区域、定义区域、注释区域，格式化前后读出来一样。宿主的区域投影和注释标记不受影响。
- **宽度不计缩进**，所以拆法与嵌套深度无关：从格式化过的父定义里取出一个嵌套定义、去掉缩进，和单独打印再格式化的结果逐字相同。这是宿主 `marksNestedDefinitions` 契约在格式化后仍成立的原因。
- **没有任何一行改动时返回原值本身**，没开拆行和开了但都放得下的输出逐 component 相同。
- 幂等：对格式化过的结果再格式化一次不再变化。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `MultilineTypeFormattingTests`（SwiftDeclarationRenderingTests） | 切行与宽度、括号树的各种文字情形（字符串、反引号、`//`、`->`、泛型参数子句与泛型签名）、拆行规则、非正宽度是前置条件失败 |
| `MultilineTypeFormattingPreservationTests`（SwiftDeclarationRenderingTests） | 语义类型与 `identifier` 逐字符不变、去掉插入的换行能还原原文、幂等、与缩进可交换、插入的换行带括号或逗号的 `identifier`、区域读回不变 |
| `NestedDefinitionRegionContractTests`（SwiftInterfaceTests） | 格式化过的 interface 里取出的嵌套定义与单独打印并格式化的一致（`formattedVariantBreaksTheFixtureTypes` 确认 fixture 真的被拆了） |
| `MultilineTypeFormattingRequestTests`（SwiftSectionKitTests） | 请求默认不格式化；interface（含写文件）与 dump 在要求时格式化 |
| `MultilineTypesFlagTests`（SwiftSectionCommandTests） | 两个 flag 映射到请求，默认关 |

## 相关文档

- [SwiftDeclarationRendering.md](../SwiftDeclarationRendering.md)：所属模块的总结。
- 提案 [0102](../../../Evolutions/0102-multiline-type-formatting.md)：规则全文、例子与替代方案。
- [SwiftPrinting.md](../SwiftPrinting.md)：`marksNestedDefinitions` 与嵌套定义的取出。
- [SwiftSectionKit.md](../SwiftSectionKit.md)：请求怎么把格式化接到输出端。
