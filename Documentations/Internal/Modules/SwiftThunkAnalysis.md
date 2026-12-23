# SwiftThunkAnalysis 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`SwiftThunkAnalysis/`](SwiftThunkAnalysis/) 目录下。入门讲解先读 [AccessorThunkResolutionExplained.md](../AccessorThunkResolutionExplained.md)：三个真实 thunk 逐行翻译、离线四步、代码地图。

## 模块定位

SwiftThunkAnalysis 干一件事：**不执行 thunk，把它算出来**。

起因是 SE-0360 的 availability-conditional opaque result type。一个 `some View` 的具体类型随 `if #available` 分叉时，IRGen 没法在 field record / associated type record 里写一个 mangled name，于是写下 `0x09` 加一个指向 metadata accessor thunk 的指针（所谓 **kind-9 符号引用**）。离线读到这里，类型该在的位置只有一个裸地址。

本模块用 Capstone 反汇编那个 thunk（仅 ARM64），把它当成一段**类型构造程序**做符号求值：寄存器与栈槽里装的不是数值而是类型表达式，每个 call 解析到 thunk 会用到的那几个运行时入口之一（取 metadata 的 accessor、opaque 类型、mangled name 实例化，以及在运行时拼函数类型、元组、关联类型、ObjC 类的入口），函数离开时 `x0` 里的表达式就是答案。可用性检查的结果判定不了，就**两支都跑**，这两次运行正好是 `if #available` 的两个分支。

它也是 ObjC 成员表联结的所在地：把类的 ObjC 方法表逐项联结到实现它的 Swift 成员，要解码 ObjC 方法的 thunk，而解码器在这里。方法表与祖先链本身在 [SwiftObjCInterop](SwiftObjCInterop.md)。

它是普通的 library target，`SwiftDeclarationRendering` 直接依赖它，**没有开关**。最初一版放在 opt-in 的 SPM trait 后面、配 per-file `#if` 和进程级注册，2026-09-12 全部删掉：没有任何消费者想关掉它，那些机关只是多几处可以出错的地方。

## 从哪读起

1. 读 [`AccessorThunkReader`](SwiftThunkAnalysis/AccessorThunkReader.md) 的「一次读取的调用链」：`read(thunkAtOffset:in:ownerLayout:searchPaths:)` 依次解码、分析、起名，就是 thunk 一侧的骨架。
2. 新出现一种 thunk 形状读不出来，先看 [`AccessorThunkAnalyzer`](SwiftThunkAnalysis/AccessorThunkAnalyzer.md) 的形状与拒绝规则，再看 [`CapstoneThunkDecoder`](SwiftThunkAnalysis/CapstoneThunkDecoder.md) 是否把哪条指令解成了「未建模」。
3. ObjC 一侧从 [`ObjCMembers`](SwiftThunkAnalysis/ObjCMembers.md) 的 `table(forSwiftClassQualifiedName:in:)` 读起。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 指令解码 | `Instructions/CapstoneThunkDecoder`、`Instructions/ThunkInstruction` | Capstone 只在这里出现，指令转成与引擎无关的 `ThunkInstruction` |
| 符号求值 | `Analysis/ThunkTypeEvaluator`、`Analysis/ThunkTypeExpression`、`Analysis/ThunkFunctionTypeDecoding`、`Analysis/ThunkRegisterTracker` | 寄存器与栈槽装类型表达式，跟进控制流与合并 accessor；函数类型与元组的 flags 认不全就答 `nil` |
| thunk 形状识别 | `Analysis/AccessorThunkAnalyzer`、`Analysis/AccessorThunkProgram`、`Analysis/RuntimeHelperShapes` | 两种策略各跑一遍，按可用性检查分出候选与局限；按形状认剥了符号的运行时 helper 副本与 global actor 垫片 |
| 环境与调用目标解析 | `Resolution/MachOThunkEnvironment`、`Resolution/MetadataAccessorIndex`、`Resolution/LoadedImageFile`（已加载镜像的磁盘文件与地址换算，进程内读 thunk 用）、`Resolution/DependencyImageResolver`、`Resolution/ProtocolRequirementDescriptorIndex` | 每个调用目标是什么、一个槽里装着什么（函数、opaque 描述符、数据符号）、cache 里别的镜像的地址归谁；地址空间、桩链、槽解析与 cache 镜像定位在 MachOKitExtensions 的 [MachOAddressResolution](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/MachOAddressResolution.md) |
| 对外读取面 | `Resolution/AccessorThunkReader`、`Resolution/AccessorThunkOwnerLayout`、`Resolution/ThunkTypeNodeBuilder`、`SwiftThunkAnalysis.swift` | 入口，以及把求值结果拼回 demangle 树 |
| ObjC 成员表联结 | `ObjCMembers/ObjCMembers`、`ObjCMembers/ObjCMethodThunkReferences`、`ObjCMembers/ObjCProtocolWitnesses` | 方法表逐项联结到 Swift 成员；替 Swift 声明的 `@objc` 协议找 witness |

地址解析那一层原是本模块的 `Resolution/ThunkAddressSpace` 与 `CacheImageResolver`，提案 [0097](../../Evolutions/0097-offline-cross-references-and-symbolication.md)（离线交叉引用与符号化）第 3 步抽成本库的 `CodeAddressResolution`，提案 [0098](../../Evolutions/0098-move-cross-reference-layers.md)（交叉引用下两层搬家）搬去 MachOKitExtensions，交叉引用的文件模式共用。

## 重要类型

- [`AccessorThunkReader`](SwiftThunkAnalysis/AccessorThunkReader.md)：thunk 一侧的唯一入口；连带 `MachOThunkEnvironment`（调用目标怎么起名、按镜像缓存什么）、`ThunkTypeNodeBuilder`（带实参的 accessor 拼名字的两条路）、偏移口径，以及按输入形态列的「当前能读到什么」。
- [`AccessorThunkAnalyzer`](SwiftThunkAnalysis/AccessorThunkAnalyzer.md)：三种实测形状、版本检查的三种写法、在调用处按寄存器值认出的检查与转跳 thunk、两次符号求值（含没认出的二选一答空）、三条故意的拒绝；连带 `ThunkTypeEvaluator` 的跟进规则与它认的运行时入口、`RuntimeHelperShapes`、`ThunkFunctionTypeDecoding`。
- [`CapstoneThunkDecoder`](SwiftThunkAnalysis/CapstoneThunkDecoder.md)：Capstone v6 的解码边界，函数结尾怎么推出来。
- [`ObjCMembers`](SwiftThunkAnalysis/ObjCMembers.md)：两档联结证据、显式 selector 的判定前提、`ObjCProtocolWitnesses`。

## 关键契约

- **一个真实存在、完全限定、但是错的类型名，比一个占位符坏得多**：表达式里任何一块认不出（一个 flag 位、一个标签串、一个描述符），整个结果答 `nil`。见 [三条故意的拒绝](SwiftThunkAnalysis/AccessorThunkAnalyzer.md#三条故意的拒绝)。
- **有版本检查的 thunk，每一支都读出才给答案**，否则整个留占位：只剩一支时它会被印成不带条件的 `typealias`，读者分不清那是当前平台还是旧系统的类型。见 [`AccessorThunkReader`](SwiftThunkAnalysis/AccessorThunkReader.md#一次读取的调用链)。
- **没认出版本检查时，两遍求值读出不同的类型就整个答空**（`selectionNotRecognized`），不取先跑的那一遍；被跟进的函数这样选时，这次调用的结果按未知处理。唯一认得出的二选一是 noncopyable 字段的门：直接答 `$sytN + 8` 的那支是给旧 runtime 的替身，取另一支。见 [两次符号求值](SwiftThunkAnalysis/AccessorThunkAnalyzer.md#两次符号求值)。
- **在调用处按寄存器值认版本检查，只对环境已认出名字、目标写在指令里的检查函数做**：任意调用前都可能恰好放着四个小常量，无名的检查函数不猜，留占位（Photos、AgenticFeedbackUI）。
- **认不出的第二次检查也答空**：形状认出的检查函数被调了不止一处（剥了名字时它既不跟进也不按寄存器值认），或有名字的检查函数被调了却没认成检查，整个 thunk 答空——否则 `if #available(A) … else if #available(B) … else …` 读成两支、中间那支丢掉，或读出类型的那一遍被当成唯一答案。
- **可用性检查的调用永远不跟进**，它的结果必须保持未知，后面的条件分支才会两支都跑。检查藏在 [outlined helper](../../Glossary.md#outlined-helper) 里时，helper 照常跟进，不跟的是它尾调用的检查函数。
- **被跟进的函数没动过栈指针、且经 `ret` 或尾调用正常离开，才整份采纳它的寄存器与栈槽**；开过栈帧或半途结束的，按 AAPCS 只取 `x0`。见 [`AccessorThunkAnalyzer`](SwiftThunkAnalysis/AccessorThunkAnalyzer.md)。
- **cache 镜像的偏移不是文件偏移**，四套记账混用不报错只出错。见 [偏移口径](SwiftThunkAnalysis/AccessorThunkReader.md#偏移口径一个混用就静默出错的地方)。
- **「在不在本镜像内」用段范围判定**，不用 `offset(forAddress:)` 是否为 nil。
- **cache 里别的镜像的数据地址，持有镜像不能只问 `CacheImageLocator`**：它只看 `__TEXT`，cache 把所有镜像的 `__TEXT` 排成一段、数据另排一段，数据地址会被算到 `__TEXT` 那段最后一个镜像上。用 `MachOThunkEnvironment.foreignCacheImage(holding:)`（核对 segment，不中再到依赖镜像里按 segment 找）。
- **剥了符号的运行时 helper 按形状认，判据全部精确**（`RuntimeHelperShapes`）：任何一处不符就不是它，留占位，不放宽去「多认几个」。
- **环境每个 thunk 一个，镜像级的事实按镜像缓存**（`thunkResolution` 分组）。见 [环境与缓存](SwiftThunkAnalysis/AccessorThunkReader.md#环境每个-thunk-一个镜像级的事实按镜像缓存)。
- **显式 selector 只在祖先链与采纳的协议都读全时才判**，否则独立文件里每个 UIKit override 都会被误判成 `@objc(…)`。见 [`ObjCMembers`](SwiftThunkAnalysis/ObjCMembers.md#显式-selector-的判定)。
- **Swift 类的成员表按 Swift 全名取**，按运行时名取的是 ObjC 类的表，strip 后一条也联结不上。

## 测试锚点

`Tests/SwiftThunkAnalysisTests/`：`CapstoneThunkDecoderTests`（真实指令编码）、`AccessorThunkAnalyzerTests` 与 `ThunkTypeEvaluatorTests`（合成指令序列，不需要二进制）、`RuntimeHelperShapesTests`、`BoundDataSymbolTests`、`StrippedProtocolDescriptorTests`、`RuntimeBuiltTypeNodeTests`（在运行时拼类型的规则与节点形状）、`RuntimeBuiltThunkFixtureTests`（现编的带符号与剥了符号两份探针）、`ThirdPartyAppThunkSampleTests` 与 `CacheFrameworkThunkSampleTests`（按 `LC_UUID` 门控的真实样本）、`AccessorThunkTypeInGenericExtensionTests`（带实参 accessor 的两条拼法）、`StandaloneFileThunkResolutionTests`、`SimulatorStandaloneSwiftUIThunkTests` 与 `SimulatorCacheSwiftUIThunkTests`（模拟器运行时，`SimulatorRuntimeThunkResolutionTests.swift`，同一文件里还有 `ArchivedMacOSCacheSwiftUICoreMergedAccessorTests`）、`ArchivedIOSCacheThunkTests`、`MergedAccessorFixtureTests`、`ThunkEnvironmentImageTablesTests`（按镜像缓存的计时尺子）、`MalformedThunkInputTests`、`ForeignCacheMetadataNamingTests` 与 `PrespecializedMetadataNamingTests`（常量 metadata 与 ObjC 类在别的镜像、预特化 record 不命名）、`ProbeImageExclusivityScanTests`（读探针镜像的套件都声明独占）、`ARM64InstructionDecodingTests.swift` 里的 `ARM64InstructionWordTests` 与 `ARM64TrampolineTests`（MachOKitExtensions 的 `ARM64InstructionDecoding` 拿 Capstone 逐条对照，`MachOAddressResolution` 认跳板靠它；`InstructionEncoding.swift` 照编码表手写指令）。各套件钉住什么见各类型文档的「测试」一节。ObjC 成员表的端到端测试在 SwiftDumpTests 的 `ObjCMemberDumpTests` 与 SwiftInterfaceTests 的 `ObjCMemberRecoveryTests`。

反汇编 resolver 是每个 task 的默认值，所以快照基线里 fixture 的 kind-9 字段就是解析后的类型；要看占位符的测试自己 scope 一个什么都不答的 resolver，见 [`AccessorThunkReader`](SwiftThunkAnalysis/AccessorThunkReader.md#测试)。

## 相关文档

- [AccessorThunkResolutionExplained.md](../AccessorThunkResolutionExplained.md)：白话讲解与代码地图，**从这里开始读**。
- [AccessorFunctionReferenceRendering.md](../AccessorFunctionReferenceRendering.md)：读不出来时渲染层怎么表达。
- [OpaqueReturnTypeResolution.md](../OpaqueReturnTypeResolution.md)：opaque 返回类型的领域知识（描述符编码、字节级调试）。
- [ObjCMemberRecovery.md](../ObjCMemberRecovery.md)、[SwiftDeclaredObjCProtocols.md](../SwiftDeclaredObjCProtocols.md)：ObjC 成员表联结与 `@objc` 协议 witness 的实现说明。
- [SwiftObjCInterop.md](SwiftObjCInterop.md)：方法表、祖先链与成员表的另一半。
- 演进提案（按时间顺序）：[0028](../../Evolutions/0028-offline-opaque-accessor-thunk-resolution.md) 离线解析起步 · [0029](../../Evolutions/0029-thunk-type-construction-evaluation.md) 换成符号求值 · [0030](../../Evolutions/0030-standalone-file-thunk-resolution.md) 非 cache 文件 · [0031](../../Evolutions/0031-merged-accessor-inline-evaluation.md) 合并 accessor · [0032](../../Evolutions/0032-cache-stub-islands-and-unmodelled-instructions.md) stub island 与未建模指令 · [0033](../../Evolutions/0033-by-name-opaque-reference-expansion.md) 按名字的跨镜像 opaque 展开 · [0071](../../Evolutions/0071-swift-capstone-7.md) 迁到 swift-capstone 7 · [0119](../../Evolutions/0119-outlined-accessor-thunks.md) 按体积优化编出的 thunk（outlined helper、opaque 类型分支、SIMD 寄存器、跟随 re-export 的依赖查找） · [0120](../../Evolutions/0120-runtime-built-thunk-types.md) 在运行时拼类型的 thunk（函数类型、元组、关联类型、ObjC 类、剥了符号的 helper 副本、cache 里别的镜像）。
