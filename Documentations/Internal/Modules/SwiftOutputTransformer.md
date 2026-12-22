# SwiftOutputTransformer 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`SwiftOutputTransformer/`](SwiftOutputTransformer/) 目录下。

## 模块定位

SwiftOutputTransformer 定义 dump 和 interface 里五种 Swift 注释的 token 模板：字段偏移、vtable 槽位、成员地址、类型布局、枚举布局。每种是一个模块（`Transformer.SwiftFieldOffset` 等），持有 `${token}` 模板串、是否启用、是否用十六进制，给出可用 token 与一批内置模板；`Transformer.SwiftConfiguration` 把五个模块打包，是 RuntimeViewer 设置界面编辑、持久化的那份配置。

**名字的关系**：`CLAUDE.md` 里的「OutputTransformer」指的是这一套机制，但现在分在两处。`OutputTransformer` 是 swift-semantic-string 包的 product，只有 `Transformer` 命名空间和 `Module` 协议；本仓库的 target `SwiftOutputTransformer`（`Sources/Output/SwiftOutputTransformer`）以扩展这个命名空间的方式加上 Swift 侧的五个模块。这些 token（`bitsNeededForTag`、`payloadRegionBytesHex` 等）是 Swift 运行时 metadata 的词汇，所以留在本仓库。ObjC 侧的模块（`CType`、`ObjCIvarOffset`、`ObjCConfiguration`）在 MachOObjCSection 的 `ObjCOutputTransformer`。机制最初从 RuntimeViewerCore 搬进库里时是本仓库一个叫 `OutputTransformer` 的零依赖 target（更早叫 `SemanticTransformer`），后来通用部分上移到 swift-semantic-string，本仓库这一半改名为现在的名字。

本模块只负责「模板加输入得到字符串」，不知道注释印在哪。把启用的模块装进渲染配置的闭包槽位在别处：`SwiftDeclarationRendering` 的 `TransformerClosureFactory.swift`（`makeMemberAddressTransformer()` 等与 `DeclarationRenderConfiguration.applyTransformers(_:)`）、`SwiftPrinting` 的 `SwiftDeclarationPrintConfiguration.applyTransformers(_:)`；`LayoutResult` 到枚举模板输入的转换在 `SwiftInspection` 的 `Transformer+EnumLayoutProjection.swift`；CLI 的 `--transformer-config`、`--enum-layout-style` 与各个 `--…-template` 参数，以及 `swift-section transformer` 子命令在 `SwiftSectionKit` 与 `swift-section`（[CLITransformerTemplateInterface.md](../CLITransformerTemplateInterface.md)）。

## 从哪读起

1. `Transformer+SwiftFieldOffset.swift`：最小的完整模块，看清一个模块由什么组成（属性、`transform(_:)`、`Input`、`Token`、`Templates`、容错解码）。
2. `Transformer+SwiftConfiguration.swift`：五个模块怎么打包、怎么解码旧的持久化数据。
3. [`Transformer.SwiftEnumLayout`](SwiftOutputTransformer/Transformer.SwiftEnumLayout.md)：占了模块一大半的枚举布局模板。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 单行模块 | `Transformer+SwiftFieldOffset.swift`、`+SwiftMemberAddress.swift`、`+SwiftVTableOffset.swift` | 一个模板串，少量数值 token；vtable 另有带 `${label}` 的第二个模板 |
| 类型布局 | `Transformer+SwiftTypeLayout.swift` | 11 个 token；value witness 的标志是可选输入，未知时印 `unknown` |
| 枚举布局 | `Transformer+SwiftEnumLayout.swift` | 三层模板（策略行、每个 case、每个固定字节）与五个预设 |
| 配置 | `Transformer+SwiftConfiguration.swift` | 五个模块的聚合，`hasEnabledModules` |

## 重要类型

- [`Transformer.SwiftEnumLayout`](SwiftOutputTransformer/Transformer.SwiftEnumLayout.md)：三层模板、条件行 token、空行丢弃、`appendsOmittedDetails`、五个预设；`.detailed` 必须与内置渲染逐字相同。
- `Transformer.SwiftConfiguration`：RuntimeViewer 存的就是它的 JSON；`DumpRequest` / `InterfaceRequest` 的 `commentTransformers` 也收它。
- `Transformer.SwiftTypeLayout`：输入里的标志（`isPOD`、`isBitwiseTakable` 等）是 `Bool?`。离线的静态布局只知道大小、对齐、extra inhabitant 和 bitwise-takable，其余标志传 nil，渲染成 `unknown`；不引用这些 token 的模板看不出区别。

## 关键契约

- **容错解码**：每个模块和 `SwiftConfiguration` 都手写 `init(from:)`，缺的键取默认值；属性名就是 RuntimeViewer 旧持久化的键名，改名会让用户存的设置解不出来。
- **默认全部关闭**：`isEnabled` 默认 `false`，`SwiftConfiguration()` 没有启用的模块；关闭的模块装进渲染配置时把槽位清回 nil，即内置渲染。
- **启用模块不等于打开注释**：`applyTransformers(_:)` 只换渲染方式，注释印不印仍看 `printFieldOffset` 等开关；`SwiftSectionKit` 的 `applyTransformersEnablingCommentKinds(_:)` 才顺带打开对应开关。
- **十六进制默认不统一**：字段偏移和成员地址默认十六进制，vtable 槽位、类型布局、枚举布局默认十进制。
- **本模块只依赖 `OutputTransformer`**：源文件只 import `Foundation` 与 `OutputTransformer`，不碰 Semantic、MachO 或本仓库的其它模块；要让模块知道读取器或渲染配置的改动，应该放进上面列的那几处桥接里。

## 测试锚点

`Tests/SwiftOutputTransformerTests/`：`SwiftOutputTransformerTests` 钉住模块挂在共享的 `Transformer` 命名空间上、启用的模块按模板渲染、`SwiftConfiguration` 缺键可解；`TransformerSwiftVTableOffsetTests`、`TransformerSwiftMemberAddressTests` 逐项钉住两个单行模块的模板选择、十六进制、token 与 Codable。`Tests/SwiftInspectionTests/` 里，`TransformerModuleTests` 钉住字段偏移缺结束偏移时印 `?`、类型布局的 `unknown`、配置的 Codable 往返；`EnumLayoutCommentTemplateTests` 钉住 `.detailed` 与内置渲染逐字相同。CLI 一侧是 `TransformerOptionGroupTests`（SwiftSectionCommandTests）。

## 相关文档

- [OutputTransformerMigration.md](../OutputTransformerMigration.md)：从 RuntimeViewerCore 搬进库的来历、持久化契约。写的时候 ObjC 侧还留在 RuntimeViewer，现在已在 MachOObjCSection 的 `ObjCOutputTransformer`。
- [CLITransformerTemplateInterface.md](../CLITransformerTemplateInterface.md)：CLI 的三层入口与 `transformer` 子命令。
- [SwiftEnumLayout.md](../../SwiftEnumLayout.md)：枚举布局本身，Part 3 讲了注释模板。
- 提案 [0084-comment-structure](../../Evolutions/0084-comment-structure.md)（注释结构标记）：闭包槽位把模板输出包成 `StructuredComment`，宿主才分得出注释的种类。
