# SwiftThunkAnalysis 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 细节文档见文末[「相关文档」](#相关文档)；本文负责全貌与分工，不复述细节。
>
> 入门请先读[《AccessorThunkResolutionExplained》](../AccessorThunkResolutionExplained.md)——三个真实 thunk 逐行翻译、离线四步、代码地图。本文是那份讲解的模块视角索引。

## 模块定位

SwiftThunkAnalysis 干一件事：**不执行 thunk，把它算出来**。

起因是 SE-0360 的 availability-conditional opaque result type。当一个 `some View` 的具体类型随 `if #available` 分叉时，IRGen 没法在 field record / associated type record 里写一个 mangled name，于是写下 `0x09` 加一个指向 metadata accessor thunk 的指针（所谓 **kind-9 符号引用**）。离线读到这里就是一个裸地址杵在类型该在的位置。

本模块用 Capstone 反汇编那个 thunk（仅 ARM64），把它当成一段**类型构造程序**做符号求值：寄存器与栈槽里装的不是数值而是类型表达式，每个 call 解析到 thunk 会用到的那几个运行时入口之一，函数离开时 `x0` 里的表达式就是答案。可用性检查的结果判定不了，就**两支都跑**——这两次运行正好是 `if #available` 的两个分支。

它是一个普通 library target，`SwiftDeclarationRendering` 直接依赖它，**没有开关**。（最初一版把它放在 opt-in 的 SPM trait 后面、配 per-file `#if` 和进程级注册，2026-09-12 全部删掉：没有任何消费者想关掉它，那些机关只是多几处可以出错的地方。）

## 文件 → 子系统对照

| 子系统 | 文件 |
|---|---|
| 1. 指令解码 | `Instructions/CapstoneThunkDecoder`、`Instructions/ThunkInstruction` |
| 2. 符号求值 | `Analysis/ThunkTypeEvaluator`、`Analysis/ThunkTypeExpression`、`Analysis/ThunkRegisterTracker` |
| 3. thunk 形状识别 | `Analysis/AccessorThunkAnalyzer`、`Analysis/AccessorThunkProgram` |
| 4. 环境与调用目标解析 | `Resolution/MachOThunkEnvironment`、`Resolution/MetadataAccessorIndex`、`Resolution/DependencyImageResolver`；地址空间、桩链、槽解析与 cache 镜像定位在 MachOKitExtensions 的 [MachOAddressResolution](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/MachOAddressResolution.md)（原 `Resolution/ThunkAddressSpace` 与 `CacheImageResolver`，提案 `offline-cross-references-and-symbolication` 第 3 步抽成本库的 `CodeAddressResolution`，提案 `move-cross-reference-layers` 搬去 MachOKitExtensions，交叉引用的文件模式共用） |
| 5. 对外读取面 | `Resolution/AccessorThunkReader`、`Resolution/AccessorThunkOwnerLayout`、`Resolution/ThunkTypeNodeBuilder`、`SwiftThunkAnalysis` |
| 6. ObjC 成员表联结 | `ObjCMembers/ObjCMembers`、`ObjCMembers/ObjCMethodThunkReferences` — 复用子系统 1 的解码器与 2 的寄存器跟踪，把一个 ObjC 方法的 IMP 反汇编、收它引用的地址换成 Swift 符号，把类的每一条 ObjC 方法联结到实现它的 Swift 成员——`@objc`、`override`、显式 selector 三个事实的第二档证据（提案 `objc-ancestor-override-recovery` 与 `objc-member-selector-recovery`；hierarchy 与接缝在 SwiftObjCInterop，只有联结表在这里，因为解码器在这里）。见 [ObjCMemberRecovery.md](../ObjCMemberRecovery.md)。`ObjCMembers/ObjCProtocolWitnesses` 在这张表上替 Swift 声明的 `@objc` 协议找实现每条要求的成员：Swift 类的表按 Swift 全名取（按运行时名取的是 ObjC 类的表，strip 后联结不上 Swift 类的成员），声明的上下文换成协议，显式 selector 按编译器的推导判断。见 [SwiftDeclaredObjCProtocols.md](../SwiftDeclaredObjCProtocols.md) |

## 当前能读到什么

按输入形态列，这是判断「某个 witness 读不出来算不算 bug」的基准：

| 输入 | 状态 |
|---|---|
| dyld shared cache 里的镜像（macOS 14.7 – 26.6、iOS 设备 cache、iOS 27 模拟器 cache） | 完整解析。跨镜像调用是 rebase 地址或镜像间跳板（读槽的 stub / 算地址的 stub island），都跟得下去；跳板的形状由 MachOKitExtensions 的 `ARM64InstructionDecoding` 里的 `ARM64Trampoline` 认，与 CrossReferenceAnalysis 共用一份（此前用 Capstone 加寄存器跟踪认，行为相同） |
| 独立文件（第三方 app、iOS 26 及更早的模拟器运行时、即时编译的 fixture） | 完整解析，前提是给得出依赖搜索路径。跨镜像调用全是 GOT bind（只有名字），靠依赖镜像的 export trie + accessor 索引解名。依赖镜像是根的直接依赖加上它们 re-export 的库（`DependencyImageResolver` 用 MachOKitExtensions 3.7.0 起的 `DependencyTraversal.directAndReexported`）：只链接 SwiftUI 的 macOS 二进制要到 SwiftUICore 里找 `ModifiedContent` 的 accessor 与 `onChange` 一类的 opaque 描述符 |
| 按体积优化编出的 thunk（machine outliner 拆出 [outlined helper](../../Glossary.md#outlined-helper)，首例 macOS 27.2 的 ControlCenter） | 完整解析。版本检查的四个立即数在 helper 里也认（helper 不动栈指针、以 `b` 尾调用检查函数，跳过 arm64e 的返回地址校验）；跟进没动过栈指针、且经 `ret` 或尾调用正常离开的被调函数时，它离开时的寄存器、SIMD 字与栈槽整份归调用方；开过栈帧的、或半途结束（`brk`、建模不了的条件分支、跳出解码范围、步数耗尽）的，照旧按 AAPCS 只取 `x0`。开栈帧的 helper 不采纳，样本里还没有 |
| `swift_getOpaqueTypeMetadata2` 选出的 opaque 类型分支 | 完整解析。描述符是本镜像地址，或按名 bind 到别的镜像的 `…QOMQ`；实参槽位去掉描述符泛型上下文的最后一层（opaque 结果类型自己）和挂在它上面的见证表；节点按命名声明分层，与 `SymbolicDemangler` 读同一引用得到的节点相同。描述符在 cache 里另一个镜像、或分不清层时留占位 |
| 编译器合并的 `…MaTm` accessor | 跟进函数体求值（真正的 accessor 从 `x3` 传入，函数体只查缓存再 `blr x3`） |
| 按名字引用的、属于**别的镜像**的 opaque 类型 | 重新 mangle 出描述符符号名、定位镜像、在那个镜像里展开 |
| macOS 27.0 的 cache（`dyld_v1arm64ex1`） | **打不开**。`MachOKit` 的 `DyldCacheHeader._cpuType` 不认这个 magic，要先改 MachOKit |

## 关键契约

### Capstone v6 的解码边界

依赖 swift-capstone 7 的 `AARCH64` trait。解码器创建一个 `Disassembler<AArch64>`，在 `forEachInstruction`
的闭包里把每条指令就地转成 `ThunkInstruction`：swift-capstone 借出的指令视图带不出闭包，Capstone 的任何
东西都不会留到 `decode` 返回之后。

capstone v6 的指令编号可能是底层操作码，但操作数已经采用显示别名的形状，例如 `cmp` 是 `SUBS` 编号加两个
比较输入，`mov x0, sp` 是 `ADD` 编号加两个寄存器。解码器按 swift-capstone 报告的别名（`alias` 为
`.aliasMov`、`.aliasCmp`）决定怎么解释操作数；6.x 没有这个字段时靠「编号 + mnemonic」配对，做的是同一件
事。普通 `orr` 没有复制语义，仍走未建模指令的寄存器作废通路。

立即数的 `lsl` 修饰必须计入数值，完整 `mov` 常量不得重复移位。写回读 swift-capstone 的
`writesBackBaseRegister`：只在基址寄存器被更新时为真（前索引 `[x1, #8]!`、后索引 `[x1], #8`）。它不是
Capstone 自己的 `writeback` 标志——那个标志对任何绑定操作数都置位，`movk`、`cas` 也算。仅凭基址出现在写
寄存器列表中同样不能判定写回，因为 `ldr x0, [x0]` 也会写 `x0`。后索引的访问偏移为零，更新量不是本次访问
的偏移。现有求值器仍保守处理写回的成对访存，未新增栈更新模拟。

字面量 `ldr xN, <label>` 的标签，Capstone 记成一个没有基址寄存器的内存操作数，位移是按指令地址算好的槽位地址（不是立即数操作数，`adr` 才是）；解码成 `ThunkOperation.loadFromSlot`，求值时与 `adrp` / `ldr` 一样按槽位读（文件里存的指针、运行时能力标志、bind 到的函数，或 bind 到的 opaque 类型描述符的名字；环境分类不了的其余 bind 读成未知，对它的条件分支交给策略）。ld64（Xcode 14 及更早，或 Xcode 15、16 加 `-ld_classic`）会把槽位在一兆字节以内的 `adrp` / `ldr` 改写成 `nop` / 这条指令，第三方 App 里常见；0.24.0 之前把它当成不建模的指令，载入的值丢失。32 位的 `ldr wN, <label>` 不是指针，仍不建模。改写过的桩（`nop` / `ldr x16, <槽>` / `br x16`）由 `ARM64Trampoline` 认，见 [CrossReferenceAnalysis](CrossReferenceAnalysis.md)「链接器改写过的代码」。

SIMD&FP 寄存器的各种宽度（`b`、`h`、`s`、`d`、`q`、`v`）折叠成同一个 `ThunkRegister.simd(_:)`；`q` / `d` 宽度的 `ldr` / `ldur` / `str` / `stur` / `ldp` / `stp` 解码成 `loadSIMDRegistersFromMemory` / `storeSIMDRegistersToMemory`，求值器按 64 位字记它们的值——outlined helper 拆开的 thunk 用 `q0` 一次搬两个实参字。更窄的宽度、两个寄存器宽度不同的成对访问、literal load、带索引与写回的寻址仍走未建模指令，写到的 SIMD 寄存器作废。取操作数的 `generalPurposeRegister(from:)` 只认通用寄存器，所以向量 `mov`、`umov` 一类不会被当成通用寄存器之间的 `mov`。

这些契约由 `CapstoneThunkDecoderTests` 的真实指令编码固定；跨仓库方案沿用
[已交付工作分支的嵌套字段提案](https://github.com/MxIris-Reverse-Engineering/swift-decompiler/blob/2e038982a8d19600d6cd082bcf42603f4f52115b/docs/evolutions/draft-nested-coordinate-field-extents.md)。
v6 迁移的授权与验证记录见[项目演进日志](../ProjectEvolutionLog.md#58-capstone-v6-解码与反编译器依赖对齐)，迁到
swift-capstone 7 见[提案](../../Evolutions/0071-swift-capstone-7.md)。

### 三条故意的拒绝

每一条都只降级受影响的那一支，不影响整棵树。它们的共同逻辑是：**一个真实存在、完全限定、但是错的类型名，比一个占位符坏得多**。

1. 一支如果**构造**类型而不是查一个类型，就不能拿它的第一个调用当答案——那会命名一个中间值。（`FeedbackGenerator.Body` 曾因此被印成 `_TaskValueModifier`。）
2. 不认识的 `csel` 条件码不产出候选：在两个真实类型之间掷硬币，不如不答。
3. 泛型描述符的 accessor 没有实参就不给它命名。（`PlatformAccessibilitySettingsDefinition.cache` 曾因此被印成 `Array<LayoutDirection>`，实际是 `Mutex<Storage>`。）

可用性检查自身的调用**永远不跟进**——它的结果必须保持未知，后面那个 `cbz` 才会被两支都跑。检查藏在 outlined helper 里时，helper 照常跟进（它在立即数之前可能先取了 thunk 的实参），不跟的是 helper 尾调用的检查函数；`PlatformAvailabilityCheck.checkFunctionAddress` 记的也是检查函数，不是 helper。

### accessor 带着实参时，类型名的两条拼法

`ThunkTypeNodeBuilder.boundTypeNode` 把「调用了某个类型的 accessor、传了这些实参」拼回类型名，按 accessor 收的实参分两条路：

- **类型的整个泛型上下文里每个参数都带 key argument**：thunk 传进来的实参正好一个参数一个。按 `GenericParameterDepthLayout` 分层，再交给 `SymbolicDemangler.instantiatedTypeNode` 照运行时的规则拼名字，extension 上下文和被扩展的类型都能处理。`extension Outer where A: Hashable { struct Inner<B>: ~Copyable }` 的 accessor 收 `A` 和 `B` 两个实参，走这条路，得到 `Outer<A>.Inner<B>`。
- **否则**（有参数被 same-type 约束固定，运行时自己推出来而不是接收）：沿类型上下文逐层绑定各层自己的 key 参数。extension 的参数不算这条遍历的一层，所以 `extension Outer where A == Int { struct Inner<B> }` 只收 `B` 的实参也对得上，拼出 `Outer< where A == Swift.Int>.Inner<A>`。

只有第二条的时候，第一种形状对不上个数（遍历只数到 `Inner` 的 1 个参数），整个放弃，字段印成 `accessor function at …`（PR #131 review 第 13 条，回归测试 `AccessorThunkTypeInGenericExtensionTests`）。第一版修法把第二条整个换掉，复现测试和全量都是绿的，却让 same-type 约束 extension 里的类型也退化成 `accessor function at …`——那是第二条本来能处理、第一条会放弃的输入；同一个测试文件里的守护测试钉着这个形状。替换一段旧逻辑时，要专门拿旧逻辑能处理的输入去比，不能只看测试。「extension 固定了一部分参数、另一部分仍要接收」的混合形状两条路都对不上，照旧放弃。

### 偏移口径：一个混用就静默出错的地方

对 dyld shared cache 里的镜像，`MachOSwiftSection` 全线使用的偏移是 `unslidVirtualAddress - sharedRegionStart`，**不是文件偏移**。同一个镜像上还并存着另外三套记账，彼此差值固定但都不等价：

- `segment.fileOffset` / `headerStartOffsetInCache`（subcache 文件偏移）
- `MachOFile.fileOffset(of:)`（文件记账，**不是** `readElements(offset:)` 所取偏移的逆运算）
- `FullDyldCache.address(of:)`（第三套）

混用不会抛错。`adrp` 是拿指令自身地址算页基址的，所以一个不到一页的误差照样能算出一个可计算、看起来合理、指向邻居镜像的候选地址（实测现象：SwiftUI 的候选看起来住在 `TextRecognition` 的 `__AUTH_CONST` 里）。本模块统一走 `resolveRebase(fileOffset:)`。

同类陷阱还有一个：`ExportedSymbol.offset` 是**相对 mach header** 的偏移，`MachOKit` 对 cache 镜像原样交出，所以它在那里不是文件偏移。唯一正确的换算是 `ImageAddressSpace.address(forExportedSymbolOffset:)`（MachOKitExtensions 的 MachOAddressResolution）（`__TEXT` 地址加偏移），dylib、可执行文件、cache 镜像通用。

### 「在不在本镜像内」用段范围判定

`ImageAddressSpace.containsAddress(_:)` 是段范围测试，**不能**用 `offset(forAddress:)` 是否返回 nil 来代替：对 cache 镜像那个换算只是一次减法，cache 里任何地址它都答得出来。

### 环境每个 thunk 一个，镜像级的事实按镜像缓存

`AccessorThunkReader.read` 每读一个 thunk 就新建一个 `MachOThunkEnvironment`，环境里记下的调用目标、解码过的函数只活到这次读完。所以凡是只取决于镜像、又要扫一遍大表的东西，都不能挂在环境上，要放进 `thunkResolution` 组的按镜像缓存：`MetadataAccessorIndex`（扫 `__swift5_types`）、`DependencyImageResolver`、`CacheImageLocator`（cache 里全部镜像的地址表，加上已打开的目标镜像与它们导出的运行时入口；类型在 MachOKitExtensions 的 MachOAddressResolution，按镜像的缓存在这里），以及给调用目标起名用的镜像自带运行时符号（`__swift_instantiateConcreteTypeFromMangledNameV2` 一类，从原始符号表里挑出来）。后两样原先挂在环境上，于是每读一个 thunk 就把整张符号表重扫一遍、把 cache 里约四千个镜像的路径重读一遍、把调用到的镜像重开一遍：离线读 SwiftUI 的 interface，约六分之一的时间花在这上面。`CacheImageLocator` 会被多个环境共用，所以它记下的已打开镜像与导出入口表加了锁，查找在锁外做、先存者胜。回归测试 `ThunkEnvironmentImageTablesTests` 拿直接读一遍对应大表的耗时当尺子，新环境第一次查调用目标必须比它快 5 倍以上。两边交替各量 10 轮、各取最快的一轮再比：只量一次时，CI 的 3 核机器上被一次偶然变慢的测量打红过。

## 测试注意

反汇编 resolver 是每个 task 的默认值，所以 fixture 的 kind-9 field record 在 dump / interface 快照基线里就是解析后的声明类型。需要占位符渲染（类型内部印 `accessor function at N`）的测试要自己 scope 一个什么都不答的 resolver：

```swift
AccessorThunkResolution.$taskResolver.withValue(UnreadableAccessorThunkResolver()) {
    // …
}
```

没有进程级 resolver，所以并行套件之间不会互相串。

## 相关文档

- [ObjCMemberRecovery.md](../ObjCMemberRecovery.md)——子系统 6：ObjC 方法 thunk 的引用解码怎么把方法表条目联结到 Swift 成员，给 `@objc` / `override` / 显式 selector 当证据。
- [AccessorThunkResolutionExplained.md](../AccessorThunkResolutionExplained.md)——白话讲解与代码地图，**从这里开始读**。
- [AccessorFunctionReferenceRendering.md](../AccessorFunctionReferenceRendering.md)——读不出来时渲染层怎么表达。
- [OpaqueReturnTypeResolution.md](../OpaqueReturnTypeResolution.md)——opaque 返回类型的领域知识（描述符编码、字节级调试）。
- 演进提案（按时间顺序，一份一批）：[0028](../../Evolutions/0028-offline-opaque-accessor-thunk-resolution.md) 离线解析起步 · [0029](../../Evolutions/0029-thunk-type-construction-evaluation.md) 换成符号求值 · [0030](../../Evolutions/0030-standalone-file-thunk-resolution.md) 非 cache 文件 · [0031](../../Evolutions/0031-merged-accessor-inline-evaluation.md) 合并 accessor · [0032](../../Evolutions/0032-cache-stub-islands-and-unmodelled-instructions.md) stub island 与未建模指令 · [0033](../../Evolutions/0033-by-name-opaque-reference-expansion.md) 按名字的跨镜像 opaque 展开 · [outlined-accessor-thunks](../../Evolutions/draft-outlined-accessor-thunks.md) 按体积优化编出的 thunk（outlined helper、opaque 类型分支、SIMD 寄存器、跟随 re-export 的依赖查找）。
