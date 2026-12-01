# 代码库体检 2026-11-29

- **分支与提交**: `next` @ `947d5321`（工作树有 1 个未提交文件 `Tests/IntegrationTests/InspectionDumps/EvolutionTests.swift`，在不审的 `Tests/` 里，不影响本轮）
- **范围**: 改动集（自上次体检的 `1ba927ad` 起 265 个提交，`Sources` 与 `Plugins` 新增约 8,000 行、删除约 14,100 行；删除大多是 `Sources/MachO/*`、交叉引用的下两层、`TypeIndexing` 搬出仓库）；轮转深审 `SwiftInspection`、`SwiftSpecialization`、`SwiftLayout`（上轮账本交接的三个，合计约 1.6 万行）；全仓机械扫描
- **降级**: 没有 `.swiftlint.yml`，没跑 lint；没装 `jscpd` / `pmd`，重复全靠人工判断
- **对照已裁决清单**: finder 与复核共跳过 A54、A59、A61（其余入口）、A62、A70、A73、A82、A83、A85 等已裁决条目；A61 的复审条件被第 12 条触发
- **流程**: 6 个 finder（改动集两个、轮转模块两个、结构、冗余）加 2 个复核，全部 medium effort；补漏与横向排查在主线程做

## 总评

窗口内最大的一批新代码——离线交叉引用（`refs` / `symbolicate` 与文件模式）、`@objc @implementation` 类的 ObjC 侧打印、ivar 类型恢复——各带出一两条结果错误，都不会崩溃，前三类已随 0.26.0 发布。轮转模块里最该先修的是第 1 条：`SwiftLayout` 用不带 private discriminator 的名字索引类型，同一模块两个文件里同名的 private 类型会互相顶替，算出错误的布局却标成已计算；issue #115 修过同一个根因在成员归属上的表现，布局这边一直没覆盖到。另有五条只在畸形二进制上触发的卡死或 trap，集中在「沿父链或递归走时不设上限」，其中父链那条在 ABI 层与索引器里有同形的循环，适合在底层统一加上限。和上一轮比，严重 bug 从 9 条变成 14 条（含 4 条待确认），但本轮多深审了三个从没整模块审过的模块；规则计数整体下降，几乎全是模块搬出仓库带来的，不是修掉的。

## 严重 bug

### 1. 静态布局把同名的 private 类型当成同一个，算出错误的偏移与大小

- **位置**: `Sources/Analysis/SwiftLayout/ImageReference.swift:76-84`（建索引）、`Sources/Analysis/SwiftLayout/StaticTypeLayoutResolver.swift:504`（查询）、`Sources/Analysis/SwiftLayout/ImageUniverse.swift:246`（跨镜像合并）
- **判定**: CONFIRMED
- **失败场景**: 同一模块两个文件各有一个 `private struct Storage`，大小不同。类型索引的键是 `NodeTypeNaming.nominalQualifiedName`，它经 `declaredName`（`Sources/Analysis/SwiftInspection/NodeTypeNaming.swift:178-197`）只保留 `$` 开头的位置名，真正的 discriminator 落到 `node.identifier`，只剩本地名，于是两个类型撞到同一个键，后写的覆盖先写的。某个类型的字段 `var storage: Storage` 就按另一个文件的描述符算布局：它的大小、其后所有字段的偏移、整个类型的 size / stride 都错，而 interface 与 dump 的布局注释把它们标成已计算，而不是降级。
- **能复现吗**: 能。fixture 里现成的 `Tests/Projects/SymbolTests/SymbolTestsCore/PrivateDoppelgangers.swift` 与 `PrivateDoppelgangersSecondFile.swift` 就是两个文件各一个同名 private struct，只因为两者恰好都是一个 `Int64`，基线看不出差别；把其中一个改成不同大小即可变红。
- **新的还是旧的**: 旧的。按限定名建索引始于 `564ef6ee`（2026-06-21，静态字段偏移引擎），`7dffe26b`（2026-11-06）改成懒建与共享时沿用；`main` 与 0.26.0 都有。
- **值不值得修**: 修。真实框架里同名 private 类型很常见（`Storage`、`Box`、`Key`），撞上就静默给出错误的偏移，而偏移注释是 interface 的卖点之一。
- **以前修过吗**: 同一个根因修过一次：issue #115（dump 把不同文件里同名 private 类型的成员合在一起，2026-08-26 关闭）改为在成员归属上用接收节点的重载（`CLAUDE.md`「Resolving one type's members/info/attributes must use the node-taking overloads」）。那次没有覆盖 `SwiftLayout` 的类型索引；上轮体检第 5 条修的也是同一类（`SwiftClassWithoutClassObjectIndex` 把同名类登记成歧义），同样只修了那一处。
- **同类实例**（未复核）: 同一个键还用在 `StaticTypeLayoutResolver.swift:574` 的 memo、`EnumLayoutBridge.swift:70`、`ImageReference.swift:144-151` 的关联类型 witness 键、`ObjCClassIndex.swift:91/111` 的 `instanceStart`（同名 private 类拿到对方的 `instanceStart`）；`SwiftLayout` 之外以 `nominalQualifiedName` 作键的还有 `ObjCProtocolAdoptionIndex.swift:167/258`、`ObjCProtocolWitnesses.swift:99`、`ClassDumper.swift:50/237`、`TypeDefinition+ObjCMembers.swift:29`、`SwiftDeclarationIndexer.swift:1074`，需要逐处判断是否会撞键。

### 2. `@objc @implementation` 类的 `unowned` 存储属性被印成 `weak var …?` 或 `let …: String!`

- **位置**: `Sources/Analysis/SwiftObjCInterop/ObjCInstanceVariableSwiftType.swift:45-59`（按 `isWeak` 分支）、`Sources/Analysis/SwiftObjCInterop/ObjCImplementationClassFacts.swift:157`（`isWeak` 读属性特性里的 `W`）
- **判定**: CONFIRMED（finder 写的失败场景不对，复核改写为下面这样）
- **失败场景**: 剥过 field-offset 符号的镜像里，`unowned var label: NSString` 的 ObjC 属性特性带 `W`——编译器对 `weak` 与 `unowned` 一律写 `,W`（`swift/lib/IRGen/GenClass.cpp:2212-2214`，「Weak and Unowned properties are (weak)」）——于是走 `isWeak` 分支，印成 `weak var label: NSString?`，关键字与可选性都错。`unowned let label: NSString` 的特性只有 `R`，ivar 编码是 `?`，走桥接分支，印成 `let label: String!`，类型也错。
- **能复现吗**: 能。在 `ObjCImplementationFixture` 一类的 fixture 里加一个 `unowned var` 与一个 `unowned let`，剥符号后看 interface。
- **新的还是旧的**: 新的。`42d1c48a`（2026-11-26，ivar 类型恢复，提案 0112），上次体检以来出现；`main` 与 0.26.0 都没有。
- **值不值得修**: 修。interface 把错误的声明当成事实输出，用到 `unowned` 的 `@objc @implementation` 类都会碰上。
- **以前修过吗**: 没修过。提案 0112 决策日志（2026-11-26 那行）的前提是「`unowned` 属性的存储写 `?`、特性里没有 `W`」，与编译器源码不符：特性里有 `W`，所以 `unowned` 被当成 `weak`。修的时候顺带更正提案的这段记录。

### 3. `refs --type` 在剥过符号的独立文件上漏掉经 mangled name 实例化的类型引用

- **位置**: `Sources/Analysis/CrossReferenceAnalysis/Scanning/SwiftCodeReferenceRecognizer.swift:168-170`、`:245-248`
- **判定**: CONFIRMED
- **失败场景**: 文件模式分析一个剥过符号的 App 可执行文件，文件集里没有 libswiftCore。对 `swift_getTypeByMangledName…` 的调用经桩解析成 `.importedSymbol`，而 `role(of:)` 的 `.importedSymbol` 分支只认 `…Ma` 访问器；按形状认 helper 的那条路要求被调方解析成 `.function` 且在 `typeByMangledNameEntries` 里，同样认不出。结果是所有经 mangled name 实例化的类型引用都不报，输出为空，也没有任何提示。没剥符号时靠 helper 的名字（`:221-223`）还能认出。
- **能复现吗**: 能。对一个剥过符号、内联了 `__swift_instantiateConcreteTypeFromMangledName` 的可执行文件跑 `refs --type`，对照没剥符号的同一产物。
- **新的还是旧的**: 新的。文件模式由 `ce9cf93c`（2026-11-19）引入，这段识别在 `7c18fbb4`（2026-11-19）拆层时成形；上次体检以来出现，已随 0.26.0 发布、`main` 上也有。
- **值不值得修**: 修。剥过符号的 App 正是离线分析最常见的输入，漏报是静默的。
- **以前修过吗**: 没修过；按形状认 helper 的做法始于 `a5895b4c`（2026-10-17），当时只有进程内模式，被调方总能解析成函数。

### 4. `symbolicate` 把存着 protocol / method descriptor 的槽说成指向函数

- **位置**: `Sources/Analysis/CrossReferenceAnalysis/CrossReferenceAnalyzer+Symbolication.swift:139-152`（`slotTarget`）
- **判定**: CONFIRMED
- **失败场景**: 槽值落在任一镜像的 `__TEXT` 内、又不在 `descriptorsByRuntimeAddress` 里，就一律返回 `.function(location)`。protocol descriptor（`…Mp`）与 method descriptor（`…Tq`）都在 `__TEXT,__const`，`symbolicate` 一个存着它们的 GOT 槽，文本与 JSON 都说它指向一个函数。存着 struct metadata（`…VN`，在 `__DATA`）的槽只试 ObjC 类，没命中就报 `unrecognized`，而 `refs` 的扫描能把它认成这个类型。
- **能复现吗**: 能。Swift 二进制里存 protocol descriptor 的 GOT 槽很常见，任取一个 `symbolicate` 即可。
- **新的还是旧的**: 新的。`c9096554`（2026-11-19），已随 0.26.0 发布。
- **值不值得修**: 修。`symbolicate` 的职责就是说清一个地址是什么，给出错误的种类比说「认不出」更糟。
- **以前修过吗**: 没修过，功能是这个窗口新加的。

### 5. `symbolicate --in-image` 遇到同名镜像只看第一个

- **位置**: `Sources/Commands/SwiftSectionKit/CrossReferences/SymbolicateRequest.swift:28-31`
- **判定**: CONFIRMED
- **失败场景**: `imageIndices(named:)` 按 lastPathComponent 匹配，在 macOS 的 dyld cache 里 macOS 版与 Mac Catalyst 版的同名框架都会命中，请求直接取 `[0]`；`place(ofUnslid:inImageAt:)` 拿到指定镜像后不再看别的，地址不在它的段里就报 `.unmapped`。`symbolicate <Catalyst 版里的地址> --in-image UIKitCore` 于是输出 macOS 版的路径加 `unmapped`。
- **能复现吗**: 能，对 macOS cache 里任一同时有 `/System/iOSSupport` 版本的框架。
- **新的还是旧的**: 新的。`7a3ee038`（2026-11-19），已随 0.26.0 发布。
- **值不值得修**: 修，改动很小：像同文件 `ReferencesRequest.function(at:)` 那样把每个同名镜像都试一遍。
- **以前修过吗**: 没修过；那行的注释承认会取第一个，理由是两者地址互不重叠，但没有在第一个落空时换下一个。
- **同类实例**: `rg 'imageIndices\(named:'` 的另外三处（`ReferencesRequest.swift:89/387/475`）都用全部匹配结果，没有同样的问题。

### 只在畸形二进制上触发的五条（6–10）

下面五条都要构造或损坏过的输入才会触发，正常编译器产不出来。库在宿主进程（RuntimeViewer）里读不可信的二进制，所以 trap 与卡死会带走宿主；上一轮同类的两条（畸形 export trie、超大 C 数组）用户都批准修了。建议修，优先级低于 1–5。

#### 6. context descriptor 的父链成环时取泛型深度卡死

- **位置**: `Sources/Analysis/SwiftInspection/GenericParameterDepthLayout.swift:151-161`、`:259-263`
- **判定**: CONFIRMED
- **失败场景**: parent 相对指针指回描述符自身（偏移 -4）或成环。两处 `while let` 都没有访问集也没有次数上限：非泛型时 CPU 空转卡死，泛型时每圈 append 一次，直到内存耗尽。dump、interface、specialize 取泛型深度都会走到。
- **能复现吗**: 能，构造一个 parent 指向自己的描述符。
- **新的还是旧的**: 旧的。`b72638f8`（2026-10-02，离线特化），`main` 与 0.26.0 都有。
- **值不值得修**: 修，但应在底层统一修（见同类实例）。
- **以前修过吗**: 没修过。`SymbolicDemangler` 走同一条链时一直限了 `recursionLimit: 50`（`SymbolicDemangler.swift:536`），其它走法没有跟上。
- **同类实例**（未复核）: 同形的无上限父链循环还有 `Sources/ABI/MachOSwiftSection/Models/Generic/GenericContext.swift:140`（每个泛型类型都会走）、`Sources/ABI/MachOSwiftSection/Models/ContextDescriptor/ContextDescriptorProtocol.swift:37`（`moduleContextDescriptor`）、`Sources/Declaration/SwiftDeclaration/Model/ExportStatus.swift:245`、`Sources/Declaration/SwiftIndexing/SwiftDeclarationIndexer.swift:549`、`:658`。更简单的形状是在 ABI 层给 context descriptor 提供一个带上限的父链序列，各处改用它。

#### 7. enum 的 empty case 数巨大时生成数十亿个 case 投影

- **位置**: `Sources/Analysis/SwiftInspection/EnumLayoutCalculator.swift:532`、`:668`（`:864`、`:883` 同理）；调用方 `Sources/Output/SwiftDeclarationRendering/RuntimeFieldLayoutBackend.swift:715`、`Sources/Analysis/SwiftLayout/EnumLayoutBridge.swift:157/167/327`
- **判定**: CONFIRMED
- **失败场景**: `numEmptyCases` 是 `UInt32` 原样转成 `Int`，descriptor 写成 0xFFFFFFFF 时 `for i in 0 ..< numEmptyCases` 每圈 append 一个带字典的投影，约 43 亿项，内存耗尽。`multiPayloadEnumLayout` 只为求 size 也会生成全部 case。
- **能复现吗**: 能，改写一个 enum descriptor 的 empty case 数。
- **新的还是旧的**: 旧的。`81ebc002`（2025-12-28），`main` 与 0.26.0 都有。
- **值不值得修**: 修；只求 size 的路径不该生成投影，注释用的投影设一个上限并标截断。
- **以前修过吗**: 没修过。`RuntimeEnumCaseProjector` 有尺寸上限，这里没有。
- **同类实例**（未复核）: 公开函数 `getEnumTagCounts`（`Sources/ABI/MachOSwiftSection/Models/Type/Enum/EnumFunctions.swift:15-17`）在 payload 为 1–3 字节、`emptyCases` 接近 `UInt32.max` 时，`emptyCases + (casesPerTagBitValue - 1)` 溢出 trap；它目前只有基线生成器调用。

#### 8. 布局累加的加法溢出 trap

- **位置**: `Sources/Analysis/SwiftLayout/BasicLayout.swift:72-73`、`Sources/Analysis/SwiftLayout/StaticLayoutCalculator.swift:447/464/483`
- **判定**: CONFIRMED
- **失败场景**: `fixedArrayLayout` 只检查 `stride × count` 的乘法（`StaticTypeLayoutResolver.swift:440`）。mangling 里 `InlineArray<9223372036854775807, Int8>` 的 stride 恰为 `Int.max`，乘法不溢出；它后面再跟一个字段时，`alignedOffset + fieldLayout.size`、`offsetAccumulator + fieldAlignmentMask` 是普通 `+`，算术溢出 trap。放进对齐为 8 的 tuple 或 enum 加 tag byte 同理。
- **能复现吗**: 能，构造这样一个字段类型的 mangling。
- **新的还是旧的**: 旧的。`564ef6ee`（2026-06-21），`main` 与 0.26.0 都有。
- **值不值得修**: 修，改成带溢出检查的加法，溢出时降级。
- **以前修过吗**: 没修过；乘法的检查当初就有，加法一直没有。

#### 9. 类的父类链递归没有守卫

- **位置**: `Sources/Analysis/SwiftLayout/StaticTypeLayoutResolver.swift:765-791`（`superclassStartLayout` → `computeClassLayout`），`StaticLayoutCalculator.swift:358` 也走这里
- **判定**: CONFIRMED（畸形输入）；经第 1 条撞键成环的那条路径是 PLAUSIBLE
- **失败场景**: 类不走 `memoizedNominalLayout` 的 in-progress 守卫，superclass 的符号引用指回自己时无限递归，栈溢出崩溃。合法源码在第 1 条的撞键下也可能拼出 `M.A` → `M.B` → `M.A` 的环，复核没能排出确定会撞上的写法。
- **能复现吗**: 畸形输入能；撞键成环要造一个碰撞后互为父类的 fixture 才能证实。
- **新的还是旧的**: 旧的。`ddbdd6f3`（2026-06-22），`main` 与 0.26.0 都有。
- **值不值得修**: 修，加 in-progress 集合或深度上限；修第 1 条后撞键那条路自然消失。
- **以前修过吗**: 没修过；值类型的递归早有 in-progress 守卫，类的父类链没接进去。

#### 10. 关联类型 witness 指回自己时无限递归

- **位置**: `Sources/Analysis/SwiftLayout/DependentMemberTypeBridge.swift:52-71`
- **判定**: CONFIRMED
- **失败场景**: `dependentMemberTypeLayout` 代换 witness 后直接递归回 `layout(forTypeNode:)`，这条路径上没有 memo、没有 in-progress 守卫、也没有跳数上限。`__swift5_assocty` 记录里 witness 写成指回自己的 `S.Element`（demangler 的 `Qa` 接受任意基类型）或两条记录互指，就无限递归、栈溢出。
- **能复现吗**: 能，构造一条自指的关联类型记录。
- **新的还是旧的**: 旧的。`605e873e`（2026-07-15），`main` 与 0.26.0 都有。
- **值不值得修**: 修；同模块的 `projectingConcreteMembers` 已有 8 跳上限（`ImageUniverse+AssociatedTypeWitnessProjection.swift:96` 的 `maximumProjectionHops`），照用即可。
- **以前修过吗**: 没修过。

### 待确认（PLAUSIBLE，后果是崩溃或卡死）

#### 11. 进程内 `symbolicate` 读未映射的内存

- **位置**: `Sources/Analysis/CrossReferenceAnalysis/CrossReferenceAnalyzer+Symbolication.swift:135`、`:158-160`
- **判定**: PLAUSIBLE
- **失败场景**: `.protocolReference` 分支没确认已映射就 `memory.pointer(at: value &+ 8)`；`cString(atRuntimeAddress:)` 只确认了 1 个字节已映射就 `String(cString:)` 一直读到终止符。进程内的 `InProcessCrossReferenceMemory` 不做边界检查（MachOKitExtensions `InProcessCrossReferenceMemory.swift:15/30`），槽值为 0 时读的是地址 8，宿主崩溃。文件模式有区间检查，不受影响。
- **能复现吗**: 机制成立，也违反 `CLAUDE.md`「Read a target's memory only after confirming it is mapped」。正常加载的镜像里 libobjc 修正过的 protorefs / selrefs 都有效，要畸形或半初始化的镜像才触发。还缺的证据：在进程内对一个手工写坏的 `__objc_protorefs` 槽调 `symbolication(of:inImageAt:)`。
- **新的还是旧的**: 新的。`c9096554`（2026-11-19），已随 0.26.0 发布。
- **值不值得修**: 建议修，改动小：读之前确认整段已映射，C 字符串设长度上限。
- **以前修过吗**: 没修过。

#### 12. 新的公开同步入口 `objcMembersRefinedForSwift(in:)` 持锁 demangle，没包大栈执行器

- **位置**: `Sources/Output/SwiftPrinting/SwiftDeclarationPrinter+ObjCImportedDefinitions.swift:61-62`
- **判定**: PLAUSIBLE
- **失败场景**: 这个入口直接调 `definition.index(in:)` 与各 extension 的 `index(in:)`，后者在 `DefinitionIndexing` 的锁里跑索引并 demangle（`ObjCImportedDefinitions+Indexing.swift:17-28`），之后在 `ObjCImplementingSwiftMembers` 里逐个 demangle，却没有包 `LargeStackTaskExecution.run` 或 `StackSafeExecutor.withLargeStack`。宿主在 512 KB 的协作线程上并发调用时，每次 demangle 都持锁跳到大栈线程等结果，线程池饱和后无限期卡住——`CLAUDE.md`「Never let a demangle or print hop while you hold a lock」描述的就是这个。
- **能复现吗**: 机制成立。目前只有测试在调用；还缺的证据：在 512 KB 协作线程上并发调用，观察锁等待或卡死。
- **新的还是旧的**: 新的。`d7fc39b8`（2026-11-17），已随 0.26.0 发布。
- **值不值得修**: 修，代价很小（包一层执行器）。A61 与 A86 不修的前提是「所有入口都包了执行器」，这个新入口不满足，正好落在 A61 的复审条件里。
- **以前修过吗**: 同类问题按 A61 处理过（入口统一包执行器）；这次是新入口没跟上那条约定。

#### 13. ObjC 类型编码的解析递归不设深度上限

- **位置**: `Sources/Analysis/SwiftObjCInterop/ObjCTypeEncoding.swift:209-215`、`:232-240`；下游 `ObjCImportedTypes.bareTypeNode`、`flattenedElementCount`（`ObjCImportedTypes.swift:198-203`）、`ObjCEncodedType.withoutExtendedNames`
- **判定**: PLAUSIBLE
- **失败场景**: `readType` 遇到 `^`、`[` 与 block 签名就递归。`__objc_methtype` 或属性的 `T` 特性里放上万个 `^`（或层层嵌套的 `[1[1…`），在 512 KB 的协作线程上解析会栈溢出，宿主崩溃。
- **能复现吗**: 正常编译器产不出这种编码。还缺的证据：喂一个含 10⁵ 个 `^` 的方法类型串。
- **新的还是旧的**: 旧的。`ae6b78f0`（2026-10-28），`main` 与 0.26.0 都有。
- **值不值得修**: 建议修，和上轮第 9 条一起看：上轮限了数组展开后的元素总数，没限嵌套深度。
- **以前修过吗**: 上轮第 9 条修过同一个解析器的另一种畸形输入（超大 C 数组），没覆盖递归深度。

#### 14. `ConformanceProvider` 在锁内同步派发事件，宿主 handler 回调它会死锁

- **位置**: `Sources/Declaration/SwiftSpecialization/ConformanceProvider.swift:262-303`
- **判定**: PLAUSIBLE
- **失败场景**: `classHierarchy()` 持 `SubclassCache` 的非递归 `NSLock` 跑 `buildClassHierarchy`，其中某个类 `Class(descriptor:)` 物化失败时同步调 `eventDispatcher.dispatch(.renderingDegraded…)`，handler 在当前线程、锁内执行（`SwiftIndexEvents.swift:119/128-131`）。宿主的 handler 若回调同一个 provider（`subclasses(of:)` / `superclassLink(of:)`，例如收到降级事件后刷新候选列表），会在同一线程重入这把锁，死锁。
- **能复现吗**: 机制成立；已知宿主里没见到这样回调的 handler。还缺的证据：在 handler 里调 provider，再配一个物化会失败的类。
- **新的还是旧的**: 旧的。`c6d77bbb`（2026-08-09），`main` 与 0.26.0 都有。
- **值不值得修**: 待确认；最省事的修法是先收集降级事件，出锁之后再派发。
- **以前修过吗**: 没修过。

## 规则

### 新增违规（上次体检以来）

| 规则 | 位置 | 说明 |
|------|------|------|
| `CLAUDE.md`「On a member's tree it rarely is [the intent]: a declaration's first child is its context …」 | `Sources/Output/SwiftPrinting/ObjCImplementingSwiftMembers.swift:297-302` | `moduleName(ofDemangledMember:)` 在成员整棵树上 `first(of: .extension)` / `first(of: .module)`；参数类型里嵌着 `(extension in M)` 的类型时模块取成 `M`。只在「ObjC 侧 `@`、Swift 侧值类型」时影响配对，输出影响是 PLAUSIBLE。`d7fc39b8`（2026-11-17） |
| 同上 | `Sources/Analysis/SwiftObjCInterop/ObjCSwiftTypeCompatibility.swift:62-71` | `root.first(of: .function)` 排在 `.allocator` 前面，局部类型的 `init` 先命中外层函数，拿外层函数的类型去比 ObjC 编码。`.function` 成员本身不受影响。`d7fc39b8` |
| `CLAUDE.md`「A CLI change updates the skill in the same batch — a new or renamed flag」 | `AgentPlugins/swift-section/skills/swift-section-cli/` | `refs --ivar`（`ReferencesCommand.swift:35`）与 `symbolicate --file`（`SymbolicateCommand.swift:15`）在 `SKILL.md` 与 `references/*.md` 里都没出现；另有一个值得写进 skill 的坑：`refs` 的文件是位置参数，`symbolicate` 却要 `--file`。`7a3ee038`（2026-11-19） |
| `CLAUDE.md`「Read a target's memory only after confirming it is mapped」 | `CrossReferenceAnalyzer+Symbolication.swift:135/158-160` | 即第 11 条。 |

另外两条判为不违规：`Sources/Declaration/SwiftIndexing/SwiftIndexEventsHandlers.swift:11` 的 `Logger(`（`OSLogEventHandler` 的 subsystem 是运行时参数，`@Loggable` 表达不了，`PrintFailureEventTests` 的 `configurableSinks` 有意放行）；`Plugins/RegenerateBaselinesPlugin/RegenerateBaselinesPlugin.swift:56/59` 的 `FileHandle.standard*.write(contentsOf:)`（会抛错的那个重载，不是会触发 ObjC 异常的 `write(_:)`，且插件不是库代码）。

### 存量计数

全仓（`Sources` 与 `Plugins`，不含生成文件）。本轮多数下降来自 `Sources/MachO/*`、交叉引用下两层与 `TypeIndexing` 搬出仓库，不是修掉的。

| 规则 | 模块分布（本轮） | 本轮 | 上轮 | 变化 |
|------|------|------|------|------|
| 不用 `print` 打日志 | SwiftInspection 12（全在 `SpareBitAnalyzer.printAnalysis`）、reader-benchmark 4（A85）、SwiftSectionFixtureSupport 4、SwiftDeclarationRendering 2（都是 `Node.print(using:)`，误报） | 22 | 27 | -5 |
| 不直接用 `os_log` / `Logger(` / `OSSignposter` | SwiftIndexing 1（判为不违规） | 1 | 1 | 0 |
| 不用 `FileHandle.standard*.write` | RegenerateBaselinesPlugin 2、注释 1 | 3 | 3 | 0 |
| 节点工厂调用数（信号） | SwiftThunkAnalysis 10、SwiftLayout 8、SwiftSpecialization 6、SwiftPrinting 4、SwiftDeclarationRendering 4、SwiftSymbols 2、SwiftDump 1、SwiftDeclaration 1 | 36 | 36 | 0 |
| 裸 `NodeReference(interning:`（信号） | SwiftSymbols 5、SwiftPrinting 1、SwiftInspection 1 | 7 | 7 | 0 |
| 单字母泛型参数（A82） | SwiftSectionTestingSupport 13、MachOSwiftSection 7、SwiftSectionFixtureSupport 6、Utilities 5、其余 11 | 42 | 86 | -44 |
| 单字母局部变量 | SwiftInspection 14、SwiftPrinting 7、其余 8 | 29 | 29 | 0 |
| 手写锁（信号） | SwiftThunkAnalysis 5、SwiftDeclarationRendering 5、CrossReferenceAnalysis 4、其余 14 | 28 | 43 | -15 |
| 废弃转发器 | SwiftDeclaration 5、SwiftInterface 2、其余 5 | 12 | 356 | -344（0.25.0 删掉了提案 0057 的转发器） |
| `"Swift.X"` 字面量（信号） | SwiftLayout 34、SwiftInterface 31、SwiftInspection 18 | 83 | 83 | 0 |
| 其余规则（读取器强转、`FullDyldCache.host`、`_mangledTypeName`、`first(of: .privateDeclName)`、裸 `NodeReference` 键、`Task {}`、注释工厂、内存压力、注释掉的日志、`#if false`） | — | 与上轮相同 | — | 0 |
| 新增：`hasPrefix("_Tt")` | 7 处，其中 6 处是协议名 `_TtP` 或过滤候选名；违规 1 处 `ObjCImporterNaming.swift:372`（`ae6b78f0`，2026-10-28，上轮窗口内就有），挡掉了 `$s…` 拼写的类名 | 7 | — | 新行 |
| 新增：裸 `SymbolIndexStore` | 1 处，`SymbolLanguage+Swift.swift:11` 的文档注释，说的正是 MachOKitExtensions 的 C / C++ store，不违规 | 1 | — | 新行 |
| 新增：`DispatchQueue.global(`（信号） | 1 处，`SwiftSymbolIndexStore.prepareWithProgress` 推进度流，调用方 `await` 流而不阻塞线程，不违规 | 1 | — | 新行 |

## 代码异味与层次

### 交叉引用的查询换算写在命令层

- **位置**: `Sources/Commands/SwiftSectionKit/CrossReferences/ReferencesRequest.swift:276-500`（重点 `:306-318`、`:427-470`）
- **问题与代价**: 把查询对象换算成表键与候选镜像（`_OBJC_CLASS_$_` / `_OBJC_IVAR_$_` 前缀、`$s…Mn/Ma/N` 归一、类先查符号再回退各镜像的类列表）只写在 `refs` 的请求里，`CrossReferenceAnalyzer` 只给积木。RuntimeViewer 已经在 `RuntimeViewerCrossReferences/Analysis/CrossReferenceQuery.swift:191-357` 自己写了一份，规则一改两边分叉。
- **更简单的形状**: 在 `CrossReferenceAnalyzer` 上提供一个接收查询对象的 `references(to:direction:among:)`，请求只做格式化。
- **四问**: 确认；`7a3ee038`（2026-11-19），已在 `main`；第二个使用方已经出现，建议修；没处理过。

### 三份解码 `_TtP…` 协议运行时名的代码

- **位置**: `Sources/Analysis/SwiftLayout/ObjCProtocolIndex.swift:71-86`（手写解析），对照 `Sources/Analysis/SwiftObjCInterop/SwiftDeclaredObjCProtocolIndex.swift:275`（经 demangler）、`ObjCRuntimeNames.swift:37`
- **问题与代价**: 手写那份只认 `components.count == 2`，Punycode 与嵌套名都读不了；`ObjCProtocolIndex` 与 `ObjCClassIndex` 还各为 `MachOImage`、`MachOFile` 写了两遍构建函数。
- **更简单的形状**: `SwiftLayout` 已依赖 `SwiftObjCInterop`（同文件 `:63` 就在用 `SwiftDeclaredObjCProtocolIndex`），改调 `qualifiedName(ofDefaultRuntimeName:)`；读取器经 `objcImplementationClassReader` 统一一次。注意合并会多认出 Punycode 与嵌套名，大概率是改进，但不是零变化。
- **四问**: 确认；`5ee60d0d`（2026-07-16），`main` 上也有；收益中等；没处理过。

### 进程内与离线的嵌套特化各写一份

- **位置**: `Sources/Declaration/SwiftSpecialization/TypeDefinition+Specialization.swift:296-389` 对照 `:577-664`（`deriveNestedSpecializedTypeChildren` 与 `deriveNestedStaticallySpecializedTypeChildren`），`makeSpecializedDefinition` 与 `makeStaticallySpecializedDefinition` 也是一对
- **问题与代价**: 约 90 行共享骨架，差别只在实参节点的传递和建特化定义用的函数；嵌套递归、深度上限、尽力而为的容错要改两处。
- **更简单的形状**: 一份递归，把读取器相关的那一步作为闭包或协议传进来。
- **四问**: 确认；`b72638f8`（2026-10-02），`main` 上也有；建议下次动特化时合并；没处理过。

### `GenericSpecializer` 一个类型管五件事

- **位置**: `Sources/Declaration/SwiftSpecialization/GenericSpecializer.swift`（2,147 行；`internalRuntimePreflight` 在 `:833-1034`，约 200 行）
- **问题与代价**: 请求构建、校验、运行时预检、执行、关联类型 witness 解析都在一个类型里，虽然按 extension 分了块。
- **更简单的形状**: 按现有 MARK 拆成几个协作类型，先把预检的约束求值抽出去。
- **四问**: 确认；2026-06 起逐步加长，`main` 上也有；收益中等、可排低优先；没处理过。

### 上轮的四条

`SwiftDeclarationPrinter` 三份成员排序、`SwiftDeclarationIndexer` 阶段函数过长（仍 1,606 行）、`SwiftSymbolIndexStore` 一个文件管太多事（1,778 行，变小只因 C / C++ 部分搬走）、`SwiftDeclaredObjCProtocolIndex` 一半存一半现算：都仍未处理。

## 重复代码

### enum 的 tag 数公式有三份

- **位置**: `Sources/Analysis/SwiftLayout/EnumLayoutBridge.swift:451-478`（`enumTagCounts`）、`Sources/Analysis/SwiftInspection/EnumLayoutCalculator.swift:24-50`（`getEnumTagCounts`）、`Sources/ABI/MachOSwiftSection/Models/Type/Enum/EnumFunctions.swift:8`（`UInt32` 版，见第 7 条的同类实例）
- **重复了什么**: 前两份逐行相同；运行时公式一改，静态与进程内的 enum 布局会分叉。
- **该合并到哪里**: `SwiftLayout` 已 import `SwiftInspection`，直接调 `EnumLayoutCalculator.getEnumTagCounts`；第三份是公开 API，可改为转发到同一实现。
- **四问**: 确认，合并后行为不变；`564ef6ee`（2026-06-21），`main` 上也有；建议合并；没处理过。

### 测试支持里的转发读取器抄了 MachOKitExtensions 的一份

- **位置**: `Sources/TestSupport/SwiftSectionTestingSupport/ForwardingMachOReader.swift:30-178`，对照 MachOKitExtensions `MachOFixtureSupport/ForwardingReader.swift:24-133`
- **重复了什么**: 约 150 行 `MachORepresentable` / `WithCache` 转发逐行相同，本仓库只多 `Readable` 与 `swift`。上游加接口，这里要跟着改。
- **该合并到哪里**: 给上游的 `ForwardingReader` 加 `where Base: MachOSwiftSectionRepresentableWithCache` 的条件遵循，本包只补那两项（约 40 行）。
- **四问**: 确认；`58820aa5` / `64a33363`（2026-11-18 / 21，搬家时留下），`main` 上也有前身；建议合并；文件头注释说的「`ForwardingReader` 不转发本包协议」用条件遵循就能解决。

### ivar 的关键字选择写了两份

- **位置**: `Sources/Output/SwiftDump/Dumper/ObjCImplementationClassDumper.swift:145-174`（及 `:190-194`）与 `Sources/Output/SwiftPrinting/SwiftDeclarationPrinter+ObjCImplementation.swift:117-170`（及 `:153-157`）
- **重复了什么**: 按 facts 取 `recoveredSwiftType`，再在 `lazy var` / `var` / `weak var` / `let` 之间选关键字。第 2 条修的时候要改两处。
- **该合并到哪里**: 关键字选择放进 `ObjCInstanceVariableSwiftType` 或 `SwiftDeclarationRendering` 共用；两边的类型打印方式与兜底文案不同，只合并关键字那段。
- **四问**: 确认；`d84944a2` / `1ffe58b6`（2026-11-26），`main` 上没有；建议随第 2 条一起合并；没处理过。

### `GenericContext+Dump` 的两个函数几乎相同

- **位置**: `Sources/Output/SwiftDeclarationRendering/Extensions/GenericContext+Dump.swift:219-256` 与 `:331-369`（`dumpContent(in:builder:)` 与 `dumpProtocolContent(in:builder:)`），`:336` 还留着一行注释掉的旧调用
- **重复了什么**: 约 35 行，只差两点：协议版走 `dumpProtocolMangledName`；`Error("SwiftDumpConformance")` 与 `Standard(...)` 不同（A70 判过的有意差异）。
- **该合并到哪里**: 抽一个私有函数，把这两处差异作为参数。
- **四问**: 确认；`fedbf876`（2025-08-21），`main` 上也有；收益中等；没处理过。

### 上轮的三条

ObjC 属性 getter / setter selector 推导两份、ObjC 协议要求的打印两份、「已 realize 的类先经 `class_rw_t` 再取 `class_ro_t`」（本仓库剩三份，第四份随交叉引用搬到了 MachOObjCSection）：都仍未处理。

## 死代码

| 位置 | 判定依据 | 引入 | 建议 |
|------|---------|------|------|
| `SwiftSectionTestingSupportC` 整个 target 与 `Sources/TestSupport/SwiftSectionFixtureSupport/SwiftStdlibDemangle.swift` 的 `stdlib_demangleName` ×2、`stdlib_demangleNodeTree`（`package`） | target 只被这个文件引用，三个函数零调用方；头文件与 swift-demangling 的 `DemanglingTestingSupportC` 相同，`.cpp` 已开始分叉 | `8a67f679`（2026-02-12），`58820aa5` 改名 | 删；要用就依赖上游 |
| `Sources/Output/SwiftDump/Dumper/ExtensionDumper.swift` 整个文件：`ExtensionDumped`、`ExtensionDumper`、`GlobalDumper`（`package`，body 为空） | 除定义外零引用，下游也搜不到 | `d2f298e2`（2025-11-17） | 删 |
| `Sources/Declaration/SwiftDeclaration/Indexing/TypeDefinition/TypeDefinition+ThunkAttributes.swift:30/34`：`applyAttributeToFunction`、`applyAttributeToVariable`（internal） | 零调用方，也没有 `@testable` 用法；匹配逻辑早已移到 `ThunkAttributeMatcher` | `e565bfed`（2026-04-03） | 删 |
| `Sources/ABI/MachOSwiftSection/Extensions/String+.swift:3/8/12/21/25`：`countedString`、`stripProtocolDescriptorMangle`、`stripNominalTypeDescriptorMangle`、`stripProtocolMangleType`、`stripDuplicateProtocolMangleType`（internal） | 零引用；同文件 `insertManglePrefix`（`:16`）也没搜到引用，删时一并核对 | `968fb89e` / `cfde518c`（2025-05-08） | 删 |
| `Sources/Declaration/SwiftDeclaration/Extensions/FieldRecord+DemangledType.swift:12`：`demangledTypeName(in:)`（`package`） | 零调用；同文件的 `demangledTypeNode` 有人用 | `17d101e6`（2026-09-30） | 删 |
| `Sources/TestSupport/SwiftSectionFixtureSupport/DyldSharedCachePath+NamedCaches.swift:7-8`：`iOS_18_5`、`iOS_26_1`（`package`） | 只有定义；IntegrationTests 用的是另一个符号 `MachOFileName.iOS_18_5_Simulator_*` | `64a33363`（2026-11-21） | 删 |
| `Sources/TestSupport/SwiftSectionFixtureSupport/Baseline/BaselineFixturePicker.swift:405/643/659`：`protocol_BaseProtocolTest`、`class_ObjCBridge`、`class_ObjCBridgeWithProto`（`package`） | 零调用，`CoverageAllowlistEntries.swift:327` 只在注释里提到；`:659` 的注释自称「为完整性保留」 | `21524a91`（2026-05-05） | 删或保留，看是否真要「完整性」 |
| public 废弃转发：`OpaqueTypeDescriptorProtocol.swift:14` `numUnderlyingTypeArugments`、`Sources/Analysis/SwiftLayout/ImageUniverse+DependencyClosure.swift:10` `LayoutDependencySearchPath` | 本仓库与已知下游（RuntimeViewer、MachOKitUI、swift-decompiler 等）都没有使用方；后者写着「Kept one release」，从 0.19.0 起已过 0.26.0 | `ca2a570c`（2026-09-18）、`e55978e0`（2026-06-21） | 下个 minor 版删 |

都不涉及动态引用：复核搜了本仓库 `Sources`、`Tests`、`Plugins`、`Package.swift`、`Tuist`，以及下游 RuntimeViewer、MachOKitUI、swift-decompiler、REAgent、MachOViewer（排除 `.build` 与 `checkouts`）。其余 10 处 `@available(*, deprecated` 不建议现在删：`MetadataReader` 在 RuntimeViewer 的 `RuntimeSwiftInterfaceIndexer.swift:178` 还在用，另外 9 处是 2026-09 到 11 月刚加的改名转发。

上轮的四条（`FunctionNodePrinter.swift:106` `isReturnOptional`、`ImageReference.swift:200` `protocolClassConstraint(forQualifiedTypeName:)`、`MangledName.swift:116` `isContentsEqual(to:)`、`MetadataWrapper+Dump.swift:68` `dumpDebugDescription`）都仍未处理。

## 复核为 PLAUSIBLE、未达门槛的线索

后果不是崩溃、丢数据或安全问题，按门槛不列为发现；记在这里，供以后有证据时重新判断。

| 位置 | 机制 | 什么能证实它 |
|------|------|-------------|
| `Sources/Output/SwiftPrinting/ObjCImplementingSwiftMembers.swift:155-178` | 只按名字配对的第 3 步对 Swift 类那条路也生效，候选里包括非 `@objc`、索引没关联的成员 | 同一镜像里一个 ObjC category 给 Swift 类加 `-reload`，Swift 类有同名非 `@objc` 的 `func reload()`，看 `-reload` 是否从「no member of the Swift class answers to」的 extension 里消失 |
| `Sources/Analysis/SwiftObjCInterop/ObjCSwiftTypeCompatibility.swift:28-34` | 「ObjC 侧 `@`、Swift 侧是实现模块自己的值类型」判为明显不兼容；Foundation 自己定义了 `Date`、`DateComponents` 这类会桥接成对象的值类型 | 在 Foundation 里找一个 Swift 实现的类（如 `_NSSwiftCalendar` 的 `date(from:)`），确认它走到第 3 步并被拒 |
| `ObjCImplementingSwiftMembers.swift:297-302`、`ObjCSwiftTypeCompatibility.swift:62-71` | 规则一节的两条整树搜索对输出的实际影响 | 一个走到第 3 步、类型里嵌着 extension 类型的成员；函数里声明的 NSObject 子类的 `init` |
| `Sources/Analysis/SwiftLayout/StaticTypeLayoutResolver.swift:765-791` | 第 1 条撞键让两个类互为父类，触发第 9 条的无限递归 | 造一个撞键后 `M.A` ↔ `M.B` 互为父类的 fixture |

## 建议不修（用户确认后登记进已裁决清单）

用户已确认，五条依次登记为 [ReviewAdjudications](../../ReviewAdjudications.md) 的 A92–A96。

| 发现 | 理由 | 重新判断的条件 |
|------|------|---------------|
| `@objc @implementation` 类的第 3 层成员配对在打印期现算，不记在定义上（`ObjCImplementingSwiftMembers.swift:8-30`，入口在 `SwiftDeclarationPrinter+ObjCImportedDefinitions.swift:64/81/116/141/260`），dump 与宿主拿不到 | 提案 0096 第 28 行有意如此：配对只服务于 ObjC 侧的 imported 声明，dump 与 Swift 侧的 interface 不受影响。但它和「源码级事实在索引里算、新识别能力默认同时接 dump」的做法相左，值得在下次动这块时重议 | dump 需要显示这层配对，或宿主要从模型读它 |
| 交叉引用扫描在原始内存上手写 context descriptor 的 kind 掩码与名字指针（`Sources/Analysis/CrossReferenceAnalysis/Scanning/SwiftTypeIndex.swift:240-251`） | 扫描热路径，读取必须经 `CrossReferenceMemory`，不能走 ABI 模型的读取 API | `ContextDescriptorFlags` 的布局变化，或 ABI 层提供能经 `CrossReferenceMemory` 读的轻量入口 |
| `ObjCProtocolRecord.swift:162-192` 对 `:202-232`、`ObjCImplementationClassIndex.swift:510-545` 对 `:675-710` 为 `MachOFile`、`MachOImage` 各写一份 | MachOObjCSection 的 `methods(in:)` 等按具体类型重载，返回值是否可选、imp 是 offset 还是要 `resolveOffset(at:)` 都不同，本仓库单方面合不了 | 上游提供泛型的读取 API |
| `OSLogEventHandler` 直接用 `Logger(subsystem:category:)`（`SwiftIndexEventsHandlers.swift:11`） | subsystem 与 category 是宿主运行时传入的参数，`@Loggable` 只接受字面量；`PrintFailureEventTests` 的 `configurableSinks` 有意放行 | FrameworkToolbox 的宏支持运行时 subsystem |
| `SpareBitAnalyzer.printAnalysis` 用 `print` 写 stdout（`Sources/Analysis/SwiftInspection/SpareBitAnalyzer.swift:153-175`） | 公开的调试接口，产物就是打出来的表，库内没有调用方，只有 IntegrationTests 用；已在 `PrintFailureEventTests.swift:177` 只减不增的名单上 | 库代码开始调用它，或它输出诊断信息 |

## 修复（2026-11-29 同日）

体检报告写完后，用户批准修 1–10，以及 11–14 中能写出变红测试的。分支 `fix/codebase-audit-2026-11-29`。每条都先在只加了新测试的 `next` 上跑红（第 6、8、9、10、11、13 条是子进程崩溃：SIGBUS 栈溢出、SIGSEGV 读未映射内存、SIGTRAP 算术溢出；其余是断言失败），修复后转绿。

- **第 1 条**：`SwiftLayout` 新增 `LayoutTypeNaming`，类型、协议、builtin 记录、assocty witness 的键与查询都保留 private discriminator（`NodeTypeNaming.nominalQualifiedName(of:distinguishesPrivateDeclarations:)`，默认仍不保留）；同一镜像里仍重名的键记进 `ImageReference.ambiguousQualifiedTypeNames`，查询报新的失败原因 `.ambiguousTypeName`。按 ObjC 运行时名建的 `instanceStart` 表不变（运行时名总带判别符，剥过符号的描述符不一定带）。测试 `SameNamedPrivateTypeLayoutTests`。
- **第 2 条**：`ObjCInstanceVariableSwiftType.ambiguity` 记下 ObjC 一侧分不开的两种声明，interface 与 dump 照旧印常见的读法，后面注明 `or unowned(unsafe) …`；只读桥接类只在 ivar 占一个指针时才算有歧义；有访问器符号时按类型是否 `Optional` 在 `weak` 与 `unowned(unsafe)` 之间选。探针确认：`@implementation` 能对上头文件声明的只有 `unowned(unsafe)`，写 `unowned` 编译器报类型不符。fixture 加 `unretainedObserver`、`unretainedOwner`；测试在 `ObjCImplementationClassRecognitionTests`、`ObjCInstanceVariableSwiftTypeTests`。提案 0112 的决策日志补了更正。
- **第 3 条**：调用点与「按形态认」的 helper 都认导入符号形式的 `swift_getTypeByMangledName…`（`SwiftRuntimeFunctions.nameRegister(ofTypeByMangledNameEntryNamed:)`）。测试 `StrippedStandaloneInstantiationTests`。
- **第 4 条**：槽值在 `__TEXT` 里、不是类型描述符也不在函数里时报 `.unrecognized(address:)`；值类型元数据经与扫描共用的 `SwiftTypeIndex.descriptorLocation(ofValueMetadataAt:in:typeIndex:)` 报成它的类型。测试 `SlotSymbolicationTests` 的两条（GOT 槽里是另一个库 `__TEXT,__const` 里的常量；`Int` 的元数据）。
- **第 5 条**：`SymbolicateRequest` 对同名的每个镜像都试，取映射着地址的那个。测试 `CrossReferenceRequestTests.symbolicateReadsAnAddressInTheSameNamedImageThatMapsIt`。
- **第 6 条**：ABI 层新增 `ContextDescriptorParentChain.maximumLength`（256）与 `MachOSwiftSectionError.parentChainTooLong`；`GenericContext`、`moduleContextDescriptor`、`GenericParameterDepthLayout` 的两处、`ExportStatus`、索引器的两处父链循环都按它截断；`GenericContext` 读父级时只读父级自己的参数，不再为每个父级重走整条链。测试 `ParentChainCycleTests`。
- **第 7 条**：`EnumLayoutCalculator.maximumProjectedCaseCount`（65,536）与 `canProjectCases(numPayloadCases:numEmptyCases:)`，三个调用方先问；同类实例 `getEnumTagCounts` 照 C++ 用回绕加法。测试在 `MalformedBinaryLayoutTests`。
- **第 8 条**：`BasicLayout.compute` 与字段循环的加法带溢出检查，单个定长数组不超过 `BasicLayout.maximumValueSize`（2⁴⁸），超出报新的 `.sizeOverflow`。测试在 `MalformedBinaryLayoutTests`。
- **第 9 条**：解析器按「镜像 + 描述符偏移」记下正在计算的类，父类链绕回报 `.cyclicLayout`；父类名重名时报 `.ambiguousTypeName`。测试在 `MalformedBinaryLayoutTests`。
- **第 10 条**：关联类型 witness 的递归限 64 层。测试在 `MalformedBinaryLayoutTests`（把 `Circle` 的 witness 改成手写进镜像的 `Circle.Element`）。
- **第 11 条**：protocol 引用读名字前确认 `value + 8` 已映射；C 字符串只读到映射的尽头、最多 4,096 字节，没有终止符不当字符串。测试 `SlotSymbolicationTests.aProtocolReferenceToNothingMappedReadsAsUnrecognized`（C 库里一个值为 `0x10` 的 `__objc_protorefs` 槽；没有 `__objc_imageinfo`，libobjc 不碰它）。
- **第 13 条**：`ObjCTypeEncodingParser.maximumNestingDepth`（64），嵌套更深的编码读不出类型。测试 `ObjCTypeEncodingNestingTests`。
- **规则一节的 skill 缺口**（2026-12-01 补）：`references/cross-references.md` 补上 `refs --ivar` 与 `symbolicate --file` 的示例，并在「Things that will bite」里写明 `refs` 的文件是位置参数、`symbolicate` 的要用 `--file`。规则一节另外两条整树搜索与 `ObjCImporterNaming.swift:372` 的 `hasPrefix("_Tt")` 仍未处理。
- **没修的**：第 12 条（新同步入口持锁 demangle）只有持锁的线程在跳到大栈，其余线程只是等锁，造不出确定的卡死，也观察不到入口内的跳转；第 14 条（锁内派发事件）要一个 `Class(descriptor:)` 失败、索引器却仍保留的类，再配一个回调 provider 的宿主 handler，没能在合理代价内构造。两条按约定不修，仍是待确认。
- **测试支持**：`SwiftSectionFixtureSupport` 新增 `CompiledFixtureCopies`（剥符号的拷贝、改写字节的拷贝），每份拷贝换一个新 `LC_UUID`——库的按镜像缓存按 UUID 认文件，拷贝与原库同 UUID 时，全量里并行的两个测试串用了对方的类型索引。
- **验证**：JHs-Mac-Studio-Ultra（macOS 27.2，Xcode 27.2，本地兄弟依赖：`next` 用到 MachOObjCSection 与 MachOKitExtensions 还没发版的接口）。这台机器上已没有 Xcode 26.6，fixture 只能用 27.2 编。新测试在只加了测试的 `next` 上全部变红、修复后全部转绿。全量 `swift test --skip IntegrationTests`：修复分支 3,052 个测试，只有 `MachOSwiftSectionTests` 一个测试包失败（195 处偏移不符，即用非 26.6 编 fixture 的已知漂移），同一份 fixture 下的 `next` 也是这 195 处，没有修复分支独有的失败。第一轮全量曾暴露两处测试自身的问题，已在本批修掉：拷贝与原库同 UUID 导致并行测试串用缓存（见上一条），以及缩写扫描抓到的 `lhs` / `rhs`。CI 的 Xcode 26.6 结果要等推送后看。

## 下一轮

- **轮转候选**（从未整模块深审，按行数与近期改动排）：`MachOSwiftSection`（8,957，两轮都只看了改动集）、`SwiftDeclaration`（6,671）、`SwiftThunkAnalysis`（3,382）、`SwiftIndexing`（2,525），合计约 2.2 万行。之后是 `SwiftPrinting`（8,713）与 `SwiftDeclarationRendering`（7,360），它们这两轮的改动集已覆盖相当一部分。
- **本轮没覆盖到的**：`SwiftPrinting`、`SwiftDeclarationRendering`、`SwiftSectionKit` 只审了改动集；测试支持（`Sources/TestSupport/*`）只做了结构与冗余，没找 bug；`SwiftTypeNameResolution` 的公开 `CFDeclaredTypeNames.init(machO:imagePath:)` 不做 foreign class 描述符确认，与 `CLAUDE.md` 的字面规则不一致，finder 认为那是给宿主的接口、库内只走受限的 init，没列为发现，下一轮可以确认一下设计意图。
- 补漏（主线程）重看了 `SymbolicDemangler` 删掉的 80 行（全是 0.25.0 删的废弃转发）、`ObjCInstanceVariableSwiftType` 与属性配对、`--multiline-types` 的 flag 与请求默认值，没有新发现；横向排查补了第 1、5、6、7 条的同类实例。
