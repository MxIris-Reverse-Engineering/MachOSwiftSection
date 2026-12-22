# 代码库体检 2026-12-04

- **分支与提交**: `next` @ `4fe7a596`（工作树有 1 个未提交文件 `Tests/IntegrationTests/InspectionDumps/EvolutionTests.swift`，在不审的 `Tests/` 里，不影响本轮）
- **范围**: 改动集（自上次体检的 `947d5321` 起 26 个提交，`Sources`、`Plugins` 与 `Package.swift` 新增 1,647 行、删除 107 行：主要是提案 0116 的 `dump --emit-witness-implementations`，以及上轮体检的修复）；轮转深审 `MachOSwiftSection`（含 `MachOSwiftSectionC`）、`SwiftDeclaration`、`SwiftIndexing`、`SwiftThunkAnalysis`（上轮交接的四个，合计约 2.2 万行）；全仓机械扫描
- **降级**: 没有 `.swiftlint.yml`，没跑 lint；没装 `jscpd` / `pmd`，重复全靠人工判断。结构类候选与补漏由主线程逐条回代码核对，没有另派独立 agent 复核
- **对照已裁决清单**: finder 与复核共跳过 A24、A50、A53、A59、A60、A61、A73、A81、A82、A93、A94、A95 等条目；A50 在新代码里多了调用点（见「下一轮」）
- **流程**: 6 个 finder（改动集、三个轮转模块各一、结构、冗余）加 2 个复核，全部 medium effort；33 条严重候选进复核，确认 18 条（合并后 12 条），待确认中 2 条够门槛，驳回 3 条

## 总评

四个轮转模块都是第一次整模块深审，找出的问题大多是早已存在、`main` 上也有的老 bug；新功能 `--emit-witness-implementations` 带来两条。正常二进制就能走到、会印出错误事实的有六条，最该先处理的是第 3 条与第 4 条：`SwiftDeclaration` 去掉编译器合成成员时只看名字和标签，会把手写的 `init(from:)`、`==` 重载整个删掉；同名的 private 变量按不带 discriminator 的名字合并，一个变量凭空消失——后者与 issue #115、上轮第 1 条同根。第 2 条说明上轮第 1 条的修复漏了一处：`instanceStart` 表保留旧键时依据的「运行时名带判别符」并不成立，键在转换时就丢了判别符。另有六条只在畸形二进制上触发的 trap 或卡死，集中在 ABI 层对二进制里的 kind 与计数不设防，以及 thunk 符号执行没有总步数预算。和上一轮比，严重 bug 都是 14 条（含 2 条待确认），持平；规则计数基本不变，没有新增违规。

## 严重 bug

### 1. dyld cache 里指向别的镜像的 witness 被说成「不是函数起点」

- **位置**: `Sources/Commands/SwiftSectionKit/Swift/CrossReferenceWitnessImplementations.swift:66`；打印端 `Sources/Output/SwiftDump/Dumper/WitnessImplementationLines.swift:99`
- **判定**: CONFIRMED
- **失败场景**: dump 一个 dyld cache 里的镜像并加 `--emit-witness-implementations`。cache 里的槽位不经 bind，直接 rebase 到目标：被死函数消除的 witness 指向 libswiftCore 的 `swift_deletedMethodError`，跨镜像的 witness 指向别的框架。provider 一律用遵循方自己镜像的 `imageIndex` 建 `CodeLocation`，`ImageFunctionTable.functionIndex(containing:)`（MachOKitExtensions）因地址不在本镜像 `__text` 内返回 nil，这个入口被跳过；打印时落到 `.notAFunction`，印出 `Witness: 0x… (not the start of a function)`。这句话是错的，提案 0116 第 324 行写明这种情况要认成 `swift_deletedMethodError` 并打说明。
- **能复现吗**: 能。`-O -wmo` 构建、含被消除 witness 的框架进 cache 就会触发；现有测试的 fixture 是独立文件，槽位走 bind（`.boundSymbol`），所以没覆盖到。
- **新的还是旧的**: 新的。`ca565955`（2026-12-04，feat(kit): read witness implementations through the cross-reference analysis），`main` 上没有，尚未发版。
- **值不值得修**: 修。这个开关主要用在系统框架上，而系统框架都在 cache 里。修法：先用已有的 `CrossReferenceAnalyzer.location(ofRuntimeAddress:)` 找到地址所在的镜像再建 `CodeLocation`，名字为 `swift_deletedMethodError` 时走已有的说明文字。
- **以前修过吗**: 没有。

### 2. 不同文件里同名的 private 类拿到对方的 `instanceStart`，字段偏移算错

- **位置**: `Sources/Analysis/SwiftLayout/ObjCClassIndex.swift:85`、`:110`（建表，先写者胜）、`Sources/Analysis/SwiftLayout/StaticTypeLayoutResolver.swift:753`（查询）；键来自 `Sources/Analysis/SwiftInspection/NodeTypeNaming.swift:155-156`
- **判定**: CONFIRMED
- **失败场景**: 建表与查询都经 `NodeTypeNaming.nominalQualifiedName(of:)` 的默认形式，不保留 private discriminator。一个模块两个文件各有一个 `private class Cell`，一个继承 `NSView`，一个是 Swift 根类。后一个查到前一个的 `instanceStart`（较大），`classFieldStartOffset` 走 `guard superclassInstanceSize > ownInstanceStart else { return ownInstanceStart }` 返回错误的起点，整个类的字段偏移都错，dump 与 interface 的偏移注释照常标成已计算。不需要剥符号。
- **能复现吗**: 能，构造如上；`PrivateDoppelgangers` 一类 fixture 加两个父类不同的同名 private 类即可变红。
- **新的还是旧的**: 旧的。`5a6d5b02`（2026-08-06，ObjC ancestor ivar-slide field starts），`main` 与已发版本都有。
- **值不值得修**: 修。同名 private 类在真实框架里常见；上轮第 1 条已经给类型索引加了 `distinguishesPrivateDeclarations` 与歧义标记，这张表照同样的办法改即可。
- **以前修过吗**: 同一根因修过两次：issue #115（成员归属）与上轮第 1 条（`SwiftLayout` 的类型索引）。上轮修复说明里写着「按 ObjC 运行时名建的 `instanceStart` 表不变（运行时名总带判别符）」——运行时名确实带，但 `swiftClassQualifiedName(fromRuntimeName:)` 转成限定名时就丢掉了，这条理由不成立。
- **同类实例**（未复核）: 同一张表的进程内版本 `ObjCClassIndex.swift:85`；关联类型 witness 索引 `ImageReference.swift:186` 后写覆盖、不记歧义（复核为 PLAUSIBLE，只在剥过符号的镜像上，列在「线索」里）。

### 3. 去掉合成成员时把手写的重载一起删掉

- **位置**: `Sources/Declaration/SwiftDeclaration/Indexing/TypeDefinition/TypeDefinition+SynthesizedMembers.swift:25-31`（只比协议名最后一段）、`:65-69`（`==`）、`:101-105`（`encode(to:)`）、`:107-115`（`init(from:)`）
- **判定**: CONFIRMED
- **失败场景**: 判断「这是合成的那份」只看名字与标签，不看参数类型，也不看它是不是 witness。`struct Foo: Codable { init(from data: Data) }` 的初始化器标签是 `["from"]`，被从类型主体里删掉；它不是 witness，conformance extension 里也没有，于是 dump 与 interface 里整个消失，不降级。`static func == (lhs: Foo, rhs: Int)`、`func encode(to writer: inout Writer)` 同理。协议名只比最后一段，遵循自定义的 `MyKit.Hashable` 并自己写了 `hash(into:)` 的类型同样会丢成员。
- **能复现吗**: 能，正常编译器产出的二进制即可。
- **新的还是旧的**: 旧的。`d704c609`（2026-04-15，dedupe auto-synthesized protocol members），`main` 与已发版本都有。
- **值不值得修**: 修。`init(from:)` 这种转换初始化器很常见，丢成员是 interface 最不该出的错。修法：匹配时核对参数类型（`init(from:)` 的参数是 `Swift.Decoder`、`encode(to:)` 是 `Swift.Encoder`、`==` 两个参数都是 `Self`），协议名比完整的 `Swift.` 限定名。
- **以前修过吗**: 修过同一函数的另一处：提案 0062（局部类型的上下文名字）把 `labels(of:)` 改成只读成员自己的标签。函数头注释承认「签名相同的手写 witness 也会从主体里删掉，但 extension 里还有一份」，那是有意的；非 witness 的重载没被考虑到。

### 4. 同名的 private 变量被并成一个

- **位置**: `Sources/Declaration/SwiftDeclaration/Indexing/Building/MemberDefinitionBuilder.swift:45-50`；全局变量从 `Sources/Declaration/SwiftIndexing/SwiftDeclarationIndexer.swift:1264` 进来
- **判定**: CONFIRMED
- **失败场景**: `variablesProduct` 用 `variableNode.identifier` 作分组键，而 swift-demangling 对 `privateDeclName` 的 `identifier` 只返回名字、不带 discriminator。保留了本地符号的镜像里，几个文件各有一个 `private let logger`（全局变量整个镜像一起分组），或几个 extension 里各有同名的 `private static var`，输出里只剩一个变量，身上挂着几组 accessor 与地址。
- **能复现吗**: 能，正常编译器产出、未剥符号的 app 或 debug 构建即可。
- **新的还是旧的**: 旧的。至迟 `da9b8be2`（2026-08-22，提案 0006 恢复成员级 `final`）起这样分组，`main` 与已发版本都有。
- **值不值得修**: 修。与第 2 条、issue #115 同根：「名字」丢了 private discriminator 就会把两个声明当成一个。修法：分组键用 `StructuralNodeReferenceKey` 或带 discriminator 的名字。
- **以前修过吗**: issue #115 修了成员归属、上轮第 1 条修了布局的类型索引，这一处没覆盖到。

### 5. identical code folding 让两个 `@objc` 成员互换 selector

- **位置**: `Sources/Analysis/SwiftThunkAnalysis/ObjCMembers/ObjCMembers.swift:121-125`
- **判定**: CONFIRMED
- **失败场景**: IMP 上没有任何符号与 selector 一致时，回退成把这个地址上的全部符号都归给这个方法，`members[symbolName]` 后写覆盖先写。`@objc(isA) var a: Bool { true }` 与 `@objc(isB) var b: Bool { true }` 的 `To` thunk 字节相同，Release 链接时被折到一个地址；两个 getter 的名字都与 selector 不符（`isConsistent` 要求 getter 的 selector 等于属性名），于是两个 ObjC 方法都认领两个符号，最后两个成员都记成后处理的那个 selector，一个成员印出别人的 `@objc(isB)`。
- **能复现吗**: 能，正常编译器产出、保留本地符号的 app 或框架即可；cache 镜像的本地 Swift 符号已剥，走不到这一层。
- **新的还是旧的**: 旧的。`c031f6f2`（2026-09-21，tie every ObjC method-table entry to its Swift member），`main` 与已发版本都有。
- **值不值得修**: 修。`ObjCMemberShape.isConsistent` 的文档承诺改名成员「宁可漏、不可错」，这个回退违背了它。修法：多个符号折到一处时不做归属，或只归给 selector 与改名后的名字对得上的那个。
- **以前修过吗**: 没有。
- **修复时改判为疑似误报**: 写复现测试时，用 Xcode 27.2 的 `swiftc` 以 `-O` 与 `-Osize` 编译两个同体的改名 getter、两个空方法，四个 `To` thunk 各占一个地址，没有折叠（被合并的是两个 Swift getter 本体）。`To` thunk 的地址被 ObjC 方法表取用，编译器与链接器都不会把它和别的函数合并，所以 IMP 上出现两个 `To` 符号的前提在默认工具链下不成立；代码注释里「identical code folding 会把几个成员的 thunk 叠在一起」也找不到实测出处。没有修，测试也没留下；用户确认后登记为误报 A99。

### 6. thunk 分析没算 parameter pack 的长度字，泛型参数错位

- **位置**: `Sources/Analysis/SwiftThunkAnalysis/Resolution/MachOThunkEnvironment.swift:422`、`Sources/Analysis/SwiftThunkAnalysis/Resolution/AccessorThunkOwnerLayout.swift:69-77`
- **判定**: CONFIRMED（两处）
- **失败场景**: 泛型参数缓冲区开头是 `numShapeClasses` 个 pack 长度字。第一处按 `genericContext.typePacks.count` 计前缀，`typePacks` 数的是 pack 描述符（含 witness table pack），`<each T: P>` 就是 2 对 1，后面所有槽位错开一格，kind-9 thunk 调这种类型的 metadata accessor 时从错的寄存器取类型参数。第二处把缓冲区第 0 个字当第一个 key 参数、完全不跳长度字，owner 是 `<U, each T>` 时 `U` 被映射成 `each T`。两处都印出看起来真实的错误类型，不降级。同仓库 `RuntimeFieldLayoutBackend.swift:633` 用的是 `numShapeClasses`。
- **能复现吗**: 能，正常编译器产出（opaque 底层类型是带 pack 的泛型类型）；带 pack 的 opaque owner 比较少见。
- **新的还是旧的**: 旧的。`1b1b60aa`（2026-09-12，read a type-construction thunk by symbolic evaluation），`main` 与已发版本都有。
- **值不值得修**: 修，改动小：两处都改用 `typePackHeader.numShapeClasses`。
- **以前修过吗**: 没有；`RuntimeFieldLayoutBackend` 写对了，thunk 分析没跟上。

### 只在畸形二进制上触发的六条（7–12）

正常 Swift 6.x 编译器产出的二进制走不到；库被宿主在进程内调用，trap 就是宿主崩溃。上轮同类的五条已修，这六条是同一类问题在别处的实例。

#### 7. witness provider 对超大地址 trap（新）

- **位置**: `Sources/Output/SwiftDeclarationRendering/WitnessImplementations.swift:243`
- **失败场景**: `Int(address) - Int(machO.address(forOffset: 0))` 是会 trap 的转换；`__TEXT` vmaddr ≥ 2^63 时，async 或 coroutine 要求、`.unknown` 的 resilient 记录走到这里就停，后面的 `guard recordOffset >= 0` 来不及挡。
- **四问**: CONFIRMED；新的，`cb280dcb`（2026-12-04），`main` 上没有；修，改成 `Int(bitPattern:)` 或先比较再相减；`c360d3c3` 修了同函数里的负偏移，漏了这一处。

#### 8. `moduleName(of:)` 沿父链走没有上限

- **位置**: `Sources/Analysis/SwiftObjCInterop/SwiftDeclaredObjCProtocolIndex.swift:254-262`
- **失败场景**: 父链成环且环上没有 module 时死循环，宿主卡死。只在镜像没有 `__swift5_fieldmd`（关了反射元数据）时被调用。
- **四问**: CONFIRMED；旧的，`02b3d5f5`（2026-10-28），`main` 有；修，换成 `ContextDescriptorParentChain.maximumLength` 截断；上轮第 6 条给七处父链循环加了上限，这一处漏了（见「代码异味」第 2 条）。

#### 9. 认不得的 kind 让 ABI 层 trap

- **位置**: 强制解包 `Sources/ABI/MachOSwiftSection/Models/FieldDescriptor/FieldDescriptor.swift:20`、`Models/Generic/GenericPackShapeDescriptor.swift:16`、`Models/Generic/GenericValueDescriptor.swift:14`、`Models/Generic/GenericRequirementDescriptor.swift:36`；`preconditionFailure` `Models/ProtocolConformance/ProtocolConformanceDescriptor.swift:20`、`Models/Generic/GenericRequirementDescriptor.swift:41`
- **失败场景**: 二进制里一条 kind 超出已知范围的记录（`FieldDescriptorKind` 只有 0–7，conformance 的 type reference kind 只有 0–3），遍历 `__swift5_fieldmd`（`SwiftDeclaredObjCProtocolIndex.swift:224`）或任何读 `protocolConformances` 的路径（dump、interface、索引、witness provider）就停掉宿主。除了畸形二进制，将来的编译器新增 kind 也会触发。
- **四问**: CONFIRMED；旧的，`FieldDescriptor` 的强制解包早在 `a0fbd1ca`（2025-06-01），两处 `preconditionFailure` 是 `a5c0e297`（2026-11-05，提案 0085）把原来的强制解包换成带说明的停止，`main` 都有；建议修：违反 `AGENTS.md`「A kind that can grow with the compiler is optional, so an unknown value reads as `nil`」，前四处改成可选，后两处要给 `TypeReference`、`GenericRequirementContent` 加装未知 kind 的分支；提案 0085 的决策日志（第 91 行）写明「是另一次改动」，一直没做。

#### 10. ABI 层三处算术与下标 trap

- **位置**: `Sources/ABI/MachOSwiftSection/Models/AssociatedType/AssociatedTypeDescriptor.swift:16`（`numAssociatedTypes * associatedTypeRecordSize` 的 `UInt32` 乘法）、`Models/Mangling/MangledName.swift:152`（`reference + 1` 的 `Int32` 加法）、`Models/Type/Enum/MultiPayloadEnumDescriptor.swift:71/79`（`contents(in:)[1]` 不查长度）
- **失败场景**: 乘积超过 `UInt32.max`、symbolic reference 后的四字节是 `Int32.max`、置了 `usesPayloadSpareBits` 却只写了一个字，分别让读 `__swift5_assocty`、任何 mangled name、多 payload 枚举布局的路径 trap。
- **四问**: CONFIRMED；旧的，`e23367f1`（2025-05-26）、`0f64ae61`（2025-05-05）、`8d9ce79c`（2025-12-07），`main` 都有；修，改成回绕运算与长度检查；上轮第 7、8 条修过同类（`EnumFunctions` 回绕加法、`BasicLayout` 溢出检查），这三处没扫到。

#### 11. thunk 分析把不是值类型 metadata 的地址当 metadata 读，trap

- **位置**: `Sources/Analysis/SwiftThunkAnalysis/Resolution/ThunkTypeNodeBuilder.swift:272-273`
- **失败场景**: `MetadataKind(rawValue: numericCast(kind))` 把 `UInt64` 的首字转成 `UInt32`，超过 `UInt32.max` 就 trap；任何被 `adrp`/`add` 物化成地址再返回的值（class metadata、witness table、GOT 读出的外部地址）都会走到。正常编译器产出的 thunk 里，能静态寻址的只有首字很小的值类型 metadata。
- **四问**: CONFIRMED；旧的，`40a49e30`（2026-09-11），`main` 有；修，改成 `UInt32(exactly:)` 失败即 `.unknown`；没修过。

#### 12. thunk 符号执行没有总步数预算

- **位置**: `Sources/Analysis/SwiftThunkAnalysis/Analysis/ThunkTypeEvaluator.swift:144`、`:148`、`:505-528`
- **失败场景**: 1024 步的上限只管单次运行；每遇到一个未知调用就跟进，每层最多跑两遍、深度 3，只防直接递归。A→B→C 各带一个含调用的回边循环时，总步数约 1024×2048³，宿主近乎卡死。
- **四问**: CONFIRMED；旧的，`1b1b60aa`（2026-09-12），`main` 有；修，加一个跨跟进共享的总预算；没修过。

### 待确认（PLAUSIBLE，后果是崩溃或卡死）

#### 13. 进程内 ObjC 成员配对对负偏移 trap

- **位置**: `Sources/Analysis/SwiftThunkAnalysis/ObjCMembers/ObjCMethodThunkReferences.swift:64`；偏移在 `ObjCMembers.swift:106` 算出
- **判定**: PLAUSIBLE
- **失败场景**: 进程内路径上，宿主经 `ObjCClassHierarchyProviding` 交来的方法 IMP 在加载地址更低的另一个镜像里（例如主程序在 extension 里给 cache 框架中的 Swift 类加 `@objc` 方法，主程序加载在 cache 之下），`MachOImage.resolveOffset(at:)` 得到负数，`imageBase &+ UInt64(implementationOffset)` 的 `UInt64(_:)` trap，宿主崩溃。
- **能复现吗**: 机制成立。还缺的证据：RuntimeViewer 的 `ObjCClassHierarchyProviding` 交来的方法表是否取自运行时 `class_rw_t`（含别的镜像附加的 category 方法）。
- **新的还是旧的**: 旧的。`1794b5d3`（2026-09-20），`main` 与 0.20.0 起的版本都有。
- **值不值得修**: 建议修，改动小：负偏移直接判为「不在本镜像」。与 A50 同类，但 A50 不修的理由（根在 MachOKitExtensions）不适用：这一行在本仓库。
- **以前修过吗**: 没修过。

#### 14. 事件派发持着进程级锁调用宿主 handler

- **位置**: `Sources/Declaration/SwiftDeclaration/Events/SwiftIndexEvents.swift:119-131`
- **判定**: PLAUSIBLE
- **失败场景**: `deliveryLock` 是进程级的 `NSRecursiveLock`，每个事件都在锁内同步调用宿主 handler。宿主 handler 若同步等主线程，而主线程正在调同步打印入口并派发事件，两边互等；handler 一阻塞，所有并行索引都卡在这把锁上。库里还有调用方带着自己的锁派发（`SwiftDeclarationIndexer.swift:422` 的依赖闭包构建闭包、上轮第 14 条的 `ConformanceProvider`），叠加起来更容易互等。
- **能复现吗**: 机制成立。RuntimeViewer 现有唯一的 handler（`ProgressEventHandler`）只做计数与 `yield`，不阻塞；还缺的证据：一个会同步等主线程的 handler。
- **新的还是旧的**: 旧的。`94a3d1c1`（2026-09-04，有意把事件派发串行化），`main` 有。
- **值不值得修**: 建议不改派发机制：串行派发是有意的（保证 handler 看到的事件有序），在文档里写明 handler 不得阻塞、不得回调库即可；见「建议不修」，和上轮第 14 条一起决定。
- **以前修过吗**: 没有；上轮第 14 条是同一族问题，仍待确认。

## 规则

### 新增违规（上次体检以来）

没有。机械检查式在改动集新增行里只命中三处，都不是违规：`StrippedWitnessFixture.swift:72` 的 `print(` 在 fixture 源码字符串里；`StaticTypeLayoutResolver.swift:338` 与 `SwiftDeclarationPrinter+ObjCImplementation.swift:104` 的 `"Swift.Optional"` 是查找键比较，不写进输出。新开关 `--emit-witness-implementations` 的请求字段、flag、`makeRequest()`、两侧测试、skill（`SKILL.md:57/214/218`）、两份 `plugin.json` 的版本、模块文档与项目演进账本都已同步。

### 本轮新识别的存量违规（老代码，只计数）

| 规则 | 模块与位置 | 处数 | 引入 |
|------|-----------|------|------|
| `AGENTS.md`「A kind that can grow with the compiler is optional, so an unknown value reads as `nil`」 | MachOSwiftSection（即严重第 9 条） | 6 | 2025-06 起 |
| `AGENTS.md`「A flag word's accessors are `@BitField` declarations, never a hand-written mask and shift」 | MachOSwiftSection：`GenericParamDescriptor.swift:11/20`、`BuiltinTypeDescriptor.swift:18/22`、`EnumDescriptor.swift:32/42`、`MultiPayloadEnumDescriptor.swift:22`（提案 0085 覆盖的 17 个类型之外；位已核对 Swift 源码，都对） | 7 | 2025-05 到 2025-12 |
| `AGENTS.md`「Do NOT re-declare a property that only forwards to `layout`, nor one that only widens a field to `Int`」 | MachOSwiftSection：`EnumDescriptor.swift:26-28` `numberOfEmptyCases` | 1 | `bf88a291`（2025-12-12） |
| `AGENTS.md`「code that only runs while the model is built (`package` / `internal`) goes under `Indexing/`」 | SwiftDeclaration：`Model/ExportStatus.swift:103-350` 的 `resolve…` 只在建模型时调用 | 1 | `278d3878`（2026-09-10） |
| `AGENTS.md`「take it from `GenericParameterDepthLayout`, never from the parent chain」 | SwiftThunkAnalysis：`AccessorThunkOwnerLayout.swift:29-30` 分组失败时退回按父链计 depth（复核 PLAUSIBLE：父上下文绑到别的镜像、或 debug 构建找不到 `…Mn` 时会走到） | 1 | `1b1b60aa`（2026-09-12） |
| `AGENTS.md`「`Node` conforms to `Sequence` … On a member's tree it rarely is [the intent]」 | SwiftDeclaration：`Extensions/Node+TypeKind.swift:15-19` 整树搜 `.enum` / `.structure` / `.class`，`enum Namespace { struct X }` 的 X 读成 `.enum`（复核确认，但不改变 dump / interface 的文字，只影响宿主的分组与着色） | 1 | — |

### 存量计数

全仓（`Sources` 与 `Plugins`，不含生成文件）。

| 规则 | 模块分布（本轮） | 本轮 | 上轮 | 变化 |
|------|------|------|------|------|
| 不用 `print` 打日志 | SwiftInspection 12（`SpareBitAnalyzer.printAnalysis`，A96）、reader-benchmark 4（A85）、SwiftSectionFixtureSupport 4、SwiftDeclarationRendering 2（`Node.print(using:)`，误报）、SwiftSectionTestingSupport 1（新，fixture 源码字符串，误报） | 23 | 22 | +1（误报） |
| `"Swift.X"` 字面量（信号） | SwiftLayout 34、SwiftInterface 31、SwiftInspection 18、SwiftPrinting 1（新，查找键比较） | 84 | 83 | +1（不违规） |
| 其余 21 条检查式 | 与上轮逐条相同（`os_log`/`Logger(` 1、`FileHandle.standard*.write` 3、节点工厂 36、裸 `NodeReference(interning:` 7、单字母泛型 42、单字母局部变量 29、`_mangledTypeName` 1、`first(of: .privateDeclName)` 2、`NodeReference` 键 1、`Task {}` 1、手写锁 28、废弃转发 12、`hasPrefix("_Tt")` 7、裸 `SymbolIndexStore` 1、`DispatchQueue.global(` 1，其余为 0） | — | — | 0 |

机械扫描对轮转模块的两处信号判为不违规：`SwiftDeclarationIndexer.swift:1101` 的 `NodeReference` 作 `OrderedDictionary` 键，键与查询可能来自不同 store、同一约束被拆成几块，但随后 `unifyExtensionContainers` 按 `StructuralNodeReferenceKey` 合并回来，输出不受影响；`DependencyImageResolver.swift:43` 的 `NSLock` 守的是 `SharedCache` 条目内部按搜索路径的记忆表，不是手写的按镜像缓存。

## 代码异味与层次

### witness 站点的走法写了两份

- **位置**: `Sources/Output/SwiftDump/Dumper/ProtocolConformanceDumper.swift:83-141` 对照 `Sources/Output/SwiftDeclarationRendering/WitnessImplementations.swift:174-237`（`ConformanceWitnessSites`）；`Sources/Output/SwiftDump/Dumper/WitnessImplementationLines.swift:28-49` 对照 `Sources/Commands/SwiftSectionKit/Swift/CrossReferenceWitnessImplementations.swift:37-59`
- **问题与代价**: dumper 在同一个循环里先手算槽位偏移（`MemoryLayout<StoredPointer>.size * (requirementIndex + 1)`），隔十行再调 `ConformanceWitnessSites.slotAddress` 算一遍；「有没有 resilient witness」的分流也在 dumper 与 `sites(of:)` 里各写一份。provider 预计算时走一遍「解码槽位 → 逐个试入口候选」，打印时 `answer(for:)` 又走一遍。两边只靠 `sites(of:)` 注释里「the same split the dump prints」维持一致；一边改了，provider 预先算好的键与 dumper 查询的键对不上，每个 witness 都会印「the slot's content could not be decoded」，测试只覆盖现有形状。`ConformanceWitnessSites` 读的全是 ABI 事实（槽位布局、`ProtocolRequirementFlags`、函数指针记录），却放在渲染层。
- **更简单的形状**: dumper 按 `sites(of:)` 的结果逐条打印，槽地址只留一个出处；provider 协议只问一个问题 `answer(for: WitnessSite)`，预计算时按站点存好答案。槽位偏移与「被调方分配的 coroutine」判断可以下沉到 `MachOSwiftSection`。
- **四问**: 确认；新的，`cb280dcb` / `ca565955`（2026-12-04），`main` 上没有；功能刚落地、改动成本最低，建议趁现在合并；没处理过。

### 父链上限手抄在七处，第八处漏了

- **位置**: `ContextDescriptorProtocol.swift:38`、`GenericContext.swift:151`、`SwiftDeclarationIndexer.swift:554/668`、`ExportStatus.swift:249`、`GenericParameterDepthLayout.swift:156/268`；漏掉的是 `SwiftDeclaredObjCProtocolIndex.swift:254-262`（严重第 8 条）
- **问题与代价**: 上轮第 6 条修父链成环时，每处都手写一遍 `walkedParentCount += 1; guard … maximumLength`，没有统一的遍历入口；新写一个父链循环的人看不到这条约定，第 8 条就是这样漏的。`moduleName(of:)` 其实在重写 `ContextDescriptorProtocol` 已有的、带上限的 module 查找。
- **更简单的形状**: ABI 层提供一个带上限的父链序列（`parentChain(in:)`），所有遍历都走它。
- **四问**: 确认；`8f96d2d3`（2026-11-29），`main` 上没有；建议随第 8 条一起改；没处理过。

### 上轮的八条

`SwiftDeclarationPrinter` 三份成员排序、`SwiftDeclarationIndexer` 阶段函数过长（1,606 → 1,616 行，只多了两处父链上限）、`SwiftSymbolIndexStore` 一个文件管太多事、`SwiftDeclaredObjCProtocolIndex` 一半存一半现算、交叉引用的查询换算写在命令层、三份 `_TtP` 解码、进程内与离线嵌套特化各一份、`GenericSpecializer` 管五件事：都仍未处理。

## 重复代码

### `MachOFile` 与 `MachOImage` 的 Swift 节访问各写一份

- **位置**: `Sources/ABI/MachOSwiftSection/MachOFile+Swift.swift` 与 `Sources/ABI/MachOSwiftSection/MachOImage+Swift.swift`（各 176 行，只有 `:128-132` 的节偏移计算不同）；`Sources/ABI/MachOSwiftSection/Extensions/MachORepresentable+.swift:4-24` 与 `:26-46` 的 `section(for:)`（函数体相同）
- **重复了什么**: 每个 `__swift5_*` 节的访问器、描述符遍历都写两遍，加一个节要改两份。
- **该合并到哪里**: 一份 `MachOSwiftSectionRepresentableWithCache` 上的泛型实现，节偏移交给两种读取器各写一行；`section(for:)` 合成 `extension MachORepresentable` 一份（MachOKit 的 `loadCommands`、`sections` 与 MachOKitExtensions 的 `_section(for:in:)` 都是协议上的）。和 A94 不同：这里两份函数体相同，不受上游 API 所迫。
- **四问**: 确认；`cdda1f85`（2025-04-23），`main` 有；收益中等，改动面是 ABI 层的公开入口，建议排在下次动这两个文件时；没处理过。

### 读 `AsyncFunctionPointer` 指向的函数写了两份，守卫已分叉

- **位置**: `Sources/Output/SwiftDeclarationRendering/WitnessImplementations.swift:242-256` 与 `Sources/Declaration/SwiftDeclaration/Indexing/TypeDefinition/TypeDefinition+ClassDispatch.swift:160-169`
- **重复了什么**: 都是带标注地 resolve `AsyncFunctionPointer` 再取 `resolvedDirectOffset(from: \.function)`；新的一份拒绝负偏移，旧的不拒。`AsyncFunctionPointer.swift` 的文档说「`functionOffset` is that last hop」，这个属性并不存在，只有返回读取上下文地址的 `functionAddress(in:)`。
- **该合并到哪里**: 在 `AsyncFunctionPointer` 上补上文档说的 `functionOffset`（带负偏移检查），两处改调它。
- **四问**: 确认；`cb280dcb`（2026-12-04）与 `TypeDefinition+ClassDispatch` 的旧实现，后者 `main` 有；代码量小，但文档与代码不符，建议顺手合并；没处理过。

### 上轮的七条

enum tag 数公式三份（本轮复核确认另两份是 64 位 `Int` 运算，不会溢出，只有 `UInt32` 那份需要回绕，已修）、测试支持转发读取器抄 MachOKitExtensions、ivar 关键字选择两份、`GenericContext+Dump` 两函数、ObjC getter / setter selector 推导两份、ObjC 协议要求打印两份、`class_rw_t` → `class_ro_t` 三份：都仍未处理。

冗余 finder 另报的三条判为不报：`witnessImplementationAnalyzer(for:)` 与 `CrossReferenceInput.makeAnalyzer()` 的三分支（约 15 行，且错误处理有意不同：dump 降级为警告，`refs` 报错；「漏了 `unsupportedArchitecture` 翻译」不成立，`DumpRequest.swift:230` 自己处理了）；witness 行与 `refs` 各自的 `hexadecimal` / `quoted`（每份不到 20 行，各命令内部大小写一致）；`SwiftIndexEventsHandlers.swift` 两份与 `SwiftIndexEventReporter` 一份的 `phaseName` / `sectionName`（删掉下面的死代码后只剩两份）。

## 死代码

| 位置 | 判定依据 | 引入 | 建议 |
|------|---------|------|------|
| `Sources/Declaration/SwiftIndexing/SwiftIndexEventReporter.swift` 整个文件：`public final class SwiftIndexEventReporter`（266 行） | 本仓库与下游零引用；它还养着第三份 `phaseName` / `sectionName` | `44040080`（2026-02-16） | 删；它是给宿主的事件流，若要留给宿主，至少要有一个使用方或测试 |
| `Sources/ABI/MachOSwiftSection/Models/Type/Class/Method/MethodImplementationPointer.swift`：`public enum MethodImplementationPointer` | 零引用；在 `Models/` 下但没有方法，不受覆盖率不变量约束 | `fa7d3136`（2025-05-18） | 删 |
| `Sources/Declaration/SwiftDeclaration/Model/SwiftAttribute.swift:35` `annotationString`（public）、`Sources/Declaration/SwiftDeclaration/Events/SwiftIndexEvents.swift:105` `removeAllHandlers()`（public）、`Sources/Declaration/SwiftDeclaration/Extensions/Sequence+NonNil.swift:2/12` `filterNonNil`、`firstNonNil`（package） | 零引用（同文件 `asyncFirstNonNil` 有人用） | `88d7ad46`（2026-04-03）、`bd0f28e2`（2025-09-15） | 删；两个 public 的放到下个 minor 版 |
| `Sources/ABI/MachOSwiftSection/Models/Metadata/MetadataKind.swift:62` `isHeap`、`:82` `isAnyClass`（internal） | 零引用 | `5949f4b1`（2025-05-17） | 删 |
| `Sources/Output/SwiftDump/Protocols/TypedDumper.swift:118` `typeLayout`（package） | 零引用（其余命中都是另一个 `typeLayout(in:)`）；它还不查 `isGeneric`，对泛型类型会用零个参数调 accessor | `23669b4c`（2025-12-22） | 删 |

排除动态引用时搜了本仓库 `Sources`、`Tests`、`Plugins`、`Package.swift`、`Tuist/`，以及 `/Volumes/Repositories/Private/Org/MxIris-Reverse-Engineering/` 下的 RuntimeViewer、MachOKitUI、swift-decompiler、REAgent、MachOViewer、HopperDecompiler（排除 `.build`、`checkouts`、`DerivedData`、`SourcePackages`）。两个改名过渡用的废弃 typealias（`ResolvedAssociatedTypeWitness.swift:54/57`）也零引用，按上轮「2026-09 到 11 月刚加的改名转发暂不删」的约定不列。

上轮的十二条仍都在（`ImageReference.swift:200` 那条的 `protocolClassConstraint(forQualifiedTypeName:)` 移到了 `:235`，仍零调用方）。

## 复核为 PLAUSIBLE、未达门槛的线索

后果不是崩溃、丢数据或安全问题，按门槛不列为发现；记在这里，供以后有证据时重新判断。

| 位置 | 机制 | 什么能证实它 |
|------|------|-------------|
| `Sources/Analysis/SwiftLayout/ImageReference.swift:186` | 关联类型 witness 索引后写覆盖、不记歧义，查询端 `DependentMemberTypeBridge.swift:48` 也不看 `ambiguousQualifiedTypeNames`（上轮第 1 条修复的另一半） | 剥过符号的 fixture：两个文件里同名 private 类型遵循同一协议、witness 不同，再用一个以它们实例化、字段是 `T.Element` 的泛型类型看字段偏移 |
| `Sources/Output/SwiftDump/Dumper/ProtocolConformanceDumper.swift:83-84` | 装了 witness provider 就无条件 `try Protocol(descriptor:)`，协议读失败时整条 conformance 从 dump 消失（provider 一侧用 `try?`） | 一个要求签名不可读的协议描述符 |
| `Sources/ABI/MachOSwiftSection/Models/ContextDescriptor/ContextDescriptorWrapper.swift:226`（同形 `TypeContextDescriptorWrapper.swift:98/183`） | 返回 `Self?` 的 `resolve` 吞错、只记日志，父链断开后嵌套类型被当成顶层印出，不发事件 | 一个父指针指向不可读地址或未知 kind 的真实样本 |
| `Sources/Declaration/SwiftIndexing/SwiftDeclarationIndexer.swift:547/576/592/600/612` | `indexTypes` 里不带 catch 的 `try`，一个类型出错就让 `prepare()` 整体失败、整个镜像什么也印不出（别处按定义降级） | 用新编译器的产物喂旧 demangler |
| `SwiftDeclarationIndexer.swift:275` | `prepare()` 先查 `isPrepared` 再长时间运行，并发调用会各跑一遍，extension 与成员加倍 | 聚合 indexer 的 `prepareIndexes()` 与某个子 indexer 自己的 `prepare()` 同时进行 |
| `SwiftDeclarationIndexer.swift:1453` 附近 | `all*` 聚合缓存「查、算、写回」三段各自加锁，`addSubIndexer` 的清空夹在中间时，新加的子镜像被旧结果覆盖到下一次失效 | RuntimeViewer 加载镜像时调 `addSubIndexer`（`RuntimeSwiftInterfaceIndexer.swift:282`）的同时查询聚合 |
| `SwiftDeclarationIndexer.swift:395-430` | 每次 `index()` 都往进程级的 catalog / resolver 仓库按镜像覆盖注册，同一镜像上两个配置不同的 indexer 会改用对方的搜索路径 | 一个在同一文件上并存两个 `dependencySearchPaths` 不同的 indexer 的宿主 |
| `Sources/Analysis/SwiftThunkAnalysis/Analysis/AccessorThunkAnalyzer.swift:74-99`、`:212-221` | 版本检查要求四条 `mov` 紧挨着调用且按 w0–w3 顺序；LLVM 重排时找不到检查，静默把条件为假那次的结果当作无条件结果，两次结果不同也不报 | 在真实 SwiftUI 的 thunk 上统计 `noRecognizedShape` 与两次结果不一致的个数 |
| `AccessorThunkAnalyzer.swift:139-146` | 只看 `csel` / `cbz` 的种类，不核对比较的是 x0 与 0；`cmp w0, #1` 配 `csel eq` 会两臂对调 | IRGen 实际生成 `icmp ne 0`，正常产物几乎走不到；需要一个手工或畸形样本 |
| 公开 API、仓库与下游都没有使用方：`Runtime/RuntimeFunctions.swift:124`（`UInt` 减法下溢）、`Models/Metadata/MetadataAccessorFunction.swift:46`（`compactMap` 丢掉 nil 让后面的 witness table 前移）、`Pointer/RelativeProtocolDescriptorPointer.swift:34`（不分直接与间接一律按间接解引用） | 机制读码成立，没有可达路径 | 出现第一个使用方时 |

被复核驳回的三条：enum tag 数公式「会溢出」（另两份是 64 位 `Int`）、`MetadataProtocol.swift:91` 对 artificial subclass 强制解包（三个调用点都拿不到这种类）、`OverrideSymbolMatcher.swift:26` 的 `Node.create` 钉进进程级缓存（有子节点的 `Node.create` 不进 `NodeCache`，后续 interning 按镜像回收）。

## 建议不修（用户确认后登记进已裁决清单）

用户已确认，两条依次登记为 [ReviewAdjudications](../../ReviewAdjudications.md) 的 A97、A98。

| 发现 | 理由 | 重新判断的条件 |
|------|------|---------------|
| 第 14 条：事件派发持进程级锁同步调用 handler | 串行派发是 `94a3d1c1` 有意的设计（handler 看到的事件有序），现有宿主的 handler 都不阻塞；与上轮第 14 条一起，在文档写明「handler 不得阻塞、不得回调库」比改派发机制划算 | 出现会同步等待的宿主 handler，或某个宿主报告卡死 |
| `Node+TypeKind.swift:15-19` 整树搜 kind | 复核确认 kind 会算错，但 `TypeName` / `ExtensionName` 的相等性不含 kind，dump 与 interface 的文字不变，只影响宿主的分组与着色；`ABIDiffer` 两边算法一致，不产生假差异 | 有消费者开始按这个 kind 做判断，或宿主报告分组错误 |

## 修复（2026-12-04 同日）

体检报告写完后，用户批准修第 1–13 条，第 14 条与 `Node+TypeKind` 登记为不修（A97、A98）。分支 `fix/codebase-audit-2026-12-04`。每条都先写测试，在只加了测试的 `next` 上跑红（第 7–13 条与第 9、10 条的各处是子进程里的 SIGTRAP；第 8 条卡死，由子进程里的看门狗以退出码 124 结束；第 12 条由计数上限以退出码 3 结束；其余是断言失败），修复后转绿。

- **第 1 条**：`CrossReferenceAnalyzer` 新增 package 级的 `location(ofAddress:readInImageAt:)`，把在某个镜像里读到的地址换成分析器地址、再找它真正所在的镜像；witness provider 改用它。测试 `WitnessImplementationRequestTests.aSlotLeadingIntoAnotherCacheImageIsReadInThatImage`（本机 cache 的 SwiftData，27 个槽位指向 libswiftCore 的 `swift_deletedMethodError`）。
- **第 2 条**：新增 `SwiftClassInstanceStartIndex`：每个类按带判别符的名字登记一次，再按不带判别符的名字登记一次、只在没有别的类同名时作答；解析器按 `LayoutTypeNaming` 的名字查，描述符那侧的名字在类型索引里已判歧义时不查。测试 `SameNamedPrivateTypeLayoutTests.eachSameNamedPrivateClassStartsItsFieldsAtItsOwnInstanceStart`。`LayoutTypeNaming` 的注释与 `Modules/SwiftLayout.md` 里「`instanceStart` 表照旧不带判别符」的说法一并改掉。
- **第 3 条**：只认 `Swift.` 模块的协议；`==` 要两个参数都是声明它的类型（逐层比较声明、不看泛型实参，`Outer<A>.Inner` 也认得），`hash(into:)` / `encode(to:)` / `init(from:)` / `_rawHashValue(seed:)` 要唯一的参数是 `Swift.Hasher` / `Encoder` / `Decoder` / `Int`。测试 `MemberIdentityRecoveryTests.aHandWrittenOverloadOfASynthesizedMemberStaysInTheBody`；第一版只比结构、认不出泛型外层里的嵌套 `CodingKeys`，被 `SymbolTestsCoreInterfaceSnapshotTests` 抓到，已改。
- **第 4 条**：变量按「名字 + private 判别符」分组（`MemberDefinitionBuilder.VariableIdentity`）。测试 `MemberIdentityRecoveryTests.sameNamedPrivateGlobalsOfTwoFilesStayTwoVariables`。
- **第 5 条**：没修，改判为疑似误报（见第 5 条末尾），用户确认后登记为误报 A99。
- **第 6 条**：accessor 的参数前缀按 `numShapeClasses` 计；`AccessorThunkOwnerLayout` 新增 `packShapeClassCount`，查询先跳过 pack 长度字。测试 `ParameterPackThunkLayoutTests`（两条）。为测试把 `MachOThunkEnvironment.accessorArgumentSlots` 从 `private` 放到 `internal`。
- **第 7 条**：先比较再相减，`Int(exactly:)` 转换。测试 `ConformanceWitnessSitesTests.aRecordAddressPastTheSignedRangeLeadsToNoFunction`。
- **第 8 条**：`moduleName(of:)` 改用 ABI 层带上限的 `moduleContextDescriptor(in:)`。测试 `ObjCProtocolModuleNameCycleTests`。
- **第 9 条**：`FieldDescriptor.kind`、`GenericPackShapeDescriptor.kind`、`GenericValueDescriptor.type`、`GenericRequirementDescriptor.content`、`ProtocolConformanceDescriptor.typeReference` 改为可选，认不得时读出 `nil`；`resolvedTypeReference(in:)` 与 `resolvedContent(in:)` 抛新的 `MachOSwiftSectionError.unknownTypeReferenceKind` / `.unknownGenericRequirement`；`SymbolicDemangler.buildGenericSignature` 遇到未知要求放弃整个签名，dump 对未知的值参数类型印 `_`。这是公开属性的类型变化：本仓库的调用处与三个基线生成器、三个夹具测试跟着改，基线文件不变；下游 MachOKitUI、REAgent 用的是已解析的 `ProtocolConformance.typeReference`，不受影响。测试在 `MalformedDescriptorTests`（六条）。
- **第 10 条**：`AssociatedTypeDescriptor.actualSize` 按 `Int` 相乘；mangled name 的相对偏移加一溢出时抛 `.symbolicReferenceOutOfRange`；多 payload 枚举的内容不够两个字时抛 `.multiPayloadEnumContentsTooShort`。测试在 `MalformedDescriptorTests`（三条）。
- **第 11 条**：`UInt32(exactly:)` 读 kind，超宽的字不当 metadata。测试 `MalformedThunkInputTests.aWordWiderThanAKindNamesNoType`。
- **第 12 条**：`ThunkTypeEvaluator` 新增跨跟进共享的总步数预算（`maximumTotalStepCount`，16 × 1024），跟进时交给被调方、再收回剩余。测试 `MalformedThunkInputTests.followedLoopsShareOneStepBudget`。
- **第 13 条**：进程内负偏移直接判为不在本镜像。测试 `MalformedThunkInputTests.anImplementationBelowTheImageReferencesNothing`。
- **第 14 条**：按 A97 只写明约束：`SwiftIndexEvents.Handler` 的文档注释与 `EventBasedDegradationReporting.md` 新增「handler 不得阻塞、不得回调库」一节。
- **横向排查**：ABI 层其余 `rawValue:)!` 只剩 `MetadataResponse.state`（读运行时返回值，不是二进制输入）；`typePacks.count` 只剩基线生成器里如实计 pack 数的一处；其余父链循环都已有上限或只在测试支持里；没有别的 `UInt64(…Offset)` 把可能为负的偏移转成无符号数。第 2 条同根的其他 `nominalQualifiedName` 键（上轮报告第 1 条列的 `ObjCProtocolAdoptionIndex`、`ObjCProtocolWitnesses`、`ClassDumper` 等）这轮没有逐处复核。
- **验证**：JHs-Mac-Studio-Ultra（macOS 27.2，Xcode 27.2，按远端版本解析依赖：MachOKitExtensions 3.4.0、MachOObjCSection 0.10.102、MachOKit 0.55.102）。fixture 用 Xcode 27.2 编。全量 `swift test --skip IntegrationTests`：修复前的 `next`（`4fe7a596`）与修复分支用同一份 fixture、同一份 `Package.resolved` 各跑一遍，两边都只有 `MachOSwiftSectionTests` 的 195 处偏移不符（同样的 161 个位置），修复分支没有独有的失败。CI 的 Xcode 26.6 结果要等推送后看。

## 下一轮

- **轮转候选**（从未整模块深审，按行数与近期改动排）：`SwiftPrinting`（8,743，近两月 70 个提交）、`SwiftDeclarationRendering`（7,637）、`SwiftDump`（3,555），合计约 2 万行；之后是 `SwiftInterface`（4,069）、`SwiftSectionKit`（4,539）、`SwiftDiffing`（3,701）、`swift-section`（2,555）、`SwiftSymbols`（2,519）。
- **本轮没覆盖到的**: `SwiftDeclarationRendering`、`SwiftDump`、`SwiftSectionKit` 只审了改动集里的 witness 功能；测试支持（`Sources/TestSupport/*`）只看了改动集里的 `CompiledFixtureCopies` 与 witness fixture 的结构。
- **A50 的新调用点**: witness provider 在打印之前就对每个 conformance 调 `ConformanceWitnessSites.sites(of:)`，resilient 记录的负偏移经 `machO.address(forOffset:)` trap 时，整个 dump 在开头停下，而不只是丢一条 conformance。A50「随 MachOKitExtensions 下一个版本修」的理由仍成立，复审时一并验证这条路径。
- **补漏**（主线程）重看了 witness 功能的请求接法与默认值（`emitsWitnessImplementations` 默认 false，provider 只在开关打开时建）、注释文字的生成、引用整理与 `swift_deletedMethodError` 的识别，没有清单外的新发现；横向排查补了第 2、6、9、10 条的同类位置。
