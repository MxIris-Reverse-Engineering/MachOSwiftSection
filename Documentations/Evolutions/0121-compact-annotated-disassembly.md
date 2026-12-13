# 0121 - 注解反汇编的紧凑写法

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-13
- **最后更新**: 2026-12-13
- **所属愿景**: [不依赖 IDA 的逆向](../Visions/ReverseEngineeringWithoutIDA.md)
- **关联提案**: [0118-function-catalog-and-annotated-disassembly](0118-function-catalog-and-annotated-disassembly.md)（注解反汇编本身与它的第 13 步测量）
- **实现分支 / PR**: 本库与 RuntimeViewer 各一条 `feature/compact-annotated-disassembly`
- **配套文档**: 实现说明 [Modules/CrossReferenceAnalysis/FunctionDisassembly.md](../Internal/Modules/CrossReferenceAnalysis/FunctionDisassembly.md)「紧凑样式」与 RuntimeViewer 的 `Documentations/ModuleMaps/RuntimeViewerCore/RuntimeViewerCrossReferences.md`；使用指南 agent skill 的 `AgentPlugins/swift-section/skills/swift-section-cli/references/disassembly.md`、RuntimeViewer 的 `Documentations/Guides/CommandLineInterface.md` 与 `runtime-viewer-cli` skill
- **网页版**: 同目录同名的 `.html`

## 摘要

给注解反汇编加一种紧凑写法：去掉对齐用的空格，每行以指令在函数内的偏移（`+0x1c`）开头，函数内的跳转也写偏移，消息发送的注释只写方法、不再重复桩名。按 0118 测量的 40 个样本估算，篇幅从 Hex-Rays 伪代码（MCP 默认输出）的 1.46 倍降到约 1.04 倍，名字一个不少。`swift-section disassemble --compact`、RuntimeViewer 的 `disassemble --compact` 与 MCP `Disassemble` 的 `compact` 参数都能要到它；不加时输出与现在一字不差。

## 动机

完整动机见愿景《[不依赖 IDA 的逆向](../Visions/ReverseEngineeringWithoutIDA.md)》。这一步特有的：

- 2026-12-13 的测量（愿景「我们选的方向」第 1 条的「实测（2026-12-13）」）里，注解反汇编名字类事实 945/945，Hex-Rays 870/945，40 个函数里 Hex-Rays 有 6 个结构性错误；但注解反汇编约 7.8 万 token，是 Hex-Rays 按 MCP 默认输出（约 5.3 万）的 1.46 倍。用户看过结果决定暂不切换 `reverse-engineering` skill 的默认流程，篇幅是两个顾虑之一（另一个是控制流的可读性，属于第 4 阶段）。
- 多出来的篇幅大半不是信息：每行行首的完整地址（`0x18a413b98`，11 个字符）与对齐空格占了约三成；消息发送的注释把同一个 selector 写两遍（`_objc_msgSend$isReady; -[NSOperation isReady]`）。

## 前期调研

- **现状代码怎么走的**
  - 文本只在一处生成：`Sources/Analysis/CrossReferenceAnalysis/Disassembly/AnnotatedDisassemblyText.swift` 的私有类 `AnnotatedDisassemblyRenderer`，公开入口 `FunctionDisassembly.annotatedText(swiftSymbols:context:)`。`line(for:)` 先拼注释，再把助记符补到第 6 列、注释起点补到第 32 列，行首写 `Self.hexadecimal(instruction.address)` 加两个空格；`targetNaming(for:)` 对函数内的跳转目标返回 `.shownByAddress`（不加注释，地址留在操作数里），对选择子桩返回 `_objc_msgSend$<selector>`，消息发送的方法（`-[X sel]`、`-[? sel]`、`+[X sel]`）来自 `comment(for:on:namesTarget:)` 对 `.messageSend` 引用的处理。
  - 调用者三处：`swift-section` 的 `DisassembleRequest`（`Sources/Commands/SwiftSectionKit/CrossReferences/DisassembleRequest.swift`，`text(of:spelling:)` 出文本，`document(of:analyzer:)` 的 JSON 每条指令带 `text`，取自同一段文本逐行拆开）；RuntimeViewer 的 `CrossReferenceQuery.disassembly(of:inImageAt:)`（`RuntimeViewerCore/Sources/RuntimeViewerCrossReferences/Analysis/CrossReferenceQuery.swift:1063`，`functionDisassembly.annotatedText(context:)`），经引擎命令 `RuntimeCrossReferences.DisassembleCommand`、公开方法 `RuntimeEngine.disassembly(of:inImageAt:)`（`RuntimeEngine+CrossReferences.swift:141`）交给命令行 `Subcommands.Disassemble` 与 MCP 工具 `MCPBridgeServer.disassemble(...)`（`MCPBridgeServer.swift:650`）。
  - 命令行侧：`DisassembleCommand`（`Sources/Executables/swift-section/Commands/DisassembleCommand.swift`）只有 `--function`、`--name`、`--mangled-names`、`--json` 与输入参数；`validate()` 已有拒绝参数组合的先例。
  - RuntimeViewer 的命令行与它的后台 host 之间有协议版本 `CommandLineProtocol.version`（`RuntimeViewerCommandLine/Sources/RuntimeViewerCommandLineInterface/Protocol/WireMessage.swift`），版本不同就不对话；0118 加命令时从 3 升到 4。引擎命令之间没有版本，旧版 payload 不认识新字段时按 `Codable` 的默认行为忽略它。
- **上游或依赖是否已具备能力**：不涉及上游；渲染全在本库，Capstone 的操作数文本照旧取自 MachOKitExtensions 的 `MachODisassembly`。
- **前人怎么做的**：`otool -tV` 与 `llvm-objdump` 都印完整地址、不印偏移；IDA 的 `disasm` 印完整地址加 `loc_` 标签；Hex-Rays 伪代码按 MCP 插件默认在行尾带 `/*0x…*/`。用函数内偏移作行首是本提案的取舍，见提议方案。
- **验证过什么**
  - 篇幅估算（2026-12-13，0118 测量的 40 个样本，脚本 `/tmp/spikes/compact-disassembly/estimate.py`，本地一次性，不入库）：在 `swift-section disassemble` 的现有输出上按各写法改写后数字符，与 Hex-Rays 按 MCP 默认输出（212,963 字符）比：

    | 写法 | 字符 | 对 Hex-Rays |
    |---|---|---|
    | 现在 | 311,400 | 1.46× |
    | 只去对齐空格 | 273,309 | 1.28× |
    | 加每行偏移（`+0x1c`），函数内跳转也写偏移 | 约 231,500 | 约 1.09× |
    | 再去掉 `-[X sel]` 前重复的 `_objc_msgSend$sel`（本提案） | 220,663 | 1.04× |
    | 偏移不带 `0x`（`+1c`） | 204,751 | 0.96× |
    | 只在被跳转到的行前标 `+0x1c:`，其余行不印位置 | 182,412 | 0.86× |
    | 再把调用的地址操作数换成名字 | 约 170,000 | 约 0.80× |

    第三行由第四行加回去掉的重复桩名推得（两者之差与不带 `0x` 时一致，约 1.1 万字符），其余为脚本实测。
  - 名字不受影响（推测，未逐条核对）：紧凑写法只删对齐空格、行首地址与重复的桩名，注释里的名字都留着，所以 0118 测量的 945 条事实应当仍在各自那一行；步骤 4 的测量脚本按偏移对行逐条核对。

## 提议方案

在 `FunctionDisassembly.annotatedText` 上加一个文本样式参数，两种样式：`aligned`（默认，即现在的写法）与 `compact`。紧凑样式的规则：

- **表头不变**：函数名、镜像、起点、大小、名字来源，与对齐样式一字不差；起点是读偏移的基准。
- **每条指令一行，以函数内偏移开头**：`+0x` 加十六进制偏移（第一条是 `+0x0`），后跟一个空格、助记符；有操作数时再一个空格、操作数；有注释时 ` ; ` 加注释。不补齐任何列。
- **函数内的跳转写偏移**：`b`、`bl`、`b.<cond>`、`bc.<cond>`、`cbz`、`cbnz`、`tbz`、`tbnz` 的目标落在本函数 `[起点, 起点 + 大小)` 之内时，操作数里那个地址换成 `+0x…`（与目标行的行首写法相同）；落在函数之外的照旧印 Capstone 给的完整地址，名字照旧写进注释——这个地址可以直接交给 `disassemble --function`、`refs --function`。其余操作数（`adrp` 的页地址、立即数、内存操作数）一律不改。这是对 0118「Capstone 原文一字不改」原则在紧凑样式下的唯一例外，对齐样式不受影响。
- **消息发送的注释只写方法**：一行的注释里，`_objc_msgSend$<selector>` 后面紧跟着同一 selector 的方法（`-[NSOperation isReady]`、`-[? setTotalUnitCount:]`、`+[NSString string]`）时，去掉前面的桩名；方法里已有 selector，桩名没有新信息。没有方法可写的（扫描没认出这次发送）照旧写桩名。
- **其余注释原样**：字符串截断、`slot -> …`、`class … (GOT slot)`、`indirect: …` 等与对齐样式完全相同，`; ` 分隔不变。

入口：

- `swift-section disassemble --compact`：打印紧凑样式。与 `--json` 同时给出时是用法错误（退出码 64）——JSON 已经按字段给出每条指令，其中的 `text` 始终是对齐样式的那一行。
- RuntimeViewer：`RuntimeEngine.disassembly(of:inImageAt:style:)` 多一个样式参数（默认对齐）；命令行 `runtime-viewer-cli disassemble --compact`；MCP 工具 `Disassemble` 多一个可选参数 `compact`（不给即 `false`）。RuntimeViewer 的 `--compact` 可以与它的 `--json` 同用：那里的 JSON 只有一个 `text` 字段，装的就是紧凑文本，不像本库的 JSON 按指令拆开。
- 默认仍是对齐样式。是否把紧凑样式设为默认、是否切换 `reverse-engineering` skill 的流程，等落地后重跑测量再定。

### 非目标

- **不把调用的地址操作数换成名字**：0118 的决策日志（2026-12-07）里用户看过 Swift 函数后定为注释式，操作数保留地址；再省约 6%（约 1.2 万字符）不值得推翻，且地址可以直接交给其他子命令。
- **不做只标跳转目标的标签式写法**：用户选了每行偏移，任一条指令都能按位置引用、能和 `refs` 报出的绝对地址对上。
- **不改 JSON**：JSON 的字段已是结构化的，每条指令的 `text` 仍是对齐样式；需要紧凑文本的调用方用文本输出。
- **不缩短注释措辞**（如 `class NSString (GOT slot)`、`slot -> …`）：措辞是 0118 定下的契约，另一回事。
- **不做控制流**：基本块、跳转表与可读性改进属于愿景第 4 阶段。
- **不改 IDA 侧与测量方法**：测量脚本只加紧凑样式一栏，标准答案与计分规则不变。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/Analysis/CrossReferenceAnalysis/Disassembly/AnnotatedDisassemblyText.swift` · `FunctionDisassembly.AnnotatedTextStyle` | 新增 | 公开枚举，`aligned` / `compact` | 样式参数的类型 | 1 |
| 同上 · `FunctionDisassembly.annotatedText(swiftSymbols:style:context:)` | 修改 | 加 `style` 参数，默认 `.aligned` | 入口 | 1 |
| 同上 · `AnnotatedDisassemblyRenderer` | 修改 | 持有样式；`line(for:)` 按样式拼行首与间隔；函数内跳转目标改写为偏移；发送注释去重 | 紧凑规则全在这里 | 1 |
| `Tests/CrossReferenceAnalysisTests/AnnotatedDisassemblyTextTests.swift` | 修改 | 紧凑样式的新测试；现有测试不动（守住对齐样式） | 行为 | 1 |
| `Tests/CrossReferenceAnalysisTests/AnnotatedDisassemblyCheckpointTests.swift` | 修改 | `everyCallTargetIsNamedOnItsLine` 对两种样式都跑 | 名字不丢 | 1 |
| `Sources/Commands/SwiftSectionKit/CrossReferences/DisassembleRequest.swift` · `DisassembleRequest.textStyle` | 新增 | 公开属性与初始化参数（默认 `.aligned`），文本输出用它，JSON 不用 | 请求层 | 2 |
| `Sources/Executables/swift-section/Commands/DisassembleCommand.swift` | 修改 | `--compact` 标志；`validate()` 拒绝与 `--json` 同用；`makeRequest()` 映射 | CLI | 2 |
| `Tests/SwiftSectionKitTests/DisassembleRequestTests.swift` | 修改 | 紧凑文本、JSON 不受影响 | 行为 | 2 |
| `Tests/SwiftSectionCommandTests/DisassemblyCommandTests.swift` | 修改 | 标志映射、与 `--json` 冲突报 64 | 行为 | 2 |
| `AgentPlugins/swift-section/skills/swift-section-cli/references/disassembly.md`、`SKILL.md` | 修改 | 紧凑样式的写法、何时用、与 `--json` 的关系 | CLI 改动同批改 skill | 3 |
| `Documentations/Internal/Modules/CrossReferenceAnalysis/FunctionDisassembly.md` | 修改 | 两种样式与紧凑规则 | 实现说明 | 3 |
| `Documentations/SwiftSectionKit.md`、`SwiftSectionKit_zh.md` | 修改 | `DisassembleRequest` 一行补 `textStyle` | 调用方指南 | 3 |
| `Documentations/Glossary.md` | 修改 | 新词条「compact annotated text（紧凑注解文本）」 | 新术语 | 3 |
| `Scripts/AnnotatedDisassemblyMeasurement/collect_swift_section.py`、`score.py`、`README.md` | 修改 | 采集紧凑文本，报告加一栏篇幅与按偏移对行的事实核对 | 验收与以后复测 | 4 |
| RuntimeViewer `RuntimeViewerCore/Sources/RuntimeViewerCrossReferences/Models/RuntimeDisassemblyTextStyle.swift` | 新增 | `RuntimeDisassemblyTextStyle`（`aligned` / `compact`，`Codable`） | 引擎层不暴露本库类型，且要过线 | 6 |
| RuntimeViewer `RuntimeEngine+CrossReferences.swift` · `disassembly(of:inImageAt:style:)` | 修改 | 加 `style` 参数，默认 `.aligned` | 公开入口 | 6 |
| RuntimeViewer `RuntimeCrossReferences+Commands.swift` · `DisassembleCommand` | 修改 | 加 `style` 字段；解码时缺省为 `.aligned` | 引擎命令 | 6 |
| RuntimeViewer `CrossReferenceQuery.swift` · `disassembly(of:inImageAt:style:)` | 修改 | 把样式映射到 `FunctionDisassembly.AnnotatedTextStyle` 交给 `annotatedText` | 查询层 | 6 |
| RuntimeViewer `RuntimeViewerCore/Tests/RuntimeViewerCrossReferencesTests/CrossReferenceFunctionCatalogTests.swift`、`CrossReferenceWireFormatTests.swift` | 修改 | 紧凑文本与库一致；旧命令解码为对齐样式 | 行为 | 6 |
| RuntimeViewer `Model/Command.swift` · `DisassembleCommand`、`CommandLine/Subcommands.swift` · `Disassemble` | 修改 | `textStyle` 字段与 `--compact` 标志 | 命令行 | 7 |
| RuntimeViewer `Protocol/WireMessage.swift` · `CommandLineProtocol.version` | 修改 | 4 → 5，注释写明这一版加了什么 | 旧 host 会悄悄忽略新字段、印出对齐文本 | 7 |
| RuntimeViewer `RuntimeViewerCommandLine/Tests/…/CrossReferenceCommandTests.swift`、`ProtocolCodingTests.swift` | 修改 | 标志解析、编码与版本号 | 行为 | 7 |
| RuntimeViewer `RuntimeViewerMCP/Sources/RuntimeViewerMCPBridge/MCPBridgeServer.swift` · `disassemble(...)` | 修改 | 可选参数 `compact: Bool?`，文档注释说明紧凑写法 | MCP | 8 |
| RuntimeViewer `RuntimeViewerMCP/Tests/RuntimeViewerMCPBridgeTests/MCPCrossReferenceToolTests.swift` | 修改 | `compact` 返回紧凑文本 | 行为 | 8 |
| RuntimeViewer `Documentations/Guides/CommandLineInterface.md`、`Documentations/Wiki/Command-Line-Interface.md`、`Documentations/Wiki/MCP-Integration.md`、`Documentations/ModuleMaps/RuntimeViewerCore/RuntimeViewerCrossReferences.md`、`AgentPlugins/runtime-viewer/skills/runtime-viewer-cli/SKILL.md` 与插件 `plugin.json` | 修改 | 新标志、新参数、引擎的样式参数；插件版本号随之升 | 使用指南、模块地图与 agent skill | 9 |
| 本库 `Package.swift`（若 RuntimeViewer 需要新版本）、RuntimeViewer 的依赖下限与锁文件 | 修改 | 按依赖顺序合并、钉版本 | 下游能编 | 5、10 |

## 架构图

```text
CrossReferenceAnalysis
  FunctionDisassembly
~   annotatedText(swiftSymbols:style:context:)      style defaults to .aligned
+   enum AnnotatedTextStyle { aligned, compact }
  AnnotatedDisassemblyRenderer (private)
~   line(for:)
      aligned: "0x18a413bd4  bl    0x1900375a0               ; _objc_msgSend$_transformToView:; -[NSView _transformToView:]"
+     compact: "+0x3c bl 0x1900375a0 ; -[NSView _transformToView:]"
+   inFunctionBranchOperand(_:)                    rewrites a target inside the function to +0x…
+   droppingRepeatedSendStub(_:)                   "_objc_msgSend$sel; -[X sel]" -> "-[X sel]"

SwiftSectionKit
~ DisassembleRequest
+   textStyle: FunctionDisassembly.AnnotatedTextStyle   used by .text, ignored by .json
swift-section
~ DisassembleCommand
+   --compact                                       rejected together with --json (exit 64)
```

```text
RuntimeViewer
  runtime-viewer-cli disassemble --compact ─┐
  MCP Disassemble(compact: true) ───────────┤
                                            v
~ RuntimeEngine.disassembly(of:inImageAt:style:)
+   RuntimeDisassemblyTextStyle (Codable)
~ RuntimeCrossReferences.DisassembleCommand { function, imagePath, + style }   missing style decodes as .aligned
~ CrossReferenceQuery.disassembly(of:inImageAt:style:)
      └─> FunctionDisassembly.annotatedText(style: .compact, context:)   (MachOSwiftSection)
~ CommandLineProtocol.version 4 -> 5
```

## 界面原型图

无：只改命令行与 MCP 的文本输出，不涉及界面。

## 详细设计

本库：

```swift
extension FunctionDisassembly {
    /// How ``annotatedText(swiftSymbols:style:context:)`` lays out a line.
    public enum AnnotatedTextStyle: Sendable, Hashable {
        /// Every line starts with its instruction's address, the mnemonic,
        /// the operands and the comment start in aligned columns, and the
        /// operand text is Capstone's, unchanged.
        case aligned
        /// Every line starts with its instruction's offset into the function
        /// (`+0x1c`), one space between the fields. A branch to an
        /// instruction of this function goes to that offset; a target
        /// outside it keeps its address. A message send's comment names the
        /// method alone, without the `_objc_msgSend$<selector>` stub that
        /// sends it. Every other name the aligned style prints is still there.
        case compact
    }

    public func annotatedText(
        swiftSymbols spelling: SwiftSymbolSpelling = .demangled,
        style: AnnotatedTextStyle = .aligned,
        context: UnnamedFunctionContext? = nil
    ) -> String
}
```

```swift
public struct DisassembleRequest: Sendable, Equatable {
    // …
    /// How the text output lays out its lines; JSON always carries the
    /// aligned line in each instruction's `text`.
    public var textStyle: FunctionDisassembly.AnnotatedTextStyle

    public init(
        input: CrossReferenceInput,
        functions: [FunctionSelector],
        imageNames: [String] = [],
        swiftSymbolSpelling: SwiftSymbolSpelling = .demangled,
        textStyle: FunctionDisassembly.AnnotatedTextStyle = .aligned,
        format: CrossReferenceOutputFormat = .text
    )
}
```

RuntimeViewer：

```swift
/// How a disassembly's text is laid out: as `swift-section disassemble`
/// prints it, or as `swift-section disassemble --compact` does.
public enum RuntimeDisassemblyTextStyle: String, Codable, Sendable, Hashable {
    case aligned
    case compact
}

extension RuntimeEngine {
    public func disassembly(
        of function: RuntimeFunctionSelector,
        inImageAt imagePath: String,
        style: RuntimeDisassemblyTextStyle = .aligned
    ) async throws -> RuntimeFunctionDisassembly
}
```

引擎命令 `DisassembleCommand` 的 `style` 用 `decodeIfPresent` 读、缺省 `.aligned`，这样新版 app 收到旧版发来的命令照常工作；旧版 payload 收到新命令会忽略这个字段、回对齐文本——文本仍然正确，只是不紧凑，指南写明。

渲染规则的实现要点：

- 偏移：`instruction.address - disassembly.function.location.address`，写作 `"+0x" + String(offset, radix: 16)`。
- 改写操作数只在 `instruction.operandAddress?.role` 为 `.branchTarget` / `.callTarget`、且目标在本函数范围内时进行：在 `operandText` 里找与 `operandAddress.address` 相等的 `0x…` 记号（Capstone 的写法，小写十六进制），换成 `+0x…`；找不到相等记号时保持原文（防御 Capstone 写法变化）。
- 发送注释去重在注释拼好之后、去重之前做：若 `comments` 第一项是 `_objc_msgSend$S` 且后面某项是 `-[… S]`、`+[… S]` 或 `-[? S]`，删去第一项。`super` 发送不经选择子桩，不涉及。

样例（0118 测量样本中的 `-[NSView convertRect:toView:]`，AppKit，macOS 27.2；完整函数）：

```text
-[NSView convertRect:toView:]  AppKit  0x18a413b98  124 bytes  (symbol)
+0x0 pacibsp
+0x4 sub sp, sp, #0x90
+0x8 stp d11, d10, [sp, #0x60]
+0xc stp d9, d8, [sp, #0x70]
+0x10 stp x29, x30, [sp, #0x80]
+0x14 add x29, sp, #0x80
+0x18 mov v8.16b, v3.16b
+0x1c mov v9.16b, v2.16b
+0x20 mov v10.16b, v1.16b
+0x24 mov v11.16b, v0.16b
+0x28 movi v0.2d, #0000000000000000
+0x2c stp q0, q0, [sp, #0x40]
+0x30 str q0, [sp, #0x30]
+0x34 cbz x0, +0x40
+0x38 add x8, sp, #0x30
+0x3c bl 0x1900375a0 ; -[NSView _transformToView:]
+0x40 ldp q0, q1, [sp, #0x30]
+0x44 stp q0, q1, [sp]
+0x48 ldr q0, [sp, #0x50]
+0x4c str q0, [sp, #0x20]
+0x50 mov x0, sp
+0x54 mov v0.16b, v11.16b
+0x58 mov v1.16b, v10.16b
+0x5c mov v2.16b, v9.16b
+0x60 mov v3.16b, v8.16b
+0x64 bl 0x190105b30 ; _CGRectApplyAffineTransform
+0x68 ldp x29, x30, [sp, #0x80]
+0x6c ldp d9, d8, [sp, #0x70]
+0x70 ldp d11, d10, [sp, #0x60]
+0x74 add sp, sp, #0x90
+0x78 retab
```

对齐样式里同一行是 `0x18a413bd4  bl    0x1900375a0               ; _objc_msgSend$_transformToView:; -[NSView _transformToView:]`。

## 影响

### 源码兼容性（source compatibility）

纯新增。`annotatedText` 的新参数有默认值、位于两个已有带标签参数之间，现有调用（`annotatedText()`、`annotatedText(context:)`、`annotatedText(swiftSymbols:context:)`）不用改；`DisassembleRequest.init` 同理。RuntimeViewer 的 `RuntimeEngine.disassembly(of:inImageAt:)` 加的也是带默认值的参数。

### 下游影响

- 本仓库：`CrossReferenceAnalysis`、`SwiftSectionKit`、`swift-section`；`SwiftSectionCommandTests`、`SwiftSectionKitTests`、`CrossReferenceAnalysisTests`。
- RuntimeViewer：`RuntimeViewerCore`（引擎命令与查询层）、`RuntimeViewerCommandLine`（命令行协议升到 5，旧的后台 host 会被新命令行按版本不同处理，照 `CommandLineHostClient.connect()` 现有的规则）、`RuntimeViewerMCP`。它要用到本库的新 API，所以本库先合进 `next`、RuntimeViewer 再跟进依赖。
- MachOKitExtensions、MachOObjCSection、swift-capstone 不受影响。

### 文档与示例（条件项）

- 发版说明：`swift-section disassemble --compact` 一句；RuntimeViewer 的 release note 写命令行 `--compact` 与 MCP `compact` 参数。

## 落地步骤

1. **渲染器支持紧凑样式** —— 改动地图第 1–5 行
   - 依赖：无
   - 行为：`AnnotatedDisassemblyTextTests.compactLinesStartWithTheirOffset`；`.compactBranchesInsideTheFunctionGoToTheirOffset`（含 `cbz`、`tbz`、`b.eq`）；`.compactBranchesOutsideTheFunctionKeepTheirAddress`；`.compactSendCommentsNameTheMethodOnce`（`-[X sel]`、`+[X sel]`、`-[? sel]` 三种）；`.compactSendsNobodyRecognizedKeepTheStubName`；`.compactHeaderIsTheAlignedHeader`；`.compactKeepsEveryOtherComment`；对齐样式的现有测试一条不改、全部通过；`AnnotatedDisassemblyCheckpointTests.everyCallTargetIsNamedOnItsLine` 两种样式都通过
   - 验收：`queued-build swift test --filter 'AnnotatedDisassemblyTextTests|AnnotatedDisassemblyCheckpointTests' --skip IntegrationTests`（检查点测试带 `CROSS_REFERENCE_DISASSEMBLY_CHECKPOINT=1`）→ 退出码 0，检查点在三种读法、两种样式下都是 100% 点名
   - 证据（已完成，2026-12-13，Ultra，主会话复跑）：上面的命令 → 退出码 0，`29 tests in 2 suites passed`；检查点紧凑样式 Foundation 176/176、AppKit 141/141、ControlCenter 141/141，与对齐样式相同。实现前把渲染器改成忽略样式跑一遍：7 条紧凑测试全红、17 条旧测试全绿。另加 `aCompiledFunctionPrintsCompactly`（编译出的 fixture，真实 Capstone 文本里 `b.lt +0x34`）
2. **请求与命令行** —— 改动地图第 6–9 行
   - 依赖：步骤 1
   - 行为：`DisassembleRequestTests.compactTextStyleShapesTheTextOutput`；`.jsonIgnoresTheTextStyle`；`DisassemblyCommandTests.compactFlagMapsOntoTheRequest`；`.compactWithJSONIsAUsageError`
   - 验收：release 构建的 CLI：`swift-section disassemble --dyld-shared-cache /Volumes/DyldSharedCaches/macOS/27.2/dyld_shared_cache_arm64e --function 0x18a413b98 --compact` → 退出码 0，输出与详细设计的样例逐字相同；加 `--json` → 退出码 64；不加 `--compact` → 与现有输出 `cmp` 相同
   - 证据（已完成，2026-12-13，Ultra，主会话复跑）：`--filter 'DisassembleRequestTests|DisassemblyCommandTests'` → 退出码 0（14 条、15 条）；release CLI `--function 0x18a413b98 --compact` → 退出码 0，与详细设计的样例 `diff` 无差异；加 `--json` → 退出码 64（`--compact lays out the text; --json's text is always the aligned line. Give one of them.`）；不加 `--compact` 与当前 `next` 的 release 版输出 `cmp` 相同。实现前 `compactTextStyleShapesTheTextOutput`、`compactWithJSONIsAUsageError` 红
3. **文档与 agent skill** —— 改动地图第 10–13 行
   - 依赖：步骤 2
   - 行为：skill 的 `references/disassembly.md` 有紧凑样式一节（样例、规则、与 `--json` 的关系）；skill 里提到的每个 flag 都存在；模块文档与调用方指南写到 `style` / `textStyle`；术语表有新词条
   - 验收：`grep -ohE -- '--[a-z][a-z0-9-]+'` 扫 skill，对照 `disassemble --help` 没有多出的 flag；`claude-isolated plugin validate AgentPlugins/swift-section` 通过
   - 证据（已完成，2026-12-13，Ultra，主会话复跑）：`references/disassembly.md` 的 flag 对照 `disassemble`、`functions`、`refs`、`symbolicate` 的 `--help` → 没有多出的；`claude-isolated plugin validate AgentPlugins/swift-section` → `✔ Validation passed`（实现者另跑 `.claude-plugin/marketplace.json --strict` 也通过；Codex 的 `validate_plugin.py` 本机没有，没跑）。skill 里两段样例与 release CLI 的实际输出逐字比对过
4. **测量脚本加紧凑一栏** —— 改动地图第 14 行
   - 依赖：步骤 2
   - 行为：`collect_swift_section.py` 另存 `--compact` 文本；`score.py` 报告紧凑文本的篇幅，并按偏移找到每条事实所在的行、核对注释里有它；`README.md` 的结果表加一栏
   - 验收：`SWIFT_SECTION=<release 构建> Scripts/AnnotatedDisassemblyMeasurement/run_all.sh` → 退出码 0；紧凑文本约 22 万字符（Hex-Rays 的 1.0–1.1 倍），945 条事实在紧凑文本里全部点名；对齐一栏的数字与 2026-12-13 相同
   - 证据（已完成，2026-12-13，Ultra，主会话用新工作目录复跑）：`run_all.sh` → 退出码 0；紧凑文本 220,663 字符（约 55,165 token），是 Hex-Rays 带行地址 212,963 字符的 1.04 倍；`Compact text, facts found on the line at their offset: 945 correct, 0 wrong, 0 missing of 945`；对齐一栏 311,400 字符与 945/945、Hex-Rays 870/1/74 都与 2026-12-13 相同；两个卷下没有残留的克隆目录。实现者另用删掉一条注释、挪走一条注释的临时数据验证过紧凑核对会报「缺失」
C1. **检查点：`swift-section` 一侧完整可用** —— 依赖：步骤 1–4
   - 验收：全量 `swift test --skip IntegrationTests` 没有新的红（已知红见项目记忆）；测量结果写进愿景「我们选的方向」第 1 条的「实测」一段
   - 证据（已通过，2026-12-13，Ultra）：全量 `swift test --skip IntegrationTests` → 退出码 0，21 个测试包 2,931 条，没有失败；愿景第 1 条「实测（2026-12-13）」加了紧凑写法一条（220,663 字符、1.04 倍、945/945）
5. **RuntimeViewer 对着本库功能分支编** —— 改动地图末行（本库部分）
   - 依赖：C1
   - 行为：沙盒 `/Volumes/DerivedData/Agents.noindex/claude/Sandboxes/CompactDisassembly/`：本库功能分支用 `git archive` 导出成真实目录 `MachOSwiftSection`，RuntimeViewer 的 `RuntimeViewerCore`、`RuntimeViewerCommandLine`、`RuntimeViewerMCP`、`RuntimeViewerPackages` 从它的功能 worktree 同步过来，另链 `swift-helper-service` 与 `swift-injection-peer`；带 `USING_LOCAL_DEPENDENCIES=1` 构建时只有本库走本地，其余依赖按远端版本。第 6–8 步的改动写在 RuntimeViewer 的功能 worktree，构建与测试前同步进沙盒
   - 验收：沙盒里 `RuntimeViewerCore` 编译通过，`workspace-state.json` 里 `machoswiftsection` 是 `fileSystem`
   - 证据（已完成，2026-12-13，Ultra）：`swift package update` 后 `queued-build swift build` → 退出码 0（`Build complete!`）；`machoswiftsection fileSystem`，MachOKit、MachOKitExtensions、MachOObjCSection 等为 `remoteSourceControl`
6. **RuntimeViewer 引擎：样式参数** —— 改动地图第 15–19 行
   - 依赖：步骤 5
   - 行为：`CrossReferenceFunctionCatalogTests.compactDisassemblyIsTheLibrarysCompactText`；`CrossReferenceWireFormatTests.aDisassembleCommandWithoutAStyleDecodesAsAligned`；`.theStyleRoundTrips`；现有反汇编测试不改、全部通过
   - 验收：`RuntimeViewerCrossReferencesTests` 相关套件退出码 0
   - 证据（已完成，2026-12-13，Ultra，沙盒，主会话复跑）：`--filter 'CrossReferenceFunctionCatalogTests|CrossReferenceWireFormatTests|CrossReferenceSharedCacheRoutingTests|RuntimeCrossReferencesInstallationTests'` → 退出码 0，`26 tests in 4 suites passed`。实现前新测试红：旧命令报 `keyNotFound`（`style`），紧凑文本不相等。实现者跑整个 `RuntimeViewerCrossReferencesTests` 时 `CrossReferencePreparationTests.preparationsOutliveARenewal` 等 AppKit 预扫描超时一次（不经反汇编代码，单独重跑通过）
7. **RuntimeViewer 命令行：`--compact` 与协议版本** —— 改动地图第 20–22 行
   - 依赖：步骤 6
   - 行为：`CrossReferenceCommandTests.disassembleCompactParses`；`ProtocolCodingTests` 覆盖新字段与版本 5
   - 验收：`RuntimeViewerCommandLine` 测试退出码 0；本机起后台 host，`runtime-viewer-cli disassemble --image Foundation --name '-[NSOperation start]' --compact` 与 `swift-section disassemble --uses-system-dyld-shared-cache --in-image Foundation --name '-[NSOperation start]' --compact` 输出 `cmp` 相同
   - 证据（已完成，2026-12-13，Ultra，沙盒，主会话复跑）：`RuntimeViewerCommandLine` 整包 → 退出码 0，`139 tests in 19 suites passed`；独立 host（`RUNTIME_VIEWER_CLI_HOST_DIRECTORY` 指向临时目录，`host status` 报 `protocol 5`）下 `disassemble --compact` 与 `swift-section … --compact` `cmp` 相同（11,026 字节），不加 `--compact` 时也相同（15,952 字节）。实现前 `disassembleCompactParses` 等三条红
8. **RuntimeViewer MCP：`compact` 参数** —— 改动地图第 23–24 行
   - 依赖：步骤 6
   - 行为：`MCPCrossReferenceToolTests.disassembleToolReturnsCompactTextWhenAsked`；不给 `compact` 时与现在逐字相同
   - 验收：`RuntimeViewerMCP` 测试退出码 0
   - 证据（已完成，2026-12-13，Ultra，沙盒，主会话复跑）：`RuntimeViewerMCP` 整包 → 退出码 0，`102 tests in 15 suites passed`；`disassembleToolReturnsCompactTextWhenAsked`（`compact: true` 与库的紧凑文本逐字相同，`false` 为对齐）与新加的 `disassembleToolAdvertisesCompact`（工具参数里 `compact` 为可选、说明提到 `--compact`）通过。实现前 `extra argument 'compact' in call` 编译失败
9. **RuntimeViewer 文档与 skill** —— 改动地图第 25 行
   - 依赖：步骤 7、8
   - 行为：指南、Wiki、runtime-viewer-cli skill 写到 `--compact` 与 `compact`；插件版本号升一个 minor
   - 验收：skill 里提到的 flag 都在 `runtime-viewer-cli disassemble --help` 里；插件校验通过
   - 证据（已完成，2026-12-13，Ultra，主会话复核）：`claude-isolated plugin validate AgentPlugins/runtime-viewer` → `✔ Validation passed`（实现者另跑 marketplace `--strict` 也通过；Codex 的 `validate_plugin.py` 本机没有）；两份 `plugin.json` 都是 1.6.0；skill 的 flag 对照沙盒 CLI 的 `--help` 只剩 `--product`（`swift build` 的参数）与 `--idle-timeout`（`host run` 的参数），都是旧内容
C2. **检查点：两边入口一致** —— 依赖：步骤 7、8、9
   - 验收：步骤 7 的 `cmp` 再跑一次；经 MCP 调 `Disassemble`（`compact: true`）的 `text` 与命令行输出逐字相同（MCP 测试里比对）
   - 证据（已通过，2026-12-13，Ultra）：独立 host 下 `-[NSOperation start]`（337 行）与 `-[NSOperationQueue addOperation:]` 两个函数，`runtime-viewer-cli disassemble --compact` 与 `swift-section disassemble --compact` 都 `cmp` 相同；MCP 一侧由第 8 步的 `disassembleToolReturnsCompactTextWhenAsked` 与库的紧凑文本逐字比对，两边都等于同一个 `annotatedText(style: .compact)`
10. **按顺序合并与钉版本**（收尾时做，见决策日志）—— 改动地图末行
    - 依赖：C2
    - 行为：本库发版（或按 RuntimeViewer 现行的依赖方式给出可解析的版本）→ RuntimeViewer 抬依赖下限、更新锁文件与 `Tuist.swift`（若有新 product，本次预计没有）→ 合进 RuntimeViewer 的 `next`
    - 验收：RuntimeViewer 在全新 scratch、不设 `USING_LOCAL_DEPENDENCIES` 时编译通过；`./TuistScript.sh check` 通过
    - 证据（2026-12-13）：本库最终代码上全量 `swift test --skip IntegrationTests` 退出码 0（21 个测试包 2,932 条）后推送 `next`。RuntimeViewer 保留交付时的 `--no-ff` 合并（之上已有别的会话的提交，用户改定不再 squash），五份锁文件把本库钉到推送后的 `next`（`ec46181b`；Debug 工作区那份有别人未提交的改动，没动），按锁文件在全新 scratch、不设 `USING_LOCAL_DEPENDENCIES` 编 `RuntimeViewerCore` → `Build complete!`，锁文件不变；随后经用户同意连同 `next` 上别的会话的提交一起推送

## 实测结果

| 验证 | 结果 |
|---|---|
| 本库全量 `swift test --skip IntegrationTests`（C1，第 4 步之后） | 退出码 0，21 个测试包 2,931 条全过。此后本库只改了帮助文字、文档注释并加了 1 条测试，相关套件（`AnnotatedDisassemblyTextTests`、`DisassemblyCommandTests`、`DisassembleRequestTests`）重跑全过 |
| 测量（0118 的 40 个样本，`Scripts/AnnotatedDisassemblyMeasurement/run_all.sh`） | 紧凑文本 220,663 字符（约 55,165 token），是 Hex-Rays 带行地址 212,963 字符的 1.04 倍、Hex-Rays 经 MCP 的完整响应（约 64,785 token）的 0.85 倍；945 条事实在紧凑文本里全部按行首偏移找到并点名；对齐文本 311,400 字符与 945/945 不变 |
| RuntimeViewer（沙盒，对着本库功能分支） | `RuntimeViewerCommandLine` 139 条、`RuntimeViewerMCP` 102 条全过；`RuntimeViewerCore` 整包：四个测试包里三个全过（36、93、251 条），`RuntimeViewerCoreTests` 1,013 条里 `RuntimeBackgroundIndexingManagerTests.cancelBatchStopsPendingItemsAndEmitsCancelledEvent` 失败一次（`batch.isCancelled`，跑了 4.1 秒，当时另一个会话的 RuntimeViewer 测试同时在跑）；它测后台索引的取消、不经本次改动的代码，单独连跑 3 次都过，判为负载下的偶发 |
| 两边入口一致（C2） | 独立 host 下 `runtime-viewer-cli disassemble --compact` 与 `swift-section disassemble --compact` 对 `-[NSOperation start]`、`-[NSOperationQueue addOperation:]` 逐字相同；MCP 的 `text` 由测试与库的紧凑文本逐字比对 |

没做的验证：Codex 的 `validate_plugin.py` 本机没有，两个插件只用 `claude-isolated plugin validate` 校验过；没有在 RuntimeViewer App 里看（改动只在命令行与 MCP 的文本输出，不涉及界面）；没有跑 release 构建的全量测试。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-13 | Created as Draft | 0118 的测量显示注解反汇编篇幅是 Hex-Rays 的 1.46 倍，用户暂不切换默认流程，选定先做紧凑写法把篇幅压到与伪代码相当再重测 |
| 2026-12-13 | 可选工序 | 用了带验收；没用独立方案对比、做小实验（篇幅的关键未知已用 0118 的 40 个样本算过） |
| 2026-12-13 | 每行写函数内偏移 | 用户在「每行偏移」（约 1.04 倍）与「只在跳转目标处标签」（约 0.86 倍）之间选了前者：任一条指令都能按位置引用，起点加偏移就是 `refs` 报的绝对地址 |
| 2026-12-13 | RuntimeViewer 一起接上 | 用户选定与 0118 一样在同一份提案里接上 RuntimeViewer 的命令行与 MCP |
| 2026-12-13 | 偏移带 `0x` | `+1c` 能再省约 8%（0.96 倍），但 `b.eq +468` 容易被读成十进制；取 `+0x468`，与 `name+0x10` 的写法一致 |
| 2026-12-13 | 用户批准，开始实现 | 状态改 Accepted |
| 2026-12-13 | 实现方式 | 可选工序：每步交给 subagent、带验收（照提案跑验收、写证据） |
| 2026-12-13 | 第 10 步改为收尾时做 | RuntimeViewer 按 `next` 分支依赖本库（开发时用兄弟目录），不需要本库发版；「钉版本」就是本库推送 `next` 后更新 RuntimeViewer 的锁文件，推送留给收尾的 `finish-feature`。开发期 RuntimeViewer 照 0118 的做法对着本库的功能分支编 |
| 2026-12-13 | 第 1 步的细节 | 改写只换操作数里值等于目标地址、前面不紧跟字母数字或 `_` 的完整 `0x…` 记号；「在函数内」按 `[起点, 起点 + 大小)` 判，与注释按哪个函数命名互相独立；地址小于起点（只有手搭的模型）时行首写完整地址；桩去重认后面以 `-[` / `+[` 开头、以 ` <selector>]` 结尾的注释。检查点的「进程内与 cache 文件逐字相同」仍只比对齐样式 |
| 2026-12-13 | 第 2 步的细节 | `--compact` 的帮助写明紧凑规则与不能和 `--json` 同用；冲突检查放在「至少选一个函数」之后、解析地址之前；JSON 路径显式传 `.aligned` |
| 2026-12-13 | 第 3 步的细节 | skill 的第二段样例取 27.2 归档 cache 里 Foundation 的 `-[NSOperation start]`；篇幅写「约少 30%」；改动地图之外顺带把 SwiftSectionKit 模块文档 `ReferencesRequest.md` 与 `AGENTS.md` 里的旧签名 `annotatedText(swiftSymbols:context:)` 改成新签名；提案里的「存根」统一成项目术语表的「桩」 |
| 2026-12-13 | 第 4 步的细节 | 偏移的起点取 JSON 里函数的地址并与紧凑文本表头核对；紧凑一栏先看分析给出的 key 对不对、再看那一行注释有没有显示它，找不到那一行算缺失；紧凑耗时另存 `compact-timings.json` |
| 2026-12-13 | 第 5 步改为沙盒 | 原写「本库合进本地 `next`」；RuntimeViewer 照 0118 的做法在沙盒里对着本库功能分支编就够了，合进用户常驻检出的 `next` 按开工流程留到全部做完交付时，免得把做了一半的功能合进去 |
| 2026-12-13 | 第 6 步的细节 | 引擎命令写显式 `init`（`style` 默认 `.aligned`）与自定义 `init(from:)`，照 `RuntimeCrossReferencePreparationOptions` 的写法；查询层用穷举 `switch` 把样式映射到库的枚举，库加了新样式时编译器会报出来；第 9 步的文档清单加上 RuntimeViewerCore 的模块地图 `RuntimeViewerCrossReferences.md` |
| 2026-12-13 | 第 7 步的细节 | 命令行的 `DisassembleCommand` 新字段用编译器合成的 `Codable`、不做缺省解码：版本 5 的握手已把旧客户端挡在外面，别的命令也这样写（引擎命令那边仍缺省为对齐）；从 `run()` 抽出 `command` 属性，不起进程就能测标志到命令的映射；`CommandLineToolVersion.current` 仍是 0.2.0，要不要随协议升级留给收尾时看 RuntimeViewer 的发版习惯 |
| 2026-12-13 | 第 8 步的细节 | 只有 `compact == true` 用紧凑写法，`nil` 与 `false` 都是对齐；工具说明加一句「Pass compact true for a text about 30% shorter that keeps every name」；改动地图之外顺带改了 `MCPDisassembleResponse.text` 的文档注释（`MCPBridgeProtocol.swift`），免得与新参数对不上；多加 `disassembleToolAdvertisesCompact` 检查客户端看到的参数说明 |
| 2026-12-13 | 第 9 步的细节 | RuntimeViewer 插件 1.5.0 → 1.6.0；它的 `--compact` 与 `--json` 可以同用（JSON 只有一个 `text` 字段，装紧凑文本），与本库 `--compact --json` 报用法错误不同，指南与 skill 写明了这个差别；只有跑着旧版 RuntimeViewer 的来源（更新前注入的进程、旧版 Bonjour 对端）会悄悄回对齐文本；RuntimeViewer 的提案索引按跨仓库惯例加了一行 |
| 2026-12-13 | 自审第 1 轮 | 独立审查者审两个仓库功能分支的全部改动：没有严重问题；一般级 1 条（RuntimeViewer 两处 DocC 链接仍指向旧签名 `disassembly(of:inImageAt:)`）、建议级 1 条（RuntimeViewer 命令行指南一行仍写 `annotatedText(swiftSymbols:context:)`），都已改，全仓搜过没有同类残留；只改文档注释与指南，没有能变红的测试可写 |
| 2026-12-13 | 自审第 2 轮 | 第 1 轮两条复核为已修好。新发现建议级 1 条已修：MCP `Disassemble` 的说明与 `swift-section disassemble` 的帮助都承诺函数内跳转的地址可以回传，紧凑文本里那是偏移，两处都补上「加上表头的起点」；回归测试 `MCPCrossReferenceToolTests.disassembleToolAdvertisesCompact` 新断言与 `DisassemblyCommandTests.helpSaysACompactOffsetIsAddedToTheHeadingsStart` 修前红、修后绿。一般级 1 条留到收尾：RuntimeViewer 的 `AGENTS.md` 要求改命令行的那个提交同时改 skill 并升插件版本，功能分支按步骤拆成了第 7 步与第 9 步两个提交；改正要重写已推送的功能分支，强推不在开工授权里，收尾合进 RuntimeViewer `next` 时由用户定用 squash 合并还是先整理提交 |
| 2026-12-13 | 自审第 3 轮（最后一轮） | 第 2 轮两条复核为已修好与推迟成立。新发现只有建议级 1 条，已改：几处文档注释、帮助、MCP 说明与指南说紧凑文本保留对齐文本的每个名字，与去掉重复的 selector 桩名自相矛盾，改为「其余名字都在」或「除了重复的 selector 桩名」；只改措辞，相关测试重跑全过；最后一轮的修复没有再复审 |
| 2026-12-13 | 实现完成，待用户看过后收尾 | 第 1–9 步与 C1、C2 都有证据，三轮自审处理完（最后一轮的措辞修正没有再复审）。文档判断：使用指南（两个 agent skill、RuntimeViewer 的指南与 Wiki）与实现说明（`FunctionDisassembly.md`、RuntimeViewer 的模块地图）都已同批写好；新术语「compact annotated text（紧凑注解文本）」已登记术语表；演进账本的一节按 A105 留到落地取号时写；配套文档字段落地时登记。第 10 步与 RuntimeViewer 提交怎么合（squash 还是先整理）留给收尾 |
| 2026-12-13 | RuntimeViewer 收尾时 squash 合并 | 用户选定：收尾把 RuntimeViewer 的功能分支合进它的 `next` 时 squash 成一个提交，满足它 `AGENTS.md` 要求命令行改动与 skill、插件版本同一提交的规则；先撤掉交付时在本地做的 `--no-ff` 合并再 squash，功能分支删前记下 SHA。本库照常 `--no-ff` |
| 2026-12-13 | Implemented，取号 0121 | 用户看过后批准收尾。本库：功能分支两次合进 `next`（交付时一次，收尾前补合最后一个记决策的提交），在最终代码上重跑全量后推送；编号 0121、演进账本第 173 节。RuntimeViewer：交付时的本地 `--no-ff` 合并之上已有别的会话未推送的提交，撤不掉，原定的 squash 合并与推送等用户另定，锁文件随它一起更新 |
| 2026-12-13 | 收尾的两项判断 | 配套文档：实现说明与使用指南都已随实现写好，登记在头部；新术语「compact annotated text（紧凑注解文本）」已登记术语表，收尾没有新增。演进账本记为第 173 节 |
| 2026-12-13 | RuntimeViewer 落地 | 交付时的本地 `--no-ff` 合并之上已有别的会话未推送的提交，撤不掉；用户改定保留这次合并、不再 squash，并同意由本会话连同那些提交一起推送。锁文件更新后推送 RuntimeViewer `next` |
