# `EnumLayoutCalculator`

> 类型参考文档（type reference），属于 [SwiftInspection 模块](../SwiftInspection.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/SwiftInspection/EnumLayoutCalculator.swift`、`RuntimeEnumCaseProjector.swift`、`SpareBitAnalyzer.swift`、`BitMask.swift`、`Transformer+EnumLayoutProjection.swift`。本文也讲 `RuntimeEnumCaseProjector`，它给计算结果补精确的字节。

## 它是什么

`EnumLayoutCalculator` 回答「一个 enum 的每个 case 在内存里写成什么字节」：tag 放在哪、payload 的哪些位还能用、每个 case 固定哪些字节。它是一个无实例的 `enum`，按编译器的三种多 case 策略各给一个纯函数，输入只有几个数（payload area 大小、payload case 数、empty case 数，以及 spare bit 掩码或 payload 的 extra inhabitant 数），不读镜像、不读 metadata。同一套公式离线和进程内两条路径共用。

Swift enum 布局本身——三种策略怎么选、extra inhabitant 是什么、spare bit 从哪来——在 [SwiftEnumLayout_zh.md](../../../SwiftEnumLayout_zh.md)（英文版 [SwiftEnumLayout.md](../../../SwiftEnumLayout.md)）里从头讲到尾，第三部分「3.6 MachOSwiftSection 怎么算枚举布局」讲的就是这里。本文只讲类型的形状和契约。

## 用法与生命周期

调用方先自己判断策略、备好输入，再调对应的函数，最后补 case 名：

```swift
guard EnumLayoutCalculator.canProjectCases(numPayloadCases: payloadCaseCount, numEmptyCases: emptyCaseCount) else {
    return nil
}
var layoutResult = EnumLayoutCalculator.calculateSinglePayload(
    payloadSize: payloadSize,
    numEmptyCases: emptyCaseCount,
    numExtraInhabitants: payloadExtraInhabitantCount
)
// In-process only: exact bytes from the enum's own value witnesses.
if let casePatterns = RuntimeEnumCaseProjector.projectCasePatterns(
    enumMetadataPointer: metadataPointer,
    payloadCaseCount: payloadCaseCount,
    caseCount: layoutResult.cases.count
) {
    layoutResult = layoutResult.applyingExactCasePatterns(
        Dictionary(uniqueKeysWithValues: casePatterns.map { ($0.caseIndex, $0.fixedBytes) })
    )
}
guard layoutResult.impliedTotalSize(payloadAreaSize: payloadSize) == valueWitnessSize else {
    return nil
}
layoutResult = layoutResult.attachingDeclaredCaseNames(declaredCaseNames)
```

两个调用方：

| 路径 | 位置 | 输入从哪来 |
|---|---|---|
| 进程内 | `SwiftDeclarationRendering` 的 `RuntimeFieldLayoutBackend.computeEnumLayout` | payload 大小与 extra inhabitant 数读活的 metadata；spare bit 读 `__swift5_mpenum`；single-payload 再用 `RuntimeEnumCaseProjector` 补精确字节，最后与 value witness table 的 size 交叉校验 |
| 离线 | `SwiftLayout` 的 `EnumLayoutBridge.enumCaseLayoutResult(of:in:environment:)` | payload 大小与 extra inhabitant 数由静态布局引擎算；spare bit 同样读 `__swift5_mpenum` |

策略由调用方选：一个 payload case 走 single-payload；多个 payload case 时，有 `__swift5_mpenum` 记录且 `usesPayloadSpareBits` 走 spare bit，否则走 tagged。记录只为布局静态固定的 enum 生成（泛型的也是，只要与实参无关），所以按**记录在不在**而不是按是否泛型选。

## 三种策略

| 函数 | 对应编译器 / runtime | 要点 |
|---|---|---|
| `calculateMultiPayload(payloadSize:spareBytes:spareBytesOffset:numPayloadCases:numEmptyCases:)` | GenEnum.cpp 的 `MultiPayloadEnumImplStrategy` | 从所有 payload 共有的 spare bit 里挑最高位放 tag，不够再在 payload 后追加 tag byte |
| `calculateTaggedMultiPayload(payloadSize:numPayloadCases:numEmptyCases:)` | TypeLowering.cpp 的 `TaggedMultiPayloadEnumTypeInfo`、Enum.cpp 的 `swift_initEnumMetadataMultiPayload` | 没有 spare bit（或 payload 是泛型、resilient）时，tag byte 一律追加在 payload 之后 |
| `calculateSinglePayload(payloadSize:numEmptyCases:numExtraInhabitants:)` | Enum.cpp 的 `swift_initEnumMetadataSinglePayload`、EnumImpl.h | empty case 先用完 payload 的 extra inhabitant，溢出的再追加 tag byte 、在 payload area 里存溢出 case 的序号 |

公共底层是 `getEnumTagCounts(payloadSize:emptyCases:payloadCases:)`，移植自 `swift/ABI/Enum.h`。`BitMask` 是编译器 `Bitmask.h` 的移植（挑 tag 位的 `keepOnlyMostSignificantBits`、写值的 `scatterBits`），`SpareBitAnalyzer` 把 spare bit 掩码整理成按字节、按连续区段的说明，两条渲染路径都用它出 spare bit 注释。

## 结果模型

`LayoutResult` 是一个 enum 的整体：策略说明、tag 需要的位数、 tag area 与 payload area（`SpareRegion`）、enum 自己剩给外层用的 extra inhabitant 数（各策略按自己的规则精确算，封顶 `maximumExtraInhabitantCount`），以及每个 case 一个 `EnumCaseProjection`。

`EnumCaseProjection` 是一个 case：tag 序号（payload case 在前、empty case 在后，与字段记录和 runtime 的 `getEnumTag` 同一种编号）、结构名与源码名、固定字节 `memoryChanges`、每字节的固定位掩码 `fixedBitMasks`、一句「怎么编码的」说明，以及 `patternResolution`：

- `.exactBytes`：`memoryChanges` 就是这个 case 的固定图样。可以是空的：single-payload enum 的 payload case 自己不写字节，任何不被 empty case 占用的图样都选中它。
- `.unresolvedExtraInhabitant(extraInhabitantIndex:)`：这个 case 存成 payload 的第 n 个 extra inhabitant，具体字节取决于 payload 类型，公式**不知道**；两条路径都会再换成精确字节——进程内由 `RuntimeEnumCaseProjector`，离线由 SwiftLayout 的 `ExtraInhabitantBridge`——换不了的才留着这个标注；`memoryChanges` 只含已知的部分（比如清零的追加 tag byte）。

**部分掩码只出现在一处**：spare bit multi-payload enum 的 payload case，tag 在 payload 的 spare bit 里，同一字节的其它位存着活的 payload，整字节都声明成固定就错了（两个 `Bool` payload 共用第 0 字节）。一个不在 `fixedBitMasks` 里的偏移表示整字节固定。

结果是值类型，三个变换返回新值：`attachingDeclaredCaseNames(_:)`（按 tag 序号挂字段记录里的名字）、`applyingExactCasePatterns(_:)`（用精确字节替换公式字节，部分掩码随之丢弃）、`impliedTotalSize(payloadAreaSize:)`（公式隐含的总大小）。

## `RuntimeEnumCaseProjector`

single-payload enum 的 empty case 存成 payload 的 extra inhabitant，这些非法位模式长什么样取决于 payload 类型：类引用是 `0x0, 0x1, 0x2, …` 这些小的非法地址，`String` 是保留的判别位模式，套一层 `Optional` 序列就后移一位，还会穿过嵌套的 payload 递归组合。**只知道「有几个」推不出「是哪些字节」**（[SwiftEnumLayout_zh.md](../../../SwiftEnumLayout_zh.md) 3.4 节）。

metadata 就在本进程时不必推：编译器生成的 `destructiveInjectEnumTag` value witness 会写出每个 case 精确的判别图样。`projectCasePatterns(enumMetadataPointer:payloadCaseCount:caseCount:)` 对每个 tag：

1. 准备一块全 `0x00`、一块全 `0xFF` 的缓冲区。
2. 两块都调一次 `destructiveInjectEnumTag(buffer, tag)`。
3. 两块上相同的字节是 witness 确定写下的，属于图样；不同的是没碰过的（payload 或 padding）。
4. empty case 再用 `getEnumTag` 从全零那块读回 tag，必须一致；payload case 不能这样校验，它的注入不写 payload，剩下的全零可能本身就是一个合法的 extra inhabitant 图样（空的类引用）。

任何一步不对（没有 enum witness、size 超过 1 MiB 的合理上限、读回不一致）就答 `nil`，调用方留在公式结果上。机制与动机见 [RuntimeEnumCaseProjection.md](../../RuntimeEnumCaseProjection.md)。

## 契约与陷阱

- **先问 `canProjectCases(numPayloadCases:numEmptyCases:)`。** 每个 case 都会建一个投影并保留，畸形描述符声称 4,294,967,295 个 empty case 时曾把进程耗尽内存；上限 `maximumProjectedCaseCount` 远超任何真实 enum。
- **结果要与真实大小交叉校验。** 公式跑在推导出的输入上（payload 大小靠解析每个 payload 类型，spare bit 来自 `__swift5_mpenum`），解析有缺口时会给出自信但错误的布局；调用方有 value witness size 时比对 `impliedTotalSize`，不等就整个丢掉（[EnumLayoutAuditFixes.md](../../EnumLayoutAuditFixes.md) 第 2 条）。 single-payload 不知道 extra inhabitant 数时传 `nil`，公式假定全部溢出，同样靠这一步兜住；进程内路径干脆在拿不到数时不出布局。
- **`RuntimeEnumCaseProjector` 不能用于 spare bit multi-payload 。** 双基线比较假定 witness 是「写入」图样；spare bit 策略的注入是把 tag OR 进 payload 的 spare bit，比较结果不成立。那条策略的图样本来就由 `__swift5_mpenum` 掩码精确给出。
- **value witness table 指针要先 strip。** arm64e 上元数据前一个字里的表指针带签名，必须先 `stripPointerTags()`；witness 本身经 `MachOSwiftSectionC` 的桩函数调用，按带 ptrauth 限定的声明认证后再跳。`swift test` 进程从不强制指针认证，这一点只有真正的 arm64e 子进程验证得了（`Arm64eSignedVWTPointerTests`）。
- **`indirect` case 的 payload 是堆对象引用**，extra inhabitant 数是 `heapObjectExtraInhabitantCount`（饱和到 `0x7FFF_FFFF`，即 `INT_MAX`），不是 payload 类型自己的（[EnumLayoutAuditFixes.md](../../EnumLayoutAuditFixes.md) 第 1 条）。
- **渲染走模板。** 默认的说明文字刻意详尽；裁剪交给 OutputTransformer 的 `Transformer.SwiftEnumLayout` 预设或自定义模板，`Transformer+EnumLayoutProjection.swift` 把结果直接接成模板输入，内置渲染本身就是 `.detailed` 模板，两者不会漂移。

## 测试

| 套件（`Tests/SwiftInspectionTests/`） | 钉住什么 |
|---|---|
| `EnumLayoutVerificationTests` | 三种策略的公式与真实 enum 的内存逐字节对照（tagged、spare bit、 single-payload 各种 payload / empty 组合）；spare bit payload case 的位掩码；empty case 字节完整；`impliedTotalSize` 与 `MemoryLayout` 一致；`getEnumTagCounts` |
| `RuntimeEnumCaseProjectorTests` | 含 `Optional` 类引用的结构体 payload、全零图样、`Bool` 的不满一字节图样、溢出 tag byte 、`indirect` single-payload 走堆指针的 extra inhabitant；投影覆盖到计算结果上 |
| `Arm64eSignedVWTPointerTests` | 带签名的表指针先 strip 再用，在真正的 arm64e 子进程里验证 |
| `EnumLayoutCommentTemplateTests` | `.detailed` 预设与内置渲染逐字一致；部分掩码、紧凑与行内预设、自定义模板的渲染 |

离线路径的布局测试在 `Tests/SwiftLayoutTests/`（如 `MultiPayloadEnumStructuralTests`）。

## 相关文档

- [SwiftInspection.md](../SwiftInspection.md)：所属模块的总结。
- [SwiftEnumLayout_zh.md](../../../SwiftEnumLayout_zh.md)：enum 布局从入门到精通，附录讲注释模板与预设。
- [RuntimeEnumCaseProjection.md](../../RuntimeEnumCaseProjection.md)：投影器的动机与设计。
- [EnumLayoutAuditFixes.md](../../EnumLayoutAuditFixes.md)：对照 Swift 源码的审计与五项修复。
- [SwiftLayout.md](../SwiftLayout.md)：离线调用方。
