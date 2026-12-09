# `AccessorThunkAnalyzer`

> 类型参考文档（type reference），属于 [SwiftThunkAnalysis 模块](../SwiftThunkAnalysis.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/SwiftThunkAnalysis/Analysis/AccessorThunkAnalyzer.swift`、`AccessorThunkProgram.swift`；本文连带讲同目录的 `ThunkTypeEvaluator.swift`、`ThunkTypeExpression.swift`、`ThunkRegisterTracker.swift`。

## 它是什么

`AccessorThunkAnalyzer.analyze(instructions:environment:)` 读一段已解码的 thunk，说出它算的是什么：一个 `AccessorThunkProgram`，含可用性检查（`PlatformAvailabilityCheck`，平台加 major / minor / patch）、候选（`ThunkCandidate`，各带一个 `Condition`：无条件、满足、不满足）与局限（`ThunkAnalysisLimitation`）。

它只吃 `ThunkInstruction` 与一个 `ThunkEvaluationEnvironment`，不碰二进制也不碰反汇编器，所以测试可以拿合成的指令序列驱动它（`AccessorThunkAnalyzerTests`、`ThunkTypeEvaluatorTests`）。局限是记下来而不是吞掉的：一半分支读懂了的 thunk 不能被当成只有一个答案，而局限的原因正是告诉维护者「是不是出了新形状」的线索。

## 实测的形状

SwiftUI（macOS 26 cache）里找到的三个 thunk 开头都一样，四个立即数装进 `w0`–`w3`，然后调 `__isPlatformVersionAtLeast`；之后用结果的方式不同：

1. `cmp w0, #0` 加 `csel`，在两个 `adrp` / `add` 算出的 **metadata** 地址之间选（`SwiftUI.ResolvedMenuStyle.Body`）。
2. `cbz w0` 分成两支，每支调一个 metadata **accessor**（`SwiftUI.OnModifierKeysChangedModifier.Body`）。
3. 同样分两支，但有一支是经一串调用**构造**出类型，不是查一个（`SwiftUI.DefinesSearchCompletionModifier.Body`）。

kind-9 *field record* 的 thunk 根本没有版本检查（fixture 的 noncopyable 字段、`SwiftUI.Drag.LazyItem<A>.state`）：它测一个运行时能力标志，或者先探缓存、缺失时再构造类型。

可用性检查是**按形状认的**：恰好四个连续的小立即数装进 `w0`–`w3` 之后的那个调用。函数出自 compiler-rt、静态链接，剥过符号的框架里没有名字可比；Swift metadata accessor 的调用约定在 `x0` 放 `MetadataRequest`、别处放指针，不会偶然出现这个形状。`checkFunctionAddress` 留着，供调用方跨 thunk 交叉核对：同一个镜像里每个 thunk 调的是同一个函数。

## 两次符号求值

所有形状用同一个办法读：`ThunkTypeEvaluator` 把 thunk 符号地跑两遍，一遍假定每个判定不了的条件为假（`assumeConditionFalse`：`cbz` / `cbnz` 落空、`csel` 取 `otherwise`），一遍假定为真。有版本检查时，这两遍就是 `if #available` 的两个分支，由策略判定的那条指令说明哪一遍是哪一支；没有版本检查时，第一个带着类型离开的运行就是答案：能力标志由求值器自己判（运行时有这个能力），缓存探测的热路径返回读不出的缓存字，所以冷路径胜出。

**可用性检查自身的调用永远不跟进**：`analyze` 把它的地址放进 `callTargetsLeftOpaque`，它的结果必须保持未知，后面那个条件分支才会两支都跑。检查藏在 outlined helper 里时，helper 照常跟进（它在立即数之前可能先取了 thunk 的实参），不跟的是 helper 尾调用的检查函数；`PlatformAvailabilityCheck.checkFunctionAddress` 记的也是检查函数，不是 helper。

### `ThunkTypeEvaluator` 的规则

- **符号的，不是模拟的**：寄存器与栈槽装 `ThunkTypeExpression`（实参、常量 metadata、绑定的 accessor、mangled name 实例化、特化 accessor 符号）、地址、小整数，从不装字节。认得的运行时入口调用产出一个表达式，不运行任何东西；实测的 thunk 只用到三种：名义类型的 metadata accessor、`swift_getWitnessTable`、`__swift_instantiateConcreteTypeFromMangledNameV2`。环境不认识的调用让依赖它的值变成未知，未知的结果报 `nil`，**从不猜**。
- **控制流是跟着走的**：函数内的 `b` 是跳转，指向已知被调者的 `b` 是尾调用；条件分支的寄存器已知就直接判（能力标志 `_swift_runtimeSupportsNoncopyableTypes` 算置位，地址算非零），否则交给策略。不建模的条件分支（`b.<cond>`、`tbz` / `tbnz`）让这次运行停在那里，记 `conditionalBranchNotModelled`：当它从不跳转往下读，会把一支当成全部答案。
- **跟进叫不出名的调用**：环境交得出被调者的指令时（编译器合并的 `…MaTm` accessor：缓存槽、实参与 accessor 本身都是参数，类型全在调用方的寄存器里），带着调用时的寄存器跑它，取它留在 `x0` 的值。先用调用方的策略跑，判定了条件却什么也没答时，反过来再跑一次；正在跟进的函数不重入；跟进深度最多 3 层（合并 accessor 一层，经本地包装再一层）。开过栈帧的被调者返回后忘掉 `x1`–`x17`，保留调用方自己的栈模型，这是 AAPCS64 的承诺；没动过栈指针、且经 `ret` 或尾调用正常离开的被调者（machine outliner 拆出的 [outlined helper](../../../Glossary.md#outlined-helper)），它离开时的寄存器、SIMD 字与栈槽整份归调用方，就像它的指令内联在调用方里；走进 `brk`、碰到建模不了的条件分支、跳出解码范围或步数耗尽的，一律按 AAPCS 只取 `x0`。换方向重跑时，没正常离开的那一次让位给正常离开的那一次（提案 [0119](../../../Evolutions/0119-outlined-accessor-thunks.md)）。
- **栈按入口时的栈指针记槽**：`sub sp, sp, #48` 移动指针，之后的 `[sp, #k]` 经移动后的值换算，所以 thunk 用 `str` / `stp` 搭的 buffer、经 `add x1, sp, #k` 交给 accessor 的，读回来一致。写回访存（`[sp, #-32]!`）只出现在序言里保存寄存器，让栈指针变成未知而不建模。
- **步数有两道上限**：单次运行最多 1024 步，防止策略逃不出的循环挂住；一次顶层运行连同跟进的函数合计最多 16 × 1024 步。只有单次上限时，三层各自绕着调用下一层的循环会乘起来，跑到约 512³ × 1024 步（2026-12-04 代码库体检第 12 条）。编译器发出的 thunk 只要几百步。

## 三条故意的拒绝

每一条都只降级受影响的那一支，不影响整棵树。共同的逻辑是：**一个真实存在、完全限定、但是错的类型名，比一个占位符坏得多。**

1. **一支如果构造类型而不是查一个类型，就不能拿它的调用当答案**，那会命名一个中间值。一支求值得不出类型时，退回「单次查找」读法：这一支在分支之后恰好调用了一次、并紧接着返回，那次调用的被调者就是答案；否则报 `branchIsNotASingleLookup(condition:callCount:)`、不给候选（分析器照旧交出另一支的候选，由 `AccessorThunkReader` 判定整个 thunk 留占位，见那篇）。这条规则按**这一支实际跑过的整条路径**算，汇合点与共享的尾部都算在内，尾调用也算一次调用。第一版在汇合点切断，两支各查一个类型、再一起用尾 `b` 交给 `ModifiedContent` 的 accessor 的 thunk，被读成两次单次查找，印出 `_TaskModifier2`，真实的 `Body` 是 `ModifiedContent<_ViewModifier_Content<…>, _TaskModifier2>`（iOS 26.5 模拟器 SwiftUI 实测，那个尾调用经一个求值器叫不出名的 GOT bind）。更早 `FeedbackGenerator.Body` 也因此被印成 `_TaskValueModifier`。
2. **不认识的 `csel` 条件码不产出候选**（`unsupportedConditionCode`）：只建模 `eq` / `ne`，在两个真实类型之间掷硬币，不如不答。
3. **泛型描述符的 accessor 没有实参就不给它命名**：`AccessorThunkReader` 给 `.metadataAccessor` 候选起名时，描述符有泛型参数就放弃。未绑定的树在替换 owner 的参数之后会印成看起来真实的错类型，`PlatformAccessibilitySettingsDefinition.cache` 曾因此被印成 `Array<LayoutDirection>`，实际是 `Mutex<Storage>`；iOS 26.5 模拟器 SwiftUI 上也量到过 `_TaskValueModifier2A`。

## 测试

| 套件（`Tests/SwiftThunkAnalysisTests/`） | 钉住什么 |
|---|---|
| `AccessorThunkAnalyzerTests` | 合成序列上的三种形状、单次查找回退、局限 |
| `ThunkTypeEvaluatorTests` | 栈模型、跟进（含 frameless callee 的采纳与半途结束）、SIMD 字（含 `fmov`）、opaque 元数据调用、能力标志、步数上限 |
| `ThunkRegisterTrackerTests` | `adrp` / `add` 地址跟踪 |
| `ConstructedThunkOracleTests` | 构造型 thunk 与预期答案对照 |
| `MergedAccessorFixtureTests` | 编译器合并的 `…MaTm` accessor |
| `RealThunkShapeProbe`、`ThunkResolutionSurveyProbe` | 在真实镜像上普查形状的探针 |

## 相关文档

- [SwiftThunkAnalysis.md](../SwiftThunkAnalysis.md)：所属模块的总结。
- [AccessorThunkReader.md](AccessorThunkReader.md)：调用方与环境；[CapstoneThunkDecoder.md](CapstoneThunkDecoder.md)：指令从哪来。
- [AccessorThunkResolutionExplained.md](../../AccessorThunkResolutionExplained.md)：三个真实 thunk 逐行翻译。
- 提案 [0029](../../../Evolutions/0029-thunk-type-construction-evaluation.md)（换成符号求值）、[0031](../../../Evolutions/0031-merged-accessor-inline-evaluation.md)（合并 accessor）、[0119](../../../Evolutions/0119-outlined-accessor-thunks.md)（outlined helper 里的版本检查、frameless callee 的采纳、opaque 类型分支）。
