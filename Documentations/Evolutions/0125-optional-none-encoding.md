# 0125 - 离线算出 `nil` 的具体字节：`Optional` 的布局与 extra inhabitant 的取值

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-26
- **最后更新**: 2026-12-27
- **所属愿景**: 无
- **关联提案**: [draft-static-layout-through-accessor-thunks](draft-static-layout-through-accessor-thunks.md)（同一个布局引擎上的另一份草案，互不依赖）、[0069-offline-generic-specialization](0069-offline-generic-specialization.md)（本提案沿用它的泛型实参绑定）
- **实现分支 / PR**: `feature/optional-none-encoding`，从 `next` 切出，已合进 `next`
- **配套文档**: [RuntimeEnumCaseProjection.md](../Internal/RuntimeEnumCaseProjection.md)（离线怎么得出字节）、[StaticLayoutCalculator.md](../Internal/Modules/SwiftLayout/StaticLayoutCalculator.md)（两个入口）、[StaticTypeLayoutResolver.md](../Internal/Modules/SwiftLayout/StaticTypeLayoutResolver.md)
- **网页版**: 同目录同名的 `.html`

## 摘要

反编译器看到「读出来的值和 0 比」时，需要知道这是不是在判断 `nil`。本提案让静态布局引擎多回答两个问题：给一个类型 `T`，`Optional<T>` 多大、靠哪几个字节区分 `nil`、`nil` 具体是什么值；以及 `T` 的第 k 个 extra inhabitant（这个类型自己永远用不到、所以能借给外层枚举当标记的取值）是哪几个字节、各是什么值。算不出就给出原因，不猜。`swift-section` 不加新选项，`--emit-enum-layout` 里现在写着「fixed bytes: not computed」的那些行会变成具体字节。

## 动机

- **反编译器要用，现在问不到。** swift-decompiler 想把「和某个数比」还原成 `if let` / `== nil`。引擎里 `Optional` 的布局是私有方法 `optionalLayout(forNode:in:)`（`Sources/Analysis/SwiftLayout/EnumLayoutBridge.swift:242`），只算出大小和 extra inhabitant 的个数；公开的 `enumCaseLayoutResult(forDescriptor:)` 只收枚举的描述符，而 `Optional` 的描述符在标准库里，调用方手上没有。
- **知道个数，不知道取值。** `EnumLayoutCalculator.calculateSinglePayload`（`Sources/Analysis/SwiftInspection/EnumLayoutCalculator.swift:815`）对借用 extra inhabitant 的 case 只标 `.unresolvedExtraInhabitant`。离线打印的枚举注释因此写着「fixed bytes: not computed」；进程内读同一个枚举却有具体字节，因为那条路让运行时真写了一遍。[RuntimeEnumCaseProjection.md](../Internal/RuntimeEnumCaseProjection.md) 早把离线这一半记成后续工作，本提案就是做它。
- **真实代码里到处都是。** 下面六处来自 macOS 26.6 的 arm64e dyld shared cache，已用 `swift-disassembler` 逐条核对：

| 类型 | 位置 | 指令 | 说明 |
|---|---|---|---|
| `Color?` | `0x1b69b9dcc` | `cbz x0` | 比 0；`Color` 是只装一个类引用的 struct |
| `PlatformItemList?` | `0x1b5f68aa8` | `cmp x23, #0` | 比 0 |
| `String?` | `0x1b6683e24` | `cbz x1` | 比 0，但比的是**第二个**字，前 8 个字节不看 |
| `AnyHashable?` | `0x1b5f0e9b8` | `cbz x8`，值在 `sp + 0x58`，读的是 `sp + 0x70` | 比偏移 24 的字，前 24 个字节不看；里面是一个协议值，这个字是它的 metadata |
| `AnySource?` | `0x1d94a6740` | `cbz x26`，读的是值的第一个字 | 值有 29 个字节，只看前 8 个；第一个字段是 `any P.Type` |
| `CGFloat?` | `0x22ddc0bcc` | `cmp w23, #1` | 没有 extra inhabitant，比的是 `+8` 处的 tag byte；写 `nil` 在 `0x22ddc0a04`：先往 payload 写 0，再往 tag byte 写 1 |

命令行现在答不出的也不少：macOS 26.6 上用 `swift-section` 0.24.0 加 `--emit-enum-layout` 读三个框架，写着「not computed」的 case 有 SwiftUI 134 处（共 744 个带布局注释的 case）、SwiftUICore 69 处（共 795 个带布局注释的 case）、Foundation 27 处（共 341 个带布局注释的 case）。

反过来，`Bool?` 里的 0 是 `false`，不是 `nil`；没有关联值的枚举 `E?` 里的 0 是第一个 case。把 0 一律当 `nil` 会写错代码，所以需要按类型给出准确答案。

## 前期调研

源码出处都是 `/Volumes/SwiftProjects/swift-project/swift` 的 `swift-6.4.0-RELEASE`。

### 引擎现状

- `StaticTypeLayout` 只有 `extraInhabitantCount`，没有取值。struct 取各字段的最大值（`BasicLayout.compute`），个数已经对，但没记下是哪个字段。
- `EnumLayoutBridge` 的整体布局、按 case 投影、`Optional` 三处都从同一个公式出发，个数与运行时的 value witness table 对得上（`WholeTypeLayoutVsRuntimeTests` 逐类型核对）。
- 进程内的 `RuntimeEnumCaseProjector` 已有可靠的取证办法：在全 0 和全 1 两块内存上各让 value witness 写一次，两边一致的字节就是它写的。`MachOSwiftSectionC` 里 `swift_section_vwt_storeEnumTagSinglePayload` 这个 C 桩也已存在，目前没人调用。

### 取值规则

每一种都能写成同一个形状：**某个偏移上一个 N 字节的小端整数，第 k 个 extra inhabitant 的值是「起点 + k」**。

| 类型 | 偏移 | N | 起点 | 个数 | 依据 |
|---|---|---|---|---|---|
| `Bool`（`Builtin.Int1`） | 0 | 1 | 2 | 254 | `lib/IRGen/GenType.cpp:306` `getSpareBitFixedExtraInhabitantValue`：7 个空闲 bit 的值从 1 起，低位放 k |
| 没有关联值的枚举，n 个 case（n ≥ 2） | 0 | 1 / 2 / 4 | n | `2^(8N) − n`，封顶 `0x7FFFFFFF` | `lib/IRGen/GenEnum.cpp:1238`：`index + ElementsWithNoPayload.size()` |
| 类引用、`Array` / `Dictionary` / `Set` | 0 | 8 | 0 | `0x7FFFFFFF` | `lib/IRGen/ExtraInhabitants.cpp:72`；运行时 `include/swift/Runtime/Metadata.h:928` `swift_storeHeapObjectExtraInhabitant` |
| `String`、`Character` | 8 | 8 | 0 | `0x7FFFFFFF` | `stdlib/public/core/StringObject.swift:99`：`_countAndFlagsBits: UInt64` 没有 extra inhabitant，`_object: Builtin.BridgeObject` 有 |
| `UnsafePointer` 一族、`OpaquePointer` | 0 | 8 | 0 | 1 | `GenType.cpp:1091` `RawPointerTypeInfo`：只有空指针 |
| 函数值 `() -> Void` | 0 | 8 | 0 | `0x7FFFFFFF` | `lib/IRGen/GenFunc.cpp:432`：只看函数指针，不看 context |
| 协议值 `any P`、`Any` | 24 | 8 | 0 | `0x7FFFFFFF` | `lib/IRGen/GenExistential.cpp:1027`：只看 metadata 那个字 |
| 只能装类的协议值、`any Error`、`any P.Type`、带存储的 metatype | 0 | 8 | 0 | `0x7FFFFFFF` | `GenExistential.cpp:566` |
| `unowned` 引用 | 0 | 8 | 0 | 1 | `lib/IRGen/GenHeap.cpp:702` `getReferenceStorageExtraInhabitantValue` |
| `unowned(unsafe)` 引用（本身不可选）、`Unmanaged` | 0 | 8 | 0 | `0x7FFFFFFF` | `GenHeap.cpp:233` `UNCHECKED_REF_STORAGE` |

组合规则也只有三条：

- **struct 与 tuple 借哪个字段**：取 extra inhabitant **个数最多**的字段，个数相同取**最前面**的那个，偏移加上这个字段的偏移。不是「第一个有 extra inhabitant 的字段」。编译器在 `lib/IRGen/GenRecord.h:498` `getFixedExtraInhabitantProvidingField` 里用严格大于来挑，运行时在 `stdlib/public/runtime/Metadata.cpp:3230`（struct）和 `:2822`（tuple）同样，tuple 那处注释写明「favoring the earliest element in a tie」。平手很常见，因为指针类的个数都封顶在 `0x7FFFFFFF`：`(类引用, String)` 借偏移 0，`(String, 类引用)` 借偏移 8，`(Bool, String)` 借偏移 16 而不是 `Bool`。
- **单 payload 枚举（含 `Optional`）**：e 个 empty case 先用掉 payload 的前 e 个，剩下的顺延，起点加 e。所以 `Bool??` 外层的 `nil` 是 3，`Bool?` 的是 2（`GenEnum.cpp:3458`）。
- **payload 的不够用**：`Optional<T>` 的 `T` 一个都没有时，payload 后面追加一个 tag byte，`nil` 是 1，有值是 0（`include/swift/ABI/Enum.h` `getEnumTagCounts`、`stdlib/public/runtime/EnumImpl.h:141` `storeEnumTagSinglePayloadImpl`）。

### 判断时看的字节，和写入时写的字节，不是一回事

- **判断**只看编译器给的掩码盖住的位（`GenEnum.cpp:2341` 取 `getFixedExtraInhabitantMask` 再比较）。`String?` 的掩码只盖后 8 个字节。用 tag byte 且只有一个 empty case 时，只看 tag byte；优化后有时只测它的最低一位，引擎按整个字节给，这种对应由反编译器负责。
- **写入** `nil` 时，编译时就知道布局的代码把整个值都写掉，规则没管到的字节写 0（`GenEnum.cpp:3323` `storeTag` 存的是整个 payload 的常量，常量由 `padWithClearBitsTo` 补 0）。
- 编译时不知道布局的代码经 value witness 写入：借用 extra inhabitant 时只写规则管到的那几个字节，其余是旧值；走 tag byte 时整个值照样写满。泛型代码是这样，用到别的模块里没标 `@frozen` 的 library evolution 类型时也是这样。实测 `URL?` 写完 `nil`，前 8 个字节是 0，后 8 个字节是残留的旧值。反编译器从常数 store 认出来的写入都属于上一条，不受影响。

反编译器两种都要：认比较用前者，认「这几条 store 合起来是写 `nil`」用后者。

### 哪些平台、哪些版本会不同

- **arm64、arm64e 上，Swift 5.0 到 6.4 完全相同。** 上表用到的每条规则都在 `swift-5.0-RELEASE` 与 `swift-6.4.0-RELEASE` 两个 tag 里逐项比过。它们也不可能再变：`nil` 的取值直接编进了调用方的机器码，而泛型类型的 metadata 由系统运行时现算，两边必须一致，源码里多处注释写着「must be consistent with」。
- **macOS 的 x86_64 不同**：类引用的第 k 个是 `k × 2`，因为那里 ObjC 占用最低位（`stdlib/public/SwiftShims/swift/shims/System.h:128` `NUM_RESERVED_LOW_BITS 1`）；函数指针仍是 k；x86_64 模拟器是 k。k 为 0 时没有区别。
- **32 位（armv7k、arm64_32）不同**：指针 4 字节、保留的低地址只有 4096、`String` 的字段完全不一样。
- **Swift 5.0 之前不同**：struct 只借第一个字段（2018-08 的 `9f02ecd1a5c` 才改成任意字段）、`String` 是另一种布局。那时没有稳定 ABI，整个引擎都不支持。
- **resilient 类型**：开了 library evolution 的模块里的类型，客户端代码不会内联比较常数，走 value witness，不会拿这个答案去比；按本次读的那个二进制算出来的取值对那个版本成立。

### 说不准的

- **多 payload 枚举**：取值从全 1 往下数，还要按 spare bit 掩码打散，规则清楚（`GenEnum.cpp:5850`），但字节里有的位算、有的位不算，验证量明显更大。本次返回「不知道」，见后续项。
- **从 C 导入的类型**：二进制里只有整体布局记录（`__swift5_builtin`），有个数，没有取值，字段记录也可能缺 C 才有的部分。个数为 0 的照样能答，因为走 tag byte；个数不为 0 的返回「不知道」。
- **`@objc` 枚举**：个数是 0（`GenEnum.cpp:1378`），走 tag byte。它和原生枚举在描述符上分不出来，但编译器从不给它发 field descriptor（`lib/IRGen/GenReflection.cpp:1864`），所以没有 field descriptor 的枚举一律返回「不知道」，不当成原生枚举算。
- **可选的 `unowned(unsafe)` 引用**（`unowned(unsafe) var x: C?`）：编译器自己的两条路不一致。含这种字段的 struct 再套一层 `Optional`，字面量 `nil` 写的是 1，value witness 写的是 0，实测如此。原因在 `GenHeap.cpp`：算常量时给序号加了「引用是否可选」（`:252`），读写内存时没加（`:257`、`:262`）。个数两边相同，对个数拦不住，所以点名排除，返回「不知道」。
- **存储没有留下记录的类型，藏在多深都算**：布局引擎把它当成 0 字节，外面一层的大小、后面字段的偏移就都不对，所以沿 struct、枚举、tuple、定长数组一路查下去，碰到一个就返回「不知道」。有两种：没有字段记录的泛型 `~Copyable` struct，可能是空的，也可能是 `@_rawLayout` 类型（Swift 6.4 之前编译器什么都不记录，`likeArrayOf:` 至今不记录）；以及用 `-disable-reflection-metadata` 编的类型，描述符里根本没有 field descriptor，C 的枚举与 struct 这时也没有整体布局记录。
- **`Builtin.Borrow`**（Swift 6.4 的 `Ref` 存的就是它）：借用是把值直接放进来还是只放一个指针，要看被借类型的两个属性，记录里没有，比如 raw layout 的类型一律按指针借。所以外层 `Optional` 的编码返回「不知道」。
- **记成 `OpaquePointer` 的字段**：编译器把 C++ 的 foreign reference 也记成它（`GenReflection.cpp` 的 `FieldTypeMetadataBuilder.addField`），两者能借出的取值个数不同（1 与 `0x7FFFFFFF`），struct 挑哪个字段、枚举要不要 tag byte 都可能跟着变。两种读法各算一遍，一致才回答：单独存一个指针的 struct 照常有答案，后面再跟一个 `Bool` 就没有。

### 官方有没有现成的

标准库自带的离线反射库做的是反方向：给一段内存，认出是第几个 extra inhabitant（`stdlib/public/RemoteInspection/TypeLowering.cpp` 的一组 `readExtraInhabitantIndex`）。它的递归规则和上面一致，struct 用 `std::max_element`，平手同样取第一个。可以当第二份依据，但它要读内存，不能直接给出取值。

### 验证过什么

- 「动机」里的六处机器码与规则一致，已逐条核对。它们覆盖了五条规则：只装一个引用的 struct、`String`、不透明协议值、带存储的 `any P.Type`、tag byte。
- 规则两头的 tag（5.0 与 6.4）逐项比过，相同。
- 用真的 value witness 写了一遍（Swift 6.4、macOS 27.2、arm64，43 种类型，其中 `MultiPayload` 与 `Data` 是多 payload 枚举、不在规则内）：**其余 41 种的偏移、字节数、起点和个数都与上面的规则一致**，包括 `(类引用, String)` 借偏移 0、`(String, 类引用)` 借偏移 8、`(Bool, String)` 借偏移 16、`Bool??` 外层的 `nil` 是 3、`@objc` 枚举走 tag byte。
- 同一个探针的 x86_64 版在 Rosetta 下跑过：类引用、`String`、协议值、metatype 的第 1 个是 2，函数值的第 1 个是 1，与源码所说相同。
- 写 `nil` 字面量的整段字节也对过，除了 `URL?`（没标 `@frozen`，见上）其余都是「规则管到的字节加上全 0」。
- 多 payload 枚举的第 0 个确实按 bit 打散：两个类引用加一个 empty case 的是 `07 00 00 00 00 00 00 f0`，说明这次不猜它是对的。
- 第二个探针补了 21 种类型：单独的 `unowned`、`unowned(unsafe)`、`weak`、300 个 case 的枚举、indirect 枚举、`InlineArray`、带 witness table 的协议值与 `any P.Type`、`AnyHashable` 等。**19 种与规则一致，另外 2 种不能给答案**：可选的 `unowned(unsafe)` 引用，编译器自相矛盾（见上）；带 witness table 的 `unowned` 协议值，两个字都写（前一个是 k，后一个是 1），规则表里没有这种形状。

## 提议方案

新增一个**取值求解器**，和现有的布局求解器并排：输入同样是类型的节点树，输出是上表那个形状——偏移、字节数、起点、个数。它对每种类型查叶子规则，对 struct、tuple、枚举按组合规则递归；大小和字段偏移一律问现有的布局求解器，不自己算。

它和布局求解器独立走一遍，算完把个数和布局求解器给的个数对一次，**不一致就返回「不知道」**。这拦得住叶子规则与类型不匹配；拦不住布局本身算错，因为字段偏移和挑哪个字段都取自布局求解器，所以真框架对账不能省。

在它之上给三样东西：

1. **第 k 个 extra inhabitant 的字节**：直接暴露求解器的答案。
2. **`Optional<T>` 的布局**：整体大小、包着的类型的布局，以及 `nil` 的编码。编码分两种：追加的 tag byte，或者借用 extra inhabitant。每种都分开给「判断时看哪几个字节」和「写 `nil` 时整个值写成什么」。整体大小算得出、取值算不出时，大小照给，编码标成未知并带原因；连大小都说不准的（下面「说不准的」里没有记录的几种），直接抛出原因，不给一个可疑的大小。
3. **枚举按 case 投影**：离线路径里借用 extra inhabitant 的 case 换成具体字节，和进程内那条路给出同样的结果。反编译器现有代码读的就是这个结构，几乎不用改。

命令行的建议：**不加新选项**。`--emit-enum-layout` 原本就承诺打印每个 case 的字节，补上缺的那部分即可，`dump` 与 `interface` 同时生效。没有这个选项时输出一字不变。

### 非目标

- **多 payload 枚举的取值**：见上，规则清楚但要按 bit 验证，单独做。
- **x86_64 与 32 位**：反编译器只读 arm64 / arm64e。x86_64 上照旧给大小与 tag byte 的位置，取值返回「不知道」；32 位镜像一律返回「不知道」，引擎按 8 字节算一个字，那里连大小都不对。
- **给每个可选字段打印 `nil` 的字节**：`dump` 会长很多，先看反编译器用下来的反馈。
- **判断一条比较指令是不是在判 `nil`**：寄存器和内存偏移怎么对应、优化器把比较改写成什么样，由反编译器负责。
- **改进程内那条路**：它已经是真值。

## 改动地图

有两条没合的分支要避开。体检修复分支正在改 `StaticTypeLayoutResolver.swift`、`Package.swift` 与 `ProjectEvolutionLog.md`，类型关系查询分支正在改 `Package.swift`、`AGENTS.md`、`Documentations/README.md`、`Documentations/Glossary.md` 与 `Documentations/Evolutions/README.md`。本提案不改 `Package.swift`，在 `StaticTypeLayoutResolver.swift` 里只改 struct 与 metatype 几处，不碰体检分支改的引用存储；文档里重叠的几个放到最后一步。

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/Analysis/SwiftLayout/FixedBytePattern.swift` · `FixedBytePattern`、`ExtraInhabitantError` | 新增 | 公开的结果类型与原因 | 两个查询共用 | 1 |
| `Sources/Analysis/SwiftLayout/ExtraInhabitantRun.swift` · `ExtraInhabitantRun` | 新增 | 内部类型：偏移、字节数、起点、个数，以及「第 k 个是哪些字节」 | 所有规则的共同形状 | 1 |
| `Sources/Analysis/SwiftLayout/ExtraInhabitantBridge.swift` · `StaticTypeLayoutResolver` 扩展 | 新增 | 取值求解器：叶子规则、组合规则、和布局的个数对账 | 与 `EnumLayoutBridge`、`ExistentialLayoutBridge` 同一种放法，不进正被改的主文件 | 1、3 |
| `Sources/Analysis/SwiftLayout/StoredFieldRecords.swift` · `StaticTypeLayoutResolver` 扩展 | 新增 | 回答之前先沿直接存着的东西走一遍：没有记录的拒绝，记成 `OpaquePointer` 的按两种读法各算一遍 | 这两种记录会让布局引擎不声不响地算错 | 1、2、4 |
| `Sources/Analysis/SwiftLayout/StaticLayoutCalculator+OptionalLayout.swift` · `StaticLayoutCalculator` 扩展、`StaticOptionalLayout` | 新增 | 公开入口 | 主文件已有五百行，新入口单独放 | 1、2 |
| `Sources/Analysis/SwiftLayout/EnumLayoutBridge.swift` · `enumCaseLayoutResult(of:in:environment:)` | 修改 | 借用 extra inhabitant 的 case 换成具体字节 | 离线与进程内给出同样的结果 | 4 |
| `Sources/Analysis/SwiftInspection/Transformer+EnumLayoutProjection.swift` · `CaseInput.init(_:)` | 修改 | 未解析时的说明改成「这个 payload 类型的取值算不出」，不再说离线都算不出 | 原句不再成立 | 4 |
| `Tests/SwiftLayoutTests/ExtraInhabitantVsRuntimeTests.swift` | 新增 | 和真的 value witness 逐字节对 | 见落地步骤 | 1、3 |
| `Tests/SwiftLayoutTests/OptionalLayoutTests.swift` | 新增 | `Optional` 的两组字节、反例、算不出的情形 | 同上 | 2 |
| `Sources/TestSupport/SwiftSectionFixtureSupport/InProcess/ExtraInhabitantWitness.swift`、`Tests/SwiftLayoutTests/Support/ExtraInhabitantFixture.swift` | 新增 | 用 `storeEnumTagSinglePayload` 取真值的测试工具；放在能用 C 桩的测试支持库里 | 两个套件共用 | 1 |
| `Tests/SwiftLayoutTests/StaticEnumCaseBytesTests.swift` | 新增 | 离线给 empty case 的字节与枚举自己的 value witness 写的相同 | 见落地步骤 | 4 |
| `ExistentialLayoutBridge.swift` · `existentialComposition(of:in:)`；`DependentMemberTypeBridge.swift` · `withAssociatedTypeWitness(forNode:_:)`；`EnumLayoutBridge.swift` · `singlePayload(of:in:environment:)` | 修改 | 从现有代码里各拆出一个能共用的函数 | 取值求解器要用同一份判断，不另抄 | 1、3 |
| `StaticTypeLayoutResolver.swift` · `metatypeLayout`、`structureLayout`；`GenericArgumentEnvironment.swift` · `substitutingForLayout(in:)`、`markingMetatypesThick(in:)` | 修改 | 布局本身的两处老错误：作泛型实参的 metatype 按指针算；struct 的整体布局记录在声明它的镜像里、或它带泛型实参时，原先查不到，现在照样采用 | 偏移取自布局，布局错了字节就跟着错，个数对账拦不住 | 1 |
| `Tests/SwiftLayoutTests/CrossImageStructLayoutTests.swift` | 新增 | 两个镜像各编一份，核对用到别家 struct 时的偏移与大小 | 见上一行 | 1 |
| `Tests/SwiftLayoutTests/ExtraInhabitantHostFrameworkTests.swift` | 新增 | 系统框架里全部非泛型 struct 与枚举，逐个和 value witness 对 | 检查点 C1 | 1、3 |
| `Documentations/Internal/RuntimeEnumCaseProjection.md` | 修改 | 离线那一半已做，写规则表与出处 | 原文记着是后续工作 | 5 |
| `Documentations/Internal/Modules/SwiftLayout.md`、`Modules/SwiftLayout/StaticLayoutCalculator.md`、`Modules/SwiftInspection/EnumLayoutCalculator.md` | 修改 | 新入口、新文件、未解析的新含义 | 模块参考与代码同步 | 5 |
| `Documentations/SwiftEnumLayout.md`、`SwiftEnumLayout_zh.md` | 修改 | 离线也有具体字节；struct 借哪个字段的规则 | 公开文档 | 5 |
| `AgentPlugins/swift-section/skills/swift-section-cli/SKILL.md` | 修改 | 枚举注释里什么时候仍是未知 | 输出变了，skill 同批更新 | 5 |
| `Documentations/Internal/ProjectEvolutionLog.md`、`Documentations/Evolutions/README.md`、`Documentations/README.md`、`Documentations/Glossary.md`、`Changelogs/<version>.md` | 修改 | 账本、索引、术语（extra inhabitant、provider field）、更新说明 | 落地时一起 | 5 |

## 架构图

改了什么：

```text
SwiftLayout
  StaticLayoutCalculator
    typeLayout(…)                       -> StaticTypeLayout
    enumCaseLayoutResult(…)             -> LayoutResult
+   optionalLayout(forWrappedTypeNode:) -> StaticOptionalLayout
+   extraInhabitantPattern(at:ofTypeNode:) -> FixedBytePattern
  StaticTypeLayoutResolver
    layout(forTypeNode:in:)                          size, stride, count
    EnumLayoutBridge
~     enumCaseLayoutResult(of:in:environment:)       fills exact bytes
    ExistentialLayoutBridge
+   ExtraInhabitantBridge
+     extraInhabitantRun(forTypeNode:in:)            offset, width, first value, count
+   StoredFieldRecords
+     opaquePointerFields(storedIn:in:)              walks what is stored inline, refuses the unrecorded
+     answer(readingOpaquePointerFields:…)           both readings have to agree
~   structureLayout, metatypeLayout                  two wrong layouts corrected
+ ExtraInhabitantRun
+ FixedBytePattern
```

问一次 `String?`：

```text
optionalLayout(forWrappedTypeNode: String)
├─ layout(forTypeNode: String)              size 16, count 0x7FFFFFFF
├─ extraInhabitantRun(forTypeNode: String)
│    └─ leaf rule                           offset 8, width 8, first 0, count 0x7FFFFFFF
├─ counts agree?  ── no ──> noneEncoding = .unresolved(.countMismatch)
└─ yes, index 0
     ├─ testedNonePattern   bytes[8..<16] = 0      bytes[0..<8] ignored
     └─ storedNoneBytes     16 bytes, all 0
```

一个 struct 怎么挑字段：

```text
struct { flag: Bool; text: String; object: SomeClass }

field    offset  count        candidate?
flag     0       254          254 > 0            -> best = flag
text     8       0x7FFFFFFF   0x7FFFFFFF > 254   -> best = text
object   24      0x7FFFFFFF   not greater        -> keep text

run(String) = offset 8  ──shift by field offset 8──>  offset 16
```

## 界面原型图

无——不涉及界面。

## 详细设计

调用点：

```swift
let calculator = try StaticLayoutCalculator(machO: image)

// Is `cbz x1` after a call returning `String?` a test for nil?
let optional = try calculator.optionalLayout(forWrappedTypeNode: stringNode)
optional.layout.size                                  // 16
optional.testedNonePattern?.bytes.map(\.offset)       // 8 ... 15: the first word is not looked at
optional.testedNonePattern?.bytes.first?.value        // 0x00

// A field record spells the whole `Bool?`. 0 is `false` there, `nil` is 2.
try calculator.optionalLayout(forMangledTypeName: fieldTypeName)?.storedNoneBytes  // [0x02]
```

公开类型与入口：

```swift
/// The bits of a value a pattern fixes: which bytes, what they hold, and which
/// bits of each count.
public struct FixedBytePattern: Sendable, Hashable {
    public struct FixedByte: Sendable, Hashable {
        public let offset: Int
        public let value: UInt8
        public let bitMask: UInt8
    }

    /// The fixed bytes, by ascending offset. The pattern says nothing about a
    /// byte that is not listed.
    public let bytes: [FixedByte]
}

/// Why the bytes of an extra inhabitant are not known.
public enum ExtraInhabitantError: Error, Sendable, Hashable {
    case layoutUnknown(LayoutUnknownReason)
    case indexOutOfRange(count: Int)
    case unsupportedArchitecture
    case multiPayloadEnum(qualifiedTypeName: String)
    case importedType(qualifiedTypeName: String)
    case missingFieldDescriptor(qualifiedTypeName: String)
    case unrecordedStorage(qualifiedTypeName: String)
    case ambiguousOpaquePointer(fields: [String])
    case unsupportedTypeKind(nodeKindName: String)
    case countMismatch(derivedCount: Int, layoutCount: Int)
    case unreadableRecord(description: String)
}

/// The layout of `Optional<Wrapped>` and how it spells `nil`.
public struct StaticOptionalLayout: Sendable, Hashable {
    public enum NoneEncoding: Sendable, Hashable {
        /// A tag byte follows the wrapped value, 1 for `nil` and 0 otherwise.
        case tagByte(offset: Int)
        case extraInhabitant(FixedBytePattern)
        case unresolved(ExtraInhabitantError)
    }

    public let layout: StaticTypeLayout
    public let wrappedLayout: StaticTypeLayout
    public let noneEncoding: NoneEncoding

    /// The bytes compiled code looks at to tell `nil` from a value. A value
    /// other than `nil` never holds them.
    public var testedNonePattern: FixedBytePattern? { get }

    /// Every byte of the value after code that knows its layout stored `nil`.
    public var storedNoneBytes: [UInt8]? { get }
}

extension StaticLayoutCalculator {
    /// `wrappedTypeNode` is the type inside the `Optional`.
    public func optionalLayout(
        forWrappedTypeNode wrappedTypeNode: Node,
        inContextOfDescriptor contextDescriptor: TypeContextDescriptorWrapper? = nil,
        genericArgumentBinding binding: GenericArgumentBinding? = nil
    ) throws(ExtraInhabitantError) -> StaticOptionalLayout

    /// `mangledTypeName` names the `Optional` itself; `nil` when it names
    /// something else.
    public func optionalLayout(
        forMangledTypeName mangledTypeName: MangledName,
        inContextOfDescriptor contextDescriptor: TypeContextDescriptorWrapper? = nil,
        genericArgumentBinding binding: GenericArgumentBinding? = nil
    ) throws(ExtraInhabitantError) -> StaticOptionalLayout?

    /// The extra inhabitants of a type are consecutive little-endian integers in
    /// the same bytes: number `index` is number 0 plus `index`.
    public func extraInhabitantPattern(
        at index: Int,
        ofTypeNode typeNode: Node,
        inContextOfDescriptor contextDescriptor: TypeContextDescriptorWrapper? = nil,
        genericArgumentBinding binding: GenericArgumentBinding? = nil
    ) throws(ExtraInhabitantError) -> FixedBytePattern
}
```

内部的共同形状与对账：

```swift
/// Consecutive extra inhabitants of a type: number `index` is the little-endian
/// integer `firstValue + index`, `byteCount` bytes wide, at `byteOffset`.
struct ExtraInhabitantRun: Hashable {
    var byteOffset: Int
    var byteCount: Int
    var firstValue: UInt64
    var count: Int

    /// What a single-payload enum leaves after `emptyCaseCount` empty cases took theirs.
    func droppingFirst(_ emptyCaseCount: Int) -> ExtraInhabitantRun
    func shifted(byFieldOffset fieldOffset: Int) -> ExtraInhabitantRun
    func pattern(at index: Int) -> FixedBytePattern
}

extension StaticTypeLayoutResolver {
    /// `nil` for a type without extra inhabitants.
    func extraInhabitantRun(forTypeNode typeNode: Node, in image: ImageReference<MachO>) throws -> ExtraInhabitantRun?
}
```

- 挑字段只比个数，用布局求解器给的 `extraInhabitantCount`；只有被挑中的字段才需要求取值。所以别的字段里有多 payload 枚举不碍事，被挑中的恰好是它才返回「不知道」。
- 从 C 导入的 struct 用 `hasForeignMetadataInitialization` 认；带 `@_alignment` 的原生 struct 也有整体布局记录，但它有完整的字段记录，照常按字段算。
- `Optional<T>` 的个数为 0 时根本不问取值求解器，所以 `@objc` 枚举、从 C 导入且没有 extra inhabitant 的 struct 都能直接答 tag byte。这条路不涉及指针规则，不受架构限制。
- 枚举投影把求出的字节与追加的 tag byte（为 0）合起来交给现有的 `applyingExactCasePatterns(_:)`，`EnumCaseProjection` 不改。

`--emit-enum-layout` 改前与改后（`SwiftFixture.Enums.SinglePayloadEnumTest`，payload 是 `String`）：

```text
  // Case 1 (0x01) `none` — empty case #0
  //   encoding: stored as the payload's extra-inhabitant pattern #0 (an invalid payload bit pattern)
- //   note: the exact bytes depend on the payload type's extra-inhabitant scheme and were not resolved offline (the in-process runtime path resolves them)
- //   fixed bytes: not computed
+ //   fixed bytes: bytes[0x8..<0x10] = 0x0
+ //       offset 0x08 = 0x00 (0b00000000)
+ //       … one line for each of the eight bytes
  case none
```

## 影响

### 源码兼容性（source compatibility）

**公开接口只增不改**。既有输出有两类会变，都是把算错的改对：metatype 作泛型实参的字段（`Pair<Int.Type>` 原来少算 8 个字节）；以及大小要看整体布局记录、而记录原先没查到的 struct，它本身与后面字段的偏移都会变——声明在别的镜像里或带泛型实参的 `@_alignment`、`@_rawLayout` struct，和作为别的镜像里泛型类型实参的 C struct。`EnumCaseProjection.PatternResolution` 不加也不减 case；离线结果里原来是 `.unresolvedExtraInhabitant` 的，现在多半是 `.exactBytes`，两种本来就都要处理。

### 下游影响

- **swift-decompiler**：第三批用新入口；它读 `EnumCaseProjection` 的现有代码不用改，升级后直接多出具体字节。
- **RuntimeViewer**：离线读取时枚举注释从「not computed」变成具体字节，不用改代码。
- **swift-disassembler**、**MachOKitUI**：不受影响。

### 文档与示例（条件项）

更新说明写一句：离线读取时，`--emit-enum-layout` 会给出借用 payload 空闲取值的 case 的具体字节。

## 落地步骤

前提：体检修复分支先合进 `next`。它改了 `unowned` 可选引用的 extra inhabitant 个数（`unowned var x: SomeClass?` 从 1 改成 0），struct 挑哪个字段会跟着变，先做会算错。

**怎么避免自己对自己。** 真值一律来自编译器和运行时，不来自本库的公式：

- **甲**：对类型 `T` 调它自己的 `storeEnumTagSinglePayload` 写第 k 个，在全 0 和全 1 两块内存上各写一次，两边一致的字节就是写入的字节。静态答案的字节集合与值必须**完全相同**，多一个少一个都算错。
- **乙**：现场用 `swiftc` 编一个夹具，导出「返回 `nil` 字面量的整段字节」的函数。这条走的是编译器自己的常量路径，和甲是两份独立的实现，用来核对「写 `nil` 时整个值写成什么」。两份都要留：可选的 `unowned(unsafe)` 引用就是靠它们互相对不上才发现的；以后再有不一致，测试会红，该类型改成返回「不知道」。
- 同一个夹具分别经 `MachOFile` 与 `MachOImage` 问一遍，答案必须相同。
- 每个套件都断言「至少答出多少个」和「这几种点名的类型必须答出」，防止全返回「不知道」也算通过。

1. **第 k 个 extra inhabitant 的字节：叶子、struct、单 payload 枚举** —— 改动地图标 1 的行
   - 依赖：体检修复分支已合入
   - 行为：
     - `Bool` 从 2 起，最后一个是 255
     - 三个 case 的枚举从 3 起；case 超过 256 个时取两个字节
     - 类引用、`Array`、`Dictionary`、`Set` 的第 0 个是 8 字节的 0，第 1 个是 1
     - `String` 只固定后 8 个字节
     - struct 借个数最多的字段，平手取最前面的
     - 单 payload 枚举剩下的从用掉的之后接着数
     - 泛型 struct 按代入的实参算；实参没代全时报布局未知
     - 多 payload 枚举、从 C 导入的类型、没有 field descriptor 的枚举、x86_64 镜像各报各的原因
     - 序号越界报 `indexOutOfRange`
   - 验收：`swift test --filter ExtraInhabitantVsRuntimeTests --skip IntegrationTests` → 退出码 0；夹具里每个类型对 k = 0、1、2 和最后一个逐字节与甲相同，点名的类型全部答出
   - 证据：已通过。`SwiftLayoutTests` 整个目标 199 条退出码 0；`ExtraInhabitantVsRuntimeTests` 里 56 种类型（含 metatype 作实参、参数包、关联类型）k = 0、1、2 与最后一个逐字节与甲相同，文件与已加载镜像各一遍

2. **`Optional<T>` 的布局** —— 改动地图标 2 的行
   - 依赖：步骤 1
   - 行为：
     - `Int?` 用偏移 8 的 tag byte；判断只看它，写 `nil` 时前 8 个字节写 0
     - `String?` 判断只看后 8 个字节，写 `nil` 时 16 个字节全是 0
     - `URL?` 判断只看前 8 个字节；别的模块写 `nil` 时只写这 8 个，测试按这一条断言，不要求整段相同
     - `Bool?` 的 `nil` 是 2，`Bool??` 外层的是 3，0 都不是 `nil`
     - `Void?` 是一个字节，`nil` 是 1
     - 大小知道而取值不知道时，照给大小，编码标未知并带原因
     - 里面任何一层的存储没有记录时，连大小都说不准，直接抛出原因，写明是哪个类型
     - 记成 `OpaquePointer` 的字段两种读法给出不同答案时，抛出原因并列出字段
     - 存着自己的畸形类型报循环，不会耗尽栈
     - 用到别的镜像里带 `@_alignment`、`@_rawLayout` 的 struct 时，大小与偏移和编译器一致，带泛型实参的也一样
     - 先问过 `Outer<Int>.Inner`，不影响 `Outer<别的实参>.Inner` 的答案
     - `InlineArray<0, …>` 不存元素，走 tag byte
     - 32 位镜像报不支持的架构
   - 验收：`swift test --filter OptionalLayoutTests --skip IntegrationTests` → 退出码 0；写入的整段字节与乙逐字节相同，大小与 `MemoryLayout<T?>.size` 相同
   - 证据：已通过。`OptionalLayoutTests` 里 65 种类型写入的整段字节与乙相同，大小与 `MemoryLayout<T?>.size` 相同；`CrossImageStructLayoutTests`、`ForeignReferenceLayoutTests` 用另编的库核对用到别的镜像与 C++ 引用时的情形

3. **其余的指针类型** —— `ExtraInhabitantBridge.swift` 的叶子表
   - 依赖：步骤 1
   - 行为：
     - 函数值只固定前 8 个字节
     - `any P` 与 `Any` 固定偏移 24 的 8 个字节
     - 只能装类的协议值、`any Error`、`any P.Type`、带存储的 metatype 固定前 8 个字节
     - unsafe 指针与 `unowned` 引用只有第 0 个
     - tuple 与 struct 同一条规则；`InlineArray` 看第一个元素
     - `weak` 与可选的 `unowned` 类引用一个都没有，外层 `Optional` 走 tag byte
     - 可选的 `unowned(unsafe)` 引用、带 witness table 的 `weak` / `unowned` 协议值报不支持
   - 验收：同步骤 1 的命令，新增的类型逐字节与甲相同
   - 证据：已通过，同步骤 1 的命令

C1. **检查点：真实框架上没有一个答错** —— 依赖：步骤 2、3
   - 验收一：在进程内把 `libswiftCore`、Foundation、SwiftUICore 的全部非泛型 struct 与枚举过一遍，k = 0、1 与甲对 → 答错 0 个，并记下答出多少、不知道多少、各自的原因；前两个框架留在测试套件里，SwiftUICore 只跑一次记数
   - 验收二：对 macOS 26.6 cache 里「动机」表格的六个类型各问一次 → `Color?`、`PlatformItemList?`、`AnySource?` 看前 8 个字节比 0，`String?` 看后 8 个字节比 0，`AnyHashable?` 看偏移 24 起的 8 个字节比 0，`CGFloat?` 看偏移 8 比 1，与表中指令一致
   - 证据：验收一通过：libswiftCore 答 144 个、Foundation 1060 个、SwiftUICore 2927 个，**答错 0 个**；不答的绝大多数是多 payload 枚举与 C 导入类型。验收二通过：macOS 26.6 cache 里 `Color?`、`PlatformItemList?`、`AnySource?`（29 字节）看前 8 个字节比 0，`String?` 看偏移 8 起的 8 个字节比 0，`AnyHashable?` 看偏移 24 起的 8 个字节比 0，`CGFloat?` 看偏移 8 比 1，与表中指令一致

4. **枚举注释给出具体字节** —— 改动地图标 4 的行
   - 依赖：步骤 1、3
   - 行为：
     - 离线读到的单 payload 枚举，借用 extra inhabitant 的 case 有具体字节
     - 与进程内读同一个枚举的字节相同
     - payload 的存储没有记录、或两种读法不一致时，整个投影不给
     - 仍算不出的 case 保留原来的写法，说明改成「这个 payload 类型的取值算不出」
     - 不带 `--emit-enum-layout` 时输出一字不变
   - 验收：`swift-section dump <SwiftFixture> --emit-enum-layout` → 现在的 6 处「not computed」（payload 分别是 `String`、struct 和 indirect 的三个枚举）全部变成具体字节；渲染 A/B 验证（默认选项）逐字节相同；带上 `--emit-enum-layout` 再比一次，差异只有「未解析 → 具体字节」这一类
   - 证据：已通过。`not computed` 夹具 6 处、Foundation 27 处、SwiftUICore 69 处，全部变成具体字节，剩 0 处。14 组输出对比：默认选项、字段偏移、类型布局都逐字节相同；带 `--emit-enum-layout` 的差异只有「未解析 → 具体字节」这一类

5. **文档、skill 与更新说明** —— 改动地图标 5 的行
   - 依赖：步骤 4
   - 行为：无代码
   - 验收：`swift-section dump --help` 里每个 skill 提到的选项仍存在；文档的规则表逐行对得上 `ExtraInhabitantBridge.swift`
   - 证据：已通过。插件 skill 里写到的 64 个完整选项都还在 `--help` 里；「取值规则」表与 `ExtraInhabitantBridge.swift` 的叶子规则逐行对过，一致

## 实测结果

- **最终验证**：Ultra，macOS 27.2，Xcode 27.2（Swift 6.4.2），debug。与最新的 `next` 和同期的字段地址修复合到一起后，全量 `swift test --skip IntegrationTests` 2,842 条全过；再合上找回约束 extension 成员的那一批之后，在 `next` 上又跑一遍，2,862 条全过。
- **系统框架对账**：macOS 27.2 上三个框架的全部非泛型 struct 与枚举，k = 0、1：答出 4,131 个，与 value witness 不符的 0 个。不答的 806 个：多 payload 枚举 709、C 导入类型 77、没有规则的类型 14、`OpaquePointer` 字段两种读法不一致 6。
- **输出变化**：对比前后的 `swift-section`（夹具、macOS 26.6 的 Foundation 与 SwiftUICore）：默认输出不变；`--emit-enum-layout` 里 102 处「not computed」全部有了具体字节。
- **审查查出的错误答案**：三轮审查与其后的一次复审在实现里找到 9 种会给出具体但错误的字节的情形，都先写出会失败的测试再修：泛型实参里的 metatype、没有记录的存储（直接与嵌套）、别的镜像与带实参的固定布局 struct、按父类型实参混用的缓存、`Builtin.Borrow`、C++ 引用、payload 存储没有记录的枚举投影、自己有布局记录的枚举（字节仍取自 payload）、没有字段名的镜像里两个 `OpaquePointer` 字段被数成一个。
- **没做的**：渲染 A/B 的整套脚本（模拟器 runtime、进程内两条读取路径）没有跑，只比了命令行读夹具与 dyld cache 的输出。

## 后续项

- **多 payload 枚举的取值**：规则在 `GenEnum.cpp:5850`，spare bit 掩码 `__swift5_mpenum` 里有；届时 `FixedByte.bitMask` 会出现不是 `0xFF` 的值，接口不用改；但它的取值不是连续整数，`extraInhabitantPattern(at:)` 文档里「第 k 个是起点加 k」那句要跟着改。等反编译器碰到真实例子再做。
- **x86_64**：类引用那一行的步长改成 2 即可，等有人要。
- **给可选字段打印 `nil` 的字节**：等反编译器用下来觉得有用，再加进 `--emit-type-layout`。
- **没有 field descriptor 的 struct，字段照样会被读**：用 `-disable-reflection-metadata` 编的镜像里，描述符的 field descriptor 是空指针，`fieldDescriptor(in:)` 会把描述符自己的字节当成记录读。新接口已经拒绝这种类型；布局引擎其余的入口 2026-12-28 起也报不知道（`.fieldRecordsUnavailable`）；`dump` 等别处的读取是老问题，另行处理。
- **只有不可复制类型的镜像，一个类型都读不出**：编译器把 `~Copyable` 类型的记录放进 `__swift5_types2`，而读取类型列表时先要求有 `__swift5_types`，没有就抛 `sectionNotFound`，两个节都不读了（`MachOFile+Swift.swift:50`、`MachOImage+Swift.swift:50`）。老问题，写测试时遇到；已另行修好，随 0.30.0 发版。
- **重名的私有类型会用错布局记录**：剥掉符号的镜像里，两个文件各有一个同名私有类型、其中一个有整体布局记录时，另一个也会用上那条记录。新接口已经拒绝重名的类型；`typeLayout` 与 `fieldLayout` 对非泛型 struct 和枚举仍会这样，是老问题，没有见到真实例子。
- **编译器缺陷存档：可选的 `unowned(unsafe)` 引用**：Swift 6.4.2（Xcode 27.2，arm64，`-Onone`）上，泛型代码写出的 `nil` 会被具体类型的代码当成「有值」。这里只存复现与依据，没有对外提交；要不要给 Swift 提 issue 由用户以后决定。

  ```swift
  final class Referent {}
  struct Holder { unowned(unsafe) var reference: Referent? }

  @inline(never)
  func makeNone<Value>(_: Value.Type) -> Value? { nil }

  let none = makeNone(Holder.self)
  print(none == nil ? "nil" : "a Holder")
  extension Holder: Equatable {
      static func == (left: Holder, right: Holder) -> Bool { left.reference === right.reference }
  }
  withUnsafeBytes(of: none) { print("generic nil:", Array($0)) }
  withUnsafeBytes(of: Holder?.none) { print("literal nil:", Array($0)) }
  ```

  第一行应当打印 `nil`，实际输出是：

  ```text
  a Holder
  generic nil: [0, 0, 0, 0, 0, 0, 0, 0]
  literal nil: [1, 0, 0, 0, 0, 0, 0, 0]
  ```

  依据是 `lib/IRGen/GenHeap.cpp`（`swift-6.4.0-RELEASE`）里同一个类型的三个函数：`getFixedExtraInhabitantValue`（`:252`）取的是 `index + IsOptional`，而 `getExtraInhabitantIndex`（`:257`）与 `storeExtraInhabitant`（`:262`）直接用 `index`，差的正好是 1。具体类型的代码走第一个，value witness 走后两个。引用自己是 `nil` 的 `Holder` 也写作 0，所以泛型代码写出的 `nil` 与它无法区分。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-26 | Created as Draft | swift-decompiler 需要判断一次比较是不是在判 `nil`；用户提出由本库提供，接口形状待批准 |
| 2026-12-26 | 取值求解器独立于布局求解器，算完对个数 | 否了「给 `StaticTypeLayout` 加取值字段」：那要改正被体检分支修改的主文件，每个构造处都得填，填错也看不出来 |
| 2026-12-26 | 判断与写入的字节分开给 | 反编译器两种用法都有；`String?` 只比第二个字，写的时候却写满 16 个字节 |
| 2026-12-26 | 入口收 `Node`，字节沿用「偏移到字节」的字典 | 反编译器建索引时手上就是 `Node`，现有代码读的就是 `EnumCaseProjection` 的这种写法 |
| 2026-12-26 | 只在 arm64 / arm64e 上给取值 | 反编译器只读这两种；x86_64 的指针规则不同，不给没验证过的答案 |
| 2026-12-26 | 命令行不加新选项 | `--emit-enum-layout` 原本就承诺这些字节 |
| 2026-12-26 | 可选工序：每步带验收，没做独立方案对比 | 验收方式由提出需求的一方点名要求 |
| 2026-12-26 | 可选的 `unowned(unsafe)` 引用返回「不知道」 | 实测编译器的常量路径与 value witness 对不上（1 与 0），没有唯一正确的答案 |
| 2026-12-26 | 用户批准，开始实现 | 选「做，常见的都带上」：步骤 3 一起做，命令行不加新选项；每步带验收，在当前会话里做 |
| 2026-12-26 | 按名字查的入口收 `Optional` 本身，两个入口都带上下文描述符 | 使用方提出：字段记录里存的就是 `X?`，剥不掉外层；`Element?` 要靠声明它的类型才知道是引用。否了 `forWrappedMangledTypeName` |
| 2026-12-26 | `FixedBytePattern` 改成按偏移排好的字节数组，每个字节自带掩码；入口写成 `throws(ExtraInhabitantError)` | 使用方提出：以后加多 payload 枚举时含义不用变；原因与 `.unresolved` 是同一个类型，不必再转 |
| 2026-12-26 | 测试都在本机跑，不发到公司那台 | 发过去要先推功能分支，会把 `next` 上还没推送的提交一起公开 |
| 2026-12-26 | 泛型实参里的 metatype 在布局里标成 thick | 审查发现的老错误：`Pair<Int.Type>` 少算 8 个字节，会让新接口给出错误字节；不修就只能对所有带 metatype 实参的类型不答 |
| 2026-12-26 | 没有记录的存储按「藏在里面也算」拒绝，不只看最外层 | 第二轮审查指出 `Optional<Atomic<Int>>` 再套一层会得到具体而错误的 tag 位置；答错比不答严重 |
| 2026-12-26 | 别的镜像里带布局属性的 struct 改用声明方的记录 | 同一轮审查指出的老错误：`@_alignment(16)` 的字段会让后面的偏移都偏小，枚举那边早就这样查 |
| 2026-12-26 | `Builtin.Borrow` 一律返回「不知道」 | 借用占一个指针还是整个值，取决于记录里没有的属性；`Ref` 刚随 Swift 6.4 出现，不值得为它猜 |
| 2026-12-26 | 大小说不准的类型直接抛错，不再给「大小加未知编码」 | 第三轮审查指出 `.unresolved` 的文档承诺大小是对的，而没有记录的存储恰恰是大小不对 |
| 2026-12-26 | 记成 `OpaquePointer` 的字段两种读法一致才回答 | 同一轮审查指出 C++ foreign reference 的记录与它一样；一律拒绝会让只包着一个指针的常见 struct 也没有答案 |
| 2026-12-27 | 实现完成，三轮审查处理完，待用户看过后收尾 | 第三轮审查之后的修复没有再复审，靠复现测试与全量测试把关 |
| 2026-12-27 | 第三轮审查之后的修复又复审一次，按结果再改 | 复审找到两种仍会答错的情形；字段改按记录的位置区分，有布局记录的枚举只要还有一个 payload 就照查 |
| 2026-12-27 | 状态改为 Implemented，编号取 0125 | 用户看过后收尾，代码已随 `next` 推送。不另写使用指南：两个入口的用法与不答的情形写在文档注释和 StaticLayoutCalculator.md；没有新术语，extra inhabitant 是编译器自己的叫法，各文档首次出现处都解释过 |
