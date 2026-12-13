# `ReferencesRequest`

> 类型参考文档（type reference），属于 [SwiftSectionKit 模块](../SwiftSectionKit.md)，随代码维护。读者：维护者。
> 文件：`Sources/Commands/SwiftSectionKit/CrossReferences/ReferencesRequest.swift`（含 `CrossReferenceSubject` / `CrossReferenceDirection` / `CrossReferenceOutputFormat` / `ReferencesResult`），以及同目录的 `SymbolicateRequest.swift`、`FunctionsRequest.swift`（含 `FunctionsResult`）、`DisassembleRequest.swift`（含 `FunctionSelector` / `DisassembleResult`）、`CrossReferenceFormatting.swift`、`CrossReferenceInput.swift`（含 `CrossReferenceRequestError`）。

## 它是什么

`ReferencesRequest` 是 `swift-section refs` 的库版本：谁引用了一个 selector、符号、ObjC 类、函数、实例变量、字符串或 Swift 类型（`callers`），或者一个函数引用了什么（`callees`），在一个 dyld cache 或一组文件的 arm64 代码里找。它和另外三个读机器码的请求共用输入（[`CrossReferenceInput`](MachOSource.md#crossreferenceinput)）、错误（`CrossReferenceRequestError`）与文本 / JSON 的拼写（`CrossReferenceFormatting`），所以合写一篇：

| 请求 | 子命令 | 做什么 |
|---|---|---|
| `ReferencesRequest` | `refs` | 引用的查询 |
| `SymbolicateRequest` | `symbolicate` | 一个未滑动地址是什么：在哪个函数里、桩与它通向哪、指针槽与它装着什么、字符串、最近的符号 |
| `FunctionsRequest` | `functions` | 列一个镜像的函数 |
| `DisassembleRequest` | `disassemble` | 反汇编几个函数并注上引用与名字 |

分析本身在 CrossReferenceAnalysis（见 [CrossReferenceAnalysis.md](../CrossReferenceAnalysis.md)），反汇编在 AnnotatedDisassembly（见 [AnnotatedDisassembly.md](../AnnotatedDisassembly.md)）；这几个请求只负责选镜像、选函数、截断与拼写。它们的 `run` 只收输出端，不收环境：产物里不盖生成器名与时间。

## 用法

```swift
let request = ReferencesRequest(
    input: .systemDyldSharedCache,
    subject: .selector("layoutSubviews"),
    direction: .callers,
    format: .json
)
let result = try await request.run(output: output)
```

## `refs`：先选候选镜像，再并发扫描

`ReferencesRequest` 先把主体解析成「要找哪些键、在哪些镜像里找」，再在候选镜像上并发扫描，最后一次性给函数起名（`functions(containing:)`，每个镜像的函数表用完即丢）。

各主体的候选镜像：

- **selector**：用 `__objc_selrefs` 预筛。
- **符号**：先按导出表与符号表找定义（`locations(ofSymbolNamed:among:)`），函数的调用者经 `imageIndices(callingFunctionAt:…)`（C 名字看导入，Swift 名字看链接关系）；没有定义的按导入名找。
- **ObjC 类**：先找 `_OBJC_CLASS_$_` 符号，找不到再读各镜像的类表，并按类对象位置过滤同名类。
- **实例变量**：定义它的类所在镜像，加导入 `_OBJC_IVAR_$_` 的镜像。
- **字符串**：不预筛。
- **Swift 类型**：按 mangling（或它的 `$s…Mn` / `$s…Ma` / `$s…N` 符号）找描述符，在 `imageName` 指名的镜像里，或在导出了它的描述符的镜像里。cache 里没有镜像导出它时抛 `swiftTypeNeedsImage`（算出每个镜像的类型键要几分钟），包装层译成要求 `--type-image` 的 usage 错误；一组文件则逐个文件找。Swift 类同时也作为它所是的 ObjC 类被引用。

**并发扫描放在一个私有串行队列里起**：`DispatchQueue.concurrentPerform` 从 `scanQueue` 上开始，仍然铺满所有核。同步等待的库调用不能把工作交给 `DispatchQueue.global()`，原因见仓库根 `AGENTS.md` 关于同步等待的规则。

**`--function` 的地址空间**：cache 里只有一个地址空间；一组文件各有各的，几个文件都在那个地址有函数时报 `ambiguousFunction`，要 `--function-image` 指名。

**截断与摘要**：`limit` 在过滤之后按镜像、函数、指令的顺序截断，`isTruncated` 如实标出；一行摘要以 note 发到诊断通道。JSON 由 `CrossReferenceJSONValue` 编码，键排序、地址一律是十六进制字符串，JSON 的名字即契约。

## `functions`

`FunctionsRequest`（提案 [0118](../../../Evolutions/0118-function-catalog-and-annotated-disassembly.md) 第 7 步，函数目录与带注解的反汇编）按镜像列 `functions(inImageAt:)`，再按 `listsOnlyUnnamedFunctions` 与 `displayNameSubstring` 过滤：

- 子串匹配实际印出的拼写（`swiftSymbolSpelling` 为 `.demangled` 时是 demangle 后的名字），区分大小写，无名函数永远不匹配。只有过滤要读名字时才先拼名字，其余在 `limit` 截断之后再拼。
- 无名函数的上下文（`unnamedFunctionContexts(inImageAt:)`，要扫整个镜像）只给截断后还留着无名函数的镜像算。
- cache 输入必须给 `imageNames`，否则在打开 cache 之前就抛 `imageRequired`（打开要几秒）；文件输入不给就列全部文件，多于一个镜像时文本多一列镜像文件名。
- 名字来源列只有四种（`symbol` / `objc` / `swift` / `-`）：门面的 `CodeFunction.Name` 分不出符号表与导出表。
- note 每次都写一行（几个函数、几个镜像），截断时补一段。

## `disassemble`

`DisassembleRequest`（同一提案第 8 步）的函数由 `FunctionSelector` 选，一个都不选时在打开输入之前抛 `noFunctionSelected`（包装层译成 `validate()` 的同一句话，退出码 64）：

- **`.address`**：走与 `refs --function` 同一个 `function(holding:inImagesNamed:input:)`，地址落在函数中间也行，cache 里不必给镜像，几个文件都在那个地址有函数时报 `ambiguousFunction`。
- **`.name`**：要与原样拼写或 demangle 后的显示名**完全相等**。全部名字在一遍镜像里一起找；名字都以 `-[` / `+[` 开头时跳过 demangle（Foundation 在 debug 构建下 demangle 全部 Swift 名约 5 秒）。cache 输入必须给 `imageNames`；找不到报 `functionNameNotFound`，对上多个报 `ambiguousFunctionName` 并带 `{address, imagePath}` 候选。

输出按 `functions` 的顺序。命令行的解析器不保留两个 option 之间的相对顺序，所以包装层把全部 `--function` 排在全部 `--name` 前面；`--name` 用 `.unconditionalSingleValue` 解析，`-[NSOperation start]` 这种以 `-` 开头的值才不会被当成 option。

文本是 `FunctionDisassembly.annotatedText(swiftSymbols:style:context:)`（渲染在 AnnotatedDisassembly，`swift-section disassemble` 与 RuntimeViewer 印出同样的文字），样式取 `textStyle`（默认 `.aligned`，`--compact` 给 `.compact`，见 [`FunctionDisassembly`「紧凑样式」](../AnnotatedDisassembly/FunctionDisassembly.md#紧凑样式)），函数之间空一行。JSON 顶层固定为 `{query, input, functions: [{function, instructions}]}`：

- `function` 与 `functions` 子命令的一行同形；上下文里 `callers` / `addressTakers` 的每个元素也像一行那样同时带 `name`（原样拼写）与 `displayName`（显示名），无名时都是 `null`。
- 每条指令带 `word`（八位十六进制）、`operands`（Capstone 原文）、`text`（对齐样式文本里对应的那一行：JSON 路径不管 `textStyle`，一律按 `.aligned` 渲染，包装层也拒绝 `--compact` 与 `--json` 同用）、`operandAddress`（地址、角色、与 `symbolicate` 同形的 `meaning`）和与 `refs` 同形的 `references`。

## 线程与用法错误

`FunctionsRequest` 与 `DisassembleRequest` 都把请求体包进 `LargeStackTaskExecution.run`：显示名的 demangle 在调用线程上跑。`FunctionsRequest` 的 `limit` 小于 1 时在打开输入之前抛 `limitNotPositive`，库的调用方与 CLI 的 `validate()` 一样把它当用法错误，而不是让截断时的 `prefix` 崩掉进程。

`imageRequired`、`ambiguousFunctionName`、`limitNotPositive`、`noFunctionSelected`、`ambiguousFunction`、`imageNotFound`、`swiftTypeNeedsImage` 是用法错误，`CommandLineErrorTranslation` 把它们译成 `ValidationError`（退出码 64）；`functionNameNotFound` 等其余错误原样抛出（退出码 1）。

## 契约与陷阱

- 能在打开输入之前查出的错误就在打开之前抛：打开一个 cache 要几秒。
- JSON 的键名与形状是契约：`refs`、`symbolicate`、`functions`、`disassemble` 共用片段（函数、候选、引用、meaning），改一处就是改四个命令的输出。
- 反汇编的文字在 AnnotatedDisassembly 渲染，不在这里拼，否则 CLI 与 RuntimeViewer 会印出不同的文字。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `CrossReferenceRequestTests`（SwiftSectionKitTests） | `refs` 与 `symbolicate` 对宿主 cache（经文件读）端到端：JSON 的地址是十六进制字符串、`limit` 截断与 `isTruncated`、函数的被调用者、符号与类（`_OBJC_CLASS_$_` 写法与类名写法结果一致）、错误；归档的 macOS 27.2 cache 上整 cache 查 selector；独立的胖可执行文件（TextEdit）必须给架构 |
| `ReferencesRequestSwiftTypeTests`（SwiftSectionKitTests） | Swift 类型主体 |
| `FunctionsRequestTests`（SwiftSectionKitTests） | 按地址排序、截断、小于 1 的 `limit` 被拒、无名函数的上下文、按显示名过滤、cache 不给镜像被拒、几个文件逐个列出、JSON 的地址是十六进制字符串 |
| `DisassembleRequestTests`（SwiftSectionKitTests） | 地址落在函数中间也能选中、无名函数的头一行、按原样或 demangle 后的名字选、重名列出候选、几个函数按顺序印、JSON 带指令与引用 |
| `CrossReferenceCommandTests`（SwiftSectionCommandTests） | `refs` 恰好一个查询、恰好一个输入，各 flag 到请求的映射，需要别的 flag 才成立的组合，`symbolicate` 的地址解析；`--in-image` 与 `--function-image` 的错误译成退出码 64 |
| `DisassemblyCommandTests`（SwiftSectionCommandTests） | 两个子命令的 flag 到请求的映射与默认值；`imageRequired`、`ambiguousFunctionName`、`limitNotPositive` 与 `noFunctionSelected` 译成退出码 64，`functionNameNotFound` 原样传出 |

`FunctionsRequestTests` 与 `DisassembleRequestTests` 对宿主 cache 与现编 fixture 端到端跑。

## 相关文档

- [SwiftSectionKit.md](../SwiftSectionKit.md)：所属模块的总结。
- [CrossReferenceAnalysis.md](../CrossReferenceAnalysis.md)：分析本身；[AnnotatedDisassembly.md](../AnnotatedDisassembly.md)：反汇编与注解文本。
- 提案 [0118](../../../Evolutions/0118-function-catalog-and-annotated-disassembly.md)。
