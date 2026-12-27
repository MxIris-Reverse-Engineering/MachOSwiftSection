# `AccessorThunkAnalyzer`

> 类型参考文档（type reference），属于 [SwiftThunkAnalysis 模块](../SwiftThunkAnalysis.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/SwiftThunkAnalysis/Analysis/AccessorThunkAnalyzer.swift`、`AccessorThunkProgram.swift`；本文连带讲同目录的 `ThunkTypeEvaluator.swift`、`ThunkTypeExpression.swift`、`ThunkRegisterTracker.swift`、`ThunkFunctionTypeDecoding.swift`、`RuntimeHelperShapes.swift`。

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

`availabilityCallSite` 依次试三种写法：四个立即数都在 thunk 里、紧挨着 `bl`；都在 `bl H` 调的 outlined helper 里（`H` 不写栈指针、以 `b X` 尾调用 `H` 之外的检查函数，跳过 arm64e 的返回地址校验后紧挨着四个立即数）；拆在两边（Rex：thunk 在 `bl H` 前按顺序写 `w0`…`w(k−1)`，`H` 写 `wk`…`w3`；`k > 0` 时 `H` 在校验之前只能有这几条，免得它改写 thunk 写好的参数）。只有立即数还不够特别——UTM 调 global actor 入口前写的 `mov w0, #0x74000000` 加三个 0 曾被认成「platform 1946157056」的检查——所以三种写法都还要求第一个参数是 MachOKit `Platform` 认得的平台（`unknown`、`any` 除外），被调函数是环境认不出的、或认作 `.availabilityCheck` 的。

**在调用处按寄存器值认。** 有两种写法没有哪一处集中放着四个立即数：outlined helper 写 `w0`、`w1` 后 `ret`，thunk 再写 `w2`、`w3` 后调检查函数（macOS 27.2 cache 的 GameCenterUI、HeadphoneSettingsUI 等处）；thunk 写 `w1` 后 `b` 进几个 thunk 共用的函数体，函数体写其余三个、调检查函数、在函数体里判定结果（Ghostty）。这两种由求值器在调用处认：调用的是环境认作 `.availabilityCheck` 的函数（静态地址）、`w0`–`w3` 都是 32 位以内的已知立即数、platform 合法（与形状识别共用 `isCheckedPlatform`）时，记下这次调用（`AvailabilityCheckCall`），`x0` 成为 `Value.availabilityCheckResult(_:)`；策略判定一个测它的 `cbz` / `cbnz`、或 `cmp #0` 之后的 `csel` 时，记下这一遍走的是满足支还是不满足支（`AvailabilityArm`）。判定发生在跟进的函数里、而且是那个函数的第一次判定时，`follow` 不再反方向重跑（否则两支读出不同类型、整个调用按未知处理），把这一支交给调用方、记在进入它的那条指令上。分析器的规则：形状没认出检查、两遍运行合起来恰好看到一次这样的调用、每遍的第一次判定都是它的一支且两遍方向相反时，按记下的方向出两支候选，之后照常经过 [AccessorThunkReader.md](AccessorThunkReader.md) 的「每支都要读出」；看到两次调用（或形状认出的检查之外又看到一次）整个 thunk 答空、记 `selectionNotRecognized`；只看到调用、方向对不上时同样答空，但保留检查。检查函数没有名字时不走这条路：任意调用都可能带四个小常量，Photos 与 AgenticFeedbackUI 那几处因此保持占位。

**看不到的第二次检查。** 上面的规则只数认出来的调用，有两种第二次检查认不出来，另加两条：
- 检查函数被剥了名字时，求值器不跟进、也不按寄存器值认它，第二次调用只留下未知的 `x0`。`callsCheckFunctionAtMostOnce` 数两遍调用记录（`Outcome.callSites`）里目标是形状认出的检查函数的调用，跟进函数里的调用记在进入它的那条指令上（outlined helper 里的检查因此只算一处）：多于一处、或一遍里有两次，整个答空。
- 调了环境认作 `.availabilityCheck` 的函数却没认成检查（参数不全是已知立即数、经寄存器调到）时，求值器把这次调用记进 `Outcome.unrecognizedAvailabilityCheckCallIndices`（跟进函数里的记在进入它的那条指令上，`follow` 两个方向的都算）。形状认出检查时它只能是那同一处；形状没认出检查时有一次就整个答空，不再交给「两遍读出不同类型」那条规则——那条规则会把读出类型的一遍当唯一答案（缓存探测的读法），而这里的条件是一次没读出的版本检查。

**转跳 thunk。** thunk 的第一条指令是 `b X`、`X` 环境认不出名字又解码得出时（LinearMouse 的 `0x1001fa340`），`analyze` 改为分析 `X`，最多两跳（`functionReachedThroughLoneBranches`）：一条单独的 `b` 原样交出全部参数寄存器，这样读是精确的。更长的链整个答空、记 `noRecognizedShape`；以前它被当成尾调用跟进，连检查函数体一起跑，读成某一支而且不带条件。看的是第一条而不是「只解码出一条」：`X` 在后面、又落在解码窗口之内时，解码器把这条 `b` 当成函数内跳转往下读，夹在 thunk 与 `X` 之间的相邻函数也被读进来，它若有版本检查就会被当成 thunk 的；`X` 解码不出时只分析这条 `b` 本身。ObjC 方法 IMP 的引用读取（`ObjCMethodThunkReferences.referencedAddresses`）同理：IMP 第一条是 `b X` 时它只引用 `X`。

## 两次符号求值

所有形状用同一个办法读：`ThunkTypeEvaluator` 把 thunk 符号地跑两遍，一遍假定每个判定不了的条件为假（`assumeConditionFalse`：`cbz` / `cbnz` 落空、`csel` 取 `otherwise`），一遍假定为真。有版本检查时，这两遍就是 `if #available` 的两个分支，由策略判定的那条指令说明哪一遍是哪一支；没有版本检查时，两遍离开时的类型就是答案：能力标志由求值器自己判（运行时有这个能力），缓存探测的热路径返回读不出的缓存字，所以冷路径胜出（只限没答的那一遍确实是缓存探测：它测的不是某次调用的返回值，也没有另一遍没有的调用，见 `Outcome.isAnswered(by:)`；否则那是读不出的一支，整个 thunk 答空）；两遍各带着一个类型离开、而且类型不同时，整个 thunk 答空、记 `selectionNotRecognized`——那个条件是没认出来的选择（platform 不合法、立即数乱序的版本检查就这样），取哪一支都是给一个没人判定过的条件印出真实的类型。例外是 noncopyable 字段的门：一支什么都不调、直接答空元组的 metadata（`$sytN + 8`，cache 里经 `dataSymbol(at:)` 认出地址），那是编译器给不支持 noncopyable 泛型的旧 runtime 的替身（`GenReflection.cpp`；cache 里那个弱引用标志的槽是 0、没有名字，判定不了），另一支就是字段的类型。

**可用性检查自身的调用永远不跟进**：`analyze` 把它的地址放进 `callTargetsLeftOpaque`，它的结果必须保持未知，后面那个条件分支才会两支都跑。检查藏在 outlined helper 里时，helper 照常跟进（它在立即数之前可能先取了 thunk 的实参），不跟的是 helper 尾调用的检查函数；`PlatformAvailabilityCheck.checkFunctionAddress` 记的也是检查函数，不是 helper。

### `ThunkTypeEvaluator` 的规则

- **符号的，不是模拟的**：寄存器与栈槽装 `ThunkTypeExpression`（实参、常量 metadata、绑定的 accessor、mangled name 实例化、特化 accessor 符号）、地址、小整数，从不装字节。认得的运行时入口调用产出一个表达式，不运行任何东西；Apple 框架的 thunk 只用到名义类型的 metadata accessor、`swift_getWitnessTable`、`__swift_instantiateConcreteTypeFromMangledName*` 与 `swift_getOpaqueTypeMetadata2`；第三方 app 的还用在运行时拼类型的入口，见下文「在运行时拼类型的入口」。环境不认识的调用让依赖它的值变成未知，未知的结果报 `nil`，**从不猜**。一个类型最多 1,024 个节点，超过就当未知：步数上限管不住它，每轮把上一次的结果当两个实参再传一遍，三十轮就是一棵谁也比不完的树。
- **控制流是跟着走的**：函数内的 `b` 是跳转，指向已知被调者的 `b` 是尾调用；条件分支的寄存器已知就直接判（能力标志 `_swift_runtimeSupportsNoncopyableTypes` 算置位，地址算非零），否则交给策略。不建模的条件分支（`b.<cond>`、`tbz` / `tbnz`）让这次运行停在那里，记 `conditionalBranchNotModelled`：当它从不跳转往下读，会把一支当成全部答案。
- **跟进叫不出名的调用**：环境交得出被调者的指令时（编译器合并的 `…MaTm` accessor：缓存槽、实参与 accessor 本身都是参数，类型全在调用方的寄存器里），带着调用时的寄存器跑它，取它留在 `x0` 的值。先用调用方的策略跑，判定了条件却什么也没答时，反过来再跑一次；判定了条件又答出了类型时也反过来跑一次，那一次答出另一个类型，就说明被调者在两个类型之间选，这次调用的结果按未知处理（被调者的状态一概不归调用方）；同一个函数、进入时 `x0`–`x7` 完全相同才算递归、不再进入（跟进栈的每层记入口地址与参数，`FollowedFunction`）——同一个 lazy-cache helper 带不同参数重入是常见写法（Pasteboard Viewer 的 `0x1000229d4`，经另一个函数又 `b` 回它）；跟进深度最多 4 层。开过栈帧的被调者返回后忘掉 `x1`–`x17`，保留调用方自己的栈模型，这是 AAPCS64 的承诺；没动过栈指针、且经 `ret` 或尾调用正常离开的被调者（machine outliner 拆出的 [outlined helper](../../../Glossary.md#outlined-helper)），它离开时的寄存器、SIMD 字与栈槽整份归调用方，就像它的指令内联在调用方里；走进 `brk`、碰到建模不了的条件分支、跳出解码范围或步数耗尽的，一律按 AAPCS 只取 `x0`。换方向重跑时，没正常离开的那一次让位给正常离开的那一次（提案 [0119](../../../Evolutions/0119-outlined-accessor-thunks.md)）。
- **栈按入口时的栈指针记槽**：`sub sp, sp, #48` 移动指针，之后的 `[sp, #k]` 经移动后的值换算，所以 thunk 用 `str` / `stp` 搭的 buffer、经 `add x1, sp, #k` 交给 accessor 的，读回来一致。序言里往栈上的前序写回（`stp x29, x30, [sp, #-16]!`）按位移挪栈指针、保留栈上原有内容，所以开了栈帧的被调者照样读得到调用方搭在栈上的 buffer（Paste 的 Extended 回部署 helper）；后序写回、基址不在栈上的写回让栈指针变成未知、栈模型作废。前序写回也算「动过栈指针」，被调者不会因此被整份采纳。
- **步数有两道上限**：单次运行最多 1024 步，防止策略逃不出的循环挂住；一次顶层运行连同跟进的函数合计最多 16 × 1024 步。只有单次上限时，三层各自绕着调用下一层的循环会乘起来，跑到约 512³ × 1024 步（2026-12-04 代码库体检第 12 条）。编译器发出的 thunk 只要几百步。

### 在运行时拼类型的入口

第三方 app 的 thunk 常在运行时把类型拼出来，环境按名字把这些入口分类（`ThunkCallee`），求值器逐个建模，产出新的表达式。每一种都是「任何一块认不出，整个结果 `nil`」：

| 入口 | `ThunkCallee` | 结果 | 答 `nil` 的情况（节选） |
|---|---|---|---|
| `swift_getFunctionTypeMetadata0`…`3`、`swift_getFunctionTypeMetadata`、`…GlobalActor`（及 `…Standalone`、`…BackDeploy`）、`swift_getExtendedFunctionTypeMetadata` | `.functionTypeMetadata(_:)`，四类 `FunctionTypeMetadataEntryPoint` | `.function(FunctionType)` | `w0` 不是已知立即数；任何 flag 字有未定义位；可微、`@noDerivative`、inverted protocols；flags 与实际传的参数、参数 flags、global actor、扩展 flags、错误类型对不上；参数 flags 数组读不出（`uint32Values(at:count:)`）；diffKind 不是 0 |
| `swift_getTupleTypeMetadata2` / `3`、`swift_getTupleTypeMetadata` | `.tupleTypeMetadata(_:)` | `.tuple([TupleElement])` | flags 有别的位或「非常量标签」；少于 2 个元素；标签串（`cString(at:)`）不是恰好 n 个各跟一个空格的普通标识符 |
| `swift_getAssociatedTypeWitness` | `.associatedTypeWitness` | `.associatedType(of:descriptor:)` | 遵循者不是泛型实参或另一个关联类型；`x3`、`x4` 不是同一协议的要求基址与关联类型描述符 |
| `swift_getAssociatedConformanceWitness` | `.associatedConformanceWitness` | witness table | — |
| `objc_opt_self`、`swift_getInitializedObjCClass` / `swift_getObjCClassMetadata` | `.objCClassObject` / `.objCClassMetadata` | 原样留下 `x0` / `.objCClass(runtimeName:)` | 类引用既不是 addend 为 0 的 `_OBJC_CLASS_$_` bind，也不是本镜像 `__objc_classlist` 里的 class object，也不是 `dataSymbol(at:)` 叫得出 `_OBJC_CLASS_$_` 符号的地址（cache 里别的镜像导出的类） |
| `swift_getTypeByMangledNameInContext*` | `.typeByMangledNameInContext(_:)` | 不建模，`x0` 未知 | 只给 `RuntimeHelperShapes` 认 helper 副本用 |

flags 的校验集中在内部的 `ThunkFunctionTypeDecoding`（函数类型，用 ABI 层的 `FunctionTypeFlags`、`FunctionTypeExtendedFlags`、`FunctionParameterTypeFlags`）与 `ThunkTupleTypeDecoding`（元组，内部的 `@BitField` 结构），求值器不直接引入 ABI 层。函数类型的 flags 常由 `mov` 加 `movk` 拼出，所以 `movk` 在目标寄存器是已知立即数时合并（按 64 位，读 flags 的一方只取低 32 位），否则忘掉；`ThunkRegisterTracker` 遇到 `movk` 一律忘掉目标。栈上的参数数组与元素数组都经私有的 `stackBufferValues` 读：个数为 0 时不读，大于 0 时那个寄存器必须是栈地址、每一格都存过值。

**数据符号。** 槽 bind 到数据符号时，环境的 `dataSymbol(boundInSlotAt:)` 给出 `ThunkBoundDataSymbol`（`typeMetadata`、`fullTypeMetadata`、两种协议要求描述符、`objCClass`），求值器存成 `Value.boundDataSymbol(_:addend:)`，`add` 立即数只累加 addend。它只在 `typeMetadata` 加 0、`fullTypeMetadata` 加 8（`metadataAddressPointOffset`）时成为类型 `namedByMetadataSymbol`；对它的 `cbz` / `cmp` 不判定、交给策略，因为数据符号可能是 weak import。已有的 `Value.boundSymbol` 仍只装 opaque 类型描述符，没有改。

### 按形状认的运行时 helper：`RuntimeHelperShapes`

两种函数在发布的 app 里没有名字，求值器也跟不进去，于是在环境给调用目标起名时按形状认（package 可见、纯分析层，只吃 `ThunkInstruction` 与环境）：

- `isMangledNameInstantiationCopy(_:environment:)`：编译器复制进镜像的 `__swift_instantiateConcreteTypeFromMangledName*`，`strip -x` 后没有本地符号。判据：至多 6 条建栈帧指令之后第一次读内存是从入口 `x0`（或它的拷贝，`mov x8, x0` 这种）读缓存字，读之前 `x0` 与拷贝都没被写过；整个函数恰好一次 `bl` 或跳出函数的 `b`，目标是 `swift_getTypeByMangledNameInContext*` 之一；调用前 generic environment 与 generic arguments 两个寄存器（`TypeByMangledNameEntryPoint.genericEnvironmentRegisters`）是立即数 0。认出后环境答 `.mangledNameInstantiation`，之后走已有路径。
- `isGlobalActorFunctionTypeShim(_:environment:)`：`libswiftCompatibilityConcurrency.a` 链进来的 `swift_getFunctionTypeMetadataGlobalActorBackDeploy`。判据：每条路径都以 `br xN` 结束、`xN` 来自同一个常量槽、`x0`–`x5` 不变；每次调用都是那次 `dispatch_once`；block 的 invoke 只把 `dlsym` 对两个规定名字的答案写进那个槽——基址未知的存储不认，答案写到槽以外（栈也算）不认。认出后环境答 `.functionTypeMetadata(.globalActor)`。

环境只对本镜像里没有名字的地址试，先解码开头 12 条预筛（副本的判据看前 7 条，垫片的看 12 条），过了才整段解码；正在识别的地址记在 `RuntimeHelperRecognition` 里，识别途中问回自己答 `.unknown`。判据为什么这样定、真实样本，见导读的「在运行时拼类型的 thunk」。

## 三条故意的拒绝

每一条都只降级受影响的那一支，不影响整棵树。共同的逻辑是：**一个真实存在、完全限定、但是错的类型名，比一个占位符坏得多。**

1. **一支如果构造类型而不是查一个类型，就不能拿它的调用当答案**，那会命名一个中间值。一支求值得不出类型时，退回「单次查找」读法：这一支在分支之后恰好调用了一次、并带着那次调用的返回值返回（`x0` 之后没被改写，`Outcome.returnsUnreadCallResult`），那次调用的被调者就是答案——除非环境把它认作某个运行时入口（`.metadataAccessor`、`.concreteTypeAccessor`、`.unknown` 之外的任何分类，用穷尽 `switch` 列出，新 callee 必须显式归类；cache 里 `swift_getOpaqueTypeMetadata2` 的 stub 曾被当成 accessor）；否则报 `branchIsNotASingleLookup(condition:callCount:)`、不给候选（分析器照旧交出另一支的候选，由 `AccessorThunkReader` 判定整个 thunk 留占位，见那篇）。这条规则按**这一支实际跑过的整条路径**算，汇合点与共享的尾部都算在内，尾调用也算一次调用。第一版在汇合点切断，两支各查一个类型、再一起用尾 `b` 交给 `ModifiedContent` 的 accessor 的 thunk，被读成两次单次查找，印出 `_TaskModifier2`，真实的 `Body` 是 `ModifiedContent<_ViewModifier_Content<…>, _TaskModifier2>`（iOS 26.5 模拟器 SwiftUI 实测，那个尾调用经一个求值器叫不出名的 GOT bind）。更早 `FeedbackGenerator.Body` 也因此被印成 `_TaskValueModifier`。
2. **不认识的 `csel` 条件码不产出候选**（`unsupportedConditionCode`）：只建模 `eq` / `ne`，在两个真实类型之间掷硬币，不如不答。
3. **泛型描述符的 accessor 没有实参就不给它命名**：`AccessorThunkReader` 给 `.metadataAccessor` 候选起名时，描述符有泛型参数就放弃。未绑定的树在替换 owner 的参数之后会印成看起来真实的错类型，`PlatformAccessibilitySettingsDefinition.cache` 曾因此被印成 `Array<LayoutDirection>`，实际是 `Mutex<Storage>`；iOS 26.5 模拟器 SwiftUI 上也量到过 `_TaskValueModifier2A`。

## 测试

| 套件（`Tests/SwiftThunkAnalysisTests/`） | 钉住什么 |
|---|---|
| `AccessorThunkAnalyzerTests` | 合成序列上的三种形状、版本检查的三种写法与平台 / 被调函数约束、在调用处按寄存器值认出的检查（含两次检查答空、无名检查函数不认、寄存器不全已知不认、形状与运行时认出的是同一次）、看不到的第二次检查（`twoVersionCheckCallsToAStrippedCheckAnswerNothing`、`twoVersionCheckCallsToANamedCheckAnswerNothing`、`unreadableCallToANamedCheckAnswersNothing`）、转跳 thunk 与第一条是向前 `b X` 的 thunk（`leadingBranchAheadReadsItsTargetNotTheFunctionInBetween`）、没认出的二选一答空（`unreadConditionBetweenTwoTypesAnswersNothing`）、noncopyable 字段的门（`noncopyableFieldGateAnswersTheSupportedArm`、`emptyTupleArmThatCallsSomethingIsNoStandIn`）、被跟进的函数在两个类型之间选（`followedCalleeSelectingBetweenTwoTypesReturnsNothingKnown`）、单次查找回退（含拒绝运行时入口）、局限 |
| `ThunkTypeEvaluatorTests` | 栈模型（含前序写回）、跟进（含 frameless callee 的采纳与半途结束、带不同参数的重入、深度 4）、SIMD 字（含 `fmov`）、`movk`、opaque 元数据调用、在运行时拼类型的各入口与拒绝条件、能力标志、步数上限 |
| `ThunkUnreadValueTests` | 读不出的值旁边的类型不能拿来作答：剥了名字的版本检查只有一支读得出（分支与 `csel` 两种，直接调用与经 helper 尾调用两种）、返回值在单次查找之后被换掉，换成更早一次调用的结果也算；缓存探测照旧作答；`ldp` 的目标就是基址；每次调用翻倍的类型被放弃 |
| `RuntimeHelperShapesTests` | 四种写法的剥符号副本、别名、递归保护；垫片认与不认 |
| `BoundDataSymbolTests` | 数据符号的分类、+0 / +8、常量字的读取 |
| `StrippedProtocolDescriptorTests` | 从协议描述符认出剥了符号的关联类型描述符 |
| `RuntimeBuiltTypeNodeTests` | 函数类型、元组、关联类型、ObjC 类的节点，与真实 mangled name demangle 出的节点逐个对照 |
| `RuntimeBuiltThunkFixtureTests` | 现编的带符号与 `strip -x` 两份探针，每个字段一条；与 runtime 的答案对照 |
| `ThirdPartyAppThunkSampleTests`、`CacheFrameworkThunkSampleTests` | 只有真实样本才有的形状（重入链、垫片、拆开的检查、Ghostty 在共用函数体里的检查 `ghosttySplitCheckReads`、转跳 thunk、cache 里别的镜像），按文件路径与 `LC_UUID` 门控 |
| `ThunkRegisterTrackerTests` | `adrp` / `add` 地址跟踪；`fmov` 写到的通用寄存器作废（`fmovForgetsItsDestination`） |
| `ConstructedThunkOracleTests` | 构造型 thunk 与预期答案对照 |
| `MergedAccessorFixtureTests` | 编译器合并的 `…MaTm` accessor |
| `RealThunkShapeProbe`、`ThunkResolutionSurveyProbe` | 在真实镜像上普查形状的探针 |

## 相关文档

- [SwiftThunkAnalysis.md](../SwiftThunkAnalysis.md)：所属模块的总结。
- [AccessorThunkReader.md](AccessorThunkReader.md)：调用方与环境；[CapstoneThunkDecoder.md](CapstoneThunkDecoder.md)：指令从哪来。
- [AccessorThunkResolutionExplained.md](../../AccessorThunkResolutionExplained.md)：三个真实 thunk 逐行翻译。
- 提案 [0029](../../../Evolutions/0029-thunk-type-construction-evaluation.md)（换成符号求值）、[0031](../../../Evolutions/0031-merged-accessor-inline-evaluation.md)（合并 accessor）、[0119](../../../Evolutions/0119-outlined-accessor-thunks.md)（outlined helper 里的版本检查、frameless callee 的采纳、opaque 类型分支）、[0120](../../../Evolutions/0120-runtime-built-thunk-types.md)（在运行时拼类型的入口、按形状认的 helper、重入、拆开的版本检查、转跳 thunk）。
