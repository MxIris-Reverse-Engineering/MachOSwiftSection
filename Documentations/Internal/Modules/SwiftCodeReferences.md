# SwiftCodeReferences 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 交叉引用各层的总说明在 [CrossReferenceAnalysis.md](CrossReferenceAnalysis.md)；本篇只讲 Swift 识别层自己的边界。

## 模块定位

SwiftCodeReferences 是交叉引用的 Swift 识别层：扫描碰到的调用与地址里，哪些说的是一个 Swift 类型——类型描述符、元数据访问器、`__swift_instantiateConcreteTypeFromMangledName` 与 `swift_getTypeByMangledNameInContext` 的 mangled name、`swift_getInitializedObjCClass` 交回的类——以及 Swift 运行时的辅助函数名单、给符号表没有名字的函数从 Swift 元数据起名、按镜像建的 Swift 类型索引。它与 MachOObjCSection 的 `ObjCCodeReferences` 平级：都接在 MachOKitExtensions 的 `MachOCodeReferences` 之上，彼此不 import。

它是包内 target，没有 product。使用方是门面 [CrossReferenceAnalysis](CrossReferenceAnalysis.md)，以及经分析器测它的 `CrossReferenceAnalysisTests`（直接依赖本模块，读 `package` 成员）。门面建它的识别器、把它的会话排进扫描、实现它的记录协议 `SwiftCodeReferenceRecording`。门面在 `Exports.swift` 里 `@_exported import` 它，于是它唯一的公开类型 `SwiftTypeName`（一个 mangled name 在哪、或一个元数据访问器的符号，`CodeReferenceTarget.swiftTypeName` 的关联值）照旧随 `import CrossReferenceAnalysis` 可见。

提案：[draft-split-cross-reference-analysis](../../Evolutions/draft-split-cross-reference-analysis.md)（从门面拆出）；识别规则的来历见 [CrossReferenceAnalysis.md](CrossReferenceAnalysis.md) 列的提案。

依赖：MachOKit、MachOKitExtensions 的 `MachOCodeReferences` 与 `ARM64InstructionDecoding`（`@_spi(Internals)`）、`MachOFoundation`、`MachOSwiftSection`、`SwiftInspection`（`SymbolicDemangler`：没有符号时从描述符拼类型名）、`Demangling`。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 识别器与会话 | `SwiftCodeReferenceRecognizer.swift` | `SwiftRuntimeFunctions`（建分析器时从运行时库的符号收集）、按镜像记住类型索引的识别器、接进核心扫描的会话 |
| 运行时辅助函数 | `SwiftRuntimeHelperNames.swift` | 哪些 `swift_` 函数算运行时辅助调用 |
| 元数据起名 | `SwiftMetadataNames.swift` | 函数表的附件：访问器、方法实现等由类型描述符起名，起名时按需读 |
| 类型索引 | `SwiftTypeIndex.swift` | `__swift5_types` 的描述符与访问器，类型的 key 按需拼（`nominalKeys(in:)` 也在这里） |
| 公开类型 | `SwiftTypeName.swift` | 门面转出的 `SwiftTypeName` |
| 读取器 | `CodeImage+SwiftSection.swift` | `CodeImage.swiftSectionReader`：两种读取器统一成 MachOSwiftSection 读的那一种 |

## 关键契约

- **门面与测试用到的才提成 `package`**，其余保持 `internal`；协议见证成员随类型一起提。
- **用到 `CodeImage.swiftSectionReader` 的文件以 `@_spi(Internals) import SwiftCodeReferences`**：`CodeImage` 是 SPI 类型，扩展它的成员也算 SPI，普通 import 下编译器报「不可访问」。门面的文件一律这样 import，与其它层一致。
- **不 import ObjC 层**：与 `ObjCCodeReferences` 平级，ObjC 的事实只在门面汇合。
- **只经 `CrossReferenceMemory` 读镜像内存**：`MemoryAccessScanTests` 扫本模块。

## 测试锚点

没有自己的测试目标：所有识别层的测试都经 `CrossReferenceAnalyzer` 驱动，留在 `Tests/CrossReferenceAnalysisTests/`，测试目标直接依赖本模块以读 `package` 成员——`SwiftTypeReferenceTests`（Swift 类型引用、`nominalKeys(in:)`、`typeName(inKey:)`）、`FallbackNamingTests` 与 `FileModeTests`（元数据起名）、`PreparedImageDataTests`（预读的类型索引）、`RecognizerExtensionPointTests`、`StrippedStandaloneInstantiationTests`。`PublicNameTests` 守着 `SwiftTypeName` 随门面可见。给识别层建不造分析器的测试入口是提案的后续项。

## 相关文档

- [CrossReferenceAnalysis.md](CrossReferenceAnalysis.md)：各层的总说明、识别器怎么接进扫描。
- [`CodeReference`](CrossReferenceAnalysis/CodeReference.md#swift-类型引用)：Swift 类型引用怎么认出来。
