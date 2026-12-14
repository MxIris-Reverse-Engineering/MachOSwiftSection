# AnnotatedDisassembly 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 重要类型的类型文档在 [`AnnotatedDisassembly/`](AnnotatedDisassembly/) 目录下。

## 模块定位

AnnotatedDisassembly 给出一个函数带名字的反汇编：`CrossReferenceAnalyzer.disassembly(of:)` 用 MachOKitExtensions 的 `MachODisassembly`（Capstone）逐条解码，贴上门面知道的引用、落点与函数名，用 `MachOUnwindTables` 读出函数的异常范围，`FunctionDisassembly.annotatedText(swiftSymbols:style:context:)` 把它排成注释式文本（对齐或紧凑两种排法）。

它从门面 [CrossReferenceAnalysis](CrossReferenceAnalysis.md) 拆出来，是为了让只查交叉引用的使用方不再链接 Capstone。公开写法没变，只是用到 `disassembly(of:)`、`CrossReferenceAnalyzer.DisassemblyError` 或 `FunctionDisassembly` 的文件要在 `import CrossReferenceAnalysis` 旁边再 `import AnnotatedDisassembly`。

使用方：`swift-section disassemble`（经 [SwiftSectionKit](SwiftSectionKit.md) 的 `DisassembleRequest`）；RuntimeViewer 的 `CrossReferenceQuery.disassembly(of:inImageAt:style:)`。

提案：[0118-function-catalog-and-annotated-disassembly](../../Evolutions/0118-function-catalog-and-annotated-disassembly.md)（注解反汇编）、[0121-compact-annotated-disassembly](../../Evolutions/0121-compact-annotated-disassembly.md)（紧凑写法）、[0122-split-cross-reference-analysis](../../Evolutions/0122-split-cross-reference-analysis.md)（拆成单独的模块）、`annotated-disassembly-exceptions-and-branch-sources`（异常范围、跳入来源与字符串结尾）。

依赖：`CrossReferenceAnalysis`；MachOKitExtensions 的 `MachOCodeReferences`、`MachODisassembly` 与 `MachOUnwindTables`、MachOObjCSection 的 `ObjCCodeReferences`（都是 `@_spi(Internals)`）；FrameworkToolbox 的 `FoundationToolbox`（读不出的异常表只记日志）。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 解码与贴注 | `CrossReferenceAnalyzer+Disassembly.swift` | `disassembly(of:)` 与 `DisassemblyError`：解码、符号化每个地址操作数、贴上引用、给落点函数起名、读出异常范围 |
| 模型 | `FunctionDisassembly.swift`、`ExceptionRange.swift` | 指令、地址操作数及其落点、引用到的函数与 Swift 类型；异常范围与它们的 handler |
| 注解文本 | `AnnotatedDisassemblyText.swift` | 表头、对齐与紧凑两种排法、注释里的名字、位置注释（landing pad、try 范围、跳入来源） |

## 关键契约

- **用到门面的都是 `package` 成员**：分析器的 `imageSet`、`functionTable(ofImageAt:)`、`symbolication(of:at:)`、`objectiveCSlotSectionNames`，以及 `DisplayNameSpeller`、`UnnamedFunctionContext.summary(spelledBy:)`、`AddressSymbolication.liesAmongSelectorStrings`。新用到门面的内部成员就提成 `package`，不复制。
- **注解文本只在本模块渲染，显示名只由门面的 `DisplayNameSpeller` 拼**：SwiftSectionKit 与宿主不各写一份，`swift-section` 与 RuntimeViewer 印同一种文本。见 [`FunctionDisassembly`](AnnotatedDisassembly/FunctionDisassembly.md#注解文本)。
- **只经 `CrossReferenceMemory` 读镜像内存**：`MemoryAccessScanTests` 扫本模块。

## 重要类型

- [`FunctionDisassembly`](AnnotatedDisassembly/FunctionDisassembly.md)：注解反汇编与无名函数上下文，注释式文本与显示名的唯一规则。

## 测试锚点

`Tests/AnnotatedDisassemblyTests/`：`DisassemblyTests`、`DisassemblyScanAgreementTests`、`AnnotatedDisassemblyTextTests`、`AnnotatedDisassemblyCheckpointTests`（`CROSS_REFERENCE_DISASSEMBLY_CHECKPOINT=1`）、`DisassemblySymbolicationTests`，逐个列在 [`FunctionDisassembly`](AnnotatedDisassembly/FunctionDisassembly.md#测试)。与 `CrossReferenceAnalysisTests` 共用 `CrossReferenceTestingSupport` 的两个分析器（一个进程只建一份）。这个目录没有并行扫描的预算，不许并行扫镜像——要并行扫的测试放 `CrossReferenceAnalysisTests`，`ParallelScanSourceTests.theDisassemblyTestsScanNothingInParallel` 守着。

## 相关文档

- [CrossReferenceAnalysis.md](CrossReferenceAnalysis.md)：门面与交叉引用各层。
- MachOKitExtensions 的 [MachODisassembly.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/MachODisassembly.md)：与语言无关的解码。
- agent 插件 skill 的 `references/disassembly.md`：CLI 的用法。
