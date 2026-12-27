# Runtime Enum Case Projection —— 基于 value witness 的枚举 case 内存图样投影

日期：2026-07-18
状态：已合入
影响模块：`SwiftInspection`（`RuntimeEnumCaseProjector` 新增、`EnumLayoutCalculator` 模型与渲染重构）、`SwiftDeclarationRendering`（`RuntimeFieldLayoutBackend` 接线）、`SwiftLayout`（`EnumLayoutBridge` 附加 case 名）

## 动机：一个真实的用户反馈

用户反馈 `SwiftUI.Text.Style.LineStyle` 的 Enum Layout 注释不对。该枚举形如：

```swift
package enum LineStyle {
    case implicit
    case explicit(Text.LineStyle)   // Text.LineStyle: { nsUnderlineStyleValue: Int, color: Color? }，16 字节
    case `default`
}
```

真实布局（用户反馈的版本，已逐字节验证正确）：

```
+0x8 的 8 字节字 = 0 或其他合法指针 → explicit（payload 有效）
+0x8 的 8 字节字 = 1               → implicit
+0x8 的 8 字节字 = 2               → default
```

原因链（对照 Swift 官方源码）：

1. `Text.LineStyle` 是 struct，struct 的 extra inhabitant（XI）取自「XI 最多的字段」
   （`Enum.cpp: findXIElement` / `swift_initStructMetadata`）——即 offset 0x8 处的 `Color?`。
2. `Color` 包一个 `AnyColorBox` 类引用；Darwin 64 位上 `LeastValidPointerValue = 0x100000000`
   （`shims/System.h`），堆指针的 XI #i 就是把整数 i 直接写成指针值
   （`Metadata.h: swift_storeHeapObjectExtraInhabitant`），数量饱和到 `INT_MAX`。
3. `Optional` 的 `nil` 消耗 XI #0（值 0），其余 XI 依次后移一位。
4. 单 payload 枚举的空 case i 存为 payload 的 XI #i
   （`EnumImpl.h: storeEnumTagSinglePayloadImpl`，`whichCase = i + 1` 走 `storeExtraInhabitantTag`）。
   于是 `implicit` → 字 = 1，`default` → 字 = 2，而全 0 反而是
   `explicit(.init(nsUnderlineStyleValue: [], color: nil))` 的合法编码。

## 旧实现的 bug

数值层面（策略选择、tag 计数、XI 计数）都是对的，错在**空 case 的内存图样投影**：

- `RuntimeFieldLayoutBackend.computeEnumLayout` 调 `calculateSinglePayload` 时只传 XI **个数**
  （来自 VWT，本身正确），不传任何图样信息。
- 旧 `calculateSinglePayload` 对 XI 空 case 用「`~index` scatter 进 spareBitMask」凭空捏造图样；
  mask 为空时 `memoryChanges` 为空，渲染成 **"(No bits set / Zero)"** ——两个空 case 无法区分，
  且与事实相反（全 0 其实选中的是 payload case）。
- 即使传了 spare bytes，`~index` scatter 对指针型 XI 也是错的：指针 XI 是「低无效地址上的小整数值」，
  不是 spare-bit 图样。根本问题是：**任何只知道 XI 个数的公式都推不出 XI 的具体字节** ——
  那是 payload 类型自己的语义（类引用的低地址、`String` 的 `_StringObject` 保留判别模式、
  嵌套 payload 逐层递归组合）。

## 新设计

### 1. `RuntimeEnumCaseProjector`（SwiftInspection，新增）

在进程内直接驱动枚举自己的 value witness，不再预测：

- 每个 case tag 各做两次注入：一块全 `0x00`、一块全 `0xFF` 的 scratch buffer 上调
  `destructiveInjectEnumTag(buffer, tag)`；注入后两块 buffer **一致的字节**就是该 case 的固定判别字节
  （witness 确定性写入），不一致的字节是 payload 存储/padding（witness 未触碰）。
- 空 case 用 `getEnumTag` 从零化 buffer 读回校验 round-trip；对不上就整体放弃、退回公式图样。
  （payload case 不能这样校验：注入不写 payload，残留的零字节可能恰好是某个空 case 的图样，
  例如非 Optional 类引用的空指针。）
- 空 case 的注入只写 tag 机制（XI 图样按定义是**非法** payload 值，不会产生真实对象引用），
  buffer 无需 destroy。
- 双基线 diff 假设注入是**纯写入**：单 payload 策略成立（XI 存储与 extra tag 存储都是 plain store）；
  多 payload spare-bits 策略的注入是 OR 进 spare bits，**不适用**本投影器——它的图样本来就从
  `__swift5_mpenum` 的 mask 精确得出，无需投影。
- arm64e（ptrauth）上 VWT 函数指针带签名（IA key + address diversity + 每 slot 独立
  discriminator，如 `getEnumTag` = `0xa3b5`、`destructiveInjectEnumTag` = `0xb2e4`），直接
  `@convention(c)` 调用会 fault：witness 调用**全平台统一**经 `MachOSwiftSectionC` 的
  `swift_section_vwt_getEnumTag` / `swift_section_vwt_destructiveInjectEnumTag` stub——其
  `EnumValueWitnessTable` C 结构体成员带 `__ptrauth_swift_value_witness_function_pointer`
  限定符（非 arm64e 下 `VWT_FP` 宏展开为空），clang 在调用点自动 auth 验签（与 runtime
  自身调用 witness 的方式一致，被篡改的指针会 fault 而非被执行；clang importer 不导入带
  ptrauth 限定符的成员，故 Swift 侧必须经 stub）。统一走 stub 使 host 测试套件日常覆盖
  同一调用路径（stub 参数顺序、C 结构体布局与表内存布局的一致性），测试覆盖不到的只剩
  ptrauth auth 指令本身。初版曾用 `#if _ptrauth(_arm64e)` 整体降级返回 nil，2026-07-22 起改为经 stub 全平台可用。
- **指向表本身的指针**（metadata 前一字长的 VWT 槽）在 arm64e 下同样带签名（`__ptrauth_swift_value_witness_table`：asda key、address diversity、discriminator 0x2E3F），2026-07-22 接 stub 时漏掉了它：裸读后直接解引用，在真 arm64e 进程必崩（RV 注入 App Store arm64e 二进制导出 interface 的真实崩溃报告 + 本地探针双重复现）。2026-08-09（提案 0004）起读出槽值后先经 `stripPointerTags()` strip（`PointerProtocol.resolve()` / `InProcessContext` 每次进程内解引用都在走的 VA 掩码惯用法），后续解引用与两个 stub 调用一律用 strip 后指针——stub 槽位限定符是 address diversity 的，discriminator 由槽位真实地址 blend 计算，表指针带 tag 位时槽位地址本身就是错的，所以 strip 必须发生在一切使用之前。
- **失实记录修正（2026-08-09，提案 0004）**：2026-07-23 曾记录「在开启 `-arm64e_preview_abi` boot-arg 的宿主上，`swift test --triple arm64e-apple-macosx --skip IntegrationTests` 全量 1253 个测试以 arm64e 进程跑通，auth 行为得到运行时验证」。该验证**真实运行过但无效**：`swift test` 的测试进程虽为 arm64e 产物（runner 是 `Mach-O 64-bit bundle arm64e`，Swift Testing 报 `Target Platform: arm64e-apple-macos14.0`），但其内 auth fixup 以 strip 形式应用、PAC 不生效——VWT 槽读出来是裸指针，签名类 bug 在其中恒过。上一条那个必崩的表指针裸读正是在这份「全绿」下存活的。任何「测试以 arm64e 跑过」形式的签名类验证都是安慰剂；要验证签名行为必须 spawn 正常 arm64e 子进程（见下方「验证」节）。

### 2. `EnumLayoutCalculator` 模型与渲染重构

`EnumCaseProjection` 增加字段：

- `declaredName: String?` —— 源码级 case 名（从 field records 读，payload 在前、空 case 在后，
  与 tag 序一致）；
- `isPayloadCase: Bool`；
- `patternResolution: PatternResolution` —— `.exactBytes`（`memoryChanges` 权威）或
  `.unresolvedExtraInhabitant(extraInhabitantIndex:)`（只知道是 payload 的第 i 个 XI 图样，
  具体字节未解析）；
- `encodingExplanation: String` —— 由构建投影的策略拼出的「这个 case 怎么编码」的整句说明
  （spare-bit tag 值、XI 图样序号、溢出 tag/索引、payload 范围），因为只有策略本身知道全部上下文。

`calculateSinglePayload` 移除 `spareBytes`/`spareBytesOffset` 参数与 scatter 捏造路径
（实际调用方从未传过）；XI 空 case 诚实标注为 `.unresolvedExtraInhabitant`；payload case 与
XI case 在存在 extra tag 字节时携带「tag 字节 = 0」这一确切约束（`EnumImpl.h:156-160`）。

### 默认渲染：信息拉满，裁剪交给 Transformer

设计取向（用户反馈）：库的**默认**渲染要尽量详尽，因为消费方（如 RuntimeViewer）可以通过
`enumLayoutCaseTransformer` / `enumLayoutTransformer` 自行挑字段、裁成更短的形式；默认给得少反而
逼每个消费方各自重造。于是 `EnumCaseProjection.description(indent:prefix:)` 输出多行块：

```
Case 1 (0x01) `implicit` — empty case #0
  encoding: stored as the payload's extra-inhabitant pattern #0 (an invalid payload bit pattern)
  note: the exact bytes depend on the payload type's extra-inhabitant scheme, which is not known for this payload offline (the in-process runtime path resolves them)
  fixed bytes: not computed
```

runtime 精确路径下则是：

```
Case 1 (0x01) `implicit` — empty case #0
  encoding: stored as the payload's extra-inhabitant pattern #0 (an invalid payload bit pattern)
  fixed bytes: bytes[0x8..<0x10] = 0x1
    offset 0x08 = 0x01 (0b00000001)
    offset 0x09 = 0x00 (0b00000000)
    …
```

每行块含：头（case 序号、hex、`declaredName`、结构标签）、encoding 解释、未解析时的 note、
run 压缩摘要（连续字节压成 little-endian run，如 `bytes[0x8..<0x10] = 0x1`；单字节附二进制
`byte[0x7] = 0x40 (0b01000000)`，方便读 spare-bit 子字节 tag）、以及逐字节
`offset / hex / binary` 明细。全零图样（如非 Optional 类引用的空 case #0 = 空指针）显示为
`bytes[0x0..<0x8] = 0x0`，与「没算出来」不再混淆。

类型级前缀注释改用 `LayoutResult.summaryDescription`：策略 + case 计数（payload/empty）+
tag 值/位数 + tag/occupied-bit 区域 + 「留给外层 enum 的剩余 XI」，一行拉满。策略行本身也改写为
完整语句（如 `Single Payload (2 empty cases stored as payload extra inhabitants)`）。

### 3. 两条路径的接线

- **Runtime（`MachOImage`，`RuntimeFieldLayoutBackend`）**：单 payload 枚举先跑公式拿
  策略/计数骨架，再用投影器把每个 case 的 `memoryChanges` 替换为精确字节
  （`LayoutResult.applyingExactCasePatterns`），最后附加真实 case 名
  （`attachingDeclaredCaseNames`）。元数据绝对地址 = `machO.ptr + metadata.offset`
  （wrapper 经 `MachOContext(machO)` 解析，offset 相对 image base；泛型特化元数据经
  `InProcessContext`，offset 即绝对地址）。投影失败（无 enum witness、round-trip 失败）
  自动退回公式图样。
- **Static（`MachOFile`，`EnumLayoutBridge.enumCaseLayoutResult`）**：同样附加真实 case 名；
  XI 空 case 的字节由 `ExtraInhabitantBridge` 按 payload 类型的规则推导（见下一节「离线怎么知道字节」），
  没有规则的保持 `.unresolvedExtraInhabitant`。

### 4. 离线怎么知道字节（提案 optional-none-encoding）

离线没有 witness 可跑，但 extra inhabitant 的取值是 ABI 的一部分，每种类型的规则都写在 IRGen 里，从 Swift 5.0 起没有变过。全部规则是同一个形状：某个偏移上一个 N 字节的小端整数，第 k 个的值是起点加 k（`ExtraInhabitantRun`）。

| 类型 | 偏移 | N | 起点 | 个数 |
|---|---|---|---|---|
| `Bool` | 0 | 1 | 2 | 254 |
| 没有关联值的枚举，n 个 case | 0 | 1 / 2 / 4 | n | 余下的取值 |
| 类引用、CF 类、标准库容器、`Unmanaged`、`unowned(unsafe)` 引用、函数、block、metatype、class-bound existential、`any Error` | 0 | 8 | 0 | `0x7FFFFFFF` |
| `String`、`Character` | 8 | 8 | 0 | `0x7FFFFFFF` |
| opaque existential | 24 | 8 | 0 | `0x7FFFFFFF` |
| unsafe 指针、`unowned` 引用 | 0 | 8 | 0 | 1 |

struct 与 tuple 借个数最多的字段，一样多取最前面的；`InlineArray` 借第一个元素的；single-payload enum 用掉 payload 的前几个，余下的顺延。出处与逐条依据见提案。

- **不改 `StaticTypeLayout`，另走一遍类型**：`StaticTypeLayoutResolver.extraInhabitantRun(forTypeNode:in:)` 与 `layout(forTypeNode:in:)` 各算各的，最后对个数，对不上就不答。它拦得住叶子规则与类型不匹配，**拦不住布局本身算错**：字段偏移、挑哪个字段都取自布局求解器，布局错了，字节跟着错，个数却照样一致。审查时就靠这一点查出一个老错误——泛型实参是 metatype（`Pair<Int.Type>`）时布局少算 8 个字节，因为代入后的树分不出「字段写成 `Int.Type`」（thin，不占地方）和「类型参数代入 `Int.Type`」（thick，一个指针）；现在代入布局用的树时把实参里的 metatype 标成 thick（`GenericArgumentEnvironment.substitutingForLayout(in:)`）。
- **没有记录的存储，藏在多深都排除**：没有字段记录的泛型 `~Copyable` struct 可能是空的，也可能是 `@_rawLayout` 类型（Swift 6.4 之前什么都不记录，`likeArrayOf:` 至今不记录），布局引擎两种都当成 0 字节。只查被问的那个类型不够：外面套一层 `Optional`、或后面跟着别的字段，偏移一样是错的。所以回答之前先沿 struct、枚举、tuple、定长数组把直接存着的东西走一遍（`StoredFieldRecords.swift` 的 `opaquePointerFields(storedIn:in:)`），碰到一个就抛出原因，连大小也不给；枚举按 case 投影走同一道检查；用 `-disable-reflection-metadata` 编的类型连 field descriptor 都没有，同样处理。`Builtin.Borrow` 也不答：它占一个指针还是整个值，取决于记录里没有的属性。
- **记成 `OpaquePointer` 的字段，两种读法都算**：编译器把 C++ 的 foreign reference 也记成 `OpaquePointer`，两者能借出的个数差得远（1 与 `0x7FFFFFFF`），记录里分不出。同一个问题让两个 resolver 各答一遍，一个把这种字段当指针、一个当引用；答案一致才给。个数从前一种读法到后一种只增不减，所以连剩余个数都一致时，字段再多、怎么混着来都成立；只有一个这样的字段时不存在混着来，字节一致就够了。字段按记录的位置区分，不按名字：用 `-disable-reflection-names` 编的镜像里名字都是空的。自己有整体布局记录的枚举也照查：`@_alignment` 的单 payload 枚举大小取自记录，字节仍取自 payload。
- **编译器自相矛盾的，点名排除**：可选的 `unowned(unsafe)` 引用，编译器的常量从 1 起、value witness 从 0 起，个数却相同（`GenHeap.cpp` 的 `UNCHECKED_REF_STORAGE`）。`theCompilerDisagreesWithItselfOnAnOptionalUnmanagedReference` 盯着这件事：编译器修好那天它会红。
- **`@objc` 枚举与原生枚举在描述符上分不出**，但编译器从不给前者发 field descriptor，所以没有 field descriptor 的枚举不答。
- **判断与写入看的字节不同**：编译器判断 `nil` 只看规则管到的字节（`String?` 只看第二个字），写 `nil` 时把其余字节也写成 0。`StaticOptionalLayout` 因此分开给 `testedNonePattern` 与 `storedNoneBytes`。
- **测试的真值有两份**：value witness 写出的字节（`ExtraInhabitantWitness`，做法同本文第 1 节），和现编夹具里 `nil` 字面量的字节。两份来自编译器的两条路，上面那处不一致就是靠它们对不上发现的。

## 验证

- **Ground truth**：脚本对真实 `SwiftUI.Text.Style.LineStyle`（mangling
  `7SwiftUI4TextV5StyleV9LineStyleO`，注意 `Text.Style` 是 struct）的元数据直接调
  `destructiveInjectEnumTag`：tag 0 → 全 0；tag 1（implicit）→ +0x8 字 = 1；
  tag 2（default）→ +0x8 字 = 2。与用户反馈完全一致。
- **单元测试** `SwiftInspectionTests/RuntimeEnumCaseProjectorTests`：本地枚举
  （LineStyle 同构形、非 Optional 类引用全零图样、Bool 子字节图样、溢出 tag 字节）
  投影图样与真实 case 值 `withUnsafeBytes` 逐字节对拍。
- **集成测试** `SwiftDeclarationRenderingTests/RuntimeEnumLayoutRenderingTests`：fixture 的
  `Enums.SinglePayloadOverStructTest`（LineStyle 同构）与 `SinglePayloadEnumTest`（String payload）
  走完整渲染链路，断言精确图样、全零图样显式呈现、case 名附加、注释文本。
- 全量 `swift test --skip IntegrationTests`：1166 通过。
- **arm64e 签名槽回归**（2026-08-09，提案 0004；`SwiftInspectionTests/Arm64eSignedVWTPointerTests`，两层、永久保留）：
  - **行为层**（处处可跑，含 GitHub CI）：构造 VWT 槽带 tag 位（崩溃报告指针的 `0x0041_8000_0000_0000` 位型，掩码外的高位在任何架构上解引用必 fault）的 fake full metadata，过真实 `projectCasePatterns` 入口。修复前该测试当场 SIGSEGV（signal 11，即崩溃报告的 fault 复刻）；修复后经 strip 恢复真表，投影与干净 metadata 的结果逐字节一致。这是「strip 接线不被后续改动删掉」的行为锁。
  - **探针层**（canary 门控：现场编译并运行最小 arm64e 程序判定宿主能力，不能执行 arm64e 三方进程的宿主——如 GitHub 托管 runner——显式 skip 并留因）：现场编译 arm64e 探针 spawn 为**正常子进程**。`raw` 模式（修复前行为）裸解引用必崩（SIGSEGV，shell 视角 exit 139）且探针先打印 `slotCarriesTagBits=1` 证明槽真带签名——这同时是「验证环境仍在真 PAC 下」的负控制，raw 模式若安然退出说明环境已变安慰剂；`strip` 模式（修复后行为）掩码后解引用 + 经 ptrauth qualified stub 的 witness round trip（注入空 case、`getEnumTag` 读回）全通。

## 兼容性

- `EnumCaseProjection` 的 memberwise init 增加了必填的 `isPayloadCase`（`declaredName`/
  `patternResolution`/`encodingExplanation` 有默认值）；`calculateSinglePayload` 移除了两个
  从未被使用的参数（仓库内唯一调用点 `IntegrationTests/MultiPayloadEnumTests` 已改为用
  `calculateMultiPayload` 结果的 `extraInhabitantCount` —— 语义反而更正确）。
- 快照测试不含 enum layout 输出（该选项默认关闭），无需重录。
- `enumLayoutCaseTransformer`/`enumLayoutTransformer` 自定义渲染的外部消费者会看到新增字段，
  默认渲染文本已变化。**RuntimeViewerCore 已同步**（`Transformer.SwiftEnumLayout`）：`CaseInput`
  新增 `declaredName`/`encoding`/`patternKind`/`patternNote`/`fixedBytesSummary` token，`Input`
  新增 `summary`/`leftoverExtraInhabitantCount`；case 分类改用 `isPayloadCase`；默认 Standard
  模板对齐库的详细格式，旧格式保留为 `Classic`；不再对未解析/payload case 打
  `(No bits set / Zero)`。
