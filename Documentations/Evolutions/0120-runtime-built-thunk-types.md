# 0120 - 读出第三方 app 里在运行时拼类型的 accessor thunk

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-09
- **最后更新**: 2026-12-12
- **所属愿景**: 无
- **关联提案**: [0119](0119-outlined-accessor-thunks.md)（outlined helper、opaque 类型分支、SIMD 搬运）、[0029](0029-thunk-type-construction-evaluation.md)（符号求值器）、[0030](0030-standalone-file-thunk-resolution.md)（独立文件经 bind 名找依赖镜像）、[0031](0031-merged-accessor-inline-evaluation.md)（跟进没名字的被调函数）、[0032](0032-cache-stub-islands-and-unmodelled-instructions.md)（不认识的指令与条件跳转）、[0033](0033-by-name-opaque-reference-expansion.md)（按名 opaque 引用的展开）。**依赖**：MachOKitExtensions 的两个 bug 修复，各在另一条分支单独做、不写提案——3.7.1 补读 `LC_DYLD_INFO` 的 lazy bind 流（前置条件 P0），3.7.2 补读没有链式 fixup 的文件里的 rebase opcode（前置条件 P1，实现中加的）
- **实现分支 / PR**: 本库 `feature/runtime-built-thunk-types`（从 `next` 切），2026-12-10 进入 `origin/next`；只动本库，依赖已发布的 MachOKitExtensions 3.7.2（本分支把下限从 3.7.1 抬到 3.7.2）
- **配套文档**: 实现说明 [AccessorThunkResolutionExplained](../Internal/AccessorThunkResolutionExplained.md)「在运行时拼类型的 thunk」一节；进度看板 [OpaqueTypeResolutionProgress](../Internal/OpaqueTypeResolutionProgress.md)；验收工具 [Scripts/AccessorThunkSurvey](../../Scripts/AccessorThunkSurvey/README.md)
- **网页版**: 同目录同名的 `.html`

## 摘要

0119（outlined accessor thunk 提案）落地后普查链接 SwiftUI 的二进制：系统 app 里已经没有 `accessor function at N`，第三方 app 与 dyld cache 里还有不少。第 1 步用修好 lazy bind 的 CLI 重定的基线是第三方 app 与扩展 1051 处（44 个二进制、793 个不同 thunk）、cache 框架 231 处（44 个镜像、49 个不同 thunk）。这些 thunk 大多不是「问一次系统版本、二选一」，而是在运行时把类型一块块拼出来：函数类型（`swift_getFunctionTypeMetadata*`）、元组（`swift_getTupleTypeMetadata*`）、关联类型（`swift_getAssociatedTypeWitness`）、ObjC 类（`swift_getObjCClassMetadata`）、按名 bind 来的 metadata 数据符号（`$sytN` 加 8），以及被剥了符号的 `__swift_instantiateConcreteTypeFromMangledName*` 本地副本；cache 里另有 opaque 描述符或常量 metadata 落在别的镜像、回退支用 `fmov` 搬运三种。

本提案在 `SwiftThunkAnalysis` 里逐类建模这些运行时入口与 helper 形状，每一类都守「认不出就留占位，绝不给真实但错误的类型」：任何一个 flag 位、标签串、描述符认不出，整个结果答 `nil`。实现中又补了几处读取器规则：同一个 helper 带不同参数重入；版本检查的四个立即数分在 thunk 与 helper 两边，或要到调用时才在寄存器里凑齐；整个 thunk 只是一条 `b`；有版本检查却只读出一支时整个 thunk 留占位；没认出版本检查、两遍求值读出不同类型时答空；往回跳的 `b` 结束函数。

结果（Ultra，macOS 27.2，MachOKitExtensions 3.7.2，自审第 2 轮修复之后）：第三方 1051 → 2，剩 Telegram（accessor 在 app 内嵌的框架里，默认搜索路径推不出）与 TestFlight（一个 thunk 里两次调用剥了名的检查函数、三支嵌套，按首要原则不认）；cache 231 → 1，剩 AgenticFeedbackUI（版本检查函数被剥了名）；系统 app 0 → 2，都在 Photos，同样是检查函数无名——原来那 0 处是把满足支印成不带条件的类型，是错的读法，现在按首要原则留占位。Apple 框架的渲染 A/B 84 对逐字节相同。只改本库；公开 API 全是纯新增。

## 动机

用户在 Paste、RuntimeViewer、Arc 这类第三方 app 的 interface 里看到成片的 `accessor function at N`。复现（Ultra，macOS 27.2，`next` 的 release 构建）：

```bash
swift-section interface /Applications/Paste.app/Contents/MacOS/Paste \
  | grep -c 'accessor function at'        # 123
swift-section interface --uses-system-dyld-shared-cache \
  -p /System/Library/PrivateFrameworks/GameControllerSettingsUI.framework/Versions/A/GameControllerSettingsUI \
  | grep -c 'accessor function at'
```

普查对 247 个链接 SwiftUI 的独立 app 与扩展、dyld cache 里 270 个链接 SwiftUI 的框架跑 `interface`：

| 范围 | 占位 | 二进制 | 不同 thunk |
|---|---|---|---|
| 系统 app | 0 | — | — |
| 第三方 app 与扩展 | 1079 | 46 | 803 |
| cache 框架 | 48 | 17 | 17 |

占位最多的几个：Paste 123、Context 119、RuntimeViewer 110、LinearMouse 76、Rex 69、Arc 64、Luma 57、LyricsX 57、Reveal 54、HapiGo 46、UTM 42、CleanShot X 36。RuntimeViewer 是本库的主要下游，它的离线模式读的就是这类 `MachOFile`。

一个只读调查用反汇编加读取器规则做了静态近似归类（部分用 lldb 挂在 CLI 上核对）。「首阻」是读取器执行路径上最先卡住的那一处；括号里是只要涉及这一类就算的总数：

| 类别 | 不同 thunk | 占位 | 代表样本（二进制:偏移） | 卡住处 |
|---|---|---|---|---|
| LAZY：lazy bind 没读到（不在本提案） | — | 87 | LinearMouse、UTM、Ducky、Telegram、Eudic、LightPeek_en、SwiftUI Companion | MachOKitExtensions 漏读 `LC_DYLD_INFO` 的 lazy bind 流 |
| MANGLED：剥了符号的 `__swift_instantiateConcreteTypeFromMangledName*` 本地副本（4 种写法） | 353（366） | 397（421） | Paste:9365244、RuntimeViewer:14604200 | 跟进副本后撞上 `swift_getTypeByMangledNameInContextInMetadataState` / `…2` / `swift_getTypeByMangledNameInContext2`；副本里还有 `ccmp` + `b.eq`、`tbnz #63` 这类没建模的条件跳转 |
| FUNC：函数类型 metadata | 247（532） | 303（676） | Paste:11025612、Paste:2421684（Extended 回部署：外面包一层 weak 槽 `cbz`）、Arc:11670572（global actor 走 `dlsym` + `dispatch_once` 兼容垫片） | `swift_getFunctionTypeMetadata0/1/2/3`、`swift_getFunctionTypeMetadata`、`swift_getExtendedFunctionTypeMetadata` |
| ASSOC：关联类型（总和 FUNC 一起出现） | 107（110） | 167（170） | Reveal:2673868、Karabiner-Elements:0xaad94 | `swift_getAssociatedTypeWitness`（另有 `swift_getAssociatedConformanceWitness`） |
| BINDMETA：按名 bind 的 metadata 数据符号 | 12（357） | 14（455） | Paste:8067104（`Mutex<()>`） | `ldr x9, [GOT $sytN]; add x1, x9, #8`；常见 `$sSbN`、`$sSSN`、`$sSiN`、`$ss6UInt64VN` |
| TUPLE | 1（59） | 1（118） | LinearMouse:2422908 | `swift_getTupleTypeMetadata2/3`（以及通用的 `swift_getTupleTypeMetadata`） |
| OBJC | 19（27） | 19（29） | CleanShot X:5328432 | `objc_opt_self` → `swift_getObjCClassMetadata` |
| REENTRY | 5 | 5 | Pasteboard Viewer:1420724、Luma:0x9ae3a8 | lazy-cache helper 里 `blr x2`，内层函数又 `b` 回同一个 helper，被 `followedFunctions.contains` 当成递归拒绝 |
| VERSION：版本检查拆成 3+1 | 1（2） | 1（5） | Rex:31028 | 三个 `mov w0–w2` 后 `bl H`，H 是 `mov w3, #0; b check`；另有整个 thunk 只是一条 `b` 到另一个 thunk 的形状（LinearMouse 0x1001fa340） |
| 没走完 | 8 | 15 | Paste:0x65a118（flags `0x64000002`：2 参、async、`@Sendable`，属 FUNC）等 | 共享构造器 + 一串 `b` 跳表 |
| C1（cache）：`popover` 对 `popoverCore`（SE-0360），opaque 描述符 rebase 到 SwiftUI 镜像 | 15 | 44 | GameControllerSettingsUI:4520419152、VisualIntelligenceUI:5167875204 | `opaqueTypeDescriptorOrigin(.address)` 遇到本镜像以外的地址就放弃；之后单次查找回退把 `swift_getOpaqueTypeMetadata2` 当成 accessor，命名失败 |
| C2（cache）：`_RealityKit_SwiftUI` | 1 | 3 | 3720132280 | 描述符在别的镜像 + `fmov x0, d0` 没建模 |
| C3（cache）：AppleMediaServicesUIKitInternal | 1 | 1 | 3788272724 | 剥了符号的 mangled-name 副本里 `ccmp; b.eq`；满足的那支读另一镜像的常量 metadata |

按 LAZY → REENTRY → MANGLED → BINDMETA → FUNC → ASSOC → TUPLE → OBJC → VERSION 的顺序依次修完，第三方累计可读出 87、92、322、343、760、928、1028、1057、1062 处（共 1079），剩下的 17 处是 8 个没走完的 thunk（15 处）和 SwiftUI Companion 两处解码不了的。（这是上一轮的数字；新基线下按 REENTRY 起的累计剩余是 1045、817、796、379、211、47、18、17，第三方剩下的仍是这 17 处，见落地步骤各步的验收。）

另外，0119 在「已知降级」里写着「目前样本里没有」的两种情况现在都有了样本：opaque 描述符的地址落在 cache 的另一个镜像（C1 的 15 个 thunk、44 处），以及版本检查的四个参数没有全部挪进 helper（Rex 的 3+1）。

## 前期调研

### 普查本身

- **做法**：Ultra（macOS 27.2）上用 `next` 的 release CLI，对 247 个链接 SwiftUI 的独立 app 与扩展跑 `interface`，对宿主 dyld cache 里 270 个链接 SwiftUI 的框架跑 `interface --uses-system-dyld-shared-cache -p <镜像路径>`，数 `accessor function at`。归类由一个只读调查完成：对每个占位反汇编 thunk 和它跟进的函数（产物在 Ultra 的 `/tmp/claude-investigate/dis-*.txt`、`records-*.json`、`final-rows.json`），按读取器的规则推出每一步走到哪里，部分用 lldb 在 `AccessorThunkReader.read` 上下断点核对（`/tmp/claude-investigate/lldb/`）。
- **是静态近似**：分类脚本按调用名与指令形状判断，不是逐个跑改过的读取器；下面各步验收里的数字都是「≤ 估计值」，实测偏离的逐个记进决策日志。
- **按二进制的累计剩余占位**（lazy bind 修好后，再依次修 REENTRY … VERSION；`final-rows.json` 算出）：

| 二进制 | 现在 | LAZY 后 | REENTRY | MANGLED | BINDMETA | FUNC | ASSOC | TUPLE | OBJC | VERSION |
|---|---|---|---|---|---|---|---|---|---|---|
| Paste | 123 | 123 | 123 | 122 | 121 | 50 | 25 | 3 | 2 | 2 |
| Context | 119 | 119 | 117 | 116 | 116 | 27 | 4 | 2 | 2 | 2 |
| RuntimeViewer | 110 | 110 | 110 | 18 | 10 | 4 | 2 | 0 | 0 | 0 |
| LinearMouse | 76 | 30 | 30 | 30 | 30 | 30 | 30 | 4 | 4 | 0 |
| Rex | 69 | 69 | 69 | 7 | 3 | 3 | 3 | 2 | 2 | 1 |
| Arc | 64 | 64 | 64 | 64 | 64 | 42 | 17 | 2 | 2 | 2 |
| LyricsX | 57 | 57 | 57 | 54 | 53 | 42 | 17 | 2 | 2 | 2 |
| Luma | 57 | 57 | 56 | 56 | 56 | 2 | 1 | 0 | 0 | 0 |
| Reveal | 54 | 54 | 54 | 48 | 48 | 43 | 18 | 3 | 2 | 2 |
| HapiGo | 46 | 46 | 46 | 46 | 46 | 14 | 14 | 14 | 0 | 0 |
| CleanShot X | 36 | 36 | 35 | 35 | 35 | 12 | 12 | 12 | 0 | 0 |
| Peekaboo | 23 | 23 | 23 | 23 | 23 | 2 | 1 | 0 | 0 | 0 |
| Karabiner-Elements | 23 | 23 | 23 | 23 | 23 | 22 | 2 | 2 | 2 | 2 |
| Pasteboard Viewer | 4 | 4 | 3 | 3 | 2 | 0 | 0 | 0 | 0 | 0 |
| **全部第三方** | **1079** | **992** | **987** | **757** | **736** | **319** | **151** | **51** | **22** | **17** |

### 现状代码怎么走的

- **运行时入口只认九个名字。** `MachOThunkEnvironment.runtimeEntryPointsByName`（`Sources/Analysis/SwiftThunkAnalysis/Resolution/MachOThunkEnvironment.swift:135`）只有 `swift_getWitnessTable`、`swift_checkMetadataState`、四种 `__swift_instantiateConcreteTypeFromMangledName*`、`__isPlatformVersionAtLeast`、两个 `swift_getOpaqueTypeMetadata*`。函数类型、元组、关联类型、ObjC 类的入口都落到 `.unknown`，`apply(callee:)`（`ThunkTypeEvaluator.swift:694`）给 `x0` 写未知，依赖它的那一支留占位。
- **本地 helper 副本只在没剥符号时认得出。** `resolveCallee(at:)`（`MachOThunkEnvironment.swift:397`）在本镜像里先查 accessor 索引，再查 `ownRuntimeSymbolNamesByAddress`——它读符号表里的本地符号，`strip -x` 之后就没了。认不出的副本被当作没名字的函数跟进（0031 的规则），而副本自己调 `swift_getTypeByMangledNameInContext*`、算相对指针（`ldr x8, [x1]; asr x2, x8, #32; add x1, x1, w8, sxtw`），求值器两样都不会。
- **bind 槽只认函数和 opaque 描述符。** `ThunkTypeEvaluator.loaded(fromSlotAt:)`（`ThunkTypeEvaluator.swift:523`）：能力标志、rebase 指针、可分类的 bind 函数、opaque 类型描述符之外的 bind 一律读成未知；`addImmediate`（`:329`）对非地址、非立即数、非栈地址的值直接忘掉。`ldr x9, [GOT $sytN]; add x1, x9, #8` 因此读不出 `()`。
- **跟进拒绝重入。** `follow(functionAt:calledFrom:policy:)`（`ThunkTypeEvaluator.swift:641`）要求 `!followedFunctions.contains(target)`，深度上限 `maximumFollowDepth = 3`（`:182`）。Pasteboard Viewer 的 lazy-cache helper `0x1000229d4` 收 `x1` 缓存、`x2` 构造函数、`x3` 外层 accessor，`blr x2` 进到 `0x10015ad98`，它设好另一组 `x1`–`x3` 后又 `b 0x1000229d4`——同一个 helper、不同参数，被当成递归拒绝。这条链 thunk → `0x1000229d4` → `0x10015ad98` → `0x1000229d4` → `0x1001456b0` 要四层。
- **版本检查要四个立即数连在一起。** `AccessorThunkAnalyzer.availabilityCallSite(in:environment:)`（`AccessorThunkAnalyzer.swift:254`）要 `bl` 前紧挨四条写 `w0`–`w3` 的立即数；`outlinedCheck(in:)`（`:316`）要四条全在 helper 里。Rex 的 thunk 在 `bl H` 前写了 `w0`–`w2`，H 只有 `mov w3, #0; b check`，两条规则都不认；认不出时求值器跟进进检查函数体本身（调查日志里跟进检查函数体的 168 次都来自这个 thunk）。另外分析器只看 thunk 自己的指令，整个 thunk 只是一条 `b` 到另一个 thunk 时（LinearMouse `0x1001fa340`），版本检查在被跳到的那个函数里，分析器看不到。
- **opaque 描述符不跟到别的镜像。** `resolveOpaqueTypeDescriptorOrigin(of:)`（`MachOThunkEnvironment.swift:343`）对 `.address` 要求地址在本镜像（`:348`），cache 里 GOT 槽 rebase 到 SwiftUI 的描述符地址时答 `nil`。之后分析器的单次查找回退（`AccessorThunkAnalyzer.swift:184`–`189`）看到这一支只有一次调用，就把调用目标——`swift_getOpaqueTypeMetadata2` 的 stub——当成 accessor 交给节点构造器，命名失败，仍是占位。这是 C1；回退本身不会产出错类型，但它把一个环境明明认得的运行时入口当成了 accessor。
- **常量 metadata 只在本镜像命名。** `MetadataNaming.typeNode(forMetadataAt:addressSpace:in:)`（`ThunkTypeNodeBuilder.swift:517`）用本镜像的符号与记录；C3 满足那支的 metadata 在另一个 cache 镜像。
- **解码器不认 `movk` 和 `fmov`。** `CapstoneThunkDecoder.modelledOperation(from:)`（`CapstoneThunkDecoder.swift:183`）只把 `mov` / `movz` 读成立即数；`mov w0, #0x2; movk w0, #0x6500, lsl #16`（函数类型的 flags）里 `movk` 是 `unmodelled`，`w0` 被忘掉。`fmov` 按 `:392` 的注释故意不当作通用寄存器搬运（C2 的 `fmov x0, d0`）。
- **穷尽 switch 的位置**：`ThunkRegisterTracker`（`ThunkRegisterTracker.swift:95`）与 `AccessorThunkAnalyzer.writesStackPointer`（`AccessorThunkAnalyzer.swift:349`）对 `ThunkOperation` 穷尽；求值器的 `step`、`apply(callee:)`、`isZero` / `isEqual` 对各自的枚举穷尽；`ThunkTypeNodeBuilder.typeNode(for:)`（`ThunkTypeNodeBuilder.swift:46`）对 `ThunkTypeExpression` 穷尽。本库以外没有人 switch 这些枚举：在 RuntimeViewer、MachOKitUI、swift-decompiler、REAgent、HopperDecompiler、MachOViewer 里搜 `ThunkCallee`、`ThunkTypeExpression`、`ThunkOperation`、`ThunkEvaluationEnvironment`、`ThunkTypeEvaluator`、`ThunkRegister`、`import SwiftThunkAnalysis`，没有命中。

### 运行时与编译器的接口

- **入口签名**（`/Volumes/SwiftProjects/swift-project/swift/include/swift/Runtime/Metadata.h`）：
  - `swift_getFunctionTypeMetadata0/1/2/3(flags, arg0…, result)`（`:526`–`:548`），参数与结果都在寄存器里；`swift_getFunctionTypeMetadata(flags, parameters*, parameterFlags*, result)`（`:497`）；`swift_getFunctionTypeMetadataGlobalActor(flags, diffKind, parameters*, parameterFlags*, result, globalActor)`（`:511`）；`swift_getExtendedFunctionTypeMetadata(flags, diffKind, parameters*, parameterFlags*, result, globalActor, extFlags, thrownError)`（`:518`）。
  - `swift_getTupleTypeMetadata2(request, elt0, elt1, labels, proposedWitnesses)`、`…3`（`:633`、`:639`）；`swift_getTupleTypeMetadata(request, flags, elements*, labels, proposedWitnesses)`（`:625`）。
  - `swift_getAssociatedTypeWitness(request, wtable, conformingType, reqBase, assocType)`（`:388`）；`swift_getAssociatedConformanceWitness(wtable, conformingType, assocType, reqBase, assocConformance)`（`:412`）。
  - `swift_getObjCClassMetadata(theClass)`（`:562`）。
- **flags 的位**：`TargetFunctionTypeFlags`（`include/swift/ABI/MetadataValues.h:1156`）：参数个数 `0xFFFF`、convention `0xFF0000`、throws `0x01000000`、参数 flags `0x02000000`、escaping `0x04000000`、differentiable `0x08000000`、global actor `0x10000000`、async `0x20000000`、Sendable `0x40000000`、extended `0x80000000`，32 位全被定义。`TargetExtendedFunctionTypeFlags`（`:1291`）：typed throws `0x1`、isolation 三位（isolated any `0x2`、nonisolated(nonsending) `0x4`）、sending result `0x10`、inverted protocols 在高 16 位。`TargetParameterTypeFlags`（`:1401`）：ownership `0x7F`、variadic `0x80`、autoclosure `0x100`、noDerivative `0x200`、isolated `0x400`、sending `0x800`。本库 ABI 层已经有对应的 `FunctionTypeFlags<IntType>`、`FunctionTypeExtendedFlags`、`FunctionParameterTypeFlags`、`FunctionParameterOwnership`、`FunctionMetadataConvention`（`Sources/ABI/MachOSwiftSection/Models/Function/`），都是 `@BitField` 写的，直接复用。元组的 flags 本库没有模型（元素个数 `0xFFFF`、非常量标签 `0x10000`）。
- **IRGen 怎么选入口**（`lib/IRGen/MetadataRequest.cpp`）：没有参数 flags、没有 extended、没有 global actor、不可微的 0–3 参函数用定长入口（`:1690`–`:1712`），参数直接进寄存器；其余用通用入口，参数数组是栈上的 alloca，参数 flags 是名为 `parameter-flags` 的常量全局数组（`emitFunctionTypeMetadataParams`，`:1495`）。global actor 在没有并发运行时的部署目标上走 `swift_getFunctionTypeMetadataGlobalActorBackDeploy`（`:1838`–`:1840`）；只有 nonisolated(nonsending) 一个扩展 flag、且 `swift_getExtendedFunctionTypeMetadata` 是 weak 链接时，生成 `__swift_getExtendedFunctionTypeMetadata_backDeploy` helper：先判 weak 槽是否为空，非空调 Extended，空则调通用入口并丢掉 isolation（`:1591`–`:1640`）。元组走 `GetTupleMetadata2/3`（`:1331`、`:1351`），ObjC 类走 `GetObjCClassMetadata`（`:467`）。
- **前人怎么做的**：运行时自己从 metadata 拼名字的 `_swift_buildDemanglingForMetadata`（`stdlib/public/runtime/Demangle.cpp`），函数类型分支 `:683`–`:882`、元组分支 `:896`–`:940`、ObjC 类 `:556`。本提案拼节点的形状照它：convention 决定 `functionType` / `noEscapeFunctionType` / `objCBlock` / `cFunctionPointer` / `thinFunctionType`；参数按 noDerivative、ownership、isolated、sending 依次包一层；只有一个不带 variadic、类型不是 tuple 的参数时直接写类型，否则包成 `tuple`；子节点顺序是 sending result、global actor / isolated any / nonisolated caller、differentiable、throws / typed throws、`concurrentFunctionType`（Sendable）、`asyncAnnotation`、`argumentTuple`、`returnType`。
- **full metadata 符号**：运行时用 `METADATA_SYM` 定义、对象本身是 full metadata（地址点在 +8）的只有几个：`$sytN`（空元组，`stdlib/public/runtime/KnownMetadata.cpp:300`）、`BuiltinTypes.def` 列出的 `$sB…N`（`KnownMetadata.cpp:286`–`:296`）、`$sypN` 与 `$syXlN`（`Metadata.cpp:5110`–`:5125`）。编译器给名义类型发的 `…N`（`$sSiN`）本身就是地址点。所以 `+8` 只对前一组成立。
- **thunk 与 helper 的真实形状**（Ultra 上 `/tmp/claude-investigate/dis-*.txt`）：
  - Paste 的剥符号副本 `0x1000fafe4`：`ldr x8, [x0]; cbz x8, slow; and x0, x8, #~1; ret`，慢路径 `ldr x8, [x1]; asr x2, x8, #32; add x1, x1, w8, sxtw; mov w0, #0xff; mov x3, #0; mov x4, #0; bl swift_getTypeByMangledNameInContextInMetadataState; orr x8, x0, #1; str x8, [x19]`。外层 lazy-cache helper `0x1008f3598` 两次调它，再 `mov w0, #1; movk w0, #0x4400, lsl #16; bl swift_getFunctionTypeMetadata1`。
  - Paste 的 `Mutex<()>`（`0x1007b1820`）：能力标志为假的那支 `ldr x8, [GOT]; add x0, x8, #8; ret`，GOT 槽 bind 到 `$sytN`。
  - Reveal 的 ASSOC + FUNC（`0x10028cccc`）：`ldp x2, x1, [x0]`；`x3` 与 `x4` 从 GOT 载入；`bl swift_getAssociatedTypeWitness`；然后 `mov w0, #2; movk w0, #0x6500, lsl #16`（2 参、Sendable、async、throws、escaping），两个参数和结果都是刚拿到的关联类型，`b swift_getFunctionTypeMetadata2`。
  - LinearMouse 的 TUPLE（`0x10024f87c`）：版本检查内联，结果存进 `x21`；`swift_getTupleTypeMetadata2(0xff, x19, ModifiedContent<…>, 0, 0)` 后包进 `TupleView`，最后按 `cbz w21` 二选一尾调用 `Group` 的 accessor。
  - CleanShot X 的 OBJC：`ldr x0, [classref]; bl objc_opt_self; bl swift_getObjCClassMetadata`。
  - Arc 的 global actor 垫片：一个函数保存 `x0`–`x5`，`bl` 一个 once 函数（`adrp x0, token; …; b dispatch_once`），恢复参数后 `b` 到 `ldr x6, [slot]; br x6`；once 的初始化函数 `dlsym(-2, "swift_getFunctionTypeMetadataGlobalActor")`，失败再试 `"swift_getFunctionTypeMetadataGlobalActorStandalone"`，结果存进同一个槽。
  - GameControllerSettingsUI 的 C1（`0x28d701f50`）：`ldp q1, q0, [x0]; stp q1, q0, [sp]`，内联版本检查（macOS 15.1），两支各从 GOT 取一个 opaque 描述符（`popoverCore` / `popover`）、`pacda`，再 `swift_getOpaqueTypeMetadata2(0, sp+0x20, x16, 0)`；0119 已经建模了这里的 SIMD 搬运与入口，只差描述符在 SwiftUI 镜像。
- **已有的对照手段**：`InProcessAccessorFunctionResolution`（`Sources/Output/SwiftDeclarationRendering/InProcessAccessorFunctionResolution.swift:28`）在进程内执行 thunk 拿运行时的答案；`ConstructedThunkOracleTests` 用它对照 SwiftUI 的离线读法。现编 fixture 可以 `dlopen` 后走同一条路。

### 验证过什么

- **小实验：低部署目标、`-O` 编出的现编 dylib 能不能复现这些类别** —— 做法：在 Ultra 上用 Xcode 27.2（Swift 6.4）把两个小文件按 `-O -target arm64-apple-macos15.0` 编成 dylib，再用 `strip -x` 剥一份。`Probe.swift`：一个类里放 `Mutex<[String: @Sendable () -> Void]>`、`Mutex<(@Sendable () async -> Void)?>`、`Mutex<(@MainActor () -> Void)?>`、`Mutex<(Int, String)>`、`Mutex<()>`、`Mutex<Bool>` 六个具体类型字段，加一个泛型类 `SequenceHolder<Sequence: AsyncSequence>` 的 `Mutex<((Sequence.Element) -> Void)?>`。`Generic.swift`：`GenericHolder<Element>` 的 `Mutex<(Element, Int)?>`、`Mutex<(Element, Int, String)?>`、`Mutex<(Element, ())?>`、`Mutex<((Element, NSObject) -> Void)?>`、`Mutex<(@Sendable (Element) async throws -> Bool)?>`。结论：当前 CLI 的 `dump`，未剥符号版 7 个字段里 6 个读出（走带本地符号的 `__swift_instantiateConcreteTypeFromMangledNameV2`），泛型的 `handler` 读不出（调 `swift_getAssociatedTypeWitness` 与 `swift_getFunctionTypeMetadata1`）；剥符号版 7 个全读不出（复现 MANGLED）；`Generic.swift` 的 5 个全读不出，反汇编里有 `swift_getTupleTypeMetadata2` ×8、`…3` ×5、`swift_getFunctionTypeMetadata1/2`、GOT 里的 `$sytN` / `$sSiN` / `$sSSN` / `$sSbN`、`swift_runtimeSupportsNoncopyableTypes`。所以 MANGLED、FUNC、ASSOC、TUPLE、BINDMETA 能用现编 fixture 在每台 macOS 27 机器上复现；OBJC（`objectClosure` 字段经本镜像的 `$sSo8NSObjectCMa` 也能部分复现）、REENTRY、VERSION 3+1、C1/C2/C3、global actor 垫片、Extended 回部署只有真实样本（Ultra 上的第三方 app 与宿主 cache），测试按文件存在与 `LC_UUID` 门控，照 `ControlCenterOutlinedThunkTests` 的写法。证据：`swift-section dump libLowTargetProbe.dylib` → `let unit: Synchronization.Mutex<()>` 等 6 行、`let handler: accessor function at 5044`；`dump libLowTargetProbe-stripped.dylib` → 7 行 `accessor function at`；`dump libGenericProbe.dylib` → 5 行 `accessor function at`。实验在 Ultra 的 `/tmp/spikes/LowTargetThunks/`，与项目代码无关，没建分支。
- **`___chkstk_darwin` 不在 thunk 里。** 小实验的反汇编里出现的 `___chkstk_darwin`（按 value witness 的大小开变长栈帧）在 `0xb7c`–`0xf88` 一带的构造函数与析构函数里，thunk 从 `0x1574` 开始；不需要为它建模。
- **`$sytN + 8` 是能力标志为假的那支**：小实验 `0x15d8` 与 Paste `0x1007b1844` 都是 `cbz` 能力标志之后的回退支，求值器把标志读成「有」，不会走进去；BINDMETA 真正要读的是 `ldr x1, [GOT $sSiN]` 这类直接当实参的（小实验 `0x1574`）以及 `Mutex<()>` 的 `add x1, x9, #8`（Paste `0x1007b1854`）。
- **推测**（实现时核对）：
  - 普查的 247 / 270 个二进制的枚举规则（链接 SwiftUI 的主程序与扩展、链接 SwiftUI 的 cache 框架）由第 1 步的脚本重新实现，数量要与这次对上。
  - global actor 垫片的形状只看过 Arc 一个样本，其他 app 用的兼容库版本可能不同。
  - 关联类型描述符符号 demangle 出来的节点形状（`associatedTypeDescriptor` 下面是不是 `dependentAssociatedTypeRef(identifier, protocol)`），以 demangle 真实符号的结果为准。
  - 没走完的 8 个 thunk 修完 FUNC 之后还剩几个，要实现时逐个核对。

## 提议方案

### 首要原则：认不出就留占位

读出一个真实、全限定、但错误的类型，比留着占位糟糕得多——读者没有办法从输出里发现它错了。下面每一类都按同一条规则落地：表达式里任何一块认不出，整个结果答 `nil`，读取器照旧留 `accessor function at N`。实现中发现这条规则在读取器的几处老路径上没守住（有版本检查只读出一支、没认出版本检查却在两种类型里挑一个），也一并改了。具体到各处：

| 类别 | 什么情况答 `nil` |
|---|---|
| MANGLED（剥了符号的 mangled-name 副本） | 跳过至多 6 条建栈帧指令之后，第一次读内存不是从入口时的 `x0` 或它的拷贝读缓存字；读之前改写、签名或认证了 `x0` 或它的拷贝；整个函数的调用不止一次（经寄存器的调用也计入）、或唯一那次的目标不是 `swift_getTypeByMangledNameInContext*`；那次调用前 generic environment 与 generic arguments 两个寄存器不是立即数 0。认出之后节点构造器读不出 mangled name 也答 `nil` |
| BINDMETA（bind 来的数据符号） | bind 名 demangle 出来不是五种数据符号之一（`…Mf`、`…Ma`、`…Mn` 与 C 全局符号都不认）；addend 与种类不符（名义类型的 `…N` 只认 +0，runtime 自己的 full metadata 只认 +8） |
| FUNC（函数类型） | 任何一个 flag 字有未定义的位；differentiable、`@noDerivative`、扩展 flags 里的 inverted protocols；flags 与实际传的东西对不上（参数个数、参数 flags、global actor、扩展 flags、错误类型只有一边有）；global actor 与别的 isolation 同时出现；typed throws 没设 throws；参数 flags 数组读不出或不全在本镜像；任何一个参数或结果读不出 |
| global actor 垫片 | 有一条路径不以经同一个常量槽的 `br` 结束、或到那里时 `x0`–`x5` 变了；有不是那次 once 调用的调用；once 的 block 向 `dlsym` 要别的名字，经基址既不是 `sp` 也不是已知地址的存储写任何东西，把 `dlsym` 的结果写到槽以外（栈也算），或用成对 / SIMD 存储覆盖到槽 |
| ASSOC（关联类型） | 遵循者不是泛型参数或另一个关联类型（具体类型时编译器不会调这个入口）；要求基址与关联类型描述符 demangle 出的协议节点不同；描述符既没有 bind 名、本镜像符号或别的 cache 镜像的导出名，也认不出是本镜像哪个协议描述符的要求；剥了符号的那个协议的名表与关联类型要求数量对不上、名字含 ASCII 标点、或同一偏移被两项占用 |
| TUPLE（元组） | flags 除元素个数与「非常量标签」以外有别的位，或置了「非常量标签」；少于 2 个元素；标签串读不出、标签数与元素数不符、标签不是普通标识符 |
| OBJC（ObjC 类） | 类引用既不是 addend 为 0 的 `_OBJC_CLASS_$_` bind，也不是本镜像 `__objc_classlist` 里某个 class object 的地址，也不是 cache 里别的镜像导出为 `_OBJC_CLASS_$_…` 的地址 |
| REENTRY（重入） | 同一函数、进入时 `x0`–`x7` 完全相同仍算递归；跟进深度超过 4 |
| 有版本检查的 thunk | 每一支都要读出，否则整个 thunk 留占位（第 7b 步）；一个 thunk 里求值时遇到第二次版本检查调用，整个答空（第 11a 步）——检查函数被剥了名、按形状认出时，两遍调用里对它的调用落在不同指令上、或同一遍调了两次，也答空；调了环境认出名字的检查函数却没认成检查（参数读不出、经寄存器调用），形状认出检查时只许出现在同一处，形状没认出时出现一次就答空（自审第 2 轮） |
| 版本检查的认法 | 拆开的立即数不按 `w0`→`w3` 顺序连续；第一个参数不是 MachOKit `Platform` 认得的平台（`unknown`、`any` 不算）；被调函数被环境认作别的运行时入口（第 11 步） |
| 按调用时的寄存器值认版本检查 | 检查函数没有名字、经寄存器调用、或 `w0`–`w3` 不全是能放进 32 位的已知立即数时不认，保持占位（第 11a 步） |
| 没认出版本检查 | 两遍求值（条件取真、条件取假）读出不同类型时答空；被跟进的函数里两条路读出不同类型时，这次调用的结果按未知（自审第 1 轮） |
| 转跳 thunk | 连跳超过两次，整个 thunk 答空 |
| 单次查找回退 | 唯一那次调用的目标被环境认作任何运行时入口时不当 accessor：只收 `.metadataAccessor`、`.concreteTypeAccessor`、`.unknown`，穷尽 `switch`，新 callee 必须显式归类 |
| cache 里别的镜像 | opaque 描述符所在镜像在该地址没有导出名；常量 metadata 是泛型类型特化出来的 record；持有地址的镜像与本镜像不是出自同一份 cache |
| `fmov` | 只认 64 位通用寄存器（含源为 `xzr`）与 `d` 之间的搬运；`w` / `s` / `h`、带向量下标（`v0.d[1]`）、`d` 到 `d`、立即数形式都不认，写到的寄存器作废 |

### 改动分块（按实际做出来的）

1. **复现回路（第 1 步）。** `RuntimeBuiltThunkFixtureTests` 现编探针 `RuntimeBuiltProbe`：源码写在测试文件里（具体类型字段、泛型字段、ObjC 类字段，第 8a 步又加了复刻 swift-sharing 形状的 `Keys.swift`），由 `FixtureCompiler` 按 `-O`、macOS 15 目标编成 dylib，`CompiledFixtureCopies.strippedCopy(of:)` 再出一份 `strip -x` 的副本；每个字段两版各一条断言，尚未支持的包 `withKnownIssue`，各步修好一类就去掉。对照：`concreteFieldsMatchTheRuntime` 拿 `dlopen` 后 runtime 给的答案对照非泛型字段，`expectedTypeIsTheTypeTheCompilerMangled` 用编译器自己的 `…vpfi` 符号核对每个期望字面量。普查做成 `Scripts/AccessorThunkSurvey/survey.py`（`--corpus third-party|system|cache`、`--cli`、`--output-directory`、`--compare`、`--list`），`--compare` 把变了的行归成 `resolved`、`regressed`、`retyped` 等几类，出现 `regressed` / `retyped`、退出码变化、只在一边或缺输出时以退出码 1 结束；`test_survey.py` 是它自己的单元测试。
2. **重入（第 2 步）。** 求值器的跟进栈每层记 `FollowedFunction`（入口地址加进入时的 `x0`–`x7`），入口相同而且 `x0`–`x7` 全等才算递归；`maximumFollowDepth` 3 → 4。
3. **剥了符号的 mangled-name 副本（第 3、7a 步）。** `RuntimeHelperShapes.isMangledNameInstantiationCopy(_:environment:)` 按形状认；预筛 `loadsTheCacheWordFirst(_:)` 只看前 7 条，判据里的「缓存参数」是一个别名集合，从 `x0` 起，`mov xN, <别名>` 加入。`MachOThunkEnvironment.resolveCallee(at:)` 在本镜像 `__TEXT` 里没有名字的地址上先解码开头 12 条预筛，过了才整段解码交给 `RuntimeHelperRecognition`，它记着正在识别的函数，绕回自己答 `.unknown`。认出的副本答 `.mangledNameInstantiation`，之后完全走已有的 mangled name 路径。四个 `swift_getTypeByMangledNameInContext*` 入口进 `runtimeEntryPointsByName`，成为 `ThunkCallee.typeByMangledNameInContext(_:)`，求值器不建模、只给识别用。
4. **bind 来的数据符号（第 4 步）。** `MachOThunkEnvironment.dataSymbol(named:)` 按 demangle 结构把符号分成五种（`ThunkBoundDataSymbol.Kind`）；`loaded(fromSlotAt:)` 在 opaque 描述符之后问 `dataSymbol(boundInSlotAt:)`，得到 `ThunkTypeEvaluator.Value.boundDataSymbol(_:addend:)`，`add` 立即数只累加 addend；addend 与种类相符时 `typeExpression(of:)` 答 `.namedByMetadataSymbol(symbolName:)`，节点由 `ThunkTypeNodeBuilder.typeNode(forMetadataSymbolNamed:)` 取。`dataSymbol(at:)` 查本镜像符号，查不到再试第 8a 步的协议描述符，别的 cache 镜像查导出名（第 12 步）。
5. **函数类型（第 5、6、7 步）。** 解码器认 `movk`（`ThunkOperation.moveImmediateKeepingOtherBits`），求值器在 64 位上合并。九个函数类型入口名分四类（`ThunkCallee.FunctionTypeMetadataEntryPoint`：`.parametersInRegisters(count:)`、`.parameterBuffer`、`.globalActor`、`.extended`）；解码集中在内部的 `ThunkFunctionTypeDecoding`，flags 用 ABI 层已有的 `FunctionTypeFlags`、`FunctionTypeExtendedFlags`、`FunctionParameterTypeFlags` 读，结果是 `.function(ThunkTypeExpression.FunctionType)`，节点由 `ThunkTypeNodeBuilder.functionTypeNode(for:typeNode:)` 照 `_swift_buildDemanglingForMetadata` 拼。参数 flags 数组经新的环境查询 `uint32Values(at:count:)` 读。求值器建模了前序写回的成对存储（`stp x29, x30, [sp, #-16]!` 按位移挪栈指针、保留栈内容），开了栈帧的 Extended 回部署 helper 才读得到调用方的参数数组；回部署 helper 本身不需要特判。`libswiftCompatibilityConcurrency` 的 global actor 垫片按形状认（`RuntimeHelperShapes.isGlobalActorFunctionTypeShim(_:environment:)`，预筛 `mayBeGlobalActorFunctionTypeShim(_:)` 看前 12 条），认出后是 `.functionTypeMetadata(.globalActor)`；为此环境加了 `cString(at:)` 与 `importedFunctionName(calledAt:)`。
6. **`fmov`（第 7c 步，从第 13 步提前）。** `ThunkOperation.moveLowSIMDWord(destination:source:)` 一个 case 管两个方向：`fmov xN, dM` 把 SIMD 字 `(M, 0)` 读进 `xN`，`fmov dM, xN` 写字 `(M, 0)`、作废字 `(M, 1)`。`ThunkRegisterTracker` 对 `movk` 与 `fmov` 都忘掉目标寄存器。
7. **版本检查有一支读不出（第 7b 步）。** 内部的 `AccessorThunkReader.resolve(_:namingCandidateWith:)` 在起名之后检查：有版本检查（`availabilityCheck` 不为 `nil`，或候选带条件）但不是每一支都读出时，整个 thunk 答空；答空而限制列表为空时补一条 `selectionNotRecognized`。求值器的结果与单次查找回退都经过这里。
8. **关联类型（第 8、8a 步）。** `.associatedTypeWitness` 读 `x2` 遵循者、`x3` 要求基址、`x4` 关联类型描述符，「同一协议」比内部的 `ProtocolDescriptorSymbols` demangle 出的协议节点；结果 `.associatedType(of:descriptor:)`，节点是 `dependentMemberType`，`dependentAssociatedTypeRef` 只带成员名。`.associatedConformanceWitness` 只产出 witness table。剥了符号的描述符靠新的 `ProtocolRequirementDescriptorIndex`（扫 `__swift5_protos` 建「偏移 → 要求基址或关联类型要求」的表）认出，拼成编译器本来会给的 `…TL` / `…Tl` 符号名、remangle 读回核对后交给求值器，求值器与节点构造器不改。
9. **元组（第 9 步）。** `ThunkCallee.TupleTypeMetadataEntryPoint` 分 `.elementsInRegisters(count:)` 与 `.elementBuffer`；flags 与标签串由内部的 `ThunkTupleTypeDecoding` 校验（flags 是内部 `@BitField` 结构）；结果 `.tuple([TupleElement])`，节点由 `ThunkTypeNodeBuilder.tupleTypeNode(for:typeNode:)` 拼。函数类型与元组共用求值器私有的 `stackBufferValues`。
10. **ObjC 类（第 10 步）。** 不加形状识别，只让环境认三个入口：`objc_opt_self`、`swift_getInitializedObjCClass` → `.objCClassObject`（原样留下 `x0`），`swift_getObjCClassMetadata` → `.objCClassMetadata`。rebase 到本镜像的类引用经 `objCClassRuntimeName(at:)`，背后是 SwiftObjCInterop 新增的 `ObjCRuntimeNames.classRuntimeNamesByClassObjectOffset(in:)`（每镜像缓存一张表）；节点由 `ThunkTypeNodeBuilder.objCClassTypeNode(forRuntimeName:in:)` 交给已有的 `ObjCRuntimeNames.classNode(forRuntimeName:in:)`。
11. **版本检查的认法（第 11、11a 步）。** `availabilityCallSite` 试三种静态写法：内联、outlined helper 写全四个、拆在 thunk 与 helper 两边（`k` 加 `4 − k`）；三种都要求第一个参数是已知平台、被调函数是环境认不出的或认作版本检查的。thunk 第一条指令是 `b X`、`X` 没有名字时改为分析 `X`（最多两跳）。静态写法都没认出时，求值器在调用一个有名字的 `__isPlatformVersionAtLeast` 那一刻按寄存器值读四个参数，结果是 `ThunkTypeEvaluator.Value.availabilityCheckResult(_:)`，并记下这次调用与每个按它判定的分支；分析器按这些记录出两支候选（`programOfCheckReadAtItsCall`）。
12. **cache：别的镜像的 opaque 描述符（第 12 步）。** `resolveOpaqueTypeDescriptorOrigin` 对本镜像以外的地址经 `CacheImageLocator` 找到所在镜像，在那里核实是 opaque 类型描述符，再取那个镜像在该地址的导出名，存进 `OpaqueTypeDescriptorOrigin.exportedSymbolName`；节点构造器有名字就走按名路径。「地址 → 导出名」的表每镜像建一次（`MachOThunkEnvironment.exportedSymbolNames(atAddress:in:)`，`SharedCache` 的 `.thunkResolution` 组）。同一步收紧了单次查找回退（见首要原则表）。
13. **cache：别的镜像的常量 metadata（第 13 步）。** `MetadataNaming.typeNode(forMetadataAt:addressSpace:in:owningImage:)` 多一个 `owningImage` 闭包，环境传 `MachOThunkEnvironment.foreignCacheImage(holding:)`：先问 `CacheImageLocator` 并核对 segment，不中再到本镜像的直接依赖及其 re-export 里按 segment 找（`DependencyImageResolver.image(holding:searchPaths:)`）；在持有镜像里先查导出名，再读 record。描述符字的 rebase 目标带最高位时改用 `Int(exactly:)`、答 `nil`，不再 trap。
14. **函数边界（C1 检查点的修复）。** 解码器遇到不向前延伸的 `b`，而且没有更早的分支落在它后面时结束函数。剥了符号的 V1 副本把慢路径放在 `ret` 之后、最后 `b` 回共用收尾，原来解码会读进下一个函数。
15. **整体自审第 1 轮的修复。** 求值器 `follow` 的「换方向重跑」两条路读出不同类型时，这次调用按未知；分析器没认出版本检查、两遍读出不同类型时答空；thunk 第一条是 `b X`、`X` 无名时一律改读 `X`（不论解码出几条）；泛型值类型特化出来的 metadata record 答 `nil`；依赖镜像只认与根出自同一份 cache 的（`DependencyImageResolver.image(holding:among:sharingDyldCacheOf:)`）；ObjC 类名先回退到 Swift 名（经 `ObjCRuntimeNames.classNode(forRuntimeName:in:)`）；cache 文件里 noncopyable 能力标志槽为 0 时，认出「直接答 `$sytN + 8`」那支是给旧 runtime 的替身、取另一支（`AccessorThunkAnalyzer` 私有的 `isOldRuntimeStandIn`）；ObjC IMP 的引用读取第一条是 `b X` 时只引用 `X`（`ObjCMethodThunkReferences`）；触及探针镜像的套件都声明 `ExclusiveImageAccess`，由 `ProbeImageExclusivityScanTests` 扫源码守住。
16. **顺手修的测试（第 7b 步验收时）。** `DescriptorOnlyVTableMemberTests` 与 `MergedAccessorFixtureTests` 的剥符号副本原来用 `cp` 加 `strip -x` 做，install name 与 `LC_UUID` 不变，每镜像缓存把两份当成同一个镜像；改为进程内加载的那份改 install name、只当文件读的那份用 `CompiledFixtureCopies.strippedCopy(of:)`，各加一条身份断言。产品代码不动。

### 非目标

- **lazy bind 与 rebase opcode**：MachOKitExtensions 漏读 `LC_DYLD_INFO` 的 lazy bind 流（3.7.1）与没有链式 fixup 的文件里的 rebase opcode（3.7.2），都作为 MachOKitExtensions 的 bug 修复在别的分支做；本提案依赖它们，验收数字按修好之后算。
- **进程内（`MachOImage`）那条路**：`InProcessAccessorFunctionResolution` 本来就执行 thunk，不需要这些建模；它拒绝泛型 conformer 的缺口是另一件事。
- **开栈帧的 outlined helper**：仍按 AAPCS 处理，普查里没有出现。
- **在 thunk 里直接调 `swift_getTypeByMangledNameInContext*`**（带 generic environment、名字指针现算）：要建模相对指针算术和 `sxtw`，普查里没有遇到。
- **可微函数类型**（`swift_getFunctionTypeMetadataDifferentiable`）、**带参数包的函数类型**、**扩展 flags 里的 inverted protocols**、**SE-0451 raw identifier 的元组标签与关联类型名**：答 `nil`，留占位。
- **`swift_getExistentialTypeMetadata`、`swift_getMetatypeMetadata`、`swift_getExistentialMetatypeMetadata`**：普查里没有出现。
- **`ccmp`、`tbz` / `tbnz`、`b.cond` 的一般建模**：MANGLED 用形状识别绕开，其余照 0032 的规则放弃。
- **检查函数没有名字、四个参数又分散在 helper 与 thunk 两边的版本检查**（Photos 两处、AgenticFeedbackUI 一处）：按寄存器值认需要先确定被调的是 `__isPlatformVersionAtLeast`，不猜，留占位，记入后续项。
- **app 内嵌框架的搜索路径**（Telegram 的 `SharedCore.framework`）与 **ObjC IMP 内联了实现时的 `@objc` 证据**（NotesUI，见第 12a 步）：不属于 thunk 的读法，记入后续项。
- **x86_64**、**zippered 的 8 参数版本检查**：不变。

原列的「没走完的 8 个 thunk（15 处）」在函数类型、关联类型等几类读出之后全部读出，不再是非目标。

## 改动地图

按 `git diff --stat 365da753 HEAD`（分支起点到现在）逐个文件列出。路径里的 `SwiftThunkAnalysis/` 指 `Sources/Analysis/SwiftThunkAnalysis/`，测试文件不写目录的都在 `Tests/SwiftThunkAnalysisTests/`。「自审」指整体自审第 1 轮的修复（见决策日志）。

| # | 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|---|
| 1 | `SwiftThunkAnalysis/Instructions/ThunkInstruction.swift` · `ThunkOperation` | 修改 | 加 `moveImmediateKeepingOtherBits(destination:value:shift:)`、`moveLowSIMDWord(destination:source:)` | `movk` 拼 flags 字；回退支 `fmov x0, d0` | 5，7c |
| 2 | `SwiftThunkAnalysis/Instructions/CapstoneThunkDecoder.swift` · `CapstoneThunkDecoder` | 修改 | 解码 `movk`；解码 `fmov xN, dM` / `fmov dM, xN`（`lowSIMDWordMove(of:)`），其余形式仍 `unmodelled`；函数边界：不向前延伸、且没有更早分支落在它后面的 `b` 结束函数 | 同上；剥了符号的 V1 副本慢路径在 `ret` 之后 | 5，7c，C1 |
| 3 | `SwiftThunkAnalysis/Analysis/ThunkTypeExpression.swift` · `ThunkTypeExpression` | 修改 | 加 `namedByMetadataSymbol(symbolName:)`、`function(FunctionType)`、`associatedType(of:descriptor:)`、`tuple([TupleElement])`、`objCClass(runtimeName:)`；嵌套 `FunctionType`（含 `Representation`、`Isolation`、`Throwing`、`Parameter`）、`TupleElement`、`AssociatedTypeDescriptorReference`（含计算属性 `symbolName`） | 新的类型表达式 | 4，5，8，9，10 |
| 4 | 同上 · `ThunkCallee` | 修改 | 加 `typeByMangledNameInContext(_:)`、`functionTypeMetadata(_:)`、`associatedTypeWitness`、`associatedConformanceWitness`、`tupleTypeMetadata(_:)`、`objCClassObject`、`objCClassMetadata`；嵌套 `FunctionTypeMetadataEntryPoint`、`TupleTypeMetadataEntryPoint`、`TypeByMangledNameEntryPoint`（含 `genericEnvironmentRegisters`） | 各类运行时入口 | 3，6，7，8，9，10 |
| 5 | 同上 · `ThunkEvaluationEnvironment`、`ThunkBoundDataSymbol` | 修改 / 新增 | 协议加 `dataSymbol(boundInSlotAt:)`、`dataSymbol(at:)`、`uint32Values(at:count:)`、`cString(at:)`、`objCClassRuntimeName(at:)`、`importedFunctionName(calledAt:)`，都带答 `nil` 的默认实现；新增公开值类型 `ThunkBoundDataSymbol`（`name`、`kind`、`init(name:kind:)`；内部的 `metadataAddressPointOffset`、`objCClassRuntimeName`） | 环境要回答的新问题 | 4，6，7，9，10 |
| 6 | 同上 · `ProtocolDescriptorSymbols`（internal） | 新增 | 读 `…TL` / `…Tl` 符号属于哪个协议、哪个成员；从协议节点拼回这两种符号名并读回核对 | 「同一协议」比节点不比文本；剥了符号的描述符要一个符号名 | 8，8a |
| 7 | `SwiftThunkAnalysis/Analysis/ThunkTypeEvaluator.swift` · `ThunkTypeEvaluator` | 修改 | 重入按 `FollowedFunction`（入口与 `x0`–`x7`）、深度 4；`Value.boundDataSymbol(_:addend:)` 与 addend 累加；`movk` 在 64 位上合并；前序写回的 `stp` 保留栈；函数类型、关联类型、元组、ObjC 各入口（共用私有的 `stackBufferValues`）；`fmov`；`Value.availabilityCheckResult(_:)` 与内部的 `AvailabilityCheckCall`、`AvailabilityArm` 记录；`follow` 的两条路读出不同类型时按未知 | 求值 | 2，4–10，7c，11a，自审 |
| 8 | `SwiftThunkAnalysis/Analysis/ThunkFunctionTypeDecoding.swift` · `ThunkFunctionTypeDecoding`、`ThunkTupleTypeDecoding`（internal） | 新增 | flags、扩展 flags、参数 flags 校验成 `FunctionType`（`announcedParameters(flags:)`、`functionType(flags:extendedFlags:parameterFlags:parameters:result:globalActor:thrownError:)`）；元组 flags（内部 `@BitField` 结构 `Flags`）与标签串（`elementCount(flags:)`、`labels(fromLabelsString:elementCount:)`） | 「认不出就 `nil`」集中在一处 | 5，6，9 |
| 9 | `SwiftThunkAnalysis/Analysis/RuntimeHelperShapes.swift` · `RuntimeHelperShapes`、`RuntimeHelperRecognition`（package） | 新增 | `isMangledNameInstantiationCopy(_:environment:)` 与预筛 `loadsTheCacheWordFirst(_:)`；`isGlobalActorFunctionTypeShim(_:environment:)` 与预筛 `mayBeGlobalActorFunctionTypeShim(_:)`；`RuntimeHelperRecognition.callee(ofFunctionAt:in:)` 防止识别绕回自己 | 剥了符号的副本与垫片只能按形状认 | 3，7，7a |
| 10 | `SwiftThunkAnalysis/Analysis/ThunkRegisterTracker.swift` | 修改 | 两个新操作都忘掉目标寄存器 | 穷尽 `switch` | 5，7c |
| 11 | `SwiftThunkAnalysis/Analysis/AccessorThunkAnalyzer.swift` · `AccessorThunkAnalyzer` | 修改 | 拆开的版本检查；平台与被调函数判据（`isCheckedPlatform`、`isAvailabilityCheck`，因此 `import MachOKit`）；第一条 `b X` 改读 `X`（`functionReachedThroughLoneBranches`，最多两跳）；单次查找只收 accessor 或认不出的目标（`isLookupCallee`）；按调用时读出的检查出两支（`programOfCheckReadAtItsCall`），两次检查答空；没认出检查、两遍读出不同类型时答空；noncopyable 标志槽为 0 时认出旧 runtime 的替身那支（`isOldRuntimeStandIn`） | 版本检查与回退的读法 | 11，12，11a，自审 |
| 12 | `SwiftThunkAnalysis/Analysis/AccessorThunkProgram.swift` | 修改 | `selectionNotRecognized` 的文档补上「没认出版本检查、读不了的条件在两种类型里挑」 | 自审 R1-A1 复用这个限制 | 自审 |
| 13 | `SwiftThunkAnalysis/Resolution/AccessorThunkReader.swift` · `AccessorThunkReader` | 修改 | 内部的 `resolve(_:namingCandidateWith:)`：有版本检查而有一支读不出时整个答空 | 旧路径把读不出满足支时的回退支印成无条件类型 | 7b |
| 14 | `SwiftThunkAnalysis/Resolution/MachOThunkEnvironment.swift` · `MachOThunkEnvironment` | 修改 | `runtimeEntryPointsByName` 加 21 个入口名；`resolveCallee(at:)` 在本镜像无名地址上试形状识别；`dataSymbol(boundInSlotAt:)`、`dataSymbol(at:)`、静态的 `dataSymbol(named:)`；剥了符号的协议要求经 `ProtocolRequirementDescriptorIndex`；`uint32Values(at:count:)`、`cString(at:)`、`importedFunctionName(calledAt:)`、`objCClassRuntimeName(at:)`；`OpaqueTypeDescriptorOrigin.exportedSymbolName`；`exportedSymbolNames(atAddress:in:)` 反查表；`foreignCacheImage(holding:)` | 环境一侧的全部新能力 | 3，4，6–10，8a，12，13 |
| 15 | `SwiftThunkAnalysis/Resolution/ProtocolRequirementDescriptorIndex.swift` · `ProtocolRequirementDescriptorIndex`（package） | 新增 | 扫 `__swift5_protos`，建「偏移 → `.requirementsBase` / `.associatedType`」的表，名表与关联类型要求按顺序配对，每镜像一次 | 剥了符号的关联类型描述符 | 8a |
| 16 | `SwiftThunkAnalysis/Resolution/DependencyImageResolver.swift` · `DependencyImageResolver` | 修改 | 加 `image(holding:searchPaths:)` 与静态的 `image(holding:among:sharingDyldCacheOf:)`（只认同一份 cache 的镜像） | 按 segment 找持有数据地址的依赖镜像 | 13，自审 |
| 17 | `SwiftThunkAnalysis/Resolution/ThunkTypeNodeBuilder.swift` · `ThunkTypeNodeBuilder`、`MetadataNaming` | 修改 | 新节点：`typeNode(forMetadataSymbolNamed:)`、`functionTypeNode(for:typeNode:)`、`tupleTypeNode(for:typeNode:)`、`associatedTypeNode(memberOf:descriptor:typeNode:)`、`objCClassTypeNode(forRuntimeName:in:)`；别的 cache 镜像的 opaque 描述符按导出名命名；`MetadataNaming.typeNode(forMetadataAt:addressSpace:in:owningImage:)`，泛型 record 答 `nil`，`Int(exactly:)` | 把表达式变回类型名 | 4，5，8，9，10，12，13，自审 |
| 18 | `SwiftThunkAnalysis/Resolution/SharedCacheEvictionGroup+SwiftThunkAnalysis.swift` | 修改 | 文档：`.thunkResolution` 组还装 class object 名表、协议要求表与导出名表 | 新缓存归同一个驱逐组 | 10，8a，12 |
| 19 | `SwiftThunkAnalysis/ObjCMembers/ObjCMethodThunkReferences.swift` | 修改 | 第一条是 `b X` 的函数只引用 `X` | 自审横向排查：与第 11 步的转跳 thunk 同类 | 自审 |
| 20 | `Sources/Analysis/SwiftObjCInterop/ObjCRuntimeNames.swift` · `ObjCRuntimeNames` | 修改 | 加 package 级 `classRuntimeNamesByClassObjectOffset(in:)` | rebase 到本镜像的类引用要运行时名；SwiftThunkAnalysis 不新增对 MachOObjCSection 的依赖 | 10 |
| 21 | `Package.swift` | 修改 | MachOKitExtensions 下限 3.7.1 → 3.7.2 | 前置条件 P1 | P1 |
| 22 | `Scripts/AccessorThunkSurvey/survey.py`、`test_survey.py`、`README.md` | 新增 | 枚举三个语料、跑 `interface`、按二进制数占位；`--compare` 归类变化并在 `regressed` / `retyped` 等情况下失败；脚本自己的单元测试 | 验收工具，重现这次普查 | 1，自审 |
| 23 | `RuntimeBuiltThunkFixtureTests.swift` · `RuntimeBuiltProbe` | 新增 | 现编探针与 `strip -x` 副本；每个字段两版各一条断言；runtime 对照与 `…vpfi` 核对 | 每台 macOS 27 机器上的复现回路 | 1，3，6–10，8a |
| 24 | `ThirdPartyAppThunkSampleTests.swift` · `ThirdPartyAppSample` | 新增 | 按二进制路径与 `LC_UUID` 门控的真样本，每类一到几个 thunk | 只有真实样本才有的形状（重入、垫片、拆开的检查、别名副本……） | 3，4，6–11，7a，7b，7c，8a，11a，C1 |
| 25 | `CacheFrameworkThunkSampleTests.swift` | 新增 | 按宿主 cache 镜像的 `LC_UUID` 门控：GameControllerSettingsUI、`_RealityKit_SwiftUI`、AppleMediaServicesUIKitInternal | cache 里别的镜像 | 12，13 |
| 26 | `RuntimeHelperShapesTests.swift`、`StrippedVersionOneCopyMachineCode.swift` | 新增 | 四种写法的副本、别名、递归、垫片；Ducky 的 V1 副本真实机器码 | 形状识别的判据 | 3，7，7a，C1 |
| 27 | `BoundDataSymbolTests.swift` | 新增 | 数据符号分类、常量字与 C 串读取、stub 背后的导入名、本镜像 class object 的运行时名 | 环境查询 | 4，6，7，10 |
| 28 | `RuntimeBuiltTypeNodeTests.swift` | 新增 | 函数类型、元组、关联类型、ObjC 类节点与真实 mangled name demangle 出的节点逐个对照；拒绝条件 | 节点形状不靠肉眼 | 5，8，9，10 |
| 29 | `StrippedProtocolDescriptorTests.swift` | 新增 | 从协议描述符认出剥了符号的描述符；名表配对；拼出的符号名就是编译器的 | 第 8a 步的判据 | 8a |
| 30 | `AvailabilityArmCompletenessTests.swift` | 新增 | 有版本检查而一支读不出时答空；两支都读出、没有检查时不变 | 第 7b 步 | 7b |
| 31 | `ForeignCacheMetadataNamingTests.swift` | 新增 | 别的 cache 镜像的常量 metadata 有名字；没有持有镜像时只有 record 能命名；别的 cache 的镜像不算持有 | 第 13 步与自审 R1-B5 | 13，自审 |
| 32 | `PrespecializedMetadataNamingTests.swift` | 新增 | 泛型类型特化出来的 record 不命名 | 自审 R1-B2 | 自审 |
| 33 | `ProbeImageExclusivityScanTests.swift` | 新增 | 读探针镜像的套件都声明 `ExclusiveImageAccess` 的源码扫描 | 自审 R1-B3 | 自审 |
| 34 | `ObjCMethodThunkReferencesTests.swift`（含 `CacheFrameworkObjCMemberSampleTests`）、`PaperSearchIndexerSharedMachineCode.swift` | 新增 | NotesUI 的真实机器码：IMP 的引用止于回跳；第一条 `b X` 只引用 `X`；门控样本用 `withKnownIssue` 记下 `@objc` 缺口 | 第 12a 步的裁决与守护 | 12a，自审 |
| 35 | `ThunkTypeEvaluatorTests.swift` | 修改 | 重入、数据符号、`movk`、各入口、前序写回、`fmov`、关联类型、元组、ObjC 的合成序列测试；旧的 `doesNotFollowARecursiveOrTooDeepCall` 拆成两条 | 各步行为 | 2，4–10，7c |
| 36 | `AccessorThunkAnalyzerTests.swift` | 修改 | 拆开的检查、不是检查的调用、转跳 thunk、单次查找拒绝运行时入口、按调用时读出的检查、两次检查、没认出检查时两种类型、旧 runtime 替身 | 各步行为 | 11，12，11a，自审 |
| 37 | `CapstoneThunkDecoderTests.swift`、`ThunkRegisterTrackerTests.swift` | 修改 | `movk`、`fmov` 的真实编码；往回跳的 `b` 结束函数；tracker 忘掉 `movk` 的目标 | 解码契约 | 5，7c，C1 |
| 38 | `OpaqueTypeNodeBuilderTests.swift` | 修改 | 原 `foreignCacheAddressIsNotNamed` 改写为 `foreignCacheDescriptorIsNamedByItsExport`，加 `foreignDescriptorWithoutExportAnswersNil` | 第 12 步 | 12 |
| 39 | `MalformedThunkInputTests.swift` | 修改 | 描述符字的 rebase 目标带最高位时不 trap；带最高位的地址不命名 | 第 13 步与自审 R1-B6 的守护 | 13，自审 |
| 40 | `MergedAccessorFixtureTests.swift`、`Tests/SwiftInterfaceTests/DescriptorOnlyVTableMemberTests.swift` | 修改 | 剥符号副本改用自己的身份，各加一条身份断言 | 分支起点上就有的假绿，挡住全量验证 | 7b |
| 41 | `Documentations/`：`Internal/AccessorThunkResolutionExplained.md`、`Internal/OpaqueTypeResolutionProgress.md`、`Internal/Modules/SwiftThunkAnalysis.md` 与 `AccessorThunkAnalyzer.md`、`AccessorThunkReader.md`、`CapstoneThunkDecoder.md`、`Internal/Modules/SwiftObjCInterop/ObjCClassHierarchy.md`、`Internal/FixtureTestingAndContinuousIntegration.md`、`Internal/ReviewAdjudications.md`、`Internal/ProjectEvolutionLog.md`、`Glossary.md`、`Evolutions/README.md`、`README.md` | 修改 | 新一节「在运行时拼类型的 thunk」、已知降级、能力表、解码契约、账本、裁决（A112–A114）、术语 runtime helper copy | 文档同批 | 各步同批，14 收尾 |

计划过但没做的：

- `simdCopyHelperBeforeTheOpaqueLookupIsAdopted`（第 12 步预备的合成序列测试）：AgentCanvasUICore 与 WorkflowUI 经 SIMD 搬运 helper 的 4 个 thunk 按 0119 的规则直接读出，不需要。
- `MetadataNaming` 多一个可选的 `CacheImageLocator` 参数：locator 只看 `__TEXT`，会把数据地址算到别的镜像头上，改成 `owningImage` 闭包（第 13 步）。
- `AccessorThunkReader` 里处理转跳 thunk：放到了 `AccessorThunkAnalyzer.analyze`，合成序列可测（第 11 步）。

## 架构图

改了什么（`+` 新增，`~` 修改；没列出的不变）：

```text
MachOSwiftSection (this package)
  SwiftThunkAnalysis
    Instructions/
~     ThunkOperation                      + moveImmediateKeepingOtherBits (movk), moveLowSIMDWord (fmov x <-> d)
~     CapstoneThunkDecoder                decodes movk and fmov; a backward b nothing jumps past ends the function
    Analysis/
~     ThunkTypeExpression                 + namedByMetadataSymbol, function(FunctionType), associatedType(of:descriptor:),
                                            tuple([TupleElement]), objCClass(runtimeName:)
~     ThunkCallee                         + typeByMangledNameInContext(entry), functionTypeMetadata(entry),
                                            associatedTypeWitness, associatedConformanceWitness,
                                            tupleTypeMetadata(entry), objCClassObject, objCClassMetadata
~     ThunkEvaluationEnvironment          + dataSymbol(boundInSlotAt:), dataSymbol(at:), uint32Values(at:count:),
                                            cString(at:), objCClassRuntimeName(at:), importedFunctionName(calledAt:)
                                            (all default nil)
+     ThunkBoundDataSymbol                name + kind (typeMetadata, fullTypeMetadata, associatedTypeDescriptor,
                                            protocolRequirementsBaseDescriptor, objCClass)
+     ProtocolDescriptorSymbols           internal: the protocol / member a ...TL / ...Tl symbol names; spells one back
+     RuntimeHelperShapes                 package: stripped mangled-name copy; global-actor dlsym shim
+     RuntimeHelperRecognition            package: one recognition at a time per function
+     ThunkFunctionTypeDecoding           internal: flags words -> FunctionType, nil on any unknown bit
+     ThunkTupleTypeDecoding              internal: tuple flags and labels string, nil on any unknown bit
~     ThunkTypeEvaluator                  + Value.boundDataSymbol(_:addend:), Value.availabilityCheckResult(_:)
                                            re-entry told apart by x0-x7, depth 4, pre-index stp keeps the stack,
                                            the new callees, movk / fmov, a followed callee's two ways disagreeing -> unknown
~     ThunkRegisterTracker                forgets movk / fmov destinations
~     AccessorThunkAnalyzer               split check, platform + callee criteria, leading b X, check read at its call,
                                            unread condition between two types -> nothing, old-runtime stand-in arm,
                                            single lookup refuses runtime entries
~     AccessorThunkProgram                selectionNotRecognized also covers an unread condition
    ObjCMembers/
~     ObjCMethodThunkReferences           a function starting with b X references X alone
    Resolution/
~     AccessorThunkReader                 resolve(_:namingCandidateWith:): a checked thunk needs every arm
~     MachOThunkEnvironment               21 runtime entry names; shape-recognized callees; data symbols (bind, own symbol,
                                            stripped protocol requirement, export of another cache image); constant reads;
                                            OpaqueTypeDescriptorOrigin.exportedSymbolName; exportedSymbolNames(atAddress:in:);
                                            foreignCacheImage(holding:)
+     ProtocolRequirementDescriptorIndex  package: offset -> requirements base / associated type requirement
~     DependencyImageResolver             + image(holding:searchPaths:), image(holding:among:sharingDyldCacheOf:)
~     ThunkTypeNodeBuilder                nodes for the new expressions; another image's opaque descriptor by its export
~     MetadataNaming                      owningImage: constant metadata of another cache image; generic record -> nil
  SwiftObjCInterop
~   ObjCRuntimeNames                      + classRuntimeNamesByClassObjectOffset(in:)
  MachOSwiftSection (ABI)                 unchanged: FunctionTypeFlags, FunctionTypeExtendedFlags,
                                            FunctionParameterTypeFlags, FunctionParameterOwnership reused as they are
  SwiftDeclarationRendering               unchanged: the node replaces the kind-9 reference as before
Package.swift
~   MachOKitExtensions                    3.7.1 -> 3.7.2 (rebase opcodes of a file without chained fixups)
Scripts/
+   AccessorThunkSurvey/                  survey.py, test_survey.py, README.md: the survey as the acceptance tool
```

关键数据流：一个 accessor thunk 从偏移到类型名，改动落在哪里：

```text
AccessorThunkReader.read(...)
  CapstoneThunkDecoder.decode
~   movk, fmov x <-> d; stops at a backward b no earlier branch jumps past
  AccessorThunkAnalyzer.analyze
~   first instruction b X, X unnamed            -> analyze X instead (at most 2 hops, else nothing)
~   availabilityCallSite                        inline | outlined helper | split k + (4 - k)
                                                  platform must be a Mach-O Platform; callee unnamed or the check
    ThunkTypeEvaluator, run twice (assumeConditionTrue, assumeConditionFalse)
      call -> MachOThunkEnvironment.callee(at:)
                accessor index, own local symbols, stubs, slots (as before)
+               runtime entry names             -> functionTypeMetadata / tupleTypeMetadata / associatedTypeWitness /
+                                                  objCClassObject / objCClassMetadata / typeByMangledNameInContext
+               unnamed function in __TEXT      -> RuntimeHelperRecognition
+                                                    stripped mangled-name copy -> mangledNameInstantiation
+                                                    global-actor shim          -> functionTypeMetadata(.globalActor)
      ldr from a GOT slot
          opaque descriptor bind -> boundSymbol (as before)
+         else dataSymbol(boundInSlotAt:) -> boundDataSymbol(symbol, addend: 0); add #k -> addend + k
      apply(callee:)
+       functionTypeMetadata(entry)  -> ThunkFunctionTypeDecoding  -> .function(FunctionType)
+       tupleTypeMetadata(entry)     -> ThunkTupleTypeDecoding     -> .tuple([TupleElement])
+       associatedTypeWitness        -> x3 / x4 via dataSymbol(at:) or ProtocolRequirementDescriptorIndex
+                                                                     -> .associatedType(of:descriptor:)
+       objCClassMetadata            -> bind name or objCClassRuntimeName(at:)   -> .objCClass(runtimeName:)
+       named availability check, w0-w3 known -> Value.availabilityCheckResult; call and arms recorded
~     follow(functionAt:)            re-entered with other x0-x7 allowed; depth 4; two ways naming different types -> unknown
~   program                          static check | check read at its call (exactly one call) | no check:
                                       two runs naming different types -> nothing; $sytN + 8 stand-in arm dropped
~   single lookup fallback           only when the one callee is an accessor or unnamed
~ AccessorThunkReader.resolve(_:namingCandidateWith:)
                                     checked thunk with an unread arm -> nothing (placeholder stays)
  ThunkTypeNodeBuilder.typeNode(for:)
+   namedByMetadataSymbol / function / tuple / associatedType / objCClass -> nodes shaped as _swift_buildDemanglingForMetadata
~   opaque descriptor in another cache image -> its exported name -> by-name path
~   MetadataNaming(owningImage:) -> foreignCacheImage(holding:) -> exported name, else a non-generic record
  AccessorFunctionReferenceRewriter (SwiftDeclarationRendering, unchanged) puts the node in place of the reference
```

一个例子：Reveal 的 ASSOC + FUNC thunk（`0x10028cccc`，属主 `<A: AsyncSequence>`），改动前后：

```text
thunk 0x10028cccc   (args buffer x0 = [A, A: AsyncSequence])
  ldp x2, x1, [x0]                      x2 = argument 0 (A), x1 = argument 1 (witness table)
  ldr x3, [GOT]   ldr x4, [GOT]
-   bind not a function, not an opaque descriptor -> unknown
+   x3 = boundDataSymbol(<AsyncSequence ...TL>, protocolRequirementsBaseDescriptor, addend: 0)
+   x4 = boundDataSymbol(<AsyncSequence.Element ...Tl>, associatedTypeDescriptor, addend: 0)
  mov w0, #0xff ; bl swift_getAssociatedTypeWitness
-   .unknown callee -> x0 unknown
+   same protocol node on both -> x0 = associatedType(of: argument 0, descriptor: .boundSymbol(AsyncSequence.Element))
  mov x1, x0
  mov w0, #2 ; movk w0, #0x6500, lsl #16
-   movk unmodelled -> w0 forgotten
+   w0 = 0x65000002 (merged on 64 bits): 2 parameters, escaping, throws, async, Sendable; no unknown bit
  mov x2, x1 ; mov x3, x1
  b swift_getFunctionTypeMetadata2      functionTypeMetadata(.parametersInRegisters(count: 2))
-   .unknown -> "accessor function at 2673868"
+   ThunkFunctionTypeDecoding -> function(parameters: [A.Element, A.Element], result: A.Element,
+                                         isSendable, isAsync, throwing: .untyped)
  ThunkTypeNodeBuilder.functionTypeNode(for:typeNode:)
+   functionType(throwsAnnotation, concurrentFunctionType, asyncAnnotation,
+                argumentTuple(type(tuple(A.Element, A.Element))), returnType(type(A.Element)))
  printer -> @Sendable (A.Element, A.Element) async throws -> A.Element
```

## 详细设计

### 新的公开类型与 case

下面照代码摘录（文档注释从简，已有的 case 省略）。全部在 `SwiftThunkAnalysis`。

```swift
public indirect enum ThunkTypeExpression: Sendable, Hashable {
    // …existing cases…
    case namedByMetadataSymbol(symbolName: String)    // $sSiN, or $sytN read 8 bytes in
    case function(FunctionType)
    case associatedType(of: ThunkTypeExpression, descriptor: AssociatedTypeDescriptorReference)
    case tuple([TupleElement])                          // never fewer than two elements
    case objCClass(runtimeName: String)                 // NSObject, OS_dispatch_queue, _TtC…

    public struct FunctionType: Sendable, Hashable {
        public enum Representation: Sendable, Hashable {
            case swift(isEscaping: Bool)
            case block
            case thin
            case cFunctionPointer
        }
        public enum Isolation: Sendable, Hashable {
            case nonisolated
            case globalActor(ThunkTypeExpression)
            case isolatedAny
            case nonisolatedNonsending
        }
        public enum Throwing: Sendable, Hashable {
            case nonthrowing
            case untyped
            case typed(ThunkTypeExpression)
        }
        public struct Parameter: Sendable, Hashable {
            public var type: ThunkTypeExpression
            public var ownership: FunctionParameterOwnership   // the ABI layer's
            public var isVariadic: Bool
            public var isAutoclosure: Bool
            public var isIsolated: Bool
            public var isSending: Bool
            public init(type: ThunkTypeExpression, ownership: FunctionParameterOwnership = .default,
                        isVariadic: Bool = false, isAutoclosure: Bool = false,
                        isIsolated: Bool = false, isSending: Bool = false)
        }
        public var representation: Representation
        public var parameters: [Parameter]
        public var result: ThunkTypeExpression
        public var isSendable: Bool
        public var isAsync: Bool
        public var throwing: Throwing
        public var isolation: Isolation
        public var hasSendingResult: Bool
        public init(parameters: [Parameter], result: ThunkTypeExpression,
                    representation: Representation = .swift(isEscaping: true),
                    isSendable: Bool = false, isAsync: Bool = false,
                    throwing: Throwing = .nonthrowing, isolation: Isolation = .nonisolated,
                    hasSendingResult: Bool = false)
    }

    public struct TupleElement: Sendable, Hashable {
        public var label: String?
        public var type: ThunkTypeExpression
        public init(label: String? = nil, type: ThunkTypeExpression)
    }

    public enum AssociatedTypeDescriptorReference: Sendable, Hashable {
        case boundSymbol(name: String)                  // another image's …Tl, by the bind
        case address(UInt64, symbolName: String)        // in this image, with the symbol naming it there
        public var symbolName: String { get }           // — or the one the compiler would have, when stripped
    }
}

public enum ThunkCallee: Sendable, Hashable {
    // …existing cases…
    case typeByMangledNameInContext(TypeByMangledNameEntryPoint)   // not modelled; for recognition only
    case functionTypeMetadata(FunctionTypeMetadataEntryPoint)
    case associatedTypeWitness
    case associatedConformanceWitness
    case tupleTypeMetadata(TupleTypeMetadataEntryPoint)
    case objCClassObject                                            // objc_opt_self, swift_getInitializedObjCClass
    case objCClassMetadata                                          // swift_getObjCClassMetadata

    public enum FunctionTypeMetadataEntryPoint: Sendable, Hashable {
        case parametersInRegisters(count: Int)   // swift_getFunctionTypeMetadata0…3
        case parameterBuffer                     // swift_getFunctionTypeMetadata
        case globalActor                         // …GlobalActor, …GlobalActorStandalone, …GlobalActorBackDeploy, the shim
        case extended                            // swift_getExtendedFunctionTypeMetadata
    }
    public enum TupleTypeMetadataEntryPoint: Sendable, Hashable {
        case elementsInRegisters(count: Int)     // swift_getTupleTypeMetadata2 / 3
        case elementBuffer                       // swift_getTupleTypeMetadata
    }
    public enum TypeByMangledNameEntryPoint: Sendable, Hashable {
        case inContext                           // swift_getTypeByMangledNameInContext, …2
        case inMetadataState                     // swift_getTypeByMangledNameInContextInMetadataState, …2
        public var genericEnvironmentRegisters: [ThunkRegister] { get }   // x2, x3 / x3, x4
    }
}

public struct ThunkBoundDataSymbol: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case typeMetadata                        // …N of a nominal type: the address point itself
        case fullTypeMetadata                    // $sytN, $sypN, $syXlN, $sB…N: address point 8 bytes in
        case associatedTypeDescriptor            // …Tl
        case protocolRequirementsBaseDescriptor  // …TL
        case objCClass                           // _OBJC_CLASS_$_<runtime name>
    }
    public var name: String
    public var kind: Kind
    public init(name: String, kind: Kind)
}

public protocol ThunkEvaluationEnvironment {
    // …existing requirements…
    func dataSymbol(boundInSlotAt slotAddress: UInt64) -> ThunkBoundDataSymbol?
    func dataSymbol(at address: UInt64) -> ThunkBoundDataSymbol?
    func uint32Values(at address: UInt64, count: Int) -> [UInt32]?
    func cString(at address: UInt64) -> String?
    func objCClassRuntimeName(at address: UInt64) -> String?
    func importedFunctionName(calledAt address: UInt64) -> String?
}
// extension ThunkEvaluationEnvironment: every one of the six defaults to nil.

public enum ThunkOperation: Sendable, Hashable {
    // …existing cases…
    case moveImmediateKeepingOtherBits(destination: ThunkRegister, value: Int64, shift: Int)   // movk
    case moveLowSIMDWord(destination: ThunkRegister, source: ThunkRegister)                    // fmov x <-> d
}

extension ThunkTypeEvaluator {
    public enum Value: Sendable, Hashable {
        // …existing cases…
        case boundDataSymbol(ThunkBoundDataSymbol, addend: Int64)
        case availabilityCheckResult(PlatformAvailabilityCheck)
    }
}
```

命名依据：`namedByMetadataSymbol(symbolName:)` 照已有的 `namedByAccessorSymbol(symbolName:)`；嵌套类型照已有的 `ThunkTypeExpression.OpaqueTypeDescriptorReference`；`FunctionType` 的字段照 Swift 源码里函数类型的写法（`@Sendable`、`async`、`throws(E)`、`@MainActor`、`@isolated(any)`、`nonisolated(nonsending)`、`sending`），`Representation` 照 SIL 与 AST 对 convention 的叫法；`ownership` 直接用 ABI 层的 `FunctionParameterOwnership`。`.boundSymbol` 原样保留给 opaque 描述符，新种类走 `.boundDataSymbol`，所以公开 API 只做加法。

### package 级与内部的新增

- `RuntimeHelperShapes`（package）：`isMangledNameInstantiationCopy(_:environment:)`、`loadsTheCacheWordFirst(_:)`、`maximumFrameSetupCount`（6）、`isGlobalActorFunctionTypeShim(_:environment:)`、`mayBeGlobalActorFunctionTypeShim(_:)`、`globalActorShimLeadingInstructionCount`（12）、`globalActorFunctionTypeEntryPointNames`。
- `RuntimeHelperRecognition`（package final class）：`callee(ofFunctionAt:in:)`，记着正在识别的函数地址。
- `ProtocolRequirementDescriptorIndex`（package）：`Descriptor`（`.requirementsBase(protocolDescriptorOffset:)`、`.associatedType(protocolDescriptorOffset:memberName:)`）、`ProtocolLayout`、`init(protocols:)`、`descriptor(atOffset:)`、`index(for:)`。
- `MachOThunkEnvironment`：上面六个环境查询的实现；静态的 `dataSymbol(named:)`、`exportedSymbolNames(atAddress:in:)`；`foreignCacheImage(holding:)`；`OpaqueTypeDescriptorOrigin.exportedSymbolName` 与带默认参数的 `init(machO:descriptorOffset:exportedSymbolName:)`。
- `DependencyImageResolver`：`image(holding:searchPaths:)`、静态的 `image(holding:among:sharingDyldCacheOf:)`。
- `ThunkTypeNodeBuilder`：`typeNode(forMetadataSymbolNamed:)`、`functionTypeNode(for:typeNode:)`、`tupleTypeNode(for:typeNode:)`、`associatedTypeNode(memberOf:descriptor:typeNode:)`、`objCClassTypeNode(forRuntimeName:in:)`；`MetadataNaming.typeNode(forMetadataAt:addressSpace:in:owningImage:)`（新参数带默认值 `nil`）。后四个节点函数把内层类型的命名用闭包传入，测试不需要 `MachOFile`。
- `ObjCRuntimeNames.classRuntimeNamesByClassObjectOffset(in:)`（SwiftObjCInterop，package）。
- 内部：`ThunkFunctionTypeDecoding`、`ThunkTupleTypeDecoding`、`ProtocolDescriptorSymbols`、`AccessorThunkReader.resolve(_:namingCandidateWith:)`、`AccessorThunkAnalyzer.isCheckedPlatform(_:)`。

### 求值器

- **数据符号**：`loaded(fromSlotAt:)` 在已有的顺序（能力标志、rebase 指针、可分类的 bind 函数、opaque 类型描述符）之后问 `dataSymbol(boundInSlotAt:)`，有就是 `.boundDataSymbol(symbol, addend: 0)`。rebase 到某地址的槽仍是 `.address`；关联类型与 ObjC 类要知道地址上是什么时再问 `dataSymbol(at:)` 或 `objCClassRuntimeName(at:)`。`addImmediate` 对 `.boundDataSymbol(s, addend: a)` 得到 `.boundDataSymbol(s, addend: a + k)`。`isZero` / `isEqual` 对 `.boundDataSymbol` 与 `.availabilityCheckResult` 都答「不知道」、交给分支策略：数据符号可能是 weak import，加载时为空（已裁决清单 A106 收窄 `.boundSymbol` 时的同一条理由）。
- **`typeExpression(of:)`**：`.boundDataSymbol` 在 addend 等于种类的地址点偏移（`typeMetadata` 为 0、`fullTypeMetadata` 为 8，内部的 `metadataAddressPointOffset`）时答 `.namedByMetadataSymbol(symbolName:)`，其余 `nil`。
- **`movk`**：目标寄存器是 `.immediate(v)` 时把第 `shift` 位起的 16 位换成新值，在 64 位上合并、不按 `w` 截断（读 flags 的一方只取低 32 位，两种做法低 32 位一样）；原值不是已知立即数就忘掉。
- **`fmov`**：`fmov xN, dM` 把 SIMD 字 `(M, 0)` 的值写进 `xN`；`fmov dM, xN` 把 `xN` 写进字 `(M, 0)`，字 `(M, 1)` 作废（不建模成 0，与已有的 `d` 宽读取一致）。
- **前序写回的成对存储**：`stp x29, x30, [sp, #-16]!` 这类往栈上的前序写回按位移挪栈指针、保留栈上内容；后序写回或基址不在栈上时照旧作废整个栈模型。开了栈帧的回部署 helper（Paste `2421684`）因此读得到调用方栈上的参数数组。
- **函数类型入口**（`apply(callee: .functionTypeMetadata(entry))`）：
  1. `w0` 必须是已知立即数，取低 32 位；
  2. `.parametersInRegisters(count:)`（0–3）：参数在 `x1`…，结果在下一个寄存器，没有参数 flags；
  3. `.parameterBuffer`：`x1` 参数数组、`x2` 参数 flags 数组、`x3` 结果；
  4. `.globalActor` / `.extended`：`x1` diffKind 必须是立即数 0，`x2` 参数数组、`x3` 参数 flags 数组、`x4` 结果、`x5` global actor（`0` 表示没有）；`.extended` 再取 `w6` 扩展 flags 与 `x7` 抛出的错误类型（`0` 表示没有）；
  5. 参数数组：参数个数由 `ThunkFunctionTypeDecoding.announcedParameters(flags:)` 给出，为 0 时不读；大于 0 时那个寄存器必须是栈地址、每格都存过值（`stackBufferValues`）。flags 宣告了参数 flags 时，数组寄存器必须是 `.address`，经 `uint32Values(at:count:)` 读足字数，整段要在本镜像内；
  6. 交给 `ThunkFunctionTypeDecoding.functionType(flags:extendedFlags:parameterFlags:parameters:result:globalActor:thrownError:)`，任何一处认不出答 `nil`。Extended 的回部署 helper 不特判：weak 槽 bind 到环境认得的函数，读成函数引用、判为非零，自然走 Extended 那支。
- **关联类型**：`apply(callee: .associatedTypeWitness)` 取 `x2`（必须是 `.type(.argument)` 或 `.type(.associatedType)`）、`x3` 与 `x4`（addend 为 0 的 `.boundDataSymbol`，或经 `dataSymbol(at:)` 认出的 `.address`，种类分别是要求基址与关联类型描述符），`ProtocolDescriptorSymbols.belongToOneProtocol` 比 demangle 出的协议节点。`x1`（witness table）不参与命名。`.associatedConformanceWitness` 只产出 `.witnessTable`。
- **元组**：`.elementsInRegisters(count:)`（2 或 3）的元素在 `x1`…，标签串在下一个寄存器；`.elementBuffer` 的 `x1` 是整个寄存器宽的 flags、`x2` 栈上元素数组、`x3` 标签串。标签串寄存器是立即数 0 表示都没有标签，是 `.address` 则经 `cString(at:)` 读、由 `ThunkTupleTypeDecoding.labels(fromLabelsString:elementCount:)` 切开（n 个标签、每个后面跟一个空格、空串表示那一位没有标签、每个是普通标识符）。request 与 proposed witnesses 不参与命名。
- **ObjC**：`.objCClassObject` 把 `x0` 原样留下；`.objCClassMetadata` 在 `x0` 是 addend 为 0 的 `.boundDataSymbol(kind: .objCClass)`（名字去掉 `_OBJC_CLASS_$_` 或 `OBJC_CLASS_$_`），或 `objCClassRuntimeName(at:)` 认得出的 `.address` 时得到 `.objCClass(runtimeName:)`。类引用槽在独立文件里是 bind、在 cache 里是 rebase。
- **重入**：`follow` 的拒绝条件是跟进栈里有同一入口、且那一层进入时的 `x0`–`x7` 与现在全等；`maximumFollowDepth` 3 → 4，总步数上限不变。
- **被跟进函数的两条路**：被跟进的函数判定过条件、读出了类型时，换方向再跑一遍；另一条路读出不同的类型，就说明这个条件在两个类型里选，求值器不知道选哪个，这次调用的结果按未知、不采纳任何一方的寄存器与栈（照 AAPCS）。被跟进函数第一个判定的条件正好是版本检查的结果时例外：那是检查的一支，由外层的两遍各跑一边。
- **按调用时的寄存器值读版本检查**：调用的目标被环境认作 `.availabilityCheck`、有静态地址，且 `w0`–`w3` 都是能放进 32 位的已知立即数、第一个是 `isCheckedPlatform` 认的平台时，`x0` 写成 `.availabilityCheckResult(check)`，并记一条内部的 `AvailabilityCheckCall`；之后每个按这个值判定的条件（`cbz` / `cbnz`、`cmp w0, #0` 之后的 `csel`）记一条 `AvailabilityArm`（哪个检查、在哪条指令判定、是不是满足那支）。判定发生在被跟进的函数里时，记到进入它的那条指令上。

### 形状识别（`RuntimeHelperShapes`）

**mangled-name 副本**（四种写法共用）：

1. 预筛 `loadsTheCacheWordFirst(_:)`：跳过至多 6 条建栈帧的指令（往栈上存、调整 `sp` / `x29`、把寄存器拷进 `x19`–`x28`、签名返回地址），第一次读内存是从缓存参数读缓存字。缓存参数是一个别名集合，从入口的 `x0` 起，`mov xN, <别名>`（`N` 为 0–28）加入；读之前写了集合里任何一个寄存器（另搬一个值进去、就地签名或认证）就不认。预筛只看前 7 条。
2. 整个函数恰好一次调用：`bl`，或跳出函数的 `b`。经寄存器的调用（`blr` / `br`）也计入次数，但它本身不认，所以有一次就不成立。目标经环境认作 `.typeByMangledNameInContext(entry)`。
3. 那次调用之前，`entry.genericEnvironmentRegisters` 两个寄存器最后一次被写都是 `moveImmediate(0)`：`.inMetadataState` 是 `x3`、`x4`，`.inContext` 是 `x2`、`x3`。

**global actor 垫片**：

- 从入口起按所有路径走（带 `x0`–`x5` 的来源），每条路径都以 `br xN` 结束，`xN` 从同一个常量槽读出，到那里 `x0`–`x5` 还是进来时的值；`ret`、经寄存器的调用、`b` 出去的路径都不认。
- 函数里每次调用都是那次 once 调用：直接调 `dispatch_once`，或调一个设好 token 与 block 再尾调用它的函数；stub 背后的名字经 `importedFunctionName(calledAt:)` 认。
- block 的 invoke 函数（block 字面量 +16 处的指针）只向 `dlsym` 要 `globalActorFunctionTypeEntryPointNames` 里的名字（经 `cString(at:)` 读），把结果写进同一个槽，别的什么都不写。
- 带内联 `dispatch_once` 快路径（`cmn x8, #-1; b.ne; br x6`）的写法与只有慢路径的写法都认。预筛 `mayBeGlobalActorFunctionTypeShim(_:)` 看前 12 条：先出现条件分支，或 `x0`–`x5` 全存进被调方保存的寄存器之后才出现调用。

**在哪里试**：`MachOThunkEnvironment.resolveCallee(at:)` 在 accessor 索引、本地符号、专用 accessor 符号都查不到之后，对本镜像 `__TEXT` 里的地址读开头 12 条（两个预筛里较长的那个）预筛，任一过了才交给 `RuntimeHelperRecognition.callee(ofFunctionAt:in:)` 整段解码、试两个识别。识别途中要问被调目标是什么，可能问回正在识别的函数，这时答 `.unknown`。

### 数据符号与剥了符号的协议描述符

- **分类**（`MachOThunkEnvironment.dataSymbol(named:)`，按 demangle 结构）：名义类型与它的 bound generic 的 `…N` 是 `typeMetadata`；空元组、`Any`、只含 `AnyObject` 的空协议列表与 builtin 的 `…N` 是 `fullTypeMetadata`；`…Tl`、`…TL` 是两种描述符；`_OBJC_CLASS_$_` 开头的是 `objCClass`。两个查询按地址缓存。
- **本镜像地址**：`dataSymbol(at:)` 先查符号表；查不到时问 `ProtocolRequirementDescriptorIndex`：关联类型描述符是某个协议描述符要求表里种类为关联类型的一项，要求基址是要求表起点前一格。名字取协议描述符自己的上下文名与关联类型名表，名表与关联类型要求按表中顺序一一配对（runtime `findAssociatedTypeName` 的约定）；再由 `ProtocolDescriptorSymbols` 拼成编译器本来会给的 `…TL` / `…Tl` 符号名、读回核对是同一个协议同一个成员。所以求值器、「同一协议」检查与节点构造器的规则原样适用，也不需要公开 API。数量对不上或名表读不出，整个协议都不认；名字含 ASCII 标点（raw identifier 的转义）不认；同一偏移被两项占用，两项都不认。
- **别的 cache 镜像的地址**：`foreignCacheImage(holding:)` 找到持有镜像，取它在该地址的导出名再分类。

### 函数类型与元组的解码

- `ThunkFunctionTypeDecoding` 用 ABI 层的 `FunctionTypeFlags<UInt32>`、`FunctionTypeExtendedFlags`、`FunctionParameterTypeFlags` 读三种 flag 字。答 `nil`：任何一个字有未定义的位（扩展 flags 只建模低 5 位：typed throws、三种 isolation、sending result；参数 flags 只建模低 12 位）；differentiable 位与 `@noDerivative` 参数；inverted protocols；参数个数、有没有参数 flags、global actor、扩展 flags、错误类型这几样 flags 与实参只有一边有；global actor 与别的 isolation 同时出现；typed throws 没设 throws。
- `ThunkTupleTypeDecoding.Flags` 是内部的 `@BitField` 结构，按 64 位读：低 16 位元素个数、第 16 位非常量标签，其余任何一位置位都答 `nil`；置了非常量标签（标签串运行时才拼，来自参数包）、少于 2 个元素也答 `nil`。

### 版本检查

- **三种静态写法**（`availabilityCallSite`）：thunk 里内联的四条立即数加 `bl`；outlined helper 写全四个；拆开的——`bl H` 之前紧挨着按顺序写 `w0`…`w(k−1)`（`k` 由 `bl` 前最后一条立即数的寄存器号推出），`H` 在尾调用之前（跳过 arm64e 的返回地址校验）紧挨着写 `wk`…`w3`，合起来恰好四个；`k > 0` 时 `H` 在校验之前只能有这几条，免得 helper 改写 thunk 已写好的参数、读出另一个版本号，不成立就退回「helper 写全四个」的规则。
- **平台与被调函数的判据**：三种写法都要求第一个参数是 MachOKit `Platform(rawValue:)` 认得的值，`unknown` 与 `any` 不算；被调函数（以及 helper 尾调用的那个函数）只能是环境答 `.unknown` 或 `.availabilityCheck` 的。UTM `592884` 把一次 global actor 入口调用的四个立即数认成版本检查、印出 `platform 1946157056 0.0 or later`，就是缺这两条。
- **转跳 thunk**：thunk 第一条指令是 `b X`、`X` 环境答 `.unknown` 时改为分析 `X`，`X` 解码不了就只分析那条 `b`；最多两跳（`maximumLoneBranchHopCount`），超过整个 thunk 答空、记 `noRecognizedShape`。看第一条而不是「只解码出一条」：`X` 在后面且落在解码窗口内时，解码器会把中间的相邻函数也读进来。一条单独的 `b` 原样交出全部参数寄存器，所以把 `X` 当 thunk 读是精确的。
- **按调用时的寄存器值认**（第 11a 步）：静态写法都没认出、而求值器记下了按寄存器读出的检查调用时，`programOfCheckReadAtItsCall` 要求两遍合起来恰好一次这样的调用、每遍第一个判定都是它的一支且两遍方向相反，才出两支候选；否则答空但保留检查，交给第 7b 步的规则。静态写法已认出检查时，求值中看到的调用必须是同一次（位置与参数相同），否则视为第二个检查、整个答空。检查函数没名字的不这样认：四个小立即数是很多调用都有的参数。
- **有版本检查就要两支都读出**（第 7b 步）：`AccessorThunkReader.resolve(_:namingCandidateWith:)` 在起名之后检查，「有版本检查」看 `availabilityCheck` 不为 `nil`，或候选带条件（检查的立即数读不出时前者为 `nil`，两支仍分得开）。

### 单次查找回退与没认出检查的两遍求值

- 单次查找回退用 `isLookupCallee` 穷尽 `switch`：只收 `.metadataAccessor`、`.concreteTypeAccessor`、`.unknown`。原来 cache 里的 `swift_getOpaqueTypeMetadata2` stub 会被当成 accessor 交给节点构造器。判定记在被跟进函数里的 `b` / `bl` 上时也不走这个回退。
- 没认出版本检查时，两遍求值读出不同类型就答空、记 `selectionNotRecognized`；读出相同类型照旧当无条件类型。
- 例外：cache 文件里 `_swift_runtimeSupportsNoncopyableTypes` 的 GOT 槽是 0（weak 引用，没留名字），标志判定不了。`isOldRuntimeStandIn` 认出其中一支什么都没调、直接答 `$sytN + 8`（编译器给不支持 noncopyable 泛型的旧 runtime 的替身，`GenReflection.cpp`），取另一支作答。

### 外镜像（cache）

- **导出名反查表**：`MachOThunkEnvironment.exportedSymbolNames(atAddress:in:)` 每镜像建一次「地址 → 导出名」的表（`SharedCache`，驱逐组 `.thunkResolution`），建表前按拼写只留可能用得上的（`MQ`、`N`、`Tl`、`TL` 结尾与 `_OBJC_CLASS_$_` 开头）。不用那个镜像的符号索引：建 SwiftUI 的要好几秒，AppleMediaServicesUIKitInternal 的样本会从 0.25 秒涨到 10.9 秒。
- **opaque 描述符**：`resolveOpaqueTypeDescriptorOrigin` 对本镜像以外的地址经 `CacheImageLocator` 找到所在镜像、核对 `containsAddress`，在那里核实是 opaque 类型描述符，取导出名放进 `OpaqueTypeDescriptorOrigin.exportedSymbolName`。节点构造器只要有名字（bind 名或外镜像导出名）就走按名路径——symbolic reference 的索引只在本镜像的读取上下文里有效；没有导出名时 origin 本身答 `nil`。
- **持有镜像为什么不能只靠 `CacheImageLocator`**：locator 只看 `__TEXT`，而 cache 把所有镜像的 `__TEXT` 排成一段、数据另排一段，一个数据地址（metadata record、`$sytN`、ObjC 类）会被算到 `__TEXT` 那段最后一个镜像头上。所以 `foreignCacheImage(holding:)` 先问 locator 并核对 segment，不中再到本镜像的直接依赖及其 re-export 里按 segment 找（`DependencyImageResolver.image(holding:searchPaths:)`，思路同 MachOKitExtensions `BaseClassLocator` 的 `image(containingData:)`）——槽是 dyld 按这些库的导出填的。
- **同一份 cache 的校验**：根在归档 cache、依赖被搜索路径找到宿主 cache 时，两份 cache 的地址范围重叠，宿主那份镜像的 segment「包含」这个地址纯属巧合。`image(holding:among:sharingDyldCacheOf:)` 只认 `MachOTargetIdentifier.dyldCacheImage` 里主 cache UUID 与根相同的镜像。
- **常量 metadata**：`MetadataNaming.typeNode(forMetadataAt:addressSpace:in:owningImage:)` 对本镜像以外的地址，在持有镜像里先查导出名，再读 record。泛型类型特化出来的 record（编译器预特化的 `Box<Int>` 只有 `…ySiGMf` 这个 full metadata 符号，地址点上没有 `…N`）经描述符只读得出 `Box`，实参在 record 后面、这里不读，所以答 `nil`。找不到持有镜像时退回旧读法：cache 镜像的读取器能读整个 cache 的字节，struct 的 record 读得出，class 读不出。描述符字的 rebase 目标带最高位时改用 `Int(exactly:)` 答 `nil`，不再 trap。

### 节点

全部照 `_swift_buildDemanglingForMetadata` 的形状，用 `Node.createTransient` 构造，`.type` 包一层；形状由 `RuntimeBuiltTypeNodeTests` 拿真实 mangled name demangle 出的节点逐个对照。

- `namedByMetadataSymbol`：`typeNode(forMetadataSymbolNamed:)` 沿 `global → typeMetadata → type` 逐级取子节点，不做整棵树搜索。
- `function`：convention 决定 `functionType` / `noEscapeFunctionType` / `objCBlock` / `cFunctionPointer` / `thinFunctionType`；参数外面依次包 ownership、isolated、sending，`@autoclosure` 照运行时不留痕迹；只有一个不带 variadic、类型不是 tuple 的参数时直接写类型，否则包成 `tuple`；返回值与元组元素包在 `.type` 里；global actor、typed throws 的类型递归调 `typeNode(for:)`。
- `tuple`：`tuple(tupleElement(tupleElementName?, type)…)`，有标签的元素才带名字。
- `associatedType`：`dependentMemberType(type(<of>), dependentAssociatedTypeRef(identifier))`，只带成员名、不带协议——编译器在基类型只遵循一个声明该名字的协议时就这样 mangle（fixture 的 `…vpfi` 里是 `7ElementQz`），带上协议会印成 `A.Swift.AsyncSequence.Element`。
- `objCClass`：`objCClassTypeNode(forRuntimeName:in:)` 交给 `ObjCRuntimeNames.classNode(forRuntimeName:in:)`：先经 `NodeTypeNaming.swiftClassNode(fromRuntimeName:)` 认 Swift 类的 ObjC 名，再经 `SwiftClassObjectIndex` 认用 `@objc(Name)` 改过名的 Swift 类，都不是才是 `__C.<名字>`。

## 替代方案考量

- **MANGLED 建模 `swift_getTypeByMangledNameInContext*`，让副本照常被跟进**：要建模读内存字当整数（`ldr x8, [x1]`）、`asr`、带 `sxtw` 的寄存器加法、`orr` / `and` 打标记位，以及副本里的 `tbnz #63`、`ccmp; b.eq`；做完只是绕一圈回到「`x1` 指向 mangled name」这个已有路径早就会读的事实。否。
- **换成完整的模拟执行**：0032 的决策日志里用户已决定保留符号求值，见进度文档「已否决」一行。否。
- **函数类型先拼成 mangled 字符串再 demangle**：要处理 substitution 和 symbolic reference，参数又往往是 `.argument`、关联类型这类没有 mangling 的东西。直接拼节点，形状照运行时自己的 `_swift_buildDemanglingForMetadata`。否。
- **BINDMETA 对任何 bind 都接受 +8**：名义类型的 `…N` 本身是地址点，`$sSiN + 8` 指进 metadata 内部，读成 `Int` 就是真实但错误的类型。只认运行时 full metadata 那几个。否。
- **把 `.boundSymbol` 改成通用的数据符号值、删掉旧 case**：更整齐，但删公开 case 是破坏性改动，会把这次推进完整档；下游没人用，收益只是少一个 case。保留 `.boundSymbol` 给 opaque 描述符，新 case 只装新种类。否（见决策日志）。
- **global actor 垫片不认、留占位**：Arc 的 FUNC 那一批（64 → 42 的一部分）就读不出。垫片的形状由兼容库固定生成，按形状认、任何一环不符就不认，风险可控。否。
- **C1 在外镜像里用 symbolic reference 索引或重新拼声明节点**：symbolic reference 的索引只在本镜像的读取上下文里有效；重新拼声明要在别的镜像里复刻 `SymbolicDemangler` 的命名。导出名直接给出按名路径要的东西，0033 以来按名展开一直这样读。否。
- **拆成两份提案（第三方 app 各类 / cache 三类）**：cache 三类共用第 3、4 步的求值器改动（C3 的副本、C1 的单次查找回退），拆开要么重复要么排队；合起来 14 步加 3 个检查点，没超过约 20 步的拆分线。否。

## 影响

### 源码兼容性（source compatibility）

纯新增，但有五个公开枚举加 case：

- `ThunkTypeExpression` 加 5 个 case（`namedByMetadataSymbol(symbolName:)`、`function(_:)`、`associatedType(of:descriptor:)`、`tuple(_:)`、`objCClass(runtimeName:)`）与 3 个嵌套类型（`FunctionType`、`TupleElement`、`AssociatedTypeDescriptorReference`）。
- `ThunkCallee` 加 7 个 case 与 3 个嵌套枚举（`FunctionTypeMetadataEntryPoint`、`TupleTypeMetadataEntryPoint`、`TypeByMangledNameEntryPoint`）。
- `ThunkOperation` 加 2 个 case；`ThunkTypeEvaluator.Value` 加 2 个 case（`boundDataSymbol(_:addend:)`、`availabilityCheckResult(_:)`）。
- 对这些枚举做穷尽 `switch` 的调用点会编不过。本库内的（`ThunkRegisterTracker`、`AccessorThunkAnalyzer`、求值器、节点构造器）随本次改了；在 RuntimeViewer、MachOKitUI、swift-decompiler、REAgent、HopperDecompiler、MachOViewer 里搜 `ThunkCallee`、`ThunkTypeExpression`、`ThunkOperation`、`ThunkEvaluationEnvironment`、`ThunkTypeEvaluator`、`import SwiftThunkAnalysis`，没有使用。
- `ThunkEvaluationEnvironment` 加 6 个协议要求，全部带答 `nil` 的默认实现，已有遵循者不用改。
- 新增公开值类型 `ThunkBoundDataSymbol`（含 `Kind` 与公开的 `init(name:kind:)`）。
- 没有删除或改名。其余新增（`RuntimeHelperShapes`、`ProtocolRequirementDescriptorIndex`、`MachOThunkEnvironment` 与 `DependencyImageResolver` 的新方法、`ObjCRuntimeNames.classRuntimeNamesByClassObjectOffset(in:)` 等）是 `package` 或 internal，不算公开 API。

### ABI 兼容性（条件项）

不适用 —— 本库以 SPM 源码分发，使用方每次重新编译。

### 下游影响

- **依赖**：MachOKitExtensions 下限 3.7.1 → 3.7.2，只在功能分支上抬，随功能分支合进 `next`（`next` 上有别的会话先合进来、还没推送的修复）。使用方随本库升级时一同解析到 3.7.2。
- **本仓库**：`SwiftThunkAnalysis` 与它的测试；`SwiftObjCInterop` 多一个 package 函数；`SwiftDeclarationRendering`、`SwiftPrinting` 代码不变，但经它们出来的 dump / interface 文本会变。
- **输出变化**：第三方 app、扩展与 cache 框架里原先的 `accessor function at N` 变成具体类型（函数类型、元组、`A.Element`、`__C` 类等），有版本检查的带两支的分支注释。另有几类原来「读出」的行变了，都对着机器码判读过：Eudic、Eudb_en_free、LightPeek_en、SimSlim、vphone-launchpad、Codepoint、LinearMouse、Rex 的旧读法把一支的类型印成不带条件的类型或自相矛盾的「always:」，现在是带条件的两支；Photos 两处、AgenticFeedbackUI 一处原来同样是满足支被印成无条件类型，现在留占位（检查函数无名，见非目标）；NotesUI 一行 `@objc static func shared()` 丢了 `@objc`，原来的 `@objc` 是解码读过函数结尾碰巧得来的（第 12a 步，已裁决清单 A112）。Apple 框架的渲染 A/B（归档 cache、模拟器独立文件、`MachOImage`）84 对逐字节相同。
- **性能**：形状识别只对本镜像里没名字的地址做，先读 12 条预筛；自审时实测识别的嵌套深度最多 2、耗时不到渲染的 1%（已裁决清单 A114）。别的 cache 镜像用导出名表而不建符号索引，避免了 AppleMediaServicesUIKitInternal 那种从 0.25 秒涨到 10.9 秒的开销。
- **RuntimeViewer**：离线模式读 `MachOFile`，直接受益；进程内模式不受影响。随本库升级，不需要改代码。
- **MachOKitExtensions**：本提案不改它；依赖它的 3.7.1（lazy bind）与 3.7.2（rebase opcode）两个修复。

### 文档与示例

- `AccessorThunkResolutionExplained.md`：新一节「在运行时拼类型的 thunk」（每类的真实样本、判据与答 `nil` 的情况、普查前后的数字）；「已知降级」改写：「外镜像的 opaque 描述符」改为「外镜像没有导出名」，补上版本检查有一支读不出、noncopyable 标志槽为 0、app 内嵌框架、本提案的非目标各一行；代码地图与「验证与怎么信它」同步。
- `OpaqueTypeResolutionProgress.md`：本批进度与样本行。
- `Modules/SwiftThunkAnalysis.md` 与类型文档（`AccessorThunkAnalyzer.md`、`AccessorThunkReader.md`、`CapstoneThunkDecoder.md`）、`Modules/SwiftObjCInterop/ObjCClassHierarchy.md`：能力表、解码契约、形状识别、新的 package 函数。
- `FixtureTestingAndContinuousIntegration.md`：剥符号副本要有自己的身份一节；`ReviewAdjudications.md`：A112–A114；`ProjectEvolutionLog.md` 记一节；`Glossary.md` 登记 runtime helper copy（编译器放进每个镜像的运行时 helper 本地副本）；`Documentations/README.md` 与 `Evolutions/README.md` 的条目。
- `swift-section` 的 CLI 与插件 skill 不变（没有新 flag）；插件 skill 里没有写到 `accessor function at`。

## API 演进与废弃策略

- 没有被替代的旧 API。`ThunkTypeEvaluator.Value.boundSymbol` 保留，含义不变（opaque 类型描述符）；新的数据符号走 `.boundDataSymbol(_:addend:)`。
- `MetadataNaming.typeNode(forMetadataAt:addressSpace:in:owningImage:)` 的新参数带默认值 `nil`，已有调用点不用改（package 级）。
- 本库下一次发版升 minor。MachOKitExtensions 不需要为本提案再发版（3.7.1、3.7.2 已发布）。

## 落地步骤

**前置条件 P0（不在本提案）**：MachOKitExtensions 的 lazy bind 修复发 3.7.1，本库下限已抬到 3.7.1。以下验收数字都按它之后的状态算；所有命令在 Ultra 上、经 `queued-build`、带 agent 专属 scratch 与 `SWIFT_FIXTURE_CACHE`，`--filter` 都同时写 `--skip IntegrationTests`。

**前置条件 P1（不在本提案，实现中加的）**：MachOKitExtensions 补读没有链式 fixup 的文件的 rebase opcode（`resolveRebase(fileOffset:)` 对 opcode rebase 的槽答出与链式 fixup 同含义的偏移），发 3.7.2，本库下限抬到 3.7.2。C2 与 C3 的第三方数字按它之后的状态算（LinearMouse 2422908 的 46 处、Ducky 2 处、UTM 1 处的一部分预期读出）。

1. **复现回路：现编 fixture 与普查脚本** —— 改动地图第 22、23 行 —— **已完成**
   - 依赖：P0
   - 行为：`probeBuildsForMacOS15WithOptimization`；`strippedCopyCarriesNoLocalRuntimeHelperSymbol`；`unstrippedProbeReadsTheSixConcreteFieldsToday`（守住现状）；其余每个字段一条，包在 `withKnownIssue` 里；`concreteFieldsMatchTheRuntime`（`InProcessAccessorFunctionResolution` 对照，只对已读出的字段）；脚本 `survey.py --corpus third-party|cache|system --cli <路径>` 输出每个二进制的占位数与合计，`--compare <旧结果>` 输出差异
   - 验收：`queued-build swift test --filter RuntimeBuiltThunkFixtureTests --skip IntegrationTests` → 退出码 0，已知问题数 = 未读出的字段数；用 `next` 的 release CLI 跑三个语料 → 第三方 992 左右（1079 减 lazy bind 的 87）、cache 48、系统 0，二进制个数 247 / 270 与普查一致，结果文件存作基线
   - 证据：（Ultra，macOS 27.2）`swift test --filter RuntimeBuiltThunkFixtureTests --skip IntegrationTests` 退出码 0：`Test run with 13 tests in 1 suite passed … with 20 known issues`——20 = 剥符号版 6 个具体字段 + 其余 7 个字段 × 两版，正是未读出的字段数；`test_survey.py` 在 Python 3.14 与 3.9 下都通过。`survey.py --list` 列出第三方 133 + 系统 114 = 247、cache 270，与上次普查的清单逐行相同。用 `next` 的 release CLI（MachOKitExtensions 3.7.1）跑三个语料，退出码 0：第三方 1051 处（44 个二进制）、系统 0、cache 231 处（44 个镜像，3 个镜像在 cache 里找不到、与上次相同）。数字与预期（992、48）不同，原因已查明，见决策日志 2026-12-09「重定基线」；基线存于 Ultra `/Volumes/DerivedData/Agents.noindex/claude/Survey/runtime-built-baseline/`，以后各步以它为准。
2. **重入（REENTRY）** —— 改动地图第 7、35 行 —— **已完成**
   - 依赖：步骤 1
   - 行为：`sameHelperReenteredWithOtherArgumentsIsFollowed`；`reentryWithIdenticalArgumentsIsRefusedAsRecursion`；`followDepthStopsAtFour`（门控样本测试 `pasteboardViewerLazyCacheChainReads` 挪到第 6 步，见决策日志）
   - 验收：单元测试通过；release CLI `interface` 对 Pasteboard Viewer、Luma、CleanShot X、Context、Ducky 与基线 `survey.py --compare` 没有退化。这几个 REENTRY thunk 的最里层还要 BINDMETA 与 FUNC，它们的下降（Pasteboard Viewer 4 → ≤ 3、Luma 57 → ≤ 56、CleanShot X 36 → ≤ 35、Context 119 → ≤ 117、Ducky 29 → ≤ 28）在第 6 步与 C1 验收
   - 证据：（Ultra）只提交测试时 `swift test --filter ThunkTypeEvaluatorTests --skip IntegrationTests` 退出码 1（`sameHelperReenteredWithOtherArgumentsIsFollowed`、`followDepthStopsAtFour` 失败）；加上实现后 `--filter SwiftThunkAnalysisTests` 退出码 0：`Test run with 153 tests in 28 suites passed … with 20 known issues`（已知问题数与第 1 步相同）。release CLI 渲染 Pasteboard Viewer、Luma、CleanShot X、Context，`survey.py --compare` 对基线：`placeholders 216 -> 216`，四份输出逐字节相同。反汇编确认链条现在走到最里层：Pasteboard Viewer 1420724 的 thunk → 0x1000229d4 → 0x10015ad98 → 0x1000229d4 → 0x1001456b0，最里层是 `ldr x8, [GOT $sytN]; add x1, x8, #8; mov w0, #0x64000000; bl swift_getFunctionTypeMetadata0`（Luma 0x9ae3a8 同形，flags `0x44000000`），要第 4–6 步才读得出
3. **剥了符号的 mangled-name 副本（MANGLED）** —— 第 4、9、14、23、24、26 行 —— **已完成**
   - 依赖：步骤 1
   - 行为：`strippedV2CopyIsRecognized`；`strippedCopiesOfAllFourSpellingsAreRecognized`；`copyPassingAGenericEnvironmentIsNotRecognized`；`copyCallingAnythingElseIsNotRecognized`；`recognitionDoesNotRecurseIntoItself`；fixture `strippedProbeReadsWhatTheUnstrippedProbeReads`（6 个具体字段）；`runtimeViewerMangledCopyReads`、`rexMangledCopyReads`（门控）
   - 验收：fixture 剥符号版 6 个具体字段 0 → 6；release CLI → RuntimeViewer 110 → ≤ 18、Rex 69 → ≤ 7、Reveal 54 → ≤ 48
   - 证据：（Ultra）只提交测试时 `--filter 'RuntimeHelperShapesTests|RuntimeBuiltThunkFixtureTests'` 退出码 1（识别、四种写法、递归与 fixture 6 个字段失败）；实现后 `swift test --filter SwiftThunkAnalysisTests --skip IntegrationTests` 退出码 0：`Test run with 161 tests in 30 suites passed … with 14 known issues`（20 − 6，正是剥符号版的 6 个具体字段），`runtimeViewerMangledCopyReads`、`rexMangledCopyReads` 实际运行并通过。release CLI 渲染四个二进制，`survey.py --compare` 对基线退出码 0：`placeholders 356 -> 189`；RuntimeViewer 110 → 18、Rex 69 → 1、Reveal 54 → 48、Paste 123 → 122，没有 regressed、没有 retyped。抽看读出的类型：`Synchronization.Mutex<RexSSH.Error?>`、`OSToolbox.Mutex<Swift.Task<(), Swift.Never>?>`。Paste 的代表样本 9365244 现在认得出两次副本，剩下卡在 `movk` 加 `swift_getFunctionTypeMetadata1`（第 5、6 步）。产物在 Ultra `/Volumes/DerivedData/Agents.noindex/claude/Survey/step3-mangled/`
4. **bind 来的数据符号（BINDMETA）** —— 第 3、5、7、14、17、24、27、35 行 —— **已完成**
   - 依赖：步骤 1
   - 行为：`boundTypeMetadataSymbolNamesItsType`；`fullMetadataSymbolNamesItsTypeOnlyAtPlusEight`；`nominalMetadataSymbolAtPlusEightIsUnknown`；`unclassifiedBindStaysUnknown`；`testOnABoundDataSymbolIsLeftToThePolicy`；`pasteMutexOfVoidReads`（门控）
   - 验收：单元测试通过；release CLI → RuntimeViewer ≤ 18 → ≤ 10、Rex ≤ 7 → ≤ 3、Pasteboard Viewer ≤ 3 → ≤ 2；第三方合计 ≤ 796
   - 证据：（Ultra）只提交测试与 API 桩时 `--filter 'ThunkTypeEvaluatorTests|BoundDataSymbolTests|ThirdPartyAppThunkSampleTests'` 退出码 1（24 个 issue；拒绝类测试在桩上本来就成立，留作守护）；实现后 `--filter SwiftThunkAnalysisTests` 退出码 0：`Test run with 172 tests in 31 suites passed … with 14 known issues`，`pasteMutexOfVoidReads` 实际运行并通过；四个源码扫描套件也通过。release CLI 渲染四个二进制，`survey.py --compare` 对基线退出码 0：`placeholders 306 -> 135`；RuntimeViewer 110 → 10、Rex 69 → 1、Paste 123 → 121、Pasteboard Viewer 4 → 3（估计 ≤ 2），没有 regressed、没有 retyped；Pasteboard Viewer 的 3 行 added 是新读出的那个 thunk 带出的「macOS 14.5 or later / before macOS 14.5」分支注释。Pasteboard Viewer 剩下的反汇编确认属于后面几步：1723260（两处）是 `movk` 加 dlsym 版 global actor 垫片（第 5、7 步），1420724 是重入链最里层的 `swift_getFunctionTypeMetadata0`（第 6 步）。产物在 Ultra `…/Survey/step4-bindmeta/`
5. **函数类型：表达式、节点与 `movk`** —— 第 1、2、3、7、8、10、17、28、35、37 行 —— **已完成**
   - 依赖：步骤 1
   - 行为：`movkMergesIntoAKnownImmediate`；`movkOnAnUnknownRegisterForgetsIt`；`functionNodeMatchesTheDemangledMangling`（`() -> ()`、`@Sendable () -> ()`、`@Sendable () async -> ()`、`(A) async throws -> Bool`、`@MainActor () -> ()`、`(inout String) -> ()`、`@convention(block) () -> ()` 各取 fixture 符号里的真实 mangled name，demangle 结果与构造的节点逐个对照）；`singleNonTupleParameterIsNotWrapped`；`unknownFlagBitAnswersNil`；`differentiableAnswersNil`；`noDerivativeParameterAnswersNil`；`invertedProtocolsAnswerNil`
   - 验收：`--filter 'RuntimeBuiltTypeNodeTests|CapstoneThunkDecoderTests|ThunkTypeEvaluatorTests'` 退出码 0（只有单元测试）
   - 证据：（Ultra）只提交测试与返回 `nil` 的桩时 `--filter 'RuntimeBuiltTypeNodeTests|CapstoneThunkDecoderTests|ThunkTypeEvaluatorTests|ThunkRegisterTrackerTests'` 退出码 1：`78 tests in 4 suites failed … with 25 issues`；实现后验收命令 `--filter 'RuntimeBuiltTypeNodeTests|CapstoneThunkDecoderTests|ThunkTypeEvaluatorTests'` 退出码 0（`74 tests in 3 suites passed`）；`--filter 'SwiftThunkAnalysisTests|ReaderKindCastScanTests|SymbolIndexStoreNamingScanTests|PrintFailureEventTests|CommentConstructionScanTests'` 退出码 0：`184 tests in 32 suites passed … with 14 known issues`（已知问题数不变），`functionNodeMatchesTheDemangledMangling` 7 个样本与 `extendedFunctionNodeMatchesTheDemangledMangling` 通过。ABI 层没动
6. **函数类型：定长与通用入口** —— 第 4、5、7、8、14、23、24、27、35 行 —— **已完成**
   - 依赖：步骤 3、4、5
   - 行为：`fixedArityEntryReadsParametersFromRegisters`；`generalEntryReadsParametersFromTheStackBuffer`；`parameterFlagsAreReadFromTheConstantArray`；`unreadableParameterFlagsAnswerNil`；fixture `asyncHandlerField`（泛型）；`pasteboardViewerLazyCacheChainReads`（门控，从第 2 步挪来：重入链最里层的 `() -> ()`）；`pasteFunctionTypeReads`（门控，Paste:11025612）
   - 验收：fixture 对应用例去掉已知问题后通过、对照测试一致；release CLI → Paste、Context、Luma 各自下降，`survey.py --compare` 显示的变化全是占位变成具体类型（global actor 与 Extended 那部分在第 7 步，精确目标在 C1）
   - 证据：（Ultra）只提交测试与桩时 `--filter 'ThunkTypeEvaluatorTests|BoundDataSymbolTests|RuntimeBuiltThunkFixtureTests|ThirdPartyAppThunkSampleTests'` 退出码 1：`76 tests in 4 suites failed … with 27 issues (including 12 known issues)`；实现后 `--filter SwiftThunkAnalysisTests` 退出码 0：`191 tests in 32 suites passed … with 12 known issues`（少的 2 个是 `asyncHandlerField` 两版），`pasteboardViewerLazyCacheChainReads`（读成 `Swift.AsyncStream<@Sendable () async -> ()>.Continuation?`）与 `pasteFunctionTypeReads` 实际运行并通过；四个源码扫描套件通过。release CLI 渲染六个二进制，`survey.py --compare` 对基线退出码 0：`placeholders 368 -> 143`；Paste 123 → 57、Context 119 → 53、Luma 57 → 8、CleanShot X 36 → 15、Ducky 29 → 8、Pasteboard Viewer 4 → 2，都好于估计，没有 regressed、没有 retyped。抽看：`var busyCallback: (@Sendable (_: Swift.Int) -> Swift.Bool)?`、`let migrate: @Sendable (_: GRDB.Database) throws -> ()`、`case custom(@Sendable (Foundation.Date, any Swift.Encoder) throws -> ())`。产物在 Ultra `…/Survey/step6-function/`
7. **函数类型：global actor、Extended、回部署与垫片** —— 第 4、5、7、9、14、23、24、26、27、35 行 —— **已完成**
   - 依赖：步骤 6
   - 行为：`globalActorEntryBuildsAGlobalActorFunctionType`；`extendedEntryReadsIsolationAndThrownError`；`backDeployHelperTakesTheExtendedArm`；`globalActorShimIsRecognizedByItsDlsymName`；`shimWithAnotherNameIsNotRecognized`；fixture 新增泛型字段 `mainActorHandler: Mutex<(@MainActor (Element) -> Void)?>` 与它的用例 `mainActorHandlerField`；`pasteExtendedBackDeployReads`（Paste:2421684）、`arcGlobalActorShimReads`（Arc:11670572）（门控）
   - 验收：单元测试与 fixture 通过；release CLI 见 C1
   - 证据：（Ultra）只提交测试与桩时退出码 1；实现后 `--filter 'SwiftThunkAnalysisTests|ConstructedThunkOracleTests|ControlCenterOutlinedThunkTests|OutlinedAccessorThunkFixtureTests'` 退出码 0：`204 tests in 33 suites passed … with 12 known issues`；`pasteExtendedBackDeployReads`（读成 `nonisolated(nonsending) (PasteLicensingAppStore.Offer.Request) async -> PasteLicensingAppStore.Offer.Resolution`）、`arcGlobalActorShimReads`、`pasteboardViewerGlobalActorShimReads`（都读成 `@Swift.MainActor @Sendable (SwiftUIIntrospect.IntrospectionPlatformViewController) -> A?`，与 swiftui-introspect 源码一致）实际运行并通过；fixture `mainActorHandlerField` 两版读成 `Mutex<Optional<@Swift.MainActor (A) -> ()>>`。release CLI 渲染九个二进制，`survey.py --compare` 对基线退出码 0：`placeholders 501 -> 181`；Paste 50、Arc 42、Luma 2、HapiGo 14、Peekaboo 2、Pasteboard Viewer 0、CleanShot X 12、Ducky 8、Context 51，没有 regressed、没有 retyped。Context 离 C1 的 ≤ 27 还差：反汇编归类为 27 行 ASSOC（第 8 步）、20 行卡在开头是 `mov x8, x0` 的剥符号副本（第 3 步的判据没收，见第 7a 步）、4 行一个未知的 lazy-cache helper。产物在 Ultra `…/Survey/step7-function-extended/`

7a. **剥了符号的副本：先把缓存参数拷进别的寄存器的写法（修复）** —— 第 9、24、26 行 —— **已完成**
   - 依赖：步骤 3
   - 行为：`strippedCopyAliasingTheCacheArgumentIsRecognized`（`mov x8, x0` 之后从 `[x0]` 或 `[x8]` 读缓存字，按 Context 的真实指令转写）；`aliasOverwrittenBeforeTheLoadIsNotRecognized`；`contextAliasingCopyReads`（门控，Context 0x10049faec 所在的 thunk）
   - 验收：单元测试通过；release CLI 渲染 Context，对基线 `survey.py --compare` 没有退化，Context 51 → ≤ 31
   - 证据：（Ultra）只提交测试时 `--filter 'RuntimeHelperShapesTests|ThirdPartyAppThunkSampleTests'` 退出码 1（7 处失败：别名两例、签名一例、Context 门控）；实现后 `--filter 'SwiftThunkAnalysisTests|ConstructedThunkOracleTests'` 退出码 0：`207 tests in 33 suites passed … with 12 known issues`；`contextAliasingCopyReads`（Context 9639648，`DefaultNetworkImageLoader.data` 读成 `(Foundation.URL) async throws -> (Foundation.Data, __C.NSURLResponse)`，与 NetworkImage 源码一致）实际运行并通过。release CLI 渲染四个二进制，`survey.py --compare` 对基线退出码 0：`placeholders 421 -> 82`；Context 51 → 27、RuntimeViewer 10 → 4、Paste 50 与 Rex 1 不变，没有 regressed、没有 retyped。产物在 Ultra `…/Survey/step7a-aliasing-copy/`
C1. **检查点：函数类型读全** —— 依赖：步骤 2–7、7a —— **已完成（合计差 2 处，见证据与决策日志）**
   - 验收：release CLI 跑第三方语料 → 合计 ≤ 379；Paste ≤ 50、Context ≤ 27、Luma ≤ 2、HapiGo ≤ 14、Peekaboo ≤ 2、Arc ≤ 42；`survey.py --compare` 列出的变化里没有「原来读出、现在占位」或「原来读出、现在换了类型」的（有就逐条核对）；`ConstructedThunkOracleTests` 通过
   - 证据：（Ultra）第一次（`f7770631`）：`--filter 'SwiftThunkAnalysisTests|ConstructedThunkOracleTests|ControlCenterOutlinedThunkTests|OutlinedAccessorThunkFixtureTests'` 退出码 0（207 个测试、12 个已知问题）；`survey.py --corpus third-party` 对基线：1051 → 386，点名六个全部达标，但比预估多 7 处（Ducky 预估 1 实测 8、Telegram 与 UTM 各多 1、Rex 少 2），且有 17 行 retyped（Eudb_en_free、LightPeek_en、Eudic、SimSlim、vphone-launchpad）。按修复步骤处理：17 行逐个对着机器码判读，新读法全对——Eudic 的 `0x1003a6a88`（macOS 13.0：满足支 `ModifiedContent<A, _SafeAreaRegionsIgnoringLayout>`，经 `$s7SwiftUI30_SafeAreaRegionsIgnoringLayoutVN` 的 GOT 槽）与 `0x1003a66ec`（macOS 11.0：满足支经剥符号副本得 `ModifiedContent<Button<…>, _EnvironmentKeyWritingModifier<ControlSize>>`），SimSlim 的 `0x10004a030`（macOS 14.5：满足支 `LimitedAvailabilityToolbarContent`，不满足支 `TupleToolbarContent<()>`，与 SDK 里 `ToolbarContentBuilder.buildLimitedAvailability` 的实现逐字一致）；旧读法是满足支读不出、只剩不满足支被印成不带条件的 typealias（见第 7b 步）。Ducky 多出的 5 处是剥符号 V1 副本的慢路径放在 `ret` 之后、往回 `b` 到共用收尾，解码器没在那里结束函数、读进了下一个函数，修在解码器的函数边界（`aBackwardBranchEndsTheFunction`、`versionOneCopyDecodedFromItsMachineCodeIsRecognized`、门控 `duckyVersionOneCopyReads`；只提交测试时退出码 1）。修后（`0d4f55a9`）同一组测试退出码 0（211 个测试、12 个已知问题），第三方 1051 → 381；Paste 50、Context 27、Luma 2、HapiGo 14、Peekaboo 2、Arc 42。剩下比预估多的 2 处都在第 2–7a 步之外：Ducky 2 处是本镜像常量 metadata 的描述符指针要经 `LC_DYLD_INFO` 的 rebase opcode 才解得出（MachOKitExtensions 不解）；Telegram 1 处是 accessor 在 app 内嵌的 `SharedCore.framework`，默认搜索路径推不出（加 `--dependency-search-path` 实测读成 `(@Sendable (_: WalletAuthorizationRequest) async throws -> PasscodeSession)?`）；UTM 1 处同样卡在 rebase opcode，另被误认了一次版本检查（第 11 步）；Ducky 另 1 处是 ASSOC（第 8 步）。Keyboard Cowboy 偶尔出现 2 行 retyped，是与本提案无关的不确定输出（见后续项）。产物在 Ultra `…/Survey/c1-function/` 与 `…/Survey/c1-function-fix/`
7b. **版本检查有一支读不出时整个 thunk 留占位（修复）** —— 改动地图第 13、24、30、40 行（`AccessorThunkReader` 与测试） —— **已完成**
   - 依赖：C1
   - 行为：`availabilityCheckWithAnUnreadableSatisfiedArmAnswersNothing`；`availabilityCheckWithAnUnreadableFallbackArmAnswersNothing`；`availabilityCheckWithBothArmsReadAnswersBoth`（守护）；`thunkWithoutAvailabilityCheckIsUnaffected`（守护）
   - 验收：单元测试通过；release CLI 跑第三方语料，对 C1 修复后的结果 `survey.py --compare`：新出现的占位（regressed）每一行都对应一个有版本检查、且有一支读不出的 thunk，逐条列出；其余没有变化
   - 证据：（Ultra）只提交测试时 `--filter 'AvailabilityArmCompletenessTests|ThirdPartyAppThunkSampleTests'` 退出码 1（四条「答空」断言红、两条守护测试绿）；实现后 `--filter 'SwiftThunkAnalysisTests|ConstructedThunkOracleTests|ControlCenterOutlinedThunkTests|OutlinedAccessorThunkFixtureTests'` 退出码 0：`216 tests in 34 suites passed … with 12 known issues`，门控 `eudicVersionCheckedThunkReadsBothArms`（Eudic 0x1003a6a88 两支全文）通过；`SwiftDumpTests`、`SwiftInterfaceTests` 的快照没变。第三方语料对 C1 修复后的结果：381 → 389，只有 Mist、Codepoint、LinearMouse 变了、没有 retyped；新出现的 8 处来自 4 个 thunk（Mist 0x9858c、Codepoint 0xd2624 与 0xd2654、LinearMouse 0x1f9c9c），都是回退支 `ldr q0, [sp]; fmov x0, d0`（原样返回 owner 的 `A`）读不出——旧输出把满足支印成不带条件的 typealias，或印出「always:」配「macOS 13.0 or later:」的矛盾注释。系统语料 0 → 23：14 个 widget 扩展各一个同形 thunk（满足支是 WidgetKit 的 `_contentMarginsDisabled` / `_containerBackgroundRemovable`）。两者都等 `fmov`，见第 7c 步。产物在 Ultra `…/Survey/step7b-partial-arms/` 与 `…-system/`
7c. **`fmov` 在通用寄存器与 SIMD 寄存器之间搬运（从第 13 步提前）** —— 第 1、2、7、10、24、35、37 行 —— **已完成**
   - 依赖：7b
   - 行为：`fmovMovesTheLowSIMDWordIntoAGeneralRegister`；`fmovIntoASIMDRegisterForgetsTheHighWord`；`mistWindowResizabilityThunkReads`（门控，Mist 0x9858c：两支都读出）；`widgetContentMarginsThunkReads`（门控，系统 widget 扩展之一）
   - 验收：单元测试通过；release CLI 跑系统语料 → 23 → 0；跑第三方语料，对第 7b 步的结果 `survey.py --compare`：Mist、Codepoint、LinearMouse 那 8 处读出、带两支的分支注释，没有 regressed / retyped
   - 证据：（Ultra）只提交测试与桩时 `--filter 'CapstoneThunkDecoderTests|ThunkTypeEvaluatorTests|ThirdPartyAppThunkSampleTests'` 退出码 1（10 个问题）；实现后 `--filter 'SwiftThunkAnalysisTests|ConstructedThunkOracleTests|ControlCenterOutlinedThunkTests|OutlinedAccessorThunkFixtureTests'` 退出码 0：`223 tests in 34 suites passed … with 12 known issues`，门控 `mistWindowResizabilityThunkReads`、`widgetContentMarginsThunkReads`（Tips 的 widget 扩展，按 `LC_UUID` 门控）实际运行并通过；`SwiftDumpTests`、`SwiftInterfaceTests` 退出码 0、快照没变。系统语料对第 7b 步：`placeholders 23 -> 0`（14 个 widget 扩展全部读出）；第三方：389 → 381（Codepoint 3 → 0、LinearMouse 94 → 90、Mist 1 → 0），regressed 与 retyped 都是 0。抽看：Mist 的 macOS 13.0 那支多一层 `ModifiedContent<…, TransformSceneListModifier>`；FindMy 是 Mac Catalyst，检查读成 iOS 17.0，与 WidgetKit 的 `if #available(iOS 17.0, …, macOS 14.0, *)` 一致。产物在 Ultra `…/Survey/step7c-fmov/` 与 `…/step7c-fmov-system/`
8. **关联类型（ASSOC）** —— 第 3、4、6、7、14、17、23、24、28、35 行 —— **已完成**
   - 依赖：C1
   - 行为：`associatedTypeWitnessOfAnArgumentNamesItsMember`；`nestedAssociatedTypeNamesItsMember`；`concreteConformingTypeAnswersNil`；`requirementBaseOfAnotherProtocolAnswersNil`；`inImageDescriptorIsNamedByItsSymbol`；`associatedConformanceWitnessYieldsAWitnessTable`；`associatedTypeNodeMatchesTheDemangledMangling`；fixture `sequenceHolderHandlerField`；`revealAssociatedFunctionTypeReads`（门控，Reveal:2673868）
   - 验收：fixture 的 `handler` 读成 `Mutex<((A.Element) -> ())?>`；release CLI → Paste ≤ 25、Arc ≤ 17、Reveal ≤ 18、Karabiner-Elements ≤ 2、LyricsX ≤ 17、Context ≤ 4；合计 ≤ 211
   - 证据：（Ultra）只提交测试与桩时 `--filter 'ThunkTypeEvaluatorTests|RuntimeBuiltTypeNodeTests|RuntimeBuiltThunkFixtureTests|ThirdPartyAppThunkSampleTests'` 退出码 1（`102 tests in 4 suites failed … 23 issues (including 10 known issues)`）；实现后 `--filter 'SwiftThunkAnalysisTests|ConstructedThunkOracleTests|ControlCenterOutlinedThunkTests|OutlinedAccessorThunkFixtureTests'` 退出码 0：`232 tests in 34 suites passed … with 10 known issues`（少的 2 个是 `sequenceHolderHandlerField` 两版，读成 `Synchronization.Mutex<Swift.Optional<(A.Element) -> ()>>`），门控 `revealAssociatedFunctionTypeReads`（读成 `@Sendable (A.Element, A.Element) async throws -> A.Element`）实际运行并通过。第三方语料对第 7c 步：`placeholders 381 -> 203`（预估 ≤ 211）；Paste 23、Arc 15、Reveal 16、Karabiner-Elements 0、LyricsX 15、Context 4，全部达标，另 Karabiner-EventViewer 22 → 0；regressed 与 retyped 都是 0。抽看与 swift-async-algorithms 源码一致：`case pending(@Sendable () -> sending A.AsyncIterator)`。产物在 Ultra `…/Survey/step8-associated/`
9. **元组（TUPLE）** —— 第 3、4、7、8、14、17、23、24、28、35 行 —— **已完成**
   - 依赖：C1
   - 行为：`tupleOfTwoReadsElementsFromRegisters`；`tupleOfThreeReadsElementsFromRegisters`；`labelsStringSplitsIntoLabels`；`labelCountMismatchAnswersNil`；`generalTupleEntryReadsTheElementBuffer`；`nonConstantLabelsAnswerNil`；fixture `pairField`、`tupleOfThreeField`、`unitAndElementField`；`linearMouseTupleViewReads`（门控，LinearMouse:2422908）
   - 验收：fixture 三个泛型元组字段读出；release CLI → LinearMouse 90 → 0、Paste ≤ 3、Arc ≤ 2、RuntimeViewer → 0；合计 ≤ 47
   - 证据：（Ultra）只提交测试与桩时 `--filter 'ThunkTypeEvaluatorTests|RuntimeBuiltTypeNodeTests|RuntimeBuiltThunkFixtureTests|ThirdPartyAppThunkSampleTests'` 退出码 1（`111 tests failed … 31 issues`）；实现后 `--filter 'SwiftThunkAnalysisTests|ConstructedThunkOracleTests|ControlCenterOutlinedThunkTests|OutlinedAccessorThunkFixtureTests'` 退出码 0：`242 tests in 34 suites passed … with 5 known issues`（fixture 的 `objectClosureField`、`objectsByElementField` 两版各 1，加 LinearMouse 2422908 的 1 个），`pairField`、`tupleOfThreeField`、`unitAndElementField` 两版通过，门控 `linearMouseTupleViewReads`（2423332，两支全文）通过；四个源码扫描套件通过。第三方语料对第 8 步：`placeholders 203 -> 85`，regressed 与 retyped 都是 0；Paste 1、Arc 0、LyricsX 0、Reveal 1、Context 2、RuntimeViewer 1、LinearMouse 46。抽看：`(childChannelSetup: A, configuration: HummingbirdCore.ServerConfiguration, onServerRunning: (@Sendable (_: any NIOCore.Channel) async -> ())?)`、`[(_: Swift.Result<(), any Swift.Error>) -> ()]`。LinearMouse 没到 0：剩下 46 处全是 2422908，两支都已求出 `TupleView<(A, ModifiedContent<B, 常量 metadata 0x100372278>)>`，卡在这个本镜像常量 metadata（`SettingsDescriptionViewModifier`）的描述符指针要经 `LC_DYLD_INFO` 的 rebase opcode 才解得出（见后续项）；门控 `linearMouseTupleViewWithAConstantElementEvaluates` 把全文读取记为已知问题。RuntimeViewer 没到 0：剩下的 5297800 是 `swift_getAssociatedTypeWitness`，两个关联类型描述符在本镜像、符号被剥，按第 8 步的规则不认。产物在 Ultra `…/Survey/step9-tuple/`
10. **ObjC 类（OBJC）** —— 第 3、4、5、7、14、17、18、20、23、24、27、28、35 行 —— **已完成**
    - 依赖：C1
    - 行为：`classReferenceBoundToObjCClassNamesItUnderC`；`objcOptSelfPassesTheClassThrough`；`swiftClassRuntimeNameGoesThroughSwiftClassNode`；`classReferenceRebasedIntoTheImageNamesItsRuntimeName`；fixture `objectClosureField`；`cleanShotObjCClassReads`（门控，CleanShot X:5328432）
    - 验收：release CLI → HapiGo 14 → 0、CleanShot X 12 → 0；合计 ≤ 18
    - 证据：（Ultra）只提交测试与桩时 `--filter 'ThunkTypeEvaluatorTests|RuntimeBuiltTypeNodeTests|BoundDataSymbolTests|RuntimeBuiltThunkFixtureTests|ThirdPartyAppThunkSampleTests'` 退出码 1（`127 tests in 5 suites failed … with 21 issues`）；实现后（MachOKitExtensions 3.7.1）`--filter 'SwiftThunkAnalysisTests|ConstructedThunkOracleTests|ControlCenterOutlinedThunkTests|OutlinedAccessorThunkFixtureTests|ReaderKindCastScanTests'` 退出码 0，已知问题只剩 LinearMouse 2422908；第三方语料对第 9 步 `placeholders 85 -> 56`，CleanShot X 12 → 0、HapiGo 14 → 0，regressed 与 retyped 都是 0。抬到 3.7.2（P1）之后同一组测试退出码 0：`249 tests in 34 suites passed`、没有已知问题（`linearMouseTupleViewWithAConstantElementEvaluates` 改成直接断言两支全文），`cleanShotObjCClassReads`、`objectClosureField`、`objectsByElementField` 两版通过；第三方语料对 3.7.1 的结果 `placeholders 56 -> 8`，regressed 与 retyped 都是 0，剩 Context 2、SwiftUI Companion 2、Ducky 1、RuntimeViewer 1、Telegram 1、UTM 1。抽看：`var httpResponseHandler: (queue: __C.OS_dispatch_queue, handler: @Sendable (__C.NSHTTPURLResponse, @escaping @Sendable (_: Alamofire.Request.ResponseDisposition) -> ()) -> ())?`、`let provider: @Swift.MainActor () async throws -> __C.NSXPCConnection`。产物在 Ultra `…/Survey/step10-objc/` 与 `…/step10-objc-372/`
11. **拆开的版本检查与转跳 thunk（VERSION）** —— 第 11、24、36 行 —— **已完成**
    - 依赖：C1
    - 行为：`callThatIsNotAVersionCheckIsNotRecognizedAsOne`（`availabilityCallSite` 要求 platform 是已知的 Mach-O 平台值、被调函数不是已认出的运行时入口；UTM 592884 曾把 `mov w0, #0x74000000; mov x1, #0; mov x2, #0; mov x3, #0; bl` 认成版本检查，能印出 `platform 1946157056 0.0 or later` 这种假条件）；`checkSplitThreeAndOneIsRecognized`；`checkSplitOneAndThreeIsRecognized`；`splitImmediatesOutOfOrderAreNotRecognized`；`thunkThatOnlyBranchesToAnotherThunkReadsThatThunk`；`branchChainLongerThanTwoIsNotFollowed`；`rexSplitCheckReads`（Rex:31028）、`linearMouseBranchOnlyThunkReads`（门控）
    - 验收：release CLI → Rex 2 → ≤ 1，Rex 那个 thunk 带一组分支注释；`linearMouseBranchOnlyThunkReads` 在基线上已经通过（lazy bind 修好后那个转跳 thunk 自己读出了），留作守护测试
    - 证据：（Ultra）只提交测试时 `--filter 'AccessorThunkAnalyzerTests|ThirdPartyAppThunkSampleTests'` 退出码 1（新测试全部失败，31 个 issue）；实现后 `--filter 'SwiftThunkAnalysisTests|ConstructedThunkOracleTests|ControlCenterOutlinedThunkTests|OutlinedAccessorThunkFixtureTests'` 退出码 0：`258 tests in 34 suites passed`，门控 `rexSplitCheckReads`、`linearMouseBranchOnlyThunkReads`、`utmFunctionTypeCallIsNotAVersionCheck` 实际运行并通过。第三方语料对第 10 步（3.7.2）：`placeholders 8 -> 7`（UTM 1 → 0，读成 `@Swift.MainActor @Sendable () async -> ()`）；系统语料 0 → 0。9 行 retyped 逐条判读：LinearMouse 4 行、Rex 3 行原来是「always:」的无条件类型，现在是「macOS 11.0 / 26.0 or later:」两支——原读法错（有版本检查却被当成无条件，求值器跟进了检查函数体本身，带 `conditionalBranchNotModelled("b.ne")` 限制）；Codepoint 少一行「always:」、多一组 macOS 13.0 分支，同理；Keyboard Cowboy 2 行是已知的不确定输出。Rex 的 `RexDiagnostics.ActionsToolbarContent.Body` 现在是「macOS 14.5 or later: …LimitedAvailabilityToolbarContent? … / before macOS 14.5: …TupleToolbarContent<()>? …」。与提案描述不符的一处：LinearMouse 0x1001fa340 在基线上并没有正确读出（读成不带条件的满足支），`linearMouseBranchOnlyThunkReads` 在基线上是红的，本步才修好；Rex 31028 同样。产物在 Ultra `…/Survey/step11-version/` 与 `…-system/`

C2. **检查点：第三方 app** —— 依赖：步骤 8–11 —— **已完成**
   - 验收：release CLI 跑第三方语料 → 合计 1051 → ≤ 17，剩下的逐个列出并归到「没走完」或「解码不了」；`survey.py --compare` 没有「读出变占位」或「换了类型」
   - 证据：（Ultra，第 11 步之后的 release CLI，MachOKitExtensions 3.7.2）`survey.py --output-directory …/step11-version --compare …/runtime-built-baseline`：`placeholders 1051 -> 7`，没有 regressed。retyped 出现在 8 个二进制，都是已经逐条对着机器码判过的纠正：Eudic、Eudb_en_free、LightPeek_en、SimSlim、vphone-launchpad（C1 时判读，原读法把旧系统的那支当成当前平台的类型）；Codepoint、LinearMouse、Rex（第 7b、11 步，原读法是自相矛盾的「always:」或不带条件的满足支）。剩下 7 处逐个归类：SwiftUI Companion 2 处（3717741464、3717741992）解码不了；Telegram 1 处（62453744）是 accessor 在 app 内嵌的 `SharedCore.framework`、默认搜索路径推不出（后续项；给 `--dependency-search-path` 能读出）；Ducky 1063580、Context 8618280 与 8709528、RuntimeViewer 5297800 共 4 处是关联类型描述符在本镜像、符号被剥（swift-sharing 等静态链进来又剥了符号；`x4` 落在协议描述符要求表里种类为关联类型的那一项，`x3` 正好是要求表起点减 8），第 8 步只认有名字的描述符——这是第 8 步的设计缺口，加第 8a 步处理
8a. **关联类型：从协议描述符的结构认出剥了符号的描述符（修复）** —— 改动地图第 6、14、15、18、23、24、29 行（`ProtocolDescriptorSymbols`、`MachOThunkEnvironment`、`ProtocolRequirementDescriptorIndex` 与测试） —— **已完成**
   - 依赖：步骤 8、C2；在第 12 步之后做（两步都改 `MachOThunkEnvironment`）
   - 行为：`strippedAssociatedTypeDescriptorIsRecognizedByItsProtocolRequirement`（`x4` 落在本镜像某协议描述符要求表里种类为关联类型的一项、`x3` 是同一张表的要求基址时，按协议描述符的上下文名与它的关联类型名表命名）；`addressInsideARequirementOfAnotherKindIsNotRecognized`；`requirementBaseOfAnotherProtocolStaysUnrecognized`；`duckySharedReaderKeyValueReads`（门控，Ducky 1063580，期望 `@Sendable () -> A.Value`）；`contextReferenceValueReads`（门控，Context 8618280，期望 `@Sendable (A.Value) -> B`）
   - 验收：单元测试通过；release CLI 跑第三方语料，对第 11 步的结果 `survey.py --compare`：Ducky 1 → 0、Context 2 → 0，RuntimeViewer 5297800 读出或说明卡在后面那个剥了符号的泛型 accessor；没有 regressed / retyped
   - 证据：（Ultra）只提交测试与桩时 `--filter 'StrippedProtocolDescriptorTests|RuntimeBuiltThunkFixtureTests|ThirdPartyAppThunkSampleTests'` 退出码 1（45 个测试、29 个 issue，新行为全部失败）；实现后 `--filter 'SwiftThunkAnalysisTests|ConstructedThunkOracleTests|ControlCenterOutlinedThunkTests|OutlinedAccessorThunkFixtureTests'` 退出码 0：`274 tests in 38 suites passed … with 1 known issue`（NotesUI 的 12a 门控），门控 `duckySharedReaderKeyValueReads`（`@Sendable () -> A.Value`）、`contextReferenceValueReads`（`@Sendable (A.Value) -> B`）实际运行并通过。第三方语料对第 12 步：`placeholders 5 -> 1`，Context 2 → 0、Ducky 1 → 0、RuntimeViewer 1 → 0（`let _currentConformanceProvider: OSToolbox.Mutex<SwiftSpecialization.IndexerConformanceProvider<A.MachO>?>`，与源码 `@Mutex private var currentConformanceProvider: IndexerConformanceProvider<MachO>?` 一致），没有 regressed、没有 retyped；对照 swift-sharing 2.10.1 的 `_SharedKeyDefault.defaultValue: @Sendable () -> Base.Value` 一致。剩下的 1 处是 Telegram（app 内嵌框架，后续项）。产物在 Ultra `…/Survey/step8a-stripped-associated/`

12. **cache：外镜像的 opaque 描述符（C1）** —— 第 11、14、17、18、25、36、38 行 —— **已完成**
    - 依赖：步骤 3
    - 行为：`foreignCacheDescriptorIsNamedByItsExport`（原 `foreignCacheAddressIsNotNamed` 改写）；`foreignDescriptorWithoutExportAnswersNil`；`singleLookupRefusesARecognizedRuntimeEntry`；`gameControllerSettingsPopoverThunkReads`（门控，宿主 cache 的 GameControllerSettingsUI:4520419152）
    - 验收：release CLI `interface --uses-system-dyld-shared-cache -p <镜像>` 对 C1 的 42 个镜像 → 46 个 thunk 全部读出、合计 221 → 0（同时数 thunk：ImagePlaygroundInternal 一个 thunk 在输出里重复 117 次），每个都带两支的分支注释——描述符对有 `popoverCore` / `popover`（`isPresented:` 与 `item:` 两种写法）和 `staticAllowsWindowActivationEvents` / `allowsWindowActivationEvents`（macOS 26.0 检查）；其中 AgentCanvasUICore、WorkflowUI 的 4 个 thunk 多经一个 outlined 的 SIMD 搬运 helper（`ldp q1, q0, [x0]; stp q1, q0, [sp]; ret`），按 0119 的无栈帧跟进应能读出，读不出就在这一步补一条合成序列测试 `simdCopyHelperBeforeTheOpaqueLookupIsAdopted` 并修好
    - 证据：（Ultra）只提交测试时 `--filter 'OpaqueTypeNodeBuilderTests|AccessorThunkAnalyzerTests|CacheFrameworkThunkSampleTests'` 退出码 1（13 个 issue）；实现后 `--filter 'SwiftThunkAnalysisTests|ConstructedThunkOracleTests|ControlCenterOutlinedThunkTests|OutlinedAccessorThunkFixtureTests'` 退出码 0：`261 tests in 35 suites passed`，门控 `gameControllerSettingsPopoverThunkReads`（宿主 cache UUID `C208F2EB-…`，macOS 15.1 两支 `popoverCore` / `popover`）实际运行并通过。cache 语料对基线：`placeholders 231 -> 0`，不同的 thunk 49 → 0（ImagePlaygroundInternal 117 → 0、GameControllerSettingsUI 16 → 0、AgentCanvasUICore 与 WorkflowUI 经 SIMD 搬运 helper 的 4 个 thunk 直接读出，没加 `simdCopyHelperBeforeTheOpaqueLookupIsAdopted`），C1 的 44 个镜像每个的分支注释行都增加；3 个非零退出与基线相同（cache 里找不到的镜像）。原属第 13 步的 `_RealityKit_SwiftUI` 3 → 0、PasswordManagerUI 7 → 0、AppleMediaServicesUIKitInternal 1 → 0 也在这一步读出（前两个只差外镜像描述符，`fmov` 已在 7c；AMS 的常量 metadata 按 cache 偏移本来就读得出，回退支是第 3 步的副本）。第三方语料对第 11 步：7 → 5，SwiftUI Companion 2 → 0（它的两个占位其实是 cache 里的 thunk，偏移是 cache 偏移，属 C1）。retyped：NotesUI 一行（`@objc static func shared() -> __C.ICPaperSearchIndexer` 丢了 `@objc`）——基线 CLI 带、第 11 步末单独编的 CLI 不带，不是本步引入，另查（见第 12a 步）；Keyboard Cowboy 2 行是已知的不确定输出。产物在 Ultra `…/Survey/step12-foreign-descriptor/` 与 `…-third-party/`
12a. **ObjC 成员的 `@objc` 回归（修复）** —— 改动地图第 34 行（判为不是回归，只加了守护测试） —— **已完成（判为不是回归、不修）**
   - 依赖：步骤 12
   - 行为：先二分找到基线到第 11 步之间让 NotesUI 的 `@objc static func shared() -> __C.ICPaperSearchIndexer` 丢掉 `@objc` 的提交与根因，再按根因写能变红的测试（合成序列或门控样本 `notesUIPaperSearchIndexerSharedIsObjC`）
   - 验收：测试修前红、修后绿；`SwiftThunkAnalysisTests`、`SwiftInterfaceTests`、`SwiftDumpTests` 退出码 0；cache 语料对第 12 步的结果，NotesUI 那一行回到带 `@objc`，没有别的变化
   - 证据：（Ultra）在 C1 修复 `0d4f55a9` 与它的父提交 `621245dc` 上各编 release CLI：父提交带 `@objc`、`0d4f55a9` 不带。加调试日志实测：`621245dc` 解出 65 条、读进下一个函数 `needsToUpdateIndex(with:)`，唯一带名字的引用是 `adrp x16, 0x1cd8ff000` 的页基址（恰好是 `static shared()` 的入口）；`0d4f55a9` 解出 23 条、止于 IMP 的回跳 `b`，引用全都无名。裁决见决策日志与已裁决清单 A112。守护测试 `ObjCMethodThunkReferencesTests.referencesEndAtTheBranchBackIntoTheThunk`（NotesUI 的真实机器码：解码止于 0x1cd8ff0b4，引用含 0x1cd8feed8、不含 0x1cd8ff000 与 0x1cd8ff160——按旧边界规则三条都会红）；门控 `CacheFrameworkObjCMemberSampleTests.notesUIPaperSearchIndexerSharedIsObjC` 在宿主 cache 上实际运行，`withKnownIssue` 记下缺口。`--filter 'SwiftThunkAnalysisTests|ConstructedThunkOracleTests|ControlCenterOutlinedThunkTests|OutlinedAccessorThunkFixtureTests'` 退出码 0：`263 tests in 37 suites passed`、1 个已知问题。累计对比三个语料，只差 `@objc` / `override` / `final` / `dynamic` / `class` / `static` 的行只有 NotesUI 这一行

13. **cache：外镜像常量 metadata（C2、C3）** —— 第 14、16、17、25、31、39 行 —— **已完成**
    - 依赖：步骤 12
    - 行为：（`fmov` 已在第 7c 步）`constantMetadataInAnotherCacheImageIsNamed`；`withoutTheOwningImageOnlyTheRecordNamesAForeignAddress`；`aDescriptorWordCarryingTheTopBitNamesNoType`；`realityKitSwiftUIThunkReads`（3720132280）、`appleMediaServicesThunkReads`（3788272724）（门控）
    - 验收：release CLI → `_RealityKit_SwiftUI` 3 → 0、AppleMediaServicesUIKitInternal 1 → 0、PasswordManagerUI 第 12 步后的 6 → 0（同一形状：真支取 `ToolbarContent.visibilityPriority` 的描述符，假支 `fmov x0, d0`）
    - 证据：（Ultra）三个样本在第 12 步已经读出，这一步补守护与两处修正。只提交测试时 `--filter 'CacheFrameworkThunkSampleTests|ForeignCacheMetadataNamingTests|MalformedThunkInputTests'` 退出码 1：`constantMetadataInAnotherCacheImageIsNamed` 红（libswiftCore 的 class `Swift.__EmptyArrayStorage` 从 SwiftUI 读不出名字）、`aDescriptorWordCarryingTheTopBitNamesNoType` 以 SIGTRAP 结束（现编 C dylib，描述符字的 rebase 目标带最高位，`Int(descriptorOffset)` trap）；门控 `realityKitSwiftUIThunkReads`（macOS 26.0：满足支是 `rootEntityGestureResponder()` 的 opaque 返回类型，回退支 `A`）、`appleMediaServicesThunkReads`（macOS 14.5：满足支 `SwiftUI.LimitedAvailabilityToolbarContent`，回退支含 `TupleToolbarContent<()>`）修前就绿。修后 `--filter 'SwiftThunkAnalysisTests|ConstructedThunkOracleTests|ControlCenterOutlinedThunkTests|OutlinedAccessorThunkFixtureTests'` 退出码 0：`279 tests in 39 suites passed … with 1 known issue`，三个 cache 门控实际运行并通过

C3. **总检查点** —— 依赖：C2、步骤 12、13 —— **已完成**
   - 验收：
     - `survey.py` 重跑三个语料：第三方 1051 → ≤ 17、cache 231 → 0、系统 app 保持 0；与基线对比没有「读出变占位」或「换了类型」；
     - `ConstructedThunkOracleTests`、`ControlCenterOutlinedThunkTests`、`OutlinedAccessorThunkFixtureTests` 通过；
     - `python3 Scripts/run-rendering-ab-verification.py <next> <候选>` → 框架样本逐字节相同（有差异时每一处都必须是占位变成具体类型）；
     - 全量 `swift test --skip IntegrationTests` 与 `next` 对照，没有新增的红。
   - 证据：（Ultra，功能分支 `09b26d59`，MachOKitExtensions 3.7.2）`survey.py` 三个语料对基线：第三方 `1051 -> 1`（剩 Telegram，app 内嵌框架，后续项），系统 `0 -> 0`，cache `231 -> 0`；retyped 只出现在已逐条判过的二进制——Eudic、Eudb_en_free、LightPeek_en、SimSlim、vphone-launchpad（C1）、Codepoint、LinearMouse、Rex（第 7b、11 步）、NotesUI（第 12a 步，A112）与 Keyboard Cowboy（已知的不确定输出，后续项），没有 regressed。渲染 A/B：基线 `365da753`（分支起点）与候选两侧都解析到 MachOKit 0.55.102、MachOKitExtensions 3.7.2、MachOObjCSection 0.10.104、swift-demangling 0.7.4，`run-rendering-ab-verification.py --skip-build --jobs 6` 退出码 0：`RESULT: all 84 pairs byte-identical.`（归档 cache 26.6 与 15.5、模拟器 iOS 16.4 / 17.5 / 26.5 等、MachOImage）。`ConstructedThunkOracleTests`、`ControlCenterOutlinedThunkTests`、`OutlinedAccessorThunkFixtureTests` 随全量通过；全量 `swift test --skip IntegrationTests` 退出码 0：2874 个测试、21 个测试进程全部通过（`next` 上 2026-12-09 是 2732 个）。产物在 Ultra `…/Survey/c3-final-*/` 与 `…/Survey/c3-ab/`
11a. **按调用时的寄存器值认出版本检查（修复）** —— 改动地图第 7、11、24、36 行（`ThunkTypeEvaluator`、`AccessorThunkAnalyzer` 与测试） —— **已完成**
   - 依赖：自审第 1 轮的 R1-A1 修复
   - 行为：`checkWhoseImmediatesAnOutlinedHelperReturnsIsRecognizedAtTheCall`（helper 写 `w0`、`w1` 后 `ret`，thunk 再写 `w2`、`w3` 后 `bl` 已认出的检查函数）；`checkWhoseImmediatesASharedBodyWritesIsRecognizedAtTheCall`（thunk 写 `w1` 后 `b` 进共用函数体，函数体写其余三个）；`checkFunctionWithoutANameIsNotRecognizedFromRegisters`（检查函数没名字时不按寄存器值认，保持占位）；`registersNotAllKnownAtTheCallAreNotRecognized`；门控 `ghosttySplitCheckReads`
   - 验收：单元测试通过；三个语料对自审第 1 轮修复后的结果：R1-A1 变回占位的 14 个 thunk 里，检查函数已认出名字的读出、带两支分支注释，检查函数无名的仍留占位；没有 regressed / retyped
   - 证据：（Ultra）只提交测试时 `--filter 'AccessorThunkAnalyzerTests|ThirdPartyAppThunkSampleTests'` 退出码 1（13 个 issue：两种写法读不出检查、两次检查只认第一次、Ghostty 门控）；实现后 `--filter 'SwiftThunkAnalysisTests|ConstructedThunkOracleTests|ControlCenterOutlinedThunkTests|OutlinedAccessorThunkFixtureTests'` 退出码 0：`299 tests in 41 suites passed … with 1 known issue`；另加 `twoVersionCheckCallsAnswerNothing` 与三条守护（无名检查函数不按寄存器认、寄存器不全已知不认、静态与运行时认出的是同一次检查）。三个语料对自审第 1 轮修复后的结果：第三方 15 → 1（Ghostty 14 → 0：`pointerStyle` 读出 macOS 15.0、`onKeyPress` 读出 macOS 14.0），cache 65 → 1（GameCenterUI、HeadphoneSettingsUI、MailUI、PhotosSwiftUICore、SharingUI、WorkflowUICore 清零；抽查 GameCenterUI 0x21d7a02cc：`_OUTLINED_FUNCTION_13` 写 `w0 = 1`、`w1 = 0x1a`，thunk 写 `w2 = 4`，读出 macOS 26.4，满足支 `_TaskModifier2`、不满足支 `_TaskModifier`，与 `cbz` 方向一致），系统 2 → 2。共读出 11 个 thunk；检查函数无名、仍留占位的 3 个是 Photos 257468 与 258468、AgenticFeedbackUI 5607908324（此前决策日志写的「12 / 2」数错了）。没有 regressed；第三方的 retyped 只有 Keyboard Cowboy 两行（已知的不确定输出）。产物在 Ultra `…/Survey/step11a-*/`

14. **文档** —— 第 41 行 —— **已完成**
    - 依赖：C3
    - 行为：文档描述与代码一致；「已知降级」不再有「目前样本里没有」却已有样本的条目
    - 验收：`AccessorThunkResolutionExplained.md` 新节与已知降级改写完成；`OpaqueTypeResolutionProgress.md` 第 9 批与样本行；文档里出现的类型名、函数名、测试名都在代码里 grep 核对过；`Documentations/README.md` 与 `Evolutions/README.md` 的条目更新
    - 证据：`AccessorThunkResolutionExplained.md` 新增「在运行时拼类型的 thunk」一节（剥符号副本、数据符号、函数类型、关联类型、元组、ObjC 类、重入、版本检查的几种写法与按调用时寄存器认、两遍读出不同类型答空、cache 外镜像），「已知降级」删掉已处理的条目、加上仍存在的；`OpaqueTypeResolutionProgress.md` 第 9 批与最终数字；`Modules/SwiftThunkAnalysis.md` 与 `AccessorThunkAnalyzer.md`、`AccessorThunkReader.md`、`CapstoneThunkDecoder.md`、`ObjCMembers.md`、SwiftObjCInterop 的 `ObjCClassHierarchy.md`；账本第 170 节（169 被 `next` 上别的修复占用）；术语表登记 runtime helper copy；`AGENTS.md` 在 dyld cache 偏移一块加一句「`CacheImageLocator.image(containing:)` 只看 `__TEXT`」；`Documentations/README.md` 索引摘要。两轮文档同步各自用 `rg` 把文中出现的类型、函数、测试名在 `Sources/` / `Tests/` 里核对过。判断：不配专题文章（导读新节与看板已覆盖）；AgentPlugins 的 CLI skill 不改（旗标与输出格式没变）

**收尾时必须判断两件事**（判断结果写进决策日志）：要不要配套专题文章（预期只更新已有的导读与进度文档）；有没有新术语（预期视情况登记 runtime helper copy）。

## 后续项

实现中发现、不在本提案范围的问题：

- ~~**MachOKitExtensions 不解 `LC_DYLD_INFO` 的 rebase opcode**~~——已决定单独修（MachOKitExtensions 3.7.2，见前置条件 P1 与决策日志），不再是后续项。
- **app 内嵌框架不在默认搜索路径里**：`/Applications` 下的 app 经 `@rpath` 链接 `Contents/Frameworks` 里的框架，阅读器默认推不出（Telegram 的 `SharedCore.framework`）。可以让默认搜索路径加上 app 包自己的 `Frameworks` 目录。
- **MachOKitExtensions 的 `SharedCacheRegistry` 不认领晚注册的组**：indexer 登记那一刻还没注册的缓存组不会被它认领，于是一个进程里第一个镜像的每镜像缓存在 indexer 释放后不会被清掉、留到进程结束，与 `SwiftDeclarationIndexer.md` 写的「在 indexer 生命周期内填的会随它走」不符。要改 MachOKitExtensions 的设计并发版。
- **ObjC 成员：IMP 内联了实现、两边只共有一个无名地址时联结不上**：NotesUI 的 `+[ICPaperSearchIndexer shared]` 把 `static shared()` 整个内联进来，两边唯一共有的是一个没有符号的一次性初始化函数（0x1cd8feed8），现有的三档证据都认不出，`@objc` 印不出来（见第 12a 步）。新证据「把 IMP 与本类唯一名字合 selector 的成员各自解码，两边引用同一个镜像内无名地址就判定内联」属于 ObjC 成员推断，另立提案。顺带：ObjC 路径把 `adrp` 的页基址也记成引用地址，`next` 上同样如此，在函数自己的代码里有守卫挡着，暂不动。
- **检查函数没有名字的版本检查**：Photos（257468、258468）与 AgenticFeedbackUI（5607908324）的 thunk 调的检查函数被剥了名，四个参数又分散在 helper 与 thunk 两边，按寄存器值认需要先确定被调的是 `__isPlatformVersionAtLeast`，现在不猜、留占位。可以按函数体的形状认出被剥了名的检查函数。系统语料因此是 2 处（C3 原写「系统 app 保持 0」，那 0 处是把满足支印成了不带条件的 typealias）。
- **嵌套版本检查的蕴含**：同一平台、内层版本不高于外层、位于外层满足支里的内层检查必然满足，可以据此把 TestFlight（1142412，先查 macOS 26、满足支里再查 macOS 13）这类三支嵌套读成两支；现在按首要原则答空。
- **MachOObjCSection 对一类可执行文件从错误的文件偏移读类对象**：链式 fixup、`__TEXT` 不在 0、文件布局与内存布局不同步的可执行文件，它把运行时偏移当地址交给 `fileOffset(of:)`，键成了虚拟偏移（见已裁决清单 A115）。对本提案只会少认出类、不会叫错名字；`objc dump` 也受影响，属上游。
- **分析层四处只会多留占位的读法**：`movk wN` 不清高 32 位、判定在被跟进函数里的静态检查、被跟进函数里同一条指令两次判定、ObjC 引用读取开头的 `b` 落在函数体内。都只会少认、不会给错类型，三条缺真实样本，自审第 3 轮登记不修，见已裁决清单 A116；普查里出现对应样本时再修。
- **一个 `Body` 里有多处带条件的引用时，分支注释多出一行「always:」**：文字与「macOS 13.0 or later:」那行完全相同，读起来像矛盾（Codepoint、Rex、Ghostty）。是渲染器把几处引用的分支组合起来时的原有行为，与 thunk 的读取无关。
- **Keyboard Cowboy 的输出不确定**：它有两个同名的私有 `@objc protocol SBApp`（运行时名 `_TtP…94D5…5SBApp_` 与 `_TtP…C09F…5SBApp_`），interface 让两者共用一张成员表，两份都印同一组成员，印哪组随进程的哈希种子变；是真实但错误的输出，与 thunk 无关。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-09 | Created as Draft | 0119 落地后普查第三方 app 与 cache 框架，剩 1079 与 48 处占位，主要是在运行时拼类型的 thunk；用户决定为它写提案，轻量档 |
| 2026-12-09 | 可选工序 | 用了带验收、做小实验，没用独立方案对比 |
| 2026-12-09 | 小实验 | `-O`、macOS 15 目标的现编 dylib 复现了 MANGLED、FUNC、ASSOC、TUPLE、BINDMETA；OBJC 部分复现；REENTRY、VERSION、垫片、Extended 回部署与 cache 三类只有真实样本，测试按文件与 `LC_UUID` 门控 |
| 2026-12-09 | lazy bind 不进本提案 | 它是 MachOKitExtensions 的 bug 修复，单独发 3.7.1；本提案依赖它，验收数字按修好之后算 |
| 2026-12-09 | 范围不拆分 | 14 步加 3 个检查点；cache 三类与第三方共用求值器改动，拆开会重复或排队 |
| 2026-12-09 | 公开 API 只做加法 | `.boundSymbol` 保留给 opaque 描述符，新种类走新 case；删旧 case 是破坏性改动，收益不够 |
| 2026-12-09 | 用户批准，开始实现 | 状态改 Accepted；实现的可选工序：每步交给 subagent，照提案跑验收、写证据。依赖的 MachOKitExtensions 3.7.1 已发布，`next` 下限已抬到 3.7.1 |
| 2026-12-09 | 重定基线 | 第 1 步按新 CLI 重跑普查：第三方 1051 处（不是预估的 992），cache 231 处（不是 48）。cache 多出的 183 处在 27 个镜像里（ImagePlaygroundInternal 一个就有 117 处），上次普查的 CLI 在 110 多个 cache 镜像上因打开文件过多崩溃、输出被截断，这些占位当时没被看到。第三方方面，lazy bind 修好后 UTM 42 → 3、Ducky 30 → 29、Eudic 与 LightPeek_en 各 1 → 0，但 LinearMouse 76 → 90：读出 18 行的同时新出现 58 行分支注释，注释里还嵌着占位，净减 28 而不是 87。以这次的基线为准；新出现的占位重新归类后修正第 2–13 步与检查点的验收数字 |
| 2026-12-09 | 第 6、7 步的 fixture 用例改为泛型字段 | 提案原写的 `closuresField`、`asyncClosureField`、`mainActorClosureField`（剥符号版）是具体类型，走的是剥了符号的 mangled-name 副本，第 3 步就会读出，不考验函数类型的建模。第 6 步留 `asyncHandlerField`；第 7 步给 fixture 新增一个泛型字段 `Mutex<(@MainActor (Element) -> Void)?>`，让 thunk 真正调 global actor 入口 |
| 2026-12-09 | 第 1 步的细节 | ObjC 字段定为 `ObjectHolder<Element: Hashable>.objectsByElement: Mutex<[Element: NSObject]>`，只缺 OBJC 一种形状；运行时对照不经 `InProcessAccessorFunctionResolution.witnessNode`（它不收 class 遵循者），改为同样的两步：`getTypeByMangledNameInContext` 加 `RuntimeTypeNameDemangling.node(forMetatype:)`；另加 `expectedTypeIsTheTypeTheCompilerMangled`，用 `…vpfi` 符号核对每个期望类型的字面量；`survey.py --compare` 把未展开的 `@_opaqueReturnTypeOf` 也算作未读 |
| 2026-12-09 | 新基线重新归类 | 按上一轮的规则把新基线逐个 thunk 重新归类：cache 没有新形状，多出的 183 处里 177 处属 C1（31 个新 thunk，42 个镜像；描述符对多了 `popover` 的 `item:` 写法与 `allowsWindowActivationEvents` 一对，都有导出名），6 处属 C2（PasswordManagerUI，形状同 `_RealityKit_SwiftUI`）；第三方只有 LinearMouse 变了——修好 lazy bind 后读出的类型带分支注释，注释里重复嵌着两个 TUPLE thunk，所以 TUPLE 首阻从 1 处变 91 处，第 9 步之后反而比原估计少 4。据此改了第 2、4、C1、8、9、10、11、C2、12、13、C3 的验收数字，第 12 步同时数 thunk。步骤顺序不变；第 12 步只依赖第 3 步，可以提前，但顺序不影响结果，按原序做 |
| 2026-12-09 | 第 2 步的细节 | 跟进栈的元素改为私有的 `FollowedFunction`（入口地址加进入时 `x0`–`x7`），入口相同且 `x0`–`x7` 全等才算递归；旧测试 `doesNotFollowARecursiveOrTooDeepCall` 的四层链在深度 4 下本来就该读出，拆成 `reentryWithIdenticalArgumentsIsRefusedAsRecursion` 与 `followDepthStopsAtFour` |
| 2026-12-09 | 中间步骤的二进制数字只作估计 | 各步点名二进制的目标是按静态归类的「首阻」算的，而静态归类看不过它自己没建模的那一层：REENTRY 那几个 thunk 走到最里层才遇到 `$sytN + 8` 与 `swift_getFunctionTypeMetadata0`。所以中间步骤的验收改为：这一步的测试通过、点名二进制与基线对比没有退化；点名数字没达到时，用反汇编确认剩下的卡点属于后面哪一步，写进证据。硬目标留给检查点 C1、C2、C3。第 2 步的数字与门控测试 `pasteboardViewerLazyCacheChainReads` 因此挪到第 6 步 |
| 2026-12-09 | 第 3 步按真实代码修正副本判据 | 提案原写「`x3`、`x4` 是 0」只对 `InMetadataState` 两个入口成立，`InContext` / `InContext2` 的 generic environment 在 `x2`、`x3`（fixture 的 V2 副本就是这样），所以 `ThunkCallee.typeByMangledNameInContext` 带入口种类；原写「第一条是 `ldr [x0]`」，但 fixture 的副本先建栈帧再读，改为允许至多 6 条不写 `x0` 的建栈帧指令。路线不变。另：唯一那次调用只认 `bl` 与跳出函数的 `b`；环境先解码 7 条预筛；新增四个运行时入口名进 `runtimeEntryPointsByName`；门控样本类型 `ThirdPartyAppSample` 写成通用的，后几步接着加样本 |
| 2026-12-09 | 第 4 步的细节 | 分类入口是 `MachOThunkEnvironment.dataSymbol(named:)`，按 demangle 结构判断：名义类型与它的 bound generic 是 type metadata；空元组、`Any`、只含 `AnyObject` 的空列表与 builtin 是运行时 full metadata（+8 才算类型）；`Tl` / `TL` 是两种描述符；`_OBJC_CLASS_$_` 开头是 ObjC 类；`Mf`、`Ma`、`Mn` 与 C 全局符号一律不认。`ThunkBoundDataSymbol` 有公开的 `init(name:kind:)`，内部的 `metadataAddressPointOffset` 给出两种 metadata 的 addend（0 与 8）。`dataSymbol(at:)` 只看本镜像（外镜像留给第 12 步），两个查询都按地址缓存。节点由 `ThunkTypeNodeBuilder.typeNode(forMetadataSymbolNamed:)` 沿 `global → typeMetadata → type` 逐级取子节点，不做整棵树搜索。分类与节点测试放在新文件 `BoundDataSymbolTests.swift` |
| 2026-12-09 | 第 5 步的细节 | 节点由 `ThunkTypeNodeBuilder.functionTypeNode(for:typeNode:)` 构造，内层类型的命名用闭包传入，测试不需要 `MachOFile`；形状照 demangler 的读法逐节点核对（返回值与元组元素包在 `.type` 里，参数外层依次是 ownership、isolated、sending，`@autoclosure` 照运行时不留痕迹）。对照样本里泛型那个是 `@Sendable (A) async throws -> Bool`（probe 的字段本来带 `@Sendable`），`@MainActor` 样本是 `@MainActor @Sendable () -> ()`（SE-0434 让 global actor 隔离的函数类型隐式 Sendable，metadata 带这一位）。解码比提案多拒绝几种情况，都答 `nil`：参数个数、参数 flags 数组、global actor 与 flag 位不一致，global actor 与别的 isolation 同时出现，扩展 flags 非零却没被宣告，typed throws 没设 throws 或缺错误类型。`movk` 一律在 64 位上合并（读 flags 的一方只取低 32 位）；tracker 遇到 `movk` 忘掉目标寄存器。另加 `ThunkRegisterTrackerTests.movkForgetsItsDestination`、`flagsThatDisagreeWithTheArgumentsAnswerNil`、`extendedFunctionNodeMatchesTheDemangledMangling` |
| 2026-12-09 | 第 6 步的细节 | `FunctionTypeMetadataEntryPoint` 这一步只有 `.parametersInRegisters(count:)` 与 `.parameterBuffer`，global actor 与 Extended 在第 7 步加；运行时入口表加 `swift_getFunctionTypeMetadata0`–`3` 与通用入口。求值器不引入 ABI 层，参数个数与「有没有参数 flags」由内部的 `ThunkFunctionTypeDecoding.announcedParameters(flags:)` 给出；flags 取 `w0` 低 32 位且必须是已知立即数；通用入口的结果在 `x3`（运行时签名）。参数个数为 0 时不读缓冲区；大于 0 时 `x1` 必须是栈地址且每格都存过值。flags 宣告了参数 flags 时 `x2` 必须读得出足够的字，否则答 `nil`。`uint32Values(at:count:)` 要求整段在本镜像内。另加 `BoundDataSymbolTests.constantWordsAreReadAtTheirAddress` |
| 2026-12-09 | 第 7 步的细节 | 入口补 `.globalActor`、`.extended`，运行时入口表加 global actor、Standalone、BackDeploy 与 Extended 四个名字。垫片识别逐条路径核对：经槽跳出且 `x0`–`x5` 不变，唯一的调用是 `dispatch_once`，block 只把 `dlsym` 两个规定名字的结果写进同一个槽；Arc 与 Pasteboard Viewer 的垫片是同一个兼容库编出来的、带内联的 `dispatch_once` 快路径（`cmn x8, #-1; b.ne; br x6`），提案写的只有慢路径的写法也认。识别前预筛：前 12 条里先出现条件分支，或 `x0`–`x5` 都存进被调方保存寄存器之后才出现调用。环境协议新增 `cString(at:)` 与 `importedFunctionName(calledAt:)`，都带默认实现 |
| 2026-12-09 | 求值器建模前序写回的成对存储 | 提案没写：`stp x29, x30, [sp, #-16]!` 这种前序写回原来会清空整个栈模型，开了栈帧的回部署 helper 因此读不到调用方放在栈上的参数数组（Paste 2421684）。改为按位移挪栈指针、保留栈上内容；后序写回照旧放弃。它让建模更准，不改方向，保留；整体自审时请审查者核对它与 0119「被跟进函数一次也没改过栈指针才内联」的判断不冲突 |
| 2026-12-09 | 加修复步骤 7a | 第 7 步渲染 Context 时发现剥了符号的 V1 / Abstract 副本开头是 `mov x8, x0`、再从 `[x8]` 读缓存字，第 3 步的判据只放行建栈帧指令，不收它（Context 20 处）。这仍是 MANGLED 一类，在 C1 之前补一步修复：识别时把入口 `x0` 的别名一并当作缓存参数，别名在读之前被改写就不认 |
| 2026-12-09 | 第 7a 步的细节 | 实测 Context 0x10049faec 是 `mov x8, x0; ldr x0, [x0]`，从 `[x0]` 读，`x8` 只在慢路径里算名字地址；判据改为别名集合从 `{x0}` 起，`mov xN, <别名>`（`N` 为 `x0`–`x28`）加入集合，读缓存字之前任何指令写了集合里的寄存器就不认。顺带收紧：读之前就地签名或认证 `x0` 或其别名也不认（原来一律放过） |
| 2026-12-09 | C1 判为通过，合计差 2 处 | C1 的合计目标 ≤ 379 来自静态归类的预估；修完第 2–7a 步范围内能修的（Ducky 的 V1 副本）之后是 381，多出的卡点逐个核过，都在本提案范围之外（`LC_DYLD_INFO` 的 rebase opcode、app 内嵌框架的搜索路径）或属于后面的步骤，记入后续项，不为它们扩大范围。17 行 retyped 逐个对着机器码判读，新读法全对 |
| 2026-12-09 | 修函数边界：往回跳的 `b` 结束函数 | Ducky 的剥符号 V1 副本把慢路径放在 `ret` 之后、最后 `b` 回共用收尾；解码器的函数边界规则改为：不向前延伸的 `b`，在没有更早的分支落在它后面时结束函数。全语料除 Ducky 外没有输出因此变化。`CapstoneThunkDecoder.md` 里的那条规则同批改了 |
| 2026-12-09 | 加修复步骤 7b | C1 判读 retyped 时发现：`AccessorThunkReader.read` 把读不出的那一支整个跳过、只记一条限制，于是满足支读不出时，不满足支被当成唯一答案、印成不带条件的 typealias——把旧系统的类型当成当前平台的类型。这是 0032 起就有的问题，`AccessorThunkResolutionExplained` 的降级表写的却是「那一支留占位符」。它违反本提案每一类建模都遵守的首要原则，而且本提案新读出的每一支都经过这里，所以在本分支修：有版本检查、但不是每一支都读出时，整个 thunk 答空、留占位。修后会有少数原来「读出」的行变回占位，是预期的 |
| 2026-12-09 | 版本检查的误认并入第 11 步 | `availabilityCallSite` 不看被调函数、也不看立即数的取值，UTM 592884 把一次函数类型调用的四个立即数认成了版本检查；第 11 步本来就改这条规则，加一条行为：platform 必须是已知的 Mach-O 平台值、被调函数不是已认出的运行时入口 |
| 2026-12-09 | 第 7b 步的细节 | 规则放在阅读器起名之后（内部的 `AccessorThunkReader.resolve(_:namingCandidateWith:)`），求值器的结果与单次查找回退都经过这里；分析器不改，照旧交出半边候选并记限制。「有版本检查」看两样：`availabilityCheck` 不为 `nil`，或候选带条件（检查的立即数读不出时前者为 `nil`，两支仍分得开）。答空而限制列表为空时补一条 `selectionNotRecognized`。同批改了 `AccessorThunkResolutionExplained.md` 的降级表与 `AccessorThunkReader.md`、`AccessorThunkAnalyzer.md` |
| 2026-12-09 | `fmov` 从第 13 步提前为第 7c 步 | 第 7b 步让系统语料从 0 变成 23（14 个 widget 扩展），第三方多 8 处，全是回退支 `fmov x0, d0` 读不出；旧输出在这些地方印的是错的类型，所以 7b 不撤，但不让分支停在系统语料退化的状态：`fmov` 的建模与外镜像无关，提前做。第 13 步只留外镜像常量 metadata |
| 2026-12-09 | 顺手修两个测试的剥符号副本 | 第 7b 步验收时 `DescriptorOnlyVTableMemberTests.unnamedSlotIsSkipped` 单独跑会红。二分确认不是本分支引入的：分支起点 `365da753` 上单独跑也红，全量跑时被别的套件掩盖。根因是副本用 `cp` 加 `strip -x` 做出，install name 与 `LC_UUID` 都没变，每镜像缓存把两份文件当成同一个镜像，剥符号那份借到了完整版的符号名；`MergedAccessorFixtureTests` 有同样的问题（可能一直是假绿，修后照样绿）。只改测试：进程内要加载的那份改 install name，只当文件读的那份改用 `CompiledFixtureCopies.strippedCopy(of:)`，各加一条身份断言；`FixtureTestingAndContinuousIntegration.md` 加一节。产品代码不动。它不属于本提案，但会挡住本分支的全量验证，所以随本分支修；缓存注册表的缺口记入后续项 |
| 2026-12-09 | 第 7c 步的细节 | 一个 case `moveLowSIMDWord(destination:source:)` 管两个方向，靠哪一边是 SIMD 寄存器区分；写 `d` 时高位字作废（不建模成 0，与已有的 `d` 宽读取一致）；只认 64 位通用寄存器（含源为 `xzr`）与 `d` 之间的搬运，带向量下标（`v0.d[1]`）、`w` / `s`、立即数形式都不认、写到的寄存器作废。门控期望先读出、再对照 SDK 的 `.swiftinterface` 核对后写死，另断言 opaque 节点绑定的实参是 `A` |
| 2026-12-09 | 第 8 步的细节 | 判断要求基址与关联类型描述符是否同一协议，比 demangle 出的协议节点而不比文本（`Tl` 把成员名写在协议前，`TL` 把协议写在最前）；这套解析是内部的 `ProtocolDescriptorSymbols`，放在 `ThunkTypeExpression.swift`。节点里的 `dependentAssociatedTypeRef` 只带成员名、不带协议——编译器在基类型只遵循一个声明该名字的协议时就这样 mangle（fixture 的 `…vpfi` 是 `7ElementQz`），带上协议会印成 `A.Swift.AsyncSequence.Element`。描述符只认 addend 为 0 的绑定数据符号或 `dataSymbol(at:)` 认得出、种类对的地址；`x1` 的 witness table 不参与命名。`AssociatedTypeDescriptorReference` 加公开计算属性 `symbolName` |
| 2026-12-09 | 第 9 步的细节 | 解码在 `ThunkFunctionTypeDecoding.swift` 里新的 `ThunkTupleTypeDecoding`，flags 用内部 `@BitField` 结构、按 64 位读，除元素数（低 16 位）与非常量标签位之外任何一位置位都答 `nil`；少于 2 个元素答 `nil`（编译器建 `()` 与单元素元组不调运行时）；标签串必须恰好是 n 个标签、各跟一个空格、每个是普通标识符，SE-0451 原始标识符的标签答 `nil`；request 与 proposed witnesses 不参与命名。求值器私有的 `parameterBufferValues` 改名 `stackBufferValues`，函数类型与元组共用。LinearMouse 的门控样本拆成两条：2423332 全文读出，2422908 只断言两支都求值到元组 |
| 2026-12-09 | rebase opcode 缺口单独修（P1） | 第 9 步后，部署目标低于 macOS 12 的 app 里还有约 49 处（LinearMouse 46、Ducky 2、UTM 1）卡在本镜像常量 metadata 或 block invoke 指针要经 `LC_DYLD_INFO` 的 rebase opcode 才解得出，MachOKitExtensions 不解。用户决定照 lazy bind 的做法：当作 MachOKitExtensions 的 bug 修复，先写变红的测试，发 3.7.2，本库抬下限；本提案的 C2 照原目标验收 |
| 2026-12-09 | 第 10 步的细节 | CleanShot X 与 HapiGo（同一开发者、都静态链接 Alamofire）的 thunk 经一个剥了符号的共享 helper（`ldr x0, [x2]; bl objc_opt_self; bl swift_getObjCClassMetadata`），类引用是 GOT bind；fixture 走本镜像的 `$sSo8NSObjectCMa`，被跟进执行。所以只需让环境认出三个入口（`objc_opt_self`、`swift_getInitializedObjCClass` → `.objCClassObject`，`swift_getObjCClassMetadata` → `.objCClassMetadata`），不加形状识别。bind 的类只认 addend 为 0；rebase 的类要求地址恰好是 `__objc_classlist` 里某个类对象，名字经 SwiftObjCInterop 新增的 `ObjCRuntimeNames.classRuntimeNamesByClassObjectOffset(in:)`（package）读，环境按镜像在 `SharedCache`（`.thunkResolution` 组）里缓存这张表，SwiftThunkAnalysis 不新增对 MachOObjCSection 的依赖。语料里没有 Swift 类经 ObjC 名读回的真实样本，那条路径只有单元测试覆盖 |
| 2026-12-09 | 3.7.2 落地 | MachOKitExtensions 3.7.2 已发布（opcode rebase 的槽按链式 fixup 同含义答出偏移；顺带修了 rebase 目标带最高位时 `SlotResolver` 的 trap）。`next` 上有别的会话先合进来、还没推送的修复，所以下限只在本功能分支上抬到 3.7.2，随功能分支合进 `next` |
| 2026-12-09 | 第 11 步的细节 | 平台合法性用 MachOKit 的 `Platform(rawValue:)`，另排除 `.unknown` 与 `.any`（`AccessorThunkAnalyzer.swift` 因此 `import MachOKit`）；被调函数只接受环境答 `.unknown` 或 `.availabilityCheck` 的，helper 尾调的那个函数同样要求。拆开时 k 由 `bl` 前最后一条立即数的寄存器号推出，k > 0 时 helper 在返回地址校验之前只能有剩下那几条立即数（防止 helper 覆盖 thunk 已写的参数、读出错误的版本号），不成立时退回「helper 写全四个」的旧规则。转跳 thunk 在 `AccessorThunkAnalyzer.analyze` 里处理（合成序列可测），超过两跳整个 thunk 答空、记 `.noRecognizedShape`，不再走「把检查函数体当普通代码跟进」那条会印出无条件类型的路 |
| 2026-12-09 | C2 通过，加修复步骤 8a | 第三方 1051 → 7，目标 ≤ 17。剩下的 7 处里 4 处（Ducky 1、Context 2、RuntimeViewer 1）是同一种形状：先 `swift_getAssociatedTypeWitness` 再拼 `@Sendable` 闭包，关联类型描述符在本镜像、静态链进来的库又被剥了符号，第 8 步只认 bind 名或本镜像有符号的地址，答空。它不在非目标里，是第 8 步的设计缺口；描述符的身份可以从结构上认（`x4` 是本镜像某协议描述符要求表里种类为关联类型的一项，`x3` 是那张表的要求基址），名字取协议描述符自己的上下文名与关联类型名表，不需要符号。加第 8a 步；它与第 12 步都改环境，排在第 12 步之后 |
| 2026-12-09 | 第 12 步的细节 | `OpaqueTypeDescriptorOrigin` 加可选的 `exportedSymbolName`（带默认参数的 init）；节点构造器只要有名字（bind 名或外镜像导出名）就走按名路径，外镜像没有导出名时 origin 本身答 `nil`。「地址 → 导出名」反查表按镜像存在 `SharedCache`（`.thunkResolution` 组），建表前按拼写过滤（后缀 `MQ`、`N`、`Tl`、`TL` 与 `_OBJC_CLASS_$_` 前缀），镜像经 `CacheImageLocator` 定位、再校验 `containsAddress`；`dataSymbol(at:)` 对外镜像地址也用这张表。单次查找判断能否当 accessor 用穷尽 `switch`，只收 `.metadataAccessor`、`.concreteTypeAccessor`、`.unknown`，新 callee 必须显式归类；与 7b 不冲突（收紧只是少出一个候选，读不出的那一支交给 7b） |
| 2026-12-09 | 加修复步骤 12a | 第 12 步的 cache 语料对比里，NotesUI 一行 `@objc static func shared()` 丢了 `@objc`；基线 CLI 带、第 11 步末的 CLI 不带，所以是本分支在那之间引入的。ObjC 成员的 tie 会解码匿名 thunk（`ObjCMembers` 用同一个解码器），嫌疑是解码器或求值器的改动；按 `diagnose-bug` 二分、定位、先写变红的测试再修 |
| 2026-12-09 | 12a：不是回归、不修 | 第一个丢 `@objc` 的提交是 C1 修复（`0d4f55a9`，往回跳的 `b` 结束函数）。基线的 `@objc` 是碰巧得来的：旧边界让 IMP 的解码读过结尾、读进下一个函数，那里一条 `adrp x16, 0x1cd8ff000` 的页基址正好是 `static shared()` 的入口，于是被标成「IMP 的代码引用了实现」——证据是假的。C1 的规则对 ObjC 路径同样正确，现在只是不再靠巧合给出这个 `@objc`，不是给出错误答案。不改代码；加一条守护测试钉住 IMP 的引用不再含那个页基址，门控样本用 `withKnownIssue` 记下缺口，裁决写进已裁决清单；找回它需要新的证据种类，记入后续项。三个语料里这个根因只影响这一行 |
| 2026-12-09 | 第 8a 步的细节 | 认出的描述符以「编译器本来会给它的符号名」交给求值器：用协议节点拼出 `…TL` / `…Tl` 再 remangle，读回来核对是同一个协议、同一个成员才用，所以求值器、「同一协议」检查与节点构造器都不改，也不加公开 API。只在 `dataSymbol(at:)` 对本镜像地址查不到符号时才走这条路。「地址 → 要求」的表每镜像建一次（新类型 `ProtocolRequirementDescriptorIndex`，`SharedCache` 的 `.thunkResolution` 组），读法全用 ABI 层的 `Protocol` / `associatedTypes(in:)`。名表与关联类型要求按表中顺序一一配对（运行时 `findAssociatedTypeName` 的约定）；数量对不上、名表读不出就整个协议都不认，名字含 ASCII 标点（raw identifier 的转义）不认，同一偏移被两项占用时两项都不认。fixture 加了第四个源文件 `Keys.swift`，复刻 Ducky 与 Context 的形状 |
| 2026-12-09 | 第 13 步按真实情况改了做法 | 第 12 步之后三个样本都已读出，这一步只补守护与两处修正。查清别的镜像的常量 metadata 原来能读出是靠巧合：cache 镜像的 `MachOFile` 按 shared region 起点算偏移，能读任何 sub-cache 的字节，所以 struct 的 record 读得出，但本镜像符号表里没有别的镜像的符号，class 读不出。提案原写「`MetadataNaming` 加可选的 `CacheImageLocator`」，实测 locator 只看 `__TEXT`，会把数据地址算到 `__TEXT` 那段最后一个镜像上，所以改为传一个 `owningImage` 闭包：新增 `MachOThunkEnvironment.foreignCacheImage(holding:)`，先问 locator 并核对 segment，不中再到本镜像直接依赖及其 re-export 里按 segment 找（新增 `DependencyImageResolver.image(holding:searchPaths:)`，思路同 MachOKitExtensions `BaseClassLocator` 的 `image(containingData:)`）；在持有镜像里先查第 12 步的导出名表再读 record（用那个镜像的符号索引会让 AMS 样本从 0.25 秒涨到 10.9 秒）；找不到持有镜像时退回旧读法。`Int(descriptorOffset)` 改 `Int(exactly:)`，本库其它地方的 rebase 结果都不经 `Int(` 换算 |
| 2026-12-09 | 整体自审第 1 轮 | 改动量大，第 1 轮拆成两个审查者并行（分析层；解析层与脚本、文档），偏离 `review-findings`「每轮一个审查者」，为的是每人能读完自己那一半。11 条发现：修 8 条（R1-A1 没认出版本检查、两遍求值读出不同类型时整个 thunk 答空；R1-A2 第一条是 `b X`、`X` 无名时一律改读 `X`；R1-A4 测试改成真能测到低位字未知；R1-B1 `survey.py --compare` 把退出码从 0 变非 0、只在一边、缺输出都算失败；R1-B2 泛型值类型的 metadata record 答 `nil`；R1-B3 触及探针镜像的套件都声明 `ExclusiveImageAccess`，加源码扫描；R1-B4 ObjC 类名经 `ObjCRuntimeNames.classNode(forRuntimeName:in:)` 回退到 Swift 名；R1-B5 依赖镜像只认与根同一份 cache 的），每条都有修前红的测试；R1-A3 不修（第 5 步已记 64 位合并，提案正文随后改）；R1-A5 不修（A114：实测识别嵌套深度最多 2、耗时不到渲染的 1%）；R1-B6 误报（A113：3.7.2 起上游已是 `Int(exactly:)`）。横向排查补了三处：求值器 `follow` 的「策略二选一」同样改为两条路读出不同类型就按未知；SwiftUICore 26.6 那个 noncopyable 标志槽为 0 的门，按编译器的写法认出「直接答 `$sytN + 8`」那支是给旧 runtime 的替身、取另一支（顺带 `dataSymbol(at:)` 改成按 segment 找别的 cache 镜像，后续项里那条随之删掉）；ObjC IMP 的引用读取第一条是 `b X` 时只引用 `X` |
| 2026-12-09 | R1-A1 修后 14 个 thunk 变回占位，加修复步骤 11a | 第三方 1 → 15（Ghostty）、系统 0 → 2（Photos）、cache 0 → 65（7 个镜像）。逐个核过机器码：都是真实的版本检查，只是写法分析器没认出——13 个是 outlined helper 写 `w0`、`w1` 后 `ret`，thunk 再写 `w2`、`w3` 后调检查函数；Ghostty 是 thunk 写 `w1` 后 `b` 进共用函数体、函数体写其余三个。C3 把它们的满足支印成不带条件的 typealias，正是 R1-A1 要拦的错误，所以变回占位是对的。这两种写法用「调用已认出名字的检查函数时，按求值器当时的寄存器值读四个参数」可以一次认出，加第 11a 步；检查函数没名字的（Photos、AgenticFeedbackUI）不按寄存器值认，保持占位 |
| 2026-12-09 | 第 11a 步的细节 | 只认对环境答 `.availabilityCheck`、有静态地址的函数的调用（经寄存器或借 GOT bind 调到的不认）；`w0`–`w3` 都要是能放进 32 位的已知立即数，platform 判据与静态识别共用内部的 `AccessorThunkAnalyzer.isCheckedPlatform`。求值器的值新增公开 case `ThunkTypeEvaluator.Value.availabilityCheckResult(PlatformAvailabilityCheck)`（与第 4 步加 `.boundDataSymbol` 同样做法），调用与分支记录是 internal。静态形状已认出检查时，运行中看到的调用必须是同一次（位置与参数相同），否则视为第二个检查、整个答空；静态没认出时，两遍合起来恰好一次调用、每遍第一次判定都是它的一支且方向相反，才出两支候选，其余答空但保留检查，交给 7b。判定记在被跟进函数里的 `b` / `bl` 上时不走单次查找回退 |
| 2026-12-09 | 整体自审第 2 轮 | 仍拆成两个审查者。第二部分复核：第 1 轮 11 条处理全部确认（8 条修好、3 条拒绝成立）。新发现 9 条：修 8 条——R2-A1（严重）剥了名的检查函数在一个 thunk 里被调两次时，三支嵌套曾被读成两支，现在答空；R2-A2 调了有名字的检查函数却没认成检查时，一支读不出、另一支读出不再当无条件答案；R2-A3 垫片识别收紧到提案写的严格程度（真实样本 Arc、Pasteboard Viewer 仍认出）；R2-A4 `fmov` 的 tracker 分支补测试；R2-B1 别的 cache 镜像导出的 `_OBJC_CLASS_$_` 地址经 `dataSymbol(at:)` 命名（原来文档写了、代码没做）；R2-B2 `survey.py --compare` 语料取两边并集，缺 tsv 记失败，一个都没比成退出 2；R2-B3 比较前把占位遮掉，剩余文本对不上算 retyped；R2-B5 文档里不存在的测试名改成实际套件。R2-B4 误报（A115：表里每项的名字从它自己的键读出，口径不一时只会少认、不会叫错名）。每条修复都有修前红的测试。三个语料对第 11a 步：第三方 1 → 2（TestFlight 1142412 退回占位：两次调用剥了名的检查函数 0x1002a8c04，先查 macOS 26、满足支里再查 macOS 13，旧读法丢了中间那支——碰巧对，因为中间那支在 26 及以上走不到，但按首要原则答空），系统与 cache 逐行不变；Keyboard Cowboy 两行 retyped 是已知的不确定输出 |
| 2026-12-09 | 提案正文按实际实现改写 | 摘要、提议方案（首要原则表、改动分块、非目标）、改动地图、架构图、详细设计、影响与 API 演进按代码重写；改动地图重新编号，各步引用的行号随之改；网页版重新生成 |
| 2026-12-09 | 整体自审第 3 轮（最后一轮） | 修 6 条：R3-B1 `survey.py --compare` 里两次都非零退出的二进制，输出不同也算失败（新一轮崩得更早时丢掉的行只记 removed，占位数看着下降）；R3-B2 至 R3-B4 文档里第三方剩 1 处的说法改成 2 处，网页版与文档索引补上第 2 轮的数字；R3-B5 探针镜像的独占扫描也认没写 `@Suite`、靠 `@Test` 成为套件的类型与文件顶层的 `@Test`；R3-B6 `symbolName(atAddress:)` 与 `dataSymbol(at:)` 一样按 segment 找别的 cache 镜像。R3-B1、R3-B5 有修前红的测试；R3-B6 写不出可信的测试——它要名字的符号只有运行时入口（都在 `__TEXT`）与能力标志（absolute 符号，cache 里槽为 0），没有落在别的镜像数据里的，改动只为与另两处一致。分析层四条建议登记不修（A116） |
| 2026-12-09 | 最终验证 | 三轮自审的修复之后（`9197ecf3`）在 Ultra 重跑：渲染 A/B 基线 `365da753` 与候选两侧都解析到 MachOKitExtensions 3.7.2，`RESULT: all 84 pairs byte-identical.`；全量 `swift test --skip IntegrationTests` 退出码 0，2900 个测试、21 个测试进程全部通过；三个语料最后一次对比：第三方 1051 → 2（Telegram、TestFlight）、cache 231 → 1（AgenticFeedbackUI）、系统 0 → 2（Photos），没有 regressed，retyped 只剩已逐条判过的纠正与 Keyboard Cowboy 的不确定输出 |
| 2026-12-09 | 实现完成，待用户看过后收尾 | 功能分支在本地合进常驻检出的 `next`、不推送；账本与 `next` 上已有的第 169 节冲突，两节都保留，本提案那节是 170。合并结果里含 `next` 在本分支之后进的一个修复（importer 合成的错误结构体），合并后的整体没有另跑全量，正式收尾推送前照 `finish-feature` 重跑验证。用户下线期间按推荐项自行决定的事已逐条记在上面各行 |
| 2026-12-12 | 收尾前在合并后的整体上重跑验证 | 功能进入 `origin/next` 时被别的会话 rebase 成线性历史，之后又落地了索引瘦身（账本第 171 节）与依赖升级，合并后的整体此前没有跑过全量。在 Ultra 对 `origin/next` 的 `c05a3f45` 重跑（按远端发布版解析：MachOKitExtensions 3.8.0、MachOObjCSection 0.10.105、swift-demangling 0.7.5）：全量 `swift test --skip IntegrationTests` 退出码 0，2919 个测试、21 个测试进程全部通过；渲染 A/B 以分支起点 `365da753` 为基线，`RESULT: all 84 pairs byte-identical.` |
| 2026-12-12 | 取号 0120，状态改 Implemented | 用户要求把没收尾的工作全部收尾。取号时 origin 上共享分支的最大编号是 0119，账本节号已是 170。文档：专题导读 `AccessorThunkResolutionExplained.md`「在运行时拼类型的 thunk」一节与进度看板已随实现写好，不另写使用指南——CLI 没有新开关，变化只是原来的占位读成了具体类型；新术语 runtime helper copy 已登记进术语表。网页版没有整份重新生成：它与提案只差最后几行决策日志与头部状态，照提案补齐，并把第一次生成时漏转的 19 处粗体改成 HTML。功能分支与 worktree 已在同日的分支清理里删除，A/B 基线检出与这个功能的普查、构建目录随这次收尾删除 |
