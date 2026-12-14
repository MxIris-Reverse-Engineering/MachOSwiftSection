# `FunctionDisassembly`

> 类型参考文档（type reference），属于 [AnnotatedDisassembly 模块](../AnnotatedDisassembly.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/AnnotatedDisassembly/` 的 `FunctionDisassembly.swift`、`ExceptionRange.swift`、`AnnotatedDisassemblyText.swift`、`CrossReferenceAnalyzer+Disassembly.swift`；门面 `Sources/Analysis/CrossReferenceAnalysis/` 的 `Naming/DisplayNameSpeller.swift`、`Naming/SwiftSymbolSpelling.swift`、`CrossReferenceAnalyzer+FunctionContexts.swift`。

## 它是什么

`FunctionDisassembly` 是一个函数带名字的反汇编：逐条解码的指令，每条带它的地址操作数落在哪、扫描在这条指令上记下了什么。它和无名函数的上下文（`UnnamedFunctionContext`）是提案 [0118-function-catalog-and-annotated-disassembly](../../../Evolutions/0118-function-catalog-and-annotated-disassembly.md) 加的两个入口，`swift-section functions` / `disassemble` 与 RuntimeViewer 的同名命令都建在它们上面。

```swift
let function = analyzer.function(containing: location)!
let contexts = analyzer.unnamedFunctionContexts(inImageAt: function.location.imageIndex)   // one scan of the image
let disassembly = try analyzer.disassembly(of: function)
print(disassembly.annotatedText(swiftSymbols: .demangled, context: contexts[function.location]))
print(disassembly.annotatedText(style: .compact))                                            // offsets, no column padding
```

## 两个入口

**`disassembly(of: CodeFunction) throws -> FunctionDisassembly`**：每条指令（`DisassembledInstruction`）带 Capstone 的助记符与操作数原文、原始字、它的地址操作数（`OperandAddress`：地址、角色、`AddressSymbolication`，以及分支、调用、取地址三种角色落进的函数），和扫描在这条指令上记下的 `CodeReference`。`FunctionDisassembly` 另带 `referencedFunctions`（桩、槽、引用通向的函数，以及落在本函数之外的 landing pad 所在的函数，已起名）、`referencedSwiftTypeKeys`（Swift 类型目标的 nominal mangling）与 `exceptionRanges`（见下面的「异常范围」），让纯函数的文本渲染不必再问分析器。只在函数不是分析器的函数（镜像不在分析器里、或不是函数表里的起点）、读不到它的字节、或建不出解码器时抛 `DisassemblyError`（可扩展的 `Code` 结构体：`noFunctionStart`、`unreadableInstructions`、`decoderUnavailable`，照 `FileAnalysisError` 的写法）；解不出的字与 data-in-code 范围里的字印 `.long`（操作数是八位十六进制的字），不抛错。

**`unnamedFunctionContexts(inImageAt:) -> [CodeLocation: UnnamedFunctionContext]`**：镜像里每个无名函数的调用者（调用与尾调用）和取地址者，都存成带名字的 `CodeFunction`，按地址排序、各列一次；函数自己调用自己或取自己的地址不算（递归函数不是自己的调用者）。无名函数不导出，调用者只可能在同一个镜像里，扫一遍这个镜像就够；扫描用临时函数表，只留指向无名函数的 `.function` 引用，不建整镜像的引用表（与 `references(to:inImageAt:)` 同一种做法）。每个无名函数都有条目，什么都没找到的是空上下文，有名函数没有条目。`disassembly(of:)` 不算它，由调用方算好传给 `annotatedText(swiftSymbols:style:context:)`。

## 异常范围

`exceptionRanges` 是函数的 language-specific data area（LSDA）里带 landing pad 的那些 call-site 记录，按表里的顺序（提案 `annotated-disassembly-exceptions-and-branch-sources`）。读表在 MachOKitExtensions 的 `MachOUnwindTables`（[实现说明](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/MachOUnwindTables.md)）：照 unwinder 的读法找到 LSDA——DWARF 模式的函数读它在 `__eh_frame` 的 FDE，其余查 `__unwind_info` 的 LSDA index，没有 `__unwind_info` 的镜像逐条找 FDE——再解析 call-site、action 与类型表。本模块在 `disassembly(of:)` 里把它转成公开模型：

- 没有 landing pad 的记录丢掉：出异常时直接穿过函数。
- 没有 action 的记录是 `[.cleanup]`；action 链逐条换成 `ExceptionHandler`：空类型表项是 `.catchAll`，非空的是 `.catching(ExceptionType)`，负的 filter 是 `.exceptionSpecification`。
- `ExceptionType` 是类型表项给的地址（直接表项是类型记录本身，间接表项是绑定它的槽）与它的 `AddressSymbolication`，读法与地址操作数相同：先在函数所在的镜像里查，镜像在 cache 里又查不到时到整个 cache 里查。cache 把镜像绑定类型记录用的 GOT 放在所有镜像之外，只按镜像查就是 `unmapped`（`aCatchOfANamedTypeIsNamedThroughItsSlot` 钉住）。同一镜像定义的异常类，编译器把它的记录写成 weak，槽同样按名字绑定。
- 读不出（越界、编码不认识、版本不对）时这个函数没有范围，`#log(.error)` 一条（subsystem `com.machoswiftsection.annotated-disassembly`、category `ExceptionRangeReading`），反汇编照常给出——反汇编不依赖它。

`@catch (id)` 读出来是 `_OBJC_EHTYPE_id` 的 catch，不是空表项；`@catch (NSException *)` 是 `_OBJC_EHTYPE_$_NSException`；C++ 的 `catch (const std::runtime_error &)` 是 `__ZTISt13runtime_error`。纯 Swift 代码没有 LSDA。

## 与分析器的分工

与语言无关的部分在 MachOKitExtensions 的 `MachODisassembly`（[实现说明](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/MachODisassembly.md)）：用 Capstone 解码、`.long` 的规则、按扫描器的寄存器规则算每条指令的地址操作数、问 `CodeImageSet.place(ofUnslid:)` 地址落在哪。本模块做三件事：把核心层的落点经门面 `package` 级的 `symbolication(of:at:)` 换成 `AddressSymbolication`（与 `symbolication(of:inImageAt:)` 同一套转换，槽节名同为 `objectiveCSlotSectionNames`，见 [`AddressSymbolication`](../CrossReferenceAnalysis/AddressSymbolication.md)），按指令地址贴上 `references(madeBy:)` 的引用，再用四源命名链（符号表、导出表、ObjC 方法表、Swift 元数据，见 [`CrossReferenceAnalyzer`](../CrossReferenceAnalysis/CrossReferenceAnalyzer.md#名字从哪来)）给落点函数起名。本模块公开的 `OperandAddress` 与 `MachODisassembly` 那个同名，后者是 `@_spi(Internals)`，不导出。

**反汇编会留下函数表。** `disassembly(of:)` 经 `functionTable(ofImageAt:)` 取表，所以反汇编过的镜像的函数表会留在分析器里，与 `references(madeBy:)` 相同。留下的不止这一张：操作数地址落进另一个镜像的函数体时（最常见的是直接 `bl` 到同一 cache 里别的镜像），符号化走 `.function` 分支，同样经 `functionTable(ofImageAt:)` 为那个镜像建表并留下；`referencedFunctions` 走 `functions(containing:)` 的临时表，不留。宿主按镜像估算、释放分析器内存时要把这些镜像一并算进去（RuntimeViewer 已经这样做），`releaseImageData(exceptForImagesAt:)` 也会放掉它们。

## 注解文本

`FunctionDisassembly.annotatedText(swiftSymbols:style:context:)` 放在本模块而不是 SwiftSectionKit，是为了让 `swift-section` 与 RuntimeViewer 印出同一种文本。写法是「注释式注解」（2026-12-07 从「混合式」改定），`style` 决定一行怎么排：默认的 `.aligned` 是下面这几条，`.compact` 见下面的「紧凑样式」。对齐样式的规则：

- Capstone 的操作数原文一字不改，分支与调用的目标也留着地址，名字全写在行尾注释里：从助记符算起，操作数从第 6 列、注释从第 32 列开始；注释引用的字符串不超过 120 个字符就印全文，更长的留前 80 个与后 40 个，中间一个 `…`——路径的文件名在结尾。转义在截完之后做，截断按字符数，不按转义后的长度。
- 分支或调用的目标先写——别的函数写显示名（中间加 `+0x…`），桩跟到底；落在本函数内或无名函数里的不写，操作数里的地址就够了（内部的 `TargetNaming`）。调用的正是某个 Swift 类型的元数据访问器（`$s<类型>Ma`）时，扫描在那里记的这个类型不再重复。
- 其余地址接着写：先写扫描在这条指令上记下的引用（它知道语言：消息发送的方法、selector、类、Swift 类型、ivar、字符串），没有引用才写符号化的结果；`adrp` 那行不带注释，补全它的那行才带。
- 再往后是这一行所在位置的注释（`positionNotes(for:)`），按这个顺序：落在这里的异常范围 `landing pad for A..<B, C..<D: <handler>`（同一个 landing pad、处理方式相同的连续几段合成一条，不同的各一条；handler 写 `cleanup`、`catch all`、`catch <类型>`、`exception specification`，多个用 `, `）；从这里开始的范围 `try until <结束> -> landing pad <落点>`（结束不含）；函数内跳到这里的分支 `from X, Y`（按地址，`bl`、函数外的跳转与顺序执行都不算）。类型名：ObjC 的 `_OBJC_EHTYPE_$_X` 写 `X`，`_OBJC_EHTYPE_id` 写 `id`，其余按这份文本对符号的写法——C++ 名照旧是 mangled 的——说不出名字的写地址。本函数内的地址对齐样式写完整地址、紧凑样式写偏移；函数外的写地址，`referencedFunctions` 里有它所在的函数就加 ` (名字+0x…)`。只有范围的结束可以正好是函数末尾、仍按本函数写；landing pad 与跳转来源是指令，落在函数末尾那个地址上的就是下一个函数的第一条，按函数外的写（`spell(address:)` 与 `spell(rangeEnd:)` 两个入口）。
- **一条指令仍占一行**，不加 `loc_` 式的标签行：0121 的测量脚本、RuntimeViewer 与 JSON 的 `text` 都按一行对一条指令读。
- 头一行：有名字的函数写显示名、镜像名、起点、字节数与名字的来源（symbol、ObjC method table、Swift metadata）；无名函数写起点、镜像名、字节数与 `(no name; <上下文摘要>)`。

逐条的对照表在 agent 插件 skill 的 `AgentPlugins/swift-section/skills/swift-section-cli/references/disassembly.md`。

**显示名**只有一套规则，在内部类型 `DisplayNameSpeller`，文本、上下文摘要与 `CodeFunction.Name.displayName(swiftSymbols:)` 共用：

- Swift 名（demangler 认的前缀：`$s`、Swift 4.2 的 `$S`、embedded Swift 的 `$e`，各自带不带前导下划线，以及 Swift 4.0 的 `_T0`；Swift 元数据给的名字也算）用 `DemangleOptions.simplified.union([.displayModuleNames, .showAsyncResumePartial]).subtracting(.displayStdlibModule)` demangle——带模块名，标准库省掉 `Swift.`，不带参数类型，async 函数的各个续体保留 `(1) suspend resume partial function for …`（`.simplified` 会去掉它，函数的每一段就都读成函数本身）——解不开就原样。
- ObjC 方法印 `±[类 selector]`；C 符号原样，带前导下划线。
- `.mangled` 时 Swift 名一律原样。
- 没有名字的函数印它第一条指令的地址。
- demangle 在调用者的线程上跑，SwiftSectionKit 的两个请求因此包在 `LargeStackTaskExecution.run` 里。

**上下文摘要**（`UnnamedFunctionContext.summary(swiftSymbols:)`）：恰好一个调用者、没人取地址时 `only called from X`；也有人取地址时去掉 `only`（持有地址的也可能调用它），两部分（`called from …`、`address taken in …`）用 `; ` 连接；多于一个时写成 `called from 4 functions: _a, _b, _c, …`，多于 3 个只列前 3 个加 `…`；什么都没有是 `no caller found`；没有名字的调用者印地址。函数清单、反汇编的头一行与 RuntimeViewer 印的都是这一句。不声称「这是 `.cold`」或「这是 block」：去掉符号后 `.cold` 与只有一个调用者的普通函数在代码上分不开，全局 block 的 invoke 指针在数据段里（提案「验证过什么」的两个小实验）。

### 紧凑样式

`AnnotatedTextStyle.compact`（提案 [0121-compact-annotated-disassembly](../../../Evolutions/0121-compact-annotated-disassembly.md)）把同一份内容排得更省篇幅：0118 测量的 40 个函数从约 31 万字符降到约 22 万，除了消息发送前重复的 selector 桩名，名字一个不少。命令行是 `swift-section disassemble --compact`，请求层是 `DisassembleRequest.textStyle`。两种样式共用一个渲染器 `AnnotatedDisassemblyRenderer`：注释照旧先拼好，只有拼行（`line(for:)` 末尾按样式分支）和下面三处不同。表头与对齐样式一字不差，读偏移就以表头里的起点为基准。

- **行首写偏移**：`position(of:)` 写 `"+" + hexadecimal(地址 - 起点)`，第一条是 `+0x0`；字段之间一个空格，注释前是 ` ; `，不按列补空格。地址小于起点时（只有宿主手工搭的模型会这样）写完整地址，不做无符号减法。
- **只改写一种操作数**：`inFunctionBranchOperand(of:)` 只在 `operandAddress.role` 是 `.branchTarget` 或 `.callTarget`、且目标落在本函数内时动手，把操作数原文里值等于目标地址的那个 `0x…` 记号换成 `+0x…`。「在函数内」按 `[起点, 起点 + 大小)` 判（`liesInFunction(_:)`），与注释给目标起哪个函数的名字互不相干。记号要完整：前面不能紧跟字母、数字或 `_`，后面取完整的一串十六进制位；找不到值相等的记号就保持原文，防的是 Capstone 换写法。`adrp` 的页地址（角色是 `.materialized`）、立即数、内存操作数、函数外的目标一律不动——函数外的地址要能原样交给 `disassemble --function`、`refs --function`。这是「Capstone 原文一字不改」在紧凑样式下唯一的例外。
- **发送注释去掉重复的 selector 桩名字**：`droppingRepeatedSendStub(_:)` 在去重之前跑：注释第一项是 `_objc_msgSend$<selector>`、后面某一项以 `-[` 或 `+[` 开头并以 ` <selector>]` 结尾（`-[NSOperation isReady]`、`+[NSString string]`、`-[? setTotalUnitCount:]`）时，删掉第一项，方法里已经有 selector。扫描没认出这次发送、后面没有方法的，桩的名字照留。`super` 发送不经 selector 桩，碰不到这条。
- **位置注释里本函数内的地址写偏移**：`try until +0x68 -> landing pad +0xa8`、`landing pad for +0x60..<+0x68: catch all`、`from +0x6c, +0xb0`，与行首的写法相同。
- **其余注释原样**：字符串截断、`slot -> …`、`class … (GOT slot)`、`indirect: …` 与对齐样式相同。

**JSON 带每个函数的 `exceptionRanges`**（起止、landing pad、handler，catch 的类型带 `address` 与 `meaning`），没有范围也写空数组；跳入来源不进 JSON，每条指令的 `operandAddress` 已经给出目标。

**JSON 不受样式影响。** `DisassembleRequest` 的 JSON 路径显式按 `.aligned` 渲染、再逐行拆给每条指令的 `text`：JSON 已经按字段给出地址、操作数原文与注释，紧凑文本在里面没有新信息，而 `text` 换写法会让解析它的调用方悄悄换格式。命令行因此把 `--compact` 与 `--json` 同用当成用法错误（退出码 64），不让人以为 JSON 变紧凑了。

## 已知局限

提案「后续项」有详情。

- 函数的结束地址仍是下一个起点，函数之间的填充印在前一个函数末尾。
- cache 镜像的 `LC_DATA_IN_CODE` 是空的，`__text` 里的数据表会被当成函数、解出一串 `udf`（macOS 27.2 Foundation 的 `0x180bcf260`）。识别要看控制流，留给愿景《[不依赖 IDA 的逆向](../../../Visions/ReverseEngineeringWithoutIDA.md)》第 4 阶段。
- `br xN` 经跳转表的目标不展开，也不进 `from` 注释；没有基本块。
- `.simplified` 把几个特化的泛型函数印成同一个名字（`specialized SetAlgebra.init<A>(_:)`），按名字选函数时会报重名。
- cache 里的 selector 字符串在公开模型里是 `.cString`，「是不是 selector」只在门面 `package` 级的 `liesAmongSelectorStrings` 里，文本据此注 `selector "…"`，JSON 的 `meaning` 看不出来。
- Capstone 把 `arm64e.x1` 切片上 `autiasppc` 等四种指令的 label 操作数印成 `#0`（swift-capstone 的对拍发现，capstone fork 的 `DecodePCRelLabel16`），不影响地址操作数。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `DisassemblyTests`（`AnnotatedDisassemblyTests`，下同） | 引用贴在它所在的指令上、落点函数由四个来源起名、不是函数起点时抛错 |
| `DisassemblyScanAgreementTests` | 守住 `MachODisassembly` 从扫描器复制的寄存器规则：本机 AppKit 抽约 400 个函数，扫描的每条引用都落在一条解码出的指令上、直接调用的目标两边相同、经寄存器得到的引用在反汇编里也有经寄存器得到的地址；再让 `ReferenceScanner` 带一个「监视所有地址」的识别会话亲自扫一遍，在每条 `adr` / `add` 与扫描器读的每条 load 上逐条比两边算出的地址，双向相等，只放过扫描器在已记录过的地址上不再报的 0 位移 load。编译出的代码很少读一条路径上不知道的寄存器，所以另有一个手写汇编的 C fixture，逐条练汇合两个不同地址、汇合同一个地址、循环头、无分支指向的不可达指令、跨调用这几条规则；改扫描器或复制品的汇合、循环头规则只改一边时它会变红——四种改法都实测变红过 |
| `ExceptionRangeTests` | ObjC 加 C++ 的现编 fixture：`@catch (NSException *)`、`@catch (id)`、C++ 类型 catch 的类型名，析构是 cleanup，只留带 landing pad 的记录，没有 LSDA 的函数没有范围，`__unwind_info` 改坏的副本没有范围但照样反汇编；27.2 归档 cache 的 `+[NSColor disabledControlTextColor]` 四段范围逐条相等 |
| `AnnotatedDisassemblyTextTests` | 现编 fixture 上一个函数的整段文本逐字相等，换名、函数内偏移、无名目标、桩、发送、字符串截断、demangle 与 `.mangled`、不以目标结尾的原文不动、宿主手工构造的目标落在函数起点之前时按地址印而不做无符号减法，以及注释表其余各行；紧凑样式的行首偏移、函数内外的跳转、三种发送去掉桩的名字与没认出的发送保留它、表头与其余注释同对齐样式，以及编译出的函数里真实的 Capstone 文本（`b.lt +0x34`）；位置注释的拼法、顺序与两种样式，共用 landing pad 的合并，函数外的 landing pad，调用与跳出函数的分支不算来源；字符串的 120 / 80 / 40 规则与截后转义 |
| `DisassemblySymbolicationTests` | 从 `-[NSOperation start]` 的反汇编取地址：cache 改写成 `adrp` / `add` 的 selector 引用读作 selector 字符串，cache 共用 GOT 里装数据符号的槽点名那个符号（从 `CrossReferenceAnalysisTests` 的 `SymbolicationTests` 拆出） |
| `UnnamedFunctionContextTests`（`CrossReferenceAnalysisTests`） | 剥了符号的 C fixture：只有一个调用者的静态函数、递归函数不算自己的调用者、被取地址的回调与栈上 block、有名函数不进结果 |
| `AnnotatedDisassemblyCheckpointTests`（`CROSS_REFERENCE_DISASSEMBLY_CHECKPOINT=1`） | 进程内、归档 cache、独立文件三种读法各 20 个函数，两种样式下每个调用目标都在那一行被点名，进程内与 cache 文件的文本逐字相同（只比对齐样式） |
| `ColdFunctionCallerMeasurementTests`（`CrossReferenceAnalysisTests`，`CROSS_REFERENCE_COLD_CALLER_INPUT=<带符号的二进制>`） | 剥符号后数 `.cold` 函数的唯一调用者是否就是它被拆出的函数，DVTFoundation 为 94.6% |

## 相关文档

- [AnnotatedDisassembly.md](../AnnotatedDisassembly.md)：所属模块的总结；[CrossReferenceAnalysis.md](../CrossReferenceAnalysis.md)：门面与交叉引用各层的总说明。
- [`AddressSymbolication`](../CrossReferenceAnalysis/AddressSymbolication.md)、[`CrossReferenceAnalyzer`](../CrossReferenceAnalysis/CrossReferenceAnalyzer.md)。
- [SwiftSectionKit.md](../SwiftSectionKit.md)：`functions` / `disassemble` 两个请求。
- 提案 [0121-compact-annotated-disassembly](../../../Evolutions/0121-compact-annotated-disassembly.md)：紧凑样式。
- MachOKitExtensions 的 [MachODisassembly.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/MachODisassembly.md)；术语表的「注解反汇编」「注释式注解」「紧凑注解文本」「无名函数上下文」。
