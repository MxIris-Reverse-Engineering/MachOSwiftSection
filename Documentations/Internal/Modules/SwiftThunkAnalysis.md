# SwiftThunkAnalysis 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`SwiftThunkAnalysis/`](SwiftThunkAnalysis/) 目录下。入门讲解先读 [AccessorThunkResolutionExplained.md](../AccessorThunkResolutionExplained.md)：三个真实 thunk 逐行翻译、离线四步、代码地图。

## 模块定位

SwiftThunkAnalysis 干一件事：**不执行 thunk，把它算出来**。

起因是 SE-0360 的 availability-conditional opaque result type。一个 `some View` 的具体类型随 `if #available` 分叉时，IRGen 没法在 field record / associated type record 里写一个 mangled name，于是写下 `0x09` 加一个指向 metadata accessor thunk 的指针（所谓 **kind-9 符号引用**）。离线读到这里，类型该在的位置只有一个裸地址。

本模块用 Capstone 反汇编那个 thunk（仅 ARM64），把它当成一段**类型构造程序**做符号求值：寄存器与栈槽里装的不是数值而是类型表达式，每个 call 解析到 thunk 会用到的那几个运行时入口之一，函数离开时 `x0` 里的表达式就是答案。可用性检查的结果判定不了，就**两支都跑**，这两次运行正好是 `if #available` 的两个分支。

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
| 符号求值 | `Analysis/ThunkTypeEvaluator`、`Analysis/ThunkTypeExpression`、`Analysis/ThunkRegisterTracker` | 寄存器与栈槽装类型表达式，跟进控制流与合并 accessor |
| thunk 形状识别 | `Analysis/AccessorThunkAnalyzer`、`Analysis/AccessorThunkProgram` | 两种策略各跑一遍，按可用性检查分出候选与局限 |
| 环境与调用目标解析 | `Resolution/MachOThunkEnvironment`、`Resolution/MetadataAccessorIndex`、`Resolution/DependencyImageResolver` | 每个调用目标是什么、一个槽里装着什么；地址空间、桩链、槽解析与 cache 镜像定位在 MachOKitExtensions 的 [MachOAddressResolution](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/MachOAddressResolution.md) |
| 对外读取面 | `Resolution/AccessorThunkReader`、`Resolution/AccessorThunkOwnerLayout`、`Resolution/ThunkTypeNodeBuilder`、`SwiftThunkAnalysis.swift` | 入口，以及把求值结果拼回 demangle 树 |
| ObjC 成员表联结 | `ObjCMembers/ObjCMembers`、`ObjCMembers/ObjCMethodThunkReferences`、`ObjCMembers/ObjCProtocolWitnesses` | 方法表逐项联结到 Swift 成员；替 Swift 声明的 `@objc` 协议找 witness |

地址解析那一层原是本模块的 `Resolution/ThunkAddressSpace` 与 `CacheImageResolver`，提案 [0097](../../Evolutions/0097-offline-cross-references-and-symbolication.md)（离线交叉引用与符号化）第 3 步抽成本库的 `CodeAddressResolution`，提案 [0098](../../Evolutions/0098-move-cross-reference-layers.md)（交叉引用下两层搬家）搬去 MachOKitExtensions，交叉引用的文件模式共用。

## 重要类型

- [`AccessorThunkReader`](SwiftThunkAnalysis/AccessorThunkReader.md)：thunk 一侧的唯一入口；连带 `MachOThunkEnvironment`（调用目标怎么起名、按镜像缓存什么）、`ThunkTypeNodeBuilder`（带实参的 accessor 拼名字的两条路）、偏移口径，以及按输入形态列的「当前能读到什么」。
- [`AccessorThunkAnalyzer`](SwiftThunkAnalysis/AccessorThunkAnalyzer.md)：三种实测形状、两次符号求值、三条故意的拒绝；连带 `ThunkTypeEvaluator` 的跟进规则。
- [`CapstoneThunkDecoder`](SwiftThunkAnalysis/CapstoneThunkDecoder.md)：Capstone v6 的解码边界，函数结尾怎么推出来。
- [`ObjCMembers`](SwiftThunkAnalysis/ObjCMembers.md)：两档联结证据、显式 selector 的判定前提、`ObjCProtocolWitnesses`。

## 关键契约

- **一个真实存在、完全限定、但是错的类型名，比一个占位符坏得多**：读不准的一支只降级它自己。见 [三条故意的拒绝](SwiftThunkAnalysis/AccessorThunkAnalyzer.md#三条故意的拒绝)。
- **可用性检查的调用永远不跟进**，它的结果必须保持未知，后面的条件分支才会两支都跑。检查藏在 [outlined helper](../../Glossary.md#outlined-helper) 里时，helper 照常跟进，不跟的是它尾调用的检查函数。
- **被跟进的函数没动过栈指针、且经 `ret` 或尾调用正常离开，才整份采纳它的寄存器与栈槽**；开过栈帧或半途结束的，按 AAPCS 只取 `x0`。见 [`AccessorThunkAnalyzer`](SwiftThunkAnalysis/AccessorThunkAnalyzer.md)。
- **cache 镜像的偏移不是文件偏移**，四套记账混用不报错只出错。见 [偏移口径](SwiftThunkAnalysis/AccessorThunkReader.md#偏移口径一个混用就静默出错的地方)。
- **「在不在本镜像内」用段范围判定**，不用 `offset(forAddress:)` 是否为 nil。
- **环境每个 thunk 一个，镜像级的事实按镜像缓存**（`thunkResolution` 分组）。见 [环境与缓存](SwiftThunkAnalysis/AccessorThunkReader.md#环境每个-thunk-一个镜像级的事实按镜像缓存)。
- **显式 selector 只在祖先链与采纳的协议都读全时才判**，否则独立文件里每个 UIKit override 都会被误判成 `@objc(…)`。见 [`ObjCMembers`](SwiftThunkAnalysis/ObjCMembers.md#显式-selector-的判定)。
- **Swift 类的成员表按 Swift 全名取**，按运行时名取的是 ObjC 类的表，strip 后一条也联结不上。

## 测试锚点

`Tests/SwiftThunkAnalysisTests/`：`CapstoneThunkDecoderTests`（真实指令编码）、`AccessorThunkAnalyzerTests` 与 `ThunkTypeEvaluatorTests`（合成指令序列，不需要二进制）、`AccessorThunkTypeInGenericExtensionTests`（带实参 accessor 的两条拼法）、`StandaloneFileThunkResolutionTests`、`SimulatorRuntimeThunkResolutionTests`、`ArchivedIOSCacheThunkTests`、`MergedAccessorFixtureTests`、`ThunkEnvironmentImageTablesTests`（按镜像缓存的计时尺子）、`MalformedThunkInputTests`。各套件钉住什么见各类型文档的「测试」一节。ObjC 成员表的端到端测试在 SwiftDumpTests 的 `ObjCMemberDumpTests` 与 SwiftInterfaceTests 的 `ObjCMemberRecoveryTests`。

反汇编 resolver 是每个 task 的默认值，所以快照基线里 fixture 的 kind-9 字段就是解析后的类型；要看占位符的测试自己 scope 一个什么都不答的 resolver，见 [`AccessorThunkReader`](SwiftThunkAnalysis/AccessorThunkReader.md#测试)。

## 相关文档

- [AccessorThunkResolutionExplained.md](../AccessorThunkResolutionExplained.md)：白话讲解与代码地图，**从这里开始读**。
- [AccessorFunctionReferenceRendering.md](../AccessorFunctionReferenceRendering.md)：读不出来时渲染层怎么表达。
- [OpaqueReturnTypeResolution.md](../OpaqueReturnTypeResolution.md)：opaque 返回类型的领域知识（描述符编码、字节级调试）。
- [ObjCMemberRecovery.md](../ObjCMemberRecovery.md)、[SwiftDeclaredObjCProtocols.md](../SwiftDeclaredObjCProtocols.md)：ObjC 成员表联结与 `@objc` 协议 witness 的实现说明。
- [SwiftObjCInterop.md](SwiftObjCInterop.md)：方法表、祖先链与成员表的另一半。
- 演进提案（按时间顺序）：[0028](../../Evolutions/0028-offline-opaque-accessor-thunk-resolution.md) 离线解析起步 · [0029](../../Evolutions/0029-thunk-type-construction-evaluation.md) 换成符号求值 · [0030](../../Evolutions/0030-standalone-file-thunk-resolution.md) 非 cache 文件 · [0031](../../Evolutions/0031-merged-accessor-inline-evaluation.md) 合并 accessor · [0032](../../Evolutions/0032-cache-stub-islands-and-unmodelled-instructions.md) stub island 与未建模指令 · [0033](../../Evolutions/0033-by-name-opaque-reference-expansion.md) 按名字的跨镜像 opaque 展开 · [0071](../../Evolutions/0071-swift-capstone-7.md) 迁到 swift-capstone 7 · [0119](../../Evolutions/0119-outlined-accessor-thunks.md) 按体积优化编出的 thunk（outlined helper、opaque 类型分支、SIMD 寄存器、跟随 re-export 的依赖查找）。
