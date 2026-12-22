# `Transformer.SwiftEnumLayout`

> 类型参考文档（type reference），属于 [SwiftOutputTransformer 模块](../SwiftOutputTransformer.md)，随代码维护。读者：维护者。
> 文件：`Sources/Output/SwiftOutputTransformer/Transformer+SwiftEnumLayout.swift`；桥接在 `Sources/Analysis/SwiftInspection/Transformer+EnumLayoutProjection.swift`。

## 它是什么

`Transformer.SwiftEnumLayout` 是 `--emit-enum-layout` 那段注释的模板。枚举布局注释有三层结构，模板也分三层：

- `template`：类型级的策略行（multi-payload 、spare bits、tag 位数、区域等）。
- `caseTemplate`：每个 case 一块，可以跨多行（头、编码方式、说明、固定字节）。
- `memoryOffsetTemplate`：每个固定字节一行，由 case 模板里的 `${memoryChangesDetail}` 展开，每行缩进四个空格。

另外有 `useHexadecimal`（数值 token 印成 `0x…`）和 `appendsOmittedDetails`（见下）。它占了模块代码的一大半，主要是三套 token、三组内置模板和五个预设。

## 用法与生命周期

库里的内置渲染本身就是这个模板：`EnumCaseProjection.description(indent:prefix:)` 委托给 `.detailed` 预设，所以模板机制和默认输出不会分叉。调用方要换样式时选一个预设或自己写模板，装进渲染配置：

```swift
var transformers = Transformer.SwiftConfiguration()
transformers.swiftEnumLayout = Transformer.SwiftEnumLayout.Preset.inline.module
configuration.applyTransformers(transformers)   // DeclarationRenderConfiguration or SwiftDeclarationPrintConfiguration
```

渲染时的调用链：

```text
EnumLayoutTransformer (TransformerClosureFactory)
└─ renderStrategyComment(for: layoutResult)          // SwiftInspection bridge
   └─ transform(Input(layoutResult))                 // template, empty lines dropped

EnumLayoutCaseTransformer
└─ caseProjection.description(indent:prefix:template:)
   └─ renderCaseComment(for:) → transformCase(CaseInput(caseProjection))
      ├─ substitute case tokens, ${memoryChangesDetail} → transformMemoryOffset per byte
      ├─ drop empty lines
      └─ appendsOmittedDetails: add note / fixed-byte lines the template left out
```

模块本身是值类型，`Codable`，没有状态；输入类型（`Input`、`CaseInput`、`MemoryOffsetInput`）只装原始事实，所有派生的措辞由模块算。

## 三层 token

- **策略行**（`Token`）：`${strategy}`、`${summary}`（`LayoutResult.summaryDescription`，内置默认就是它）、tag 与 payload 的位数、case 计数、剩余的 extra inhabitant、 tag area 与 payload area 的范围、位数和字节。
- **case 块**（`CaseToken`）：编号与 tag / payload 值的十进制、十六进制、二进制形式，`${caseName}`（结构标签，如 `payload case #1`）与 `${declaredName}`（字段记录里的源码名字，没有时退回结构标签），以及几个**派生**的整句：`${caseHeader}`、`${fixedBytesLine}`、`${fixedBytesPhrase}`、`${memoryChangesDetail}`。
- **固定字节**（`MemoryOffsetToken`）：偏移与值的各种进制，`${fixedBitMask}`，以及两个整句 `${offsetDescription}`（内置的写法）和 `${fixedBitsPhrase}`（用平实的话讲位区间）。

## 让模板写得省事的三条规则

**条件行。** `${encodingLine}` 与 `${patternNoteLine}` 在没有内容时替换成空串，替换后空的或只剩空白的行整行丢掉。所以模板可以无条件地列出它们，不会留下空行。策略行模板同样丢空行。

**补全被省略的细节。** `appendsOmittedDetails` 为真时（默认值，延续 RuntimeViewer 原来的行为），一个完全没引用字节信息 token 的 case 模板，渲染后会自动在后面补上 `note:` 行和固定字节行，于是只写了一个简短头部的模板仍然能看到字节。只想要一行的预设（`inline`、`compact`）把它关掉。

**部分固定的字节不交给不懂掩码的模板。** spare bits 的 tag 和 payload 共用一个字节时，只有部分位是固定的。如果 `memoryOffsetTemplate` 没引用 `${fixedBitMask}`、`${fixedBitMaskBinaryPadded}`、`${fixedBitsPhrase}` 或 `${offsetDescription}` 中的任何一个，这样的字节改用内置的带掩码写法，否则用整个字节的值会把不固定的位也说成固定的。

## 预设

`Preset` 按信息量从多到少：

| 预设 | 策略行 | case 块 | 字节行 |
|---|---|---|---|
| `detailed` | `libraryDefault`（`${summary}`） | `CaseTemplates.standard` | `libraryDefault`（`${offsetDescription}`，带二进制掩码） |
| `explained` | 同上 | 同上 | `explained`（`${fixedBitsPhrase}`，位区间写成句子） |
| `standard` | `caseBreakdown` | `summaryOnly`（没有逐字节行） | — |
| `inline` | `strategyOnly` | `inlineSummary`（一行，字节摘要接在冒号后） | 关闭补全 |
| `compact` | `strategyOnly` | `compactLine`（一行，没有字节信息） | 关闭补全 |

CLI 的 `--enum-layout-style` 就是在这五个里选。`Templates`、`CaseTemplates`、`MemoryOffsetTemplates` 各自还有一批具名模板（`all` 列出名字与模板），给设置界面和 `swift-section transformer templates` 展示。

## 契约与陷阱

- **`.detailed` 必须与内置渲染逐字相同。** case 块那一半是结构上保证的（内置渲染就是委托给它）；策略行那一半靠测试：`.detailed` 渲染的策略行要等于 `LayoutResult.summaryDescription`。改 `CaseTemplates.standard`、`MemoryOffsetTemplates.libraryDefault` 或派生措辞，就是改了所有人的默认输出，dump 与 interface 快照会一起变。
- **持久化键名不能改**：`template`、`caseTemplate`、`memoryOffsetTemplate`、`useHexadecimal`、`appendsOmittedDetails` 是 RuntimeViewer 存的 JSON 键，解码缺键取默认值。
- **派生措辞在 `CaseInput` 上**（`headerDescription`、`fixedBytesLine`、`fixedBytesPhrase`）：离线没算出字节时写「not computed / not resolved offline」，payload case 没有固定字节时写明「任何空 case 没占用的位模式都选中它」，不要改成看起来更确定的说法。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `EnumLayoutCommentTemplateTests`（SwiftInspectionTests） | `.detailed` 与内置渲染逐字相同；预设与条件行、补全、部分固定字节的行为 |
| `SwiftOutputTransformerTests`（SwiftOutputTransformerTests） | `compact` 预设渲染一个 case 的结果 |
| `TransformerOptionGroupTests`（SwiftSectionCommandTests） | CLI 的 `--enum-layout-style` 与模板参数映射到模块 |

## 相关文档

- [SwiftOutputTransformer.md](../SwiftOutputTransformer.md)：所属模块的总结。
- [SwiftEnumLayout.md](../../../SwiftEnumLayout.md)：枚举布局本身，Part 3 有注释模板一节。
- [OutputTransformerMigration.md](../../OutputTransformerMigration.md)：五个预设与 `inline` 的来历。
- [StaticLayoutEngine.md](../../StaticLayoutEngine.md)：离线布局引擎，模板的输入 `LayoutResult` 由 `SwiftInspection` 的 `EnumLayoutCalculator` 算出。
