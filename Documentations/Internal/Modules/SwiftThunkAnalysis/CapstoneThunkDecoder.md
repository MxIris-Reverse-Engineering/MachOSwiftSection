# `CapstoneThunkDecoder`

> 类型参考文档（type reference），属于 [SwiftThunkAnalysis 模块](../SwiftThunkAnalysis.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/SwiftThunkAnalysis/Instructions/CapstoneThunkDecoder.swift`、`ThunkInstruction.swift`。

## 它是什么

`CapstoneThunkDecoder` 把一段 ARM64 机器码解成 `ThunkInstruction` 数组。它是模块里**唯一**知道 Capstone 存在的文件：上面的形状识别与求值只认 `ThunkInstruction.swift` 里与引擎无关的词汇（`ThunkOperation`：`call`、`branch`、`branchIfZero`、`loadFromSlot`、`conditionalSelect`、`indirectCall`……），所以能拿合成序列驱动，换引擎或加 x86_64 只换这一个文件。

用反汇编器而不是手写解码，是提案调研时量出来的两个理由：thunk 已经不止一种形状、还随编译器漂移，手写就要每种形状一个位域读取器；而手写解码最容易错的正是 PC 相对的算术，`adrp` 的页基址相对指令自身地址，拿*文件偏移*去算会静默得出一个位置错了的、看起来合理的地址。（CrossReferenceAnalysis 为了速度走的是手写解码，那是另一笔取舍。）

两个入口共用它：`AccessorThunkReader` 读 accessor thunk（上限 `constructionMaximumInstructionCount` = 160 条，构造型 thunk 连两支约九十条），`ObjCMethodThunkReferences` 读 ObjC 方法的 thunk（上限 96 条）。默认上限 `defaultMaximumInstructionCount` = 48；上限存在是为了让定位错了的偏移落进无关代码时停下，而不是反汇编整个 `__TEXT`。

## 函数结尾怎么推出来

thunk 没有符号也没有大小，紧挨着下一个函数躺在剥过符号的 `__TEXT` 里，结尾只能**推出来**。`decodeFunction` 用标准的线性扫描规则：`ret`（含带指针认证的 `retaa` / `retab`，以前当普通指令读，解码器会一路走进下一个函数）、目标在已解码字节之外的 `b`（尾调用），或者跳回函数里已解码代码的 `b`，结束函数，**前提是**之前见过的分支都没有指向它后面。这个前提把 `if #available` 的两半拼在一起：满足的那支以一个跳过不满足那支的 `b` 结束，停在那里会默默丢掉两个候选之一，而那正是本模块存在的全部意义。往回跳的 `b` 同样不会顺序执行下去：慢路径放在 `ret` 后面、最后 `b` 回快慢两路共用的收尾，是剥了符号的 mangled-name helper 副本的常见写法（Ducky 0.25.0 的 `0x1000030b0`）。以前把它当函数内跳转、接着往下读，读进了下一个函数和它的调用，副本因此不再是「只调一次」的 helper，认不出来。

反过来，一个向前、目标落在窗口内又叫不出名的 `b` 照规则是函数内跳转，夹在中间的字节会被接着读下去。thunk 或 ObjC IMP 的第一条就是这样一条 `b X` 时，读进来的是别的函数；解码器不改，两个调用方看第一条指令自己处理：`AccessorThunkAnalyzer.analyze` 改为分析 `X`，`ObjCMethodThunkReferences.referencedAddresses` 只引用 `X`。

另一条例外：一个向前、指向调用方叫得出名的函数（`isKnownFunction`）的 `b` 是尾调用，不是跳转。那个函数可能就在窗口里紧跟着（fixture 的 thunk 尾调用本镜像自带的 `__swift_instantiateConcreteTypeFromMangledNameV2` 副本，它就在后面），当跳转读会把这个函数延伸进那个函数。

## Capstone v6 的解码边界

依赖 swift-capstone 7（底层 Capstone v6），`Package.swift` 只转发它的 `AARCH64` trait：解码器只做 ARM64。`decode` 创建一个 `Disassembler<AArch64>`，在 `forEachInstruction` 的闭包里把每条指令就地转成 `ThunkInstruction`：swift-capstone 借出的指令视图带不出闭包，Capstone 的任何东西都不会留到 `decode` 返回之后。

**别名决定操作数怎么读。** Capstone v6 的指令编号可能是底层操作码，但操作数已经是显示别名的形状：`cmp` 是 `SUBS` 编号加两个比较输入，`mov x0, sp` 是 `ADD` 编号加两个寄存器，`mov x0, x1` 是 `orr` 加两个操作数。解码器按 swift-capstone 报告的别名（`alias` 为 `.aliasMov`、`.aliasCmp`）决定怎么解释操作数（`semanticInstruction(of:)`）。普通 `orr` 没有复制语义，仍走未建模指令的寄存器作废通路。

**立即数与写回。** 立即数的 `lsl` 修饰必须计入数值，完整的 `mov` 常量不得重复移位。写回读 swift-capstone 的 `writesBackBaseRegister`：只在基址寄存器被更新时为真（前索引 `[x1, #8]!`、后索引 `[x1], #8`）。它不是 Capstone 自己的 `writeback` 标志，那个标志对任何绑定操作数都置位，`movk`、`cas` 也算；仅凭基址出现在写寄存器列表里也不能判定写回，`ldr x0, [x0]` 同样写 `x0`。后索引的访问偏移为零，更新量不是本次访问的偏移。求值器只建模一种写回：往栈上的前序成对存储（序言里的 `stp x29, x30, [sp, #-16]!`），按位移挪栈指针、保留栈内容；后序写回与基址不在栈上的写回仍让栈指针变未知（见 [`AccessorThunkAnalyzer`](AccessorThunkAnalyzer.md) 的求值器规则）。`movk` 解码成 `moveImmediateKeepingOtherBits(destination:value:shift:)`，立即数与移位分开存、不预先移好：它只替换那 16 位、保留其余位，函数类型的 flags 字就这样拼出（`mov w0, #2; movk w0, #0x6500, lsl #16`），合并由求值器在原值已知时做。

**字面量 `ldr`。** `ldr xN, <label>` 的标签，Capstone 记成一个没有基址寄存器的内存操作数，位移是按指令地址算好的槽地址（不是立即数操作数，`adr` 才是）；解码成 `ThunkOperation.loadFromSlot`，求值时与 `adrp` / `ldr` 一样按槽读（文件里存的指针、运行时能力标志、bind 到的函数，或 bind 到的 opaque 类型描述符的名字；环境分类不了的其余 bind 读成未知，对它的条件分支交给策略）。ld64（Xcode 14 及更早，或 Xcode 15、16 加 `-ld_classic`）会把槽在一兆字节以内的 `adrp` / `ldr` 改写成 `nop` 加这条指令，第三方 app 里常见；0.24.0 之前把它当成不建模的指令，载入的值丢失。32 位的 `ldr wN, <label>` 不是指针，仍不建模。改写过的桩（`nop` / `ldr x16, <槽>` / `br x16`）由 `ARM64Trampoline` 认，见 CrossReferenceAnalysis 的 [`CodeReference`](../CrossReferenceAnalysis/CodeReference.md#链接器改写过的代码)。

**SIMD 寄存器。** SIMD&FP 寄存器的各种宽度（`b`、`h`、`s`、`d`、`q`、`v`）折叠成同一个 `ThunkRegister.simd(_:)`；`q` / `d` 宽度的 `ldr` / `ldur` / `str` / `stur` / `ldp` / `stp` 解码成 `loadSIMDRegistersFromMemory` / `storeSIMDRegistersToMemory`，求值器按 64 位字记它们的值——outlined helper 拆开的 thunk 用 `q0` 一次搬两个实参字。更窄的宽度、两个寄存器宽度不同的成对访问、literal load、带索引与写回的寻址仍走未建模指令，写到的 SIMD 寄存器作废。`fmov` 只认 64 位通用寄存器与 `d` 寄存器之间的搬运（`fmov xN, dM` / `fmov dM, xN`，源可以是 `xzr`），解码成 `moveLowSIMDWord(destination:source:)`——outlined 的版本检查 thunk 在回退支用 `ldr q0, [sp]; fmov x0, d0` 原样返回 owner 的泛型实参；`w` / `s` / `h` 宽度、带向量下标的 `v0.d[1]`、两个 SIMD 寄存器之间的 `fmov d0, d1` 和立即数形式仍是未建模指令。取操作数的 `generalPurposeRegister(from:)` 只认通用寄存器，所以向量 `mov`、`umov` 一类不会被当成通用寄存器之间的 `mov`。

**条件码与指针认证。** `csel` 只建模 `eq` / `ne`，其余记成 `unsupported`，由形状识别拒绝（见 [三条故意的拒绝](AccessorThunkAnalyzer.md#三条故意的拒绝)）。`tbz` / `tbnz` 与 `b.<cond>` 解成 `conditionalBranchNotModelled`。`pac*` / `aut*` / `xpac*` 解成 `signOrAuthenticatePointer`，`braa` / `brab`、`blraa` 一族与普通的 `br` / `blr` 同等对待。

这些契约由 `CapstoneThunkDecoderTests` 的真实指令编码固定。跨仓库方案沿用 swift-decompiler 那边[已交付工作分支的嵌套字段提案](https://github.com/MxIris-Reverse-Engineering/swift-decompiler/blob/2e038982a8d19600d6cd082bcf42603f4f52115b/docs/evolutions/draft-nested-coordinate-field-extents.md)；迁到 Capstone v6 的授权与验证记录见[项目演进日志第 58 节](../../ProjectEvolutionLog.md#58-capstone-v6-解码与反编译器依赖对齐)，迁到 swift-capstone 7 见提案 [0071](../../../Evolutions/0071-swift-capstone-7.md)。

## 相关文档

- [SwiftThunkAnalysis.md](../SwiftThunkAnalysis.md)：所属模块的总结。
- [AccessorThunkAnalyzer.md](AccessorThunkAnalyzer.md)：解码结果的消费者。
- 提案 [0032](../../../Evolutions/0032-cache-stub-islands-and-unmodelled-instructions.md)（未建模指令的寄存器作废通路）。
- 提案 [runtime-built-thunk-types](../../../Evolutions/draft-runtime-built-thunk-types.md)（`movk`、`fmov`、往回跳的 `b` 结束函数）。
