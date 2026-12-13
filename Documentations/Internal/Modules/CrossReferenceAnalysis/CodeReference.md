# `CodeReference`

> 类型参考文档（type reference），属于 [CrossReferenceAnalysis 模块](../CrossReferenceAnalysis.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/CrossReferenceAnalysis/Models/CodeReference.swift`、`Models/CodeReferenceTable.swift`；Swift 层 `Sources/Analysis/SwiftCodeReferences/` 的 `SwiftCodeReferenceRecognizer.swift`、`SwiftTypeIndex.swift`、`SwiftRuntimeHelperNames.swift`、`SwiftTypeName.swift`；扫描本身在 MachOKitExtensions 的 `MachOCodeReferences`（`ReferenceScanner`、`RegisterFile`、`CallTargetResolver`）与 MachOObjCSection 的 `ObjCCodeReferences`（`ObjCCodeReferenceRecognizer`）。

## 它是什么

`CodeReference` 是扫描的产物：一条指令引用了什么。它带所在函数的起点（`function`）、指令的未滑动地址（`instructionAddress`）、种类（`kind`）、目标（`target`）、路线（`route`），以及是不是运行时辅助调用（`isRuntimeHelperCall`）。三层各自认一部分，门面的 `ReferenceCollector` 把三层记下的东西统一造成它，并按查询的键过滤。

本文讲每种引用**是什么、扫描怎么认出它**。扫描的大部分代码在下两层，这里讲的是三层合起来对外的契约；各层自己的边界与测试见 MachOKitExtensions 的 [MachOCodeReferences.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/MachOCodeReferences.md) 与 MachOObjCSection 的 [ObjCCodeReferences.md](https://github.com/MxIris-Reverse-Engineering/MachOObjCSection/blob/next/Documentations/Internal/ObjCCodeReferences.md)。

## 种类、目标与路线

`kind`（`CodeReferenceKind`，核心层定义）三种：`call`、`tailCall`（跳出函数、不再返回）、`reference`（取了地址但不跳转：类对象、元数据、访问器、槽、字符串……）。调用类型的元数据访问器或按 mangled 名字实例化，除了这次调用还另报一条 `reference`。

`target`（`CodeReferenceTarget`）与它在 `CodeReferenceTable` 里的键（`tableKey`）：

| 目标 | 表的键 | 说明 |
|---|---|---|
| `.function(CodeLocation)` | `.function` | 同镜像、别的镜像，或桩、GOT 槽、stub island 通向的函数 |
| `.importedSymbol(name:)` | `.importedSymbol` | 分析器没覆盖的镜像的符号，按引用方导入它的名字 |
| `.messageSend(selector:receiver:)` | `.selector` | selector 已知的发送；`receiver` 是 `ReceiverClassHint`（`methodReceiver`、`classLiteral(名字)`、`unknown`） |
| `.superMessageSend(selector:className:)` | `.selector` | 经 `objc_msgSendSuper2` 的发送与查找起点的类 |
| `.selector(String)` | `.selector` | 载入了却没用来发送的 selector |
| `.objectiveCClass(name:location:)` | `.objectiveCClass`（按类名） | 类引用，另带类对象的位置 |
| `.swiftType(descriptor:)` | `.swiftTypeDescriptor` | 按描述符位置的 Swift 类型 |
| `.swiftTypeName(SwiftTypeName)` | 无 | mangled 名字或没有描述符的访问器符号，扫描不解开 |
| `.objectiveCInstanceVariable(className:name:)` | `.instanceVariable` | ivar 偏移变量的载入 |
| `.cString(String)`、`.constantString(String)` | 同名的键 | 取了地址的字符串字面量 |
| `.indirect(IndirectCallEvidence)` | 无 | 经寄存器的调用与跳转 |
| `.unrecognized(address:)` | 无 | 不在任何镜像与已知跳板里，或 `__text` 里被解成分支的数据 |

**路线**（`CodeReferenceRoute`，核心层定义，提案 [0097-offline-cross-references-and-symbolication](../../../Evolutions/0097-offline-cross-references-and-symbolication.md) 第 5 步）说明这条引用是怎么到达目标的，不说明目标是什么：`direct`（`bl` / `b` 直达）、`imageStub`（本镜像的 `__stubs`、`__auth_stubs`、`__objc_stubs`）、`stubIsland`（cache 镜像之间的 [stub island](../../../Glossary.md)，可多跳）、`cacheSharedStub`（macOS / iOS 27 整个 cache 共用的 selector 桩与 GOT 桩）、`pointerSlot`（经指针槽载入：GOT、ObjC 引用节、ivar 偏移变量）、`addressMaterialization`（`adrp; add` 或 `adr` 算地址）、`literalLoad`（字面量 `ldr`）、`indirect`（经寄存器的调用与跳转，认证与否看证据）。调用的路线由核心层的 `CallTargetResolver` 给出，经多跳时取第一种跳板；会话认领的目标按地址落在哪定（本镜像代码直达、本镜像其他节经本镜像桩、镜像之外经 cache 共用桩）。常驻索引把路线存在每条记录 `flags` 的第 5–7 位。

## 引用种类

0097 第 5 步加了三种目标、对导入符号的数据引用，以及路线；提案 [0113-cross-reference-recall-gaps](../../../Evolutions/0113-cross-reference-recall-gaps.md) 又补了 selector 引用与取函数地址。

- **ivar**：代码经 `adrp; ldrsw`（或 ld64 改写出的字面量 `ldrsw`、Swift 的 64 位 `ldr`）读 `__objc_ivar` 里的偏移变量；ObjC 会话把这个节作为「观察的槽」，核心在 32 位与 64 位载入时都问它。名字先取 `_OBJC_IVAR_$_<类>.<变量>` 符号，没有符号再从类的 ivar 列表反查（列表项的第一个字段指向偏移变量，第二个是名字），在 ObjC 层的附件 `ObjCInstanceVariableNames` 里，第一次碰到时读。父类是 `NSObject` 的类，clang 直接用常量偏移，不经偏移变量；Swift 类经 ObjC ivar 列表登记的偏移变量是 `__data` 里的 Swift 字段偏移全局量，不在 `__objc_ivar`，眼下不收。
- **字符串**：`.cString`（`adrp; add` 或 `adr` 落进 C 字符串节——`__cstring`、`__objc_methname`、`__oslogstring` 等 `S_CSTRING_LITERALS` 节）与 `.constantString`（落进 `__cfstring`，按 `{ isa, flags, characters, length }` 读，`flags & 0x10` 是 UTF-16）。核心层认，默认不记：文件模式的分析器用 `recordingStringReferences: true` 打开（读 `recordsStringReferences`），查询里含 `.cString` / `.constantString` 键时那次扫描也会找；进程内的 `init?()` 没有这个参数。减法算出的地址从不当作字符串：Swift 的大字符串字面量是 `adrp; add; sub #0x20`，`add` 已经指到字符串起点，`sub` 之后的地址会落进前一个字符串中间。
- **对导入符号的数据引用**：从引用槽（GOT 等）读到一个 bind，而它绑到的符号不在分析器覆盖的镜像里——只给一个 app 时读 `_OBJC_CLASS_$_CALayer`、ivar、全局量都是这样——记成 `.importedSymbol(name:)`、`kind == .reference`。进程内槽里都是地址，不会出现。查一个类的全部引用时，调用方还要查 `_OBJC_CLASS_$_<类>` 这个导入名。
- **selector 引用**：`.selector`、`kind == .reference`——从 `__objc_selrefs` 载入、却没有用来发送的 selector：`respondsToSelector:` 与 `performSelector:` 的参数、返回的 selector、控件的 action。ObjC 会话把载入先记为待定，经典发送与 `super` 发送用 `x1` 里的它发送时消掉，离开函数时把剩下的记下。归在与发送相同的 `.selector` 键下，`--selector` 和 RuntimeViewer 的 selector 查询都取得到（RuntimeViewer 暂不显示）。收集器把它按指令地址插回所在函数的引用之间，被调仍按指令顺序。dyld cache 的构建器把 selref 载入改写成取 selector 字符串的地址，所以只在独立文件里有；符号化把 selref 槽说成 `.selector`，不再说成一次发送。
- **取函数地址**：`adrp; add` 或 `adr` 算出本镜像某个函数的起点，记一条 `kind == .reference`、路线 `addressMaterialization`、目标 `.function(location)` 的引用，归 `.function` 键：`--function` 与调用层级因此列出建栈上 block、把回调交给 `dispatch_async_f`、返回闭包的函数。只在查询含函数键或建整表时找（`ReferenceCollector.findsFunctionAddressReferences`）。指向函数的数据（方法表的 IMP、vtable）仍不算。

## 两种桩布局

macOS 27 / iOS 27 起的那种见术语表 [cache-shared stub（全缓存共用桩）](../../../Glossary.md#cache-shared-stub全缓存共用桩)。

| 缓存 | ObjC 消息 | 跨库调用 |
|---|---|---|
| macOS 15 至 26、iOS 26 及更早的真机，以及 Simulator | 镜像自己的 `__objc_stubs`（经 MachOKit `objcStubs(in:)` 读 selector 引用） | 镜像自己的 `__stubs` / `__auth_stubs`（MachOKit `stubs(in:)` 给出槽位；它读不出的 ld64 改写形态由 `ARM64Trampoline` 补读，见下文「链接器改写过的代码」） |
| macOS 27、iOS 27 真机 | 镜像里的段大小为 0；`bl` 落到全缓存共用的 selector 桩：`adrp x1; add x1; b <objc_msgSend 副本>`，`x1` 就是 selector 字符串 | 全缓存共用的 GOT 桩：`adrp x17; add x17; ldr x16, [x17]; braa x16, x17` |

同一个 selector 在不同子缓存里各有一份共用桩（macOS 27.2：被调用的 155 万个桩只对应 104 万个字符串），所以 selector 以字符串为键，不以桩地址为键。GOT 槽在进程内已经绑定，读出指针、去掉指针认证位就是目标；读之前先确认槽位落在缓存的映射里。

**去掉哪些位按平台定。** 从进程内存读出的指针（GOT 槽、selector 引用、类列表与 `isa`、Swift 类元数据 +0x40 与值类型元数据 +8 的描述符）一律经读取层的 `slotContent(at:)` / `pointer(at:)`，进程内用 `InProcessContext.addressMask`，即 MachOKitExtensions 按镜像平台给的 `vmaddrMask`。Mac 的用户地址是 47 位，iPhone 等真机是 36 位，arm64e 的签名从地址宽度之上开始，iPhone 上从第 39 位开始。0.24.0 在六处写死了 Mac 的 47 位掩码，在 iOS、tvOS、watchOS、visionOS 真机上会把签名的第 39–46 位留在地址里，带签名的槽位全都跟不过去（[第二轮审查](../../../../Roadmaps/2026-10-27-cross-reference-analysis-second-review-findings.md) N1）；`AddressMaskScanTests` 扫遍库的源码，不许再出现这种常量。

**第三种形态：直接 `bl` / `b` 到 `objc_msgSend`。** 缓存构建器把读 selector 引用的 `adrp` / `ldr` 改写成了 `adrp` / `add` 出字符串本身的地址，指令里只剩字符串地址。macOS 27.2 的 `-[NSObject debugDescription]` 就是 `adrp x8; add x1, x8, #…; b _objc_msgSend`（`objc_msgSend` 在 `/usr/lib/objc/libobjcMsgSend.dylib` 里）。所以传统发送的 selector 两处都要认：`x1` 从本镜像的 `__objc_selrefs` 读来，或 `x1` 是 `adrp` / `add` 算出的地址；后者要确认它落在映射里、到结尾为止是不含空格的可打印字符（最长 1,024 字节），不满足就不当作发送。第一批漏了后一种，这些发送全被当成对 `objc_msgSend` 的普通调用；RuntimeViewer 第 3 步查 `-[NSObject description]` 的调用者时发现。

## libobjc 的发送入口

提案 [0076-objc-runtime-send-entry-points](../../../Evolutions/0076-objc-runtime-send-entry-points.md)。clang 把一部分发送编成对 libobjc 专用入口的调用：`[[Foo alloc] init]` 是 `objc_alloc_init(Foo)`，`[Foo alloc]`、`[Foo allocWithZone:nil]`、`[Foo new]` 是 `objc_alloc`、`objc_allocWithZone`、`objc_opt_new`，`[x self]`、`[x class]` 是 `objc_opt_self`、`objc_opt_class`，`[x isKindOfClass:c]`、`[x respondsToSelector:s]` 是 `objc_opt_isKindOfClass`、`objc_opt_respondsToSelector`。这样的发送不经 `objc_msgSend`，镜像里也可能没有这个 selector 的引用。macOS 26.6 的 AppKit 里 `objc_alloc_init` 有 2,488 处，按 selector 发送的 `init` 只有 720 处；`objc_opt_isKindOfClass` 3,369 处、`objc_opt_respondsToSelector` 2,977 处、`objc_opt_new` 590 处，对应的 selector 一次直接发送都没有。0.24.0 只认 `objc_msgSend`，这些都记成对 libobjc 函数的普通调用，查 `init` 的调用者漏掉约 78%，查另外几个一处都查不到（[第二轮审查](../../../../Roadmaps/2026-10-27-cross-reference-analysis-second-review-findings.md)第 2 条）。

现在每处这样的调用记成它代表的发送（ObjC 层的 `MessageSendEntryPoints`）：

- 入口按 libobjc 里的位置认，经桩、GOT 或共用桩到达都算；桩跟不过去、只剩导入名时按名字认。
- 接收者按 `x0` 判断，与 `objc_msgSend` 相同。`objc_alloc_init` 在同一条指令上记 `alloc` 与 `init` 两条发送，`init` 发给 `alloc` 返回的实例，接收者记 `.unknown`。
- 这些调用不再同时记成对 C 函数的调用：按函数查 `_objc_alloc_init` 的调用者没有结果，按 selector 查才对，与 `objc_msgSend` 的处理一致。
- `objc_opt_self` 调用之后 `x0` 照旧保留；`objc_opt_class` 只在 `x0` 是类对象时照旧保留（见下文「类引用」的类字面量接收者）。
- `objc_retain`、`objc_release`、`objc_autorelease` 不算：ARC 插入的调用与源码里的 `[x retain]` 编出来是同一个调用，分不开，仍是运行时辅助调用。
- selector 预筛（`imageIndices(referencingSelector:among:)`）对这几个 selector 另外留下导入或定义对应入口的镜像：只经 `objc_alloc_init` 发送 `init` 的镜像，`__objc_selrefs` 里根本没有 `init`。

## 链接器改写过的代码

ld64——Xcode 14 及更早的链接器，以及 Xcode 15、16 加 `-ld_classic` 时用的那个——排好地址之后，会按编译器留下的 linker optimization hint 改写指令：槽位在一兆字节以内的 `adrp` / `ldr` 改成 `nop` / `ldr xN, <槽>`，地址在一兆字节以内的 `adrp` / `add` 改成 `adr xN, <地址>` / `nop`，懒绑定的桩改成 `nop` / `ldr x16, <槽>` / `br x16`。Xcode 26 的链接器不做这种改写，Xcode 27 不再带 `ld-classic`，Apple 自己的二进制里也没有；用旧工具链链接的第三方 App 里却常见。抽查的 12 个第三方 App 里有 2 个，其中 Asset Catalog Viewer（macOS 12 SDK）有 357 处 selector 引用和 71 处类引用以字面量 `ldr` 载入，212 个桩全是改写过的形态。这一组修复出自 [第二轮审查](../../../../Roadmaps/2026-10-27-cross-reference-analysis-second-review-findings.md)。

扫描把这些形态读成改写之前的样子：

- 字面量 `ldr` 是从已知槽位载入（`RegisterFile.load(into:fromSlotAt:)`），载入的偏移记成槽位在页内的偏移，与改写前那对指令记下的相同。之后按槽位认 selector、类引用与 `__objc_superrefs`，与 `adrp` / `ldr` 一样。
- `adr` 与 `adrp` / `add` 一样：算出的地址是类对象、元数据或元数据访问器时，报一处引用。`ARM64InstructionWord.addressMaterialization` 的 `isPageAddress` 区分两者，只给出页地址的 `adrp` 不报。
- 改写过的桩，MachOKit（0.54.101）的 `stubs(in:)` 读不出槽位，给的是 `.unknown`；`ImageFunctionTable` 这时改用 `ARM64Trampoline` 读桩自己的字节，`ARM64Trampoline` 认字面量 `ldr`。SwiftThunkAnalysis 也经 `ARM64Trampoline` 认桩，同样受益。0.24.0 时这些桩只剩导入名，经它们调用 `objc_msgSend` 的发送一处也认不出来。

SwiftThunkAnalysis 自己的 Capstone 解码器原先也把字面量 `ldr` 当成不建模的指令，同一轮补上了 `ThunkOperation.loadFromSlot`，求值时按槽位读，与 `adrp` / `ldr` 相同（[SwiftThunkAnalysis.md](../SwiftThunkAnalysis.md)）。0.24.0 之前的设计判断是「缓存与几个缓存外的系统 App 里都没有这两种形态，不解码」，那次只量了 Apple 自己的二进制。

## 读任何目标之前先确认它可读

`__text` 里夹着数据（跳转表之类，缓存镜像的 `LC_DATA_IN_CODE` 是空的），按指令解码会得到指向任意地址的「跳转」。扫描只在目标落在某个镜像的 `__TEXT`、或缓存的可执行映射里时才去读那里的指令；读槽位前确认它在缓存或镜像的映射里。探针第一次全量扫描就崩在没做这一步上。

## 寄存器跟踪只记确定的事

`RegisterFile` 只记录 `adrp` / `adr` / `add` 算出的地址、从已知地址加载的槽位（`ldr` 的基址算得出来，或者是字面量 `ldr xN, <槽>`）、ObjC 方法入口时 `x0` 里的接收者、指针认证常量，以及「这个寄存器的值是从内存读来的」和读取时的偏移。不建模的指令一律作废它写的寄存器（宁可多忘，不留陈旧的值）；调用作废 `x0`–`x18` 与 `x30`——原样返回所传类的三个函数例外，`x0` 留着（见下文「类引用」）。PAC 与 AUT 原地签名或认证，寄存器的含义不变，保留；XPAC 作废。

一条指令写哪些寄存器由 `RegisterFile.registersWritten(by:)` 按 A64 的编码分组判断，容易漏的几类：前 / 后变址的读写（单寄存器与寄存器对、通用与 SIMD 寄存器都一样）会改掉基址寄存器；原子指令不论内存序都返回旧值，不带内存序的那种（`ldadd`、`swp`）编码像存储；`ldxp` 写第二个寄存器，`casp` 写 `Rs` 与 `Rs+1`；`umov` / `smov`、浮点转整数与转定点写通用寄存器；SVE / SME 里有几条写通用寄存器（`cntd`、`addvl`、`rdsvl`）；`mrs` 与 `sysl`；`svc` 的结果在 `x0`、`x1`。第一批漏了其中大半（[2026-10-17 审查](../../../../Roadmaps/2026-10-17-cross-reference-analysis-review-findings.md) A1）；`RegisterFileTests` 用汇编器编出的 48 条指令逐条核对，并用 Capstone 的寄存器访问表独立核对那张表没有漏项（Capstone 把 `cas` / `casp` 的基址也算作被写，架构上并不写，测试里列为已知偏差）。SwiftThunkAnalysis 的两个跟踪器同一轮补上了成对回写的基址。

**寄存器状态沿着分支走（第二批）。** 一个函数内：向前的分支（条件跳转与 `b`）把当时的寄存器状态带到目标处；目标处若前一条是无条件转移（`b`、`br`、`ret`），就以带来的状态为准，否则与顺序走下来的状态取交集——同一个寄存器两条路径放的东西一致才保留。无条件转移之后没有分支指向的指令（跳转表的落点之类）、以及向后分支的目标（循环头，回边的状态此时还不知道）忘掉调用方保存的寄存器。第一批只按指令顺序往下读，汇合处会沿用最后一条路径的值：`-[NSString stringByAppendingString:]` 里一个块把参数放进 `x0`、下一个块放 `self`，两者跳到同一处发送 `copyWithZone:`，顺序读法把接收者说成 `self`。这一改动让 AppKit 80 万处引用里 9,699 处发送多认出了 `self`（前一条路径的调用冲掉了 `x0`，而实际到达的路径没有），78 处不再说 `self`，selector 几乎不受影响；release 下全缓存整表扫描由 1.6–1.8 s 变为 2.0 s。快照是定长值（`SIMD32`），不分配内存；待到的目标与循环头按地址排序、随扫描游标前进。只记「无条件转移后忘掉」的简化版试过，会丢掉 `+[NSObject instanceMethodForSelector:]` 这类早退之后的正确接收者，弃用。注解反汇编的 `MachODisassembly` 复制了这套规则，两边由 `DisassemblyScanAgreementTests` 对拍（见 [`FunctionDisassembly`](../AnnotatedDisassembly/FunctionDisassembly.md#测试)）。

**已知局限（2026-10-17 审查 A5）。** 循环头与没人指向的落点只作废 `x0`–`x18`，`x19`–`x28` 可能带着到不了那里的旧值：`-[NSMenuItem _titlePathForUserKeyEquivalents]` 的循环把 `x22` 从 `self` 换成父菜单项再跳回，循环头之后的发送仍被说成发给 `self`。量过（release，六个大镜像 332 万条引用、257 个抽样镜像 711 万条）：对含循环的函数反复扫到回边状态不变的精确做法，与现行做法相差 0.04% / 0.02% 的引用，扫描多花 42% / 61%；循环头一律全部作废则会丢掉约 3.9 万条正确的事实（`self` 发送少 15%）。只作废「循环里写过的寄存器」的近似试了几版，都还会丢掉正确的事实，弃用。数据与抽查见 [2026-10-17 审查记录](../../../../Roadmaps/2026-10-17-cross-reference-analysis-review-findings.md) A5。看过数据后决定保持现状，理由与复审条件见 [ReviewAdjudications](../../ReviewAdjudications.md) A68。

## 尾调用与跳转表

`b` / 条件跳转的目标在本函数之外就是尾调用。经寄存器的 `br`：带认证的（`braa` 等）一律算尾调用；不带认证的，只有寄存器的值是从内存读来的（函数指针）才算——跳转表的目标是 `add` 算出来的，不算。

## 运行时辅助调用

名单分在两层维护（ObjC 层的 `ObjCRuntimeHelperNames`、Swift 层 `SwiftCodeReferences` 的 `SwiftRuntimeHelperNames`）：libobjc 的 retain / release / autorelease / weak 系列，Swift 运行时的 retain / release / bridgeObject / unknownObject / unowned / weak / beginAccess / endAccess，编译器写进每个镜像的 `___swift_*_boxed_opaque_existential*` / `___swift_memcpy*`，以及以 `WO` 加小写字母结尾的 outlined 值操作。跨镜像的辅助函数只在 libobjc、libswiftCore、libswift_Concurrency 里找；镜像内的在该镜像的函数表里标出。结果只打标记（`isRuntimeHelperCall`），过滤交给宿主。

## 类引用

一条指令取了某个类对象的地址、但不跳转，就是一处类引用：`kind == .reference`，目标 `.objectiveCClass(name:location:)`。macOS 27.2 的缓存里几乎没有 `__objc_classrefs` 了，类有三种取法：`adrp` / `add` 出本镜像的类对象（AppKit 3,319 处）；从本镜像的 `__got` / `__auth_got` 载入；从缓存放在所有镜像之外的共用 GOT 池载入别的镜像的类（AppKit 后两种合计 53,026 处）。缓存外的二进制还经 `__objc_classrefs`。别的槽里即使放着类指针也不算：常量字符串的 `isa`（`__cfstring`）、缓存某个类的全局变量都不是对类的静态引用。ld64 改写出的 `adr` 与字面量 `ldr` 也按这三种取法认，见上文「链接器改写过的代码」。元类的引用按它的类报。

**一个值是不是类对象，看它所在的镜像列没列它。** 不能按所在的节判断：缓存里 9.2 万个 Swift 类与元类放在 `__data` 而不是 `__objc_data`。ObjC 层的 `ObjectiveCClassIndex` 直接读 `__objc_classlist` 与每个类的 `isa`（即元类），不经 `MachOImage.objc.classes64`——后者对每个类都重新查一遍 load command，扫描全缓存时让整表扫描慢了一倍。类名只在要报出引用时经 `MachOObjCSection` 读 `class_ro_t`（类已被运行时实现时经 `class_rw_t`）。

**类的身份带位置。** 全缓存 203,621 个类名里有 18,906 个不止一个镜像定义——多是 `/System/iOSSupport` 下的 Mac Catalyst 变体，两个 SwiftUI 都定义 `_TtC7SwiftUI13PinnedBarView`。引用表的键是类名（`CodeReferenceTable.Key.objectiveCClass`，预筛与过滤都按它），引用目标另带类对象的 `CodeLocation`，宿主按位置区分。

**类字面量接收者。** 发送时 `x0` 里是这样取来的类，接收者记为 `.classLiteral(名字)`（AppKit 35,175 处，发送的 11%）。`objc_opt_self`、`swift_getInitializedObjCClass` 原样返回传入的参数，调用之后 `x0` 不作废：Swift 调 ObjC 类方法先过 `objc_opt_self`，SwiftUI 665 处类字面量接收者里 478 处经它。`objc_opt_class` 返回的是参数的类，只有参数本身是类对象时才等于参数：`x0` 是类字面量、或在类方法（`+[…]`）里是方法自己的接收者时照旧保留；在实例方法里，`[[self class] foo]` 的 `x0` 已是接收者的类而不是接收者，调用之后作废，接下来的发送记 `.unknown`（[2026-11-16 代码库体检](../../Reviews/CodebaseAudits/CodebaseAudit20261116.md)第 1 条：此前一律保留，把对类方法的发送记成了发给实例，`ClassOfReceiverSendTests`）。`objc_opt_self`、`objc_opt_class` 本身也记成 `self`、`class` 发送（见上文「libobjc 的发送入口」）。

**super 发送的类**取同一函数里从 `__objc_superrefs` 载入的类：分类方法（`-[NSDictionary(NSKeyValueCoding) valueForKey:]` 得到 `NSDictionary`）、类方法（槽里是元类，按类报）、没有符号的方法都对；没见到这种载入就退回方法符号里的类。这一载入本身不算类引用——它是编译器实现 `super` 的方式，报出来只会让每个调 `super` 的方法都「引用」了自己的类。Swift 代码的 super 发送不经 `__objc_superrefs`，类来自 `self` 的运行时类或元数据访问器的返回值，扫描不知道，类记为空：Foundation 1,803 处 super 发送里有 374 处、AppKit 8,336 处里有 1,133 处是这种，其余都有类。

按字符串取类（`objc_getClass("NSFoo")`，AppKit 183 处）不算类引用。类的预筛见 [`CrossReferenceAnalyzer`](CrossReferenceAnalyzer.md#预筛)。

**取到类的 GOT 槽地址也是类引用**（提案 [0113](../../../Evolutions/0113-cross-reference-recall-gaps.md)）。优化过的 Swift 代码取 ObjC 类的元数据时，先 `adrp x2; add x2, <类的 GOT 槽>`，再调合并后的访问器（`$sSo22NSAppleEventDescriptorCMaTm` 这类），由它载入槽、`objc_opt_self`、`swift_getObjCClassMetadata`；ControlCenter 26.7 有 554 处这种调用，2026-11-26 以前全部漏掉。核心层把落在引用槽上的地址当作在这条 `add` 上读槽，之后经同一寄存器的零位移载入不再重记（MachOKitExtensions 的 `MachOCodeReferences.md`）。

**代价**（release，28 核，与只有分支跟踪的那次提交交替跑三轮取最好）：全缓存整表 2.03 → 2.40 秒（引用多了 326 万条，+17%），查 `init` 的调用者 1.54 → 1.70 秒，`makeKeyAndOrderFront:` 0.29 → 0.33 秒。扫描器自己缓存类索引，查类不抢分析器的锁；地址落在本镜像 `__TEXT`、或载入的槽是本镜像的非类槽时，在任何查表之前就排除。

## Swift 类型引用

一处 Swift 类型引用有三种来源，都报成 `reference` 种类，由 Swift 层 `SwiftCodeReferences` 的 `SwiftCodeReferenceRecognizer` 认：

1. **调用类型的元数据访问器。** 调用照常报一条，另加一条目标为 `.swiftType(descriptor:)` 的引用。访问器靠各镜像 `__swift5_types` 列出的描述符认（描述符 +12 处是访问器的相对指针），`SwiftTypeIndex` 按需给每个镜像建一份。
2. **取访问器或元数据的地址。** `adrp` / `add` 出、或从 GOT 槽载入访问器地址，或结构体、枚举、`Optional`、导入类型的元数据——元数据首字是种类（0x200–0x204），次字是描述符（`SwiftTypeIndex.descriptorLocation(ofValueMetadataAt:in:typeIndex:)`，符号化读槽时也用它）。Swift 类的元数据就是它的 ObjC 类对象，按类引用报（见上一节）。
3. **按 mangled 名字实例化。** 调用本镜像的 `__swift_instantiateConcreteTypeFromMangledName…` 辅助函数，或运行时的 `swift_getTypeByMangledName…`。macOS 27.2 上几乎都是 V2：`x1` 指向 `{到名字的 int32 偏移, int32 长度}` 记录；旧形态的名字在 `x0` 的缓存变量里，类型一经实例化缓存里就只剩元数据，名字读不到，不报。没有符号的辅助函数按形态认：不超过 0x90 字节、调用运行时那几个入口；读 `[x1]` 的是 V2。目标是 `.swiftTypeName(.mangledName(location:length:))`：名字里可能夹着符号引用，解开一个要几十微秒，扫描不解开，表也不按类型归档它。没有描述符的访问器——泛型实例（`$sSay7SwiftUI4TextVGMa`）、存在类型、导入类型——按符号名认，报 `.swiftTypeName(.accessorSymbol(…))`。一组独立文件里没有 libswiftCore，运行时入口只能经桩解析成导入符号：调用点与「按形态认」都同时认导入符号的名字（`SwiftRuntimeFunctions.nameRegister(ofTypeByMangledNameEntryNamed:)`），否则剥过符号的 app 里所有经 mangled 名字的实例化都漏报（[2026-11-29 代码库体检](../../Reviews/CodebaseAudits/CodebaseAudit20261129.md)第 3 条，`StrippedStandaloneInstantiationTests`）。

**表按描述符位置归档**（`CodeReferenceTable.Key.swiftTypeDescriptor`），不按类型的 key。key 是名义类型的 mangling（`7SwiftUI4TextV`、`Sa`），取自描述符的 `…Mn` 符号（demangle 再 mangle，与名字、符号里的拼法一致）；没有符号时才 demangle 描述符的上下文，而那样拼出的 key 会偏：受约束扩展里的嵌套类型带上扩展的要求（SwiftUICore 有 58 处访问器调用拼法不同），其他模块类型的扩展里的 private 类型干脆丢了自己（Foundation 的 `Mutex<…>.LockResult` 成了 `15Synchronization5MutexV`）。位置没有这些问题，扫描时也不必解开任何东西。从名字取 key 时，泛型实参各算一个类型，嵌套在泛型类型（或它的受约束扩展）里的类型去掉父类型的实参：`Regex<AnyRegexOutput>.Match` 是 `17_StringProcessing5RegexV5MatchV` 加上 `AnyRegexOutput`。按类型查询、按 key 找类型与类型预筛见 [`CrossReferenceAnalyzer`](CrossReferenceAnalyzer.md#swift-类型查询)。

**代价**（release，28 核，与只有分支跟踪的那次提交交替跑）：全缓存整表 2.1 → 3.0 秒（引用 1.16 亿 → 1.26 亿条），查 `init` 的调用者 1.6 → 1.8 秒——只查 selector 或函数时不找类与类型引用，发送处的类字面量接收者照认。踩过两个坑。一是 `keep(reference(to: …))` 这种写法：参数里修改扫描器，外层又在同一个扫描器上调非 mutating 方法，Swift 只好每次把整个扫描器连同它的备忘字典复制一份，整表扫描一度要 95 秒——第一批的 `keep` 是静态方法，没有这个问题。二是类型索引若每次都去识别器的锁里取，等锁占掉大半时间；现在每个扫描会话自己留一份（`SwiftCodeReferenceRecognitionSession` 的 `typeIndexes`），只在第一次碰到一个镜像时进识别器的锁。

## 缓存外镜像的 GOT 槽

缓存外的镜像（第三方 App 自己的二进制）经自己的 `__stubs` / `__auth_stubs` 调别的镜像，槽位由 dyld 在加载时绑定，按 macOS 11 部署目标、不用 chained fixups 编出来的懒绑定二进制也一样：macOS 27.2 上以 `RTLD_LAZY` 加载，函数第一次被调用之前槽里已经是目标地址。所以扫描直接读槽。`LazyBindingTests` 是这件事的哨兵：哪天 dyld 不再在加载时绑定，槽会指回镜像自己的 `__stub_helper`，测试变红，那时再退回桩上的导入名。它在 macOS 27.2 与 26.6 上都通过（2026-10-27 第二轮审查据此把「懒绑定的槽指向 `__stub_helper`」判为误报，[ReviewAdjudications](../../ReviewAdjudications.md) A80）。ld64 链接的懒绑定桩多半是改写过的 `nop` / `ldr x16, <槽>` / `br x16`，槽位由 `ARM64Trampoline` 读出，见上文「链接器改写过的代码」。

## 测试

| 套件（`Tests/CrossReferenceAnalysisTests/`） | 钉住什么 |
|---|---|
| `ARM64InstructionWordTests`、`ARM64TrampolineTests`（`ARM64InstructionDecodingTests.swift`） | 手写编码器造指令字；`capstoneAgreesWithTheEncoders` 让 Capstone 反汇编同一批字，编码器写错也藏不住。`linkerRewrittenAddressesAndLoads` 与 `linkerRewrittenSlotStub` 核对 ld64 改写出的 `adr`、字面量 `ldr` 与桩；`decoderDecodesThirtyTwoBitLoadAndLoadSignedWord` 核对 32 位载入的解码，Capstone 对拍 |
| `CrossReferenceAnalyzerTests`（只在 arm64 进程里跑） | `-[NSWindow makeKeyAndOrderFront:]` 发出的三条消息及接收者；SwiftUICore 经桩调用 `swift_beginAccess` 落到 libswiftCore；`branchesCarryTheirStateToTheirTargets` 与 `pathsThatDisagreeLeaveTheRegisterUnknown`：寄存器状态沿着分支走，后者在第一批的顺序读法下失败；`classicSendsInsideTheCacheNameTheirSelector`：libobjc 的 `-[NSObject debugDescription]` 认出发给 `self` 的 `description`（上文第三种形态）；`callSitesMatchCapstone` 抽样 400 个 AppKit 函数双向比对：Capstone 找到的每一处调用与跳出函数的跳转，扫描都找到了；扫描报的每一处也都是 Capstone 眼里的调用或跳转（`br` 除外，Capstone 分不出跳转表与尾调用）。Capstone 不开 detail 模式就不给操作数，那半边比对曾因此什么都没比，测试断言比对过不止一处 |
| `RegisterFileTests` | 48 条汇编器编出的指令，每条写的寄存器都被作废，Capstone 的寄存器访问表独立核对这张表；普通读写只作废目标寄存器 |
| `LinkerOptimizationHintTests` | 现编两个 dylib，按 ld64 的做法改写好、重新签名后加载：字面量 `ldr` 载入的 selector 认成发送、载入的类与 `adr` 取的类认成类引用，改写过的桩跟到 libsystem_c 的 `puts`；修复前四个测试都失败。编译与改写的辅助代码在 `CompiledFixture` |
| `RuntimeSendEntryPointTests` | 现编的 dylib 里八个 libobjc 入口各调用一处，每处都记成对应的发送（`objc_alloc_init` 两条，在同一条指令上），不再有对 libobjc 函数的调用；八个 selector 的预筛都留下这个没有一个 selector 引用的镜像。修复前全部失败 |
| `ObjectiveCClassReferenceTests` | AppKit 里三种取法都有（取本镜像类的地址、载入本镜像的类、载入别的镜像的类，`NSString` 在其中）；`+[NSThread currentThread]` 发给类字面量 `NSNotificationCenter`；`_BenchmarkHost._started(test:)` 经 `objc_opt_self` 发给 `NSApplication`；分类方法与类方法的 super 类；Block 里的 super 发送按 `__objc_superrefs` 得到所在方法的类（Block 的符号不是方法名，只有槽位能给出类；分类方法那个测试里槽位与符号给出的类相同，分辨不出）；Matter 里没有符号的方法，super 类与方法表一致；两个 SwiftUI 的同名类各自指向自己；类预筛（`NSWindow`、`NSUUID`、`__NSStackBlock__`、`OS_xpc_dictionary`）丢掉的镜像里抽样一处引用也没有。其中三个在去掉对应做法时变红过：经 `objc_opt_self` 不保留 `x0`、不读 `__objc_superrefs`、预筛只认 `_OBJC_CLASS_$_` |
| `ClassOfReceiverSendTests` | 实例方法里经 `objc_opt_class` 之后的发送不再记成发给实例 |
| `SwiftTypeReferenceTests`（扫描部分） | SwiftUICore 里访问器调用报出的类型与访问器符号全部一致（一万处以上）；紧邻的 `adrp` / `add` 取出的地址上若有符号，报出的类型与符号一致；Foundation 的名字取自 `x1` 的记录、落在 `__swift5_typeref`、能解开；两个 SwiftUI 的同名类型按位置分开。查询部分见 [`CrossReferenceAnalyzer`](CrossReferenceAnalyzer.md#测试) |
| `StrippedStandaloneInstantiationTests` | 独立文件里剥了符号的 mangled 名字实例化照样报出，运行时入口只有导入名也认 |
| `SelectorReferenceTests`、`SlotAddressReferenceTests`、`FunctionAddressReferenceTests`（0113） | 经典发送的 ObjC 库里，`copy`、`name` 与 `respondsToSelector:` 的参数是 selector 引用、发送不重复、常驻索引存得下、被调按指令顺序、selref 槽符号化成 selector；`-O` 编的 Swift 库里，`Timer.self` 在 `add x2` 上引用 `_OBJC_CLASS_$_NSTimer`；`dispatch_async_f` 的回调与栈上 block 的 invoke 函数被取地址处引用、整表也有。召回的数字与测量办法在愿景《[不依赖 IDA 的逆向](../../../Visions/ReverseEngineeringWithoutIDA.md)》「我们选的方向」第 1 条，脚本在 `Scripts/CrossReferenceRecall/` |
| `ReferenceKindAndRouteTests`（0097 第 5 步） | 现编的 ObjC 库里，读 ivar 的两个方法各有一条 ivar 引用（带符号与剥了符号两种）；字符串只在打开时或查字符串键时记；8 位与 UTF-16 的 `CFString` 常量带字符；Swift 大字符串只在 `add` 处记一条；调用、经本镜像桩的调用与发送、字符串的路线；常驻索引与整表对新种类与路线一致；运行中的 cache 里 AppKit 的路线覆盖直达、经槽、算地址、间接与桩；cache 里有一个恰好页对齐的类对象由 `adrp; add #0` 引用 |
| `LazyBindingTests` | 现编一个懒绑定的 dylib，见上文「缓存外镜像的 GOT 槽」 |
| `AddressMaskScanTests` | 库的源码里不许出现 33 到 62 位宽的地址掩码常量，指针一律按平台的掩码去掉签名 |

## 相关文档

- [CrossReferenceAnalysis.md](../CrossReferenceAnalysis.md)：所属模块的总结，各层与识别器。
- [`CrossReferenceAnalyzer`](CrossReferenceAnalyzer.md)：查询、预筛、表与索引。
- MachOKitExtensions 的 [MachOCodeReferences.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/MachOCodeReferences.md)、[ARM64InstructionDecoding.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/ARM64InstructionDecoding.md)；MachOObjCSection 的 [ObjCCodeReferences.md](https://github.com/MxIris-Reverse-Engineering/MachOObjCSection/blob/next/Documentations/Internal/ObjCCodeReferences.md)。
- 两次审查记录：[2026-10-17](../../../../Roadmaps/2026-10-17-cross-reference-analysis-review-findings.md)、[2026-10-27](../../../../Roadmaps/2026-10-27-cross-reference-analysis-second-review-findings.md)。
