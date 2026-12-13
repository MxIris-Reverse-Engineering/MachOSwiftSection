# `AddressSymbolication`

> 类型参考文档（type reference），属于 [CrossReferenceAnalysis 模块](../CrossReferenceAnalysis.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/CrossReferenceAnalysis/Symbolication/AddressSymbolication.swift`、`CrossReferenceAnalyzer+Symbolication.swift`；结构判断在 MachOKitExtensions 的 `MachOCodeReferences/Symbolication/`（`AddressPlace`）。

## 它是什么

`AddressSymbolication` 回答「这个未滑动地址是什么」（提案 [0097-offline-cross-references-and-symbolication](../../../Evolutions/0097-offline-cross-references-and-symbolication.md) 第 6 步）：在哪个镜像（`imagePath`）、段与节（`segmentName`、`sectionName`），以及在那里的意思（`meaning`）。它比 `atos` 多回答几件事：桩和它通向哪里、指针槽和里面装着什么、字符串的内容。`swift-section symbolicate` 与 RuntimeViewer 的同名功能、注解反汇编的每个操作数地址都建在它上面。

```swift
let symbolication = analyzer.symbolication(of: 0x1_8a2b_3c40)
switch symbolication.meaning {
case .function(let start, let name, let offset):
    print(name ?? "0x" + String(start.address, radix: 16), "+", offset)
case .stub(let hops, let target):
    print("stub through", hops.count, "hops to", target)
default:
    print(symbolication.meaning)
}
```

`Meaning` 的各种情形：

| 情形 | 意思 |
|---|---|
| `.function(start:name:offset:)` | 函数体里：起点、名字、偏移。名字的来源与 `functions(inImageAt:)` 相同，含导出表、ObjC 方法表与 Swift 元数据的后备名 |
| `.stub(hops:target:)` | 桩或跳板：经过的每一跳（从问的地址起）与最终目标 |
| `.pointerSlot(PointerSlotKind, target:)` | 指针槽：种类（`globalOffsetTable`、`selectorReference`、`classReference`、`superclassReference`、`protocolReference`、`instanceVariableOffset`）与里面装的东西 |
| `.cString`、`.constantString` | 字符串 |
| `.symbol(name:offset:)` | 以上都不是：同一节里最近的符号加偏移 |
| `.data` | 映射着，但以上都不是，也没有符号 |
| `.unmapped` | 不在分析器覆盖的任何镜像里，也不在它的 shared cache 的镜像之间 |

## 两层的分工

**核心层判断结构。** `AddressPlace` 先找镜像（按各镜像用到的 slide 逐一试，cache 优先），再看节：`__text` 是函数，`S_SYMBOL_STUBS` 是本镜像的桩（经 `CallTargetResolver` 解目标），镜像之间的可执行映射是跳板链（逐跳读 `ARM64Trampoline`），GOT、懒指针与语言层报上来的引用节是槽（经读取层解槽），C 字符串节与 `__cfstring` 是字符串，其余给同一节里最近的符号——别的节的符号说明不了这里是什么，不在任何节里的地址不给符号（macOS 27 cache 里 libobjc 的 `__OBJC_RO` 没有节，原来会报一亿多字节之外、另一个段里的符号）。核心层另给出指针值正好指向的符号（`symbol(atRuntimeAddress:)`）。门面问核心时带上 ObjC 的槽节名（`objectiveCSlotSectionNames`：`__objc_selrefs`、`__objc_classrefs`、`__objc_superrefs`、`__objc_protorefs`、`__objc_ivar`），注解反汇编也用同一组，所以 `__objc_selrefs` 里的地址两边都落在同一个槽上。

**门面补语言层知道的**（内部的 `symbolication(of:at:)`，`symbolication(of:inImageAt:)` 与反汇编共用这一套转换）：

- 本镜像 `__objc_stubs` 里的桩：按桩所在的地址给出它发送的 selector（`.stub`，目标是 `.messageSend`）。
- 槽里的类与 Swift 类型、selector 引用的 selector、protocol 引用的名字（`protocol_t` 的名字，作为 `.cString`）、`__objc_ivar` 的 ivar。
- 槽里数据符号的名字：cache 构建器把 `___stack_chk_guard` 这类绑定解成了地址，按那里的符号记成 `.importedSymbol`，与独立文件按名字绑定的槽一致。
- cache 收进 libobjc `__OBJC_RO` 的 ObjC 字符串（`.cString`）：只在字符串起点（前一个字节是 NUL，或正是段的起点）、且形如 selector（不超过 1,024 字节、全是不含空格的可打印字符）时认。cache 构建器把 selref 载入改写成取这里的 selector，注解反汇编据此注 `selector "…"`；「是不是 selector」只在内部的 `liesAmongSelectorStrings` 里（`__objc_methname` 或没有节的 `__OBJC_RO`），公开模型里它就是 `.cString`。

## 契约

**槽里的东西照扫描的读法说**（[2026-11-29 代码库体检](../../Reviews/CodebaseAudits/CodebaseAudit20261129.md)第 4、11 条，`SlotSymbolicationTests`）。值落在某镜像的 `__TEXT` 里时，是类型描述符就是 `.swiftType`，落在函数里才是 `.function`，那里正好有符号就是 `.importedSymbol`，其余（protocol 描述符、方法描述符、常量）是 `.unrecognized(address:)`，不再一律说成函数。值是 struct、enum 等值类型的元数据时，与扫描的 `recordSlotReference` 共用 `SwiftTypeIndex.descriptorLocation(ofValueMetadataAt:in:typeIndex:)`，说成它的类型；再不是就看是不是某个镜像的类对象。

**读之前先确认已映射。** protocol 引用读 `protocol_t` 的名字前先确认 `value + 8` 已映射，C 字符串只读到映射的尽头、最多 `maximumCStringLength`（4096）字节，没有终止符就不当字符串——进程内的读取不做边界检查，畸形或半初始化镜像的一个槽就能让宿主崩溃。

**镜像怎么选。** cache 的镜像共用一套未滑动地址；一组独立文件各留自己的地址，两个文件都有的地址取第一个，`symbolication(of:inImageAt:)` 指定镜像。`swift-section symbolicate --in-image` 给的名字对应多个镜像（cache 里框架的 macOS 版与 Mac Catalyst 版）时，取映射着这个地址的那个，都没有才取第一个（这一步在 SwiftSectionKit 的 `SymbolicateRequest`）。

**符号化用留存的函数表。** 地址很少只问一个，所以落进函数体时经 `functionTable(ofImageAt:)` 为落点镜像建表并留在分析器里——落点镜像不一定是问的那个，宿主估算内存时要算进去（见 [`FunctionDisassembly`](../AnnotatedDisassembly/FunctionDisassembly.md#与分析器的分工)）。

## 测试

`SymbolicationTests`（0097 第 6 步）：26.7 SwiftUICore 的全部 `__auth_stubs` 都解到函数或导入名，其中 5 个经 `ipsw` 独立核对、间接符号表给错名的桩解对；macOS 27 AppKit 经 cache 共用桩的发送，桩要么是 selector 桩（selector 与发送一致），要么是通向 libobjc 入口的 GOT 桩；现编库的 GOT 槽给出导入名与 self-bind 的函数；Matter 里只有方法表起名的函数，地址落在函数体里；cache 文件里 0x10 与 0x7FFF00000000 没有映射；现编库的 C 字符串、`CFString` 与 ivar 偏移变量；本机 cache 里 `__OBJC_RO` 开头的表头是 `.data`，不借用前一个节的最后一个符号（提案 [0118](../../../Evolutions/0118-function-catalog-and-annotated-disassembly.md) 步骤 6A）。

`DisassemblySymbolicationTests`（`AnnotatedDisassemblyTests`，从 `SymbolicationTests` 拆出，因为地址取自反汇编）：本机 cache 里 Foundation `-[NSOperation start]` 传给 `_NSMethodExceptionProem` 的 `_cmd`（改写成取 `__OBJC_RO` 里的 `"start"`）是 C 字符串而不是远处的符号，读 `___stack_chk_guard` 的 GOT 槽给出它的名字。

`SlotSymbolicationTests`：在现编并加载进进程的库里，槽里的值按上面的规则说成类型、函数或无法识别。

## 相关文档

- [CrossReferenceAnalysis.md](../CrossReferenceAnalysis.md)：所属模块的总结。
- [`FunctionDisassembly`](../AnnotatedDisassembly/FunctionDisassembly.md)（AnnotatedDisassembly 模块）：每个操作数地址都经它符号化。
- 术语表的「地址符号化」与 [stub island、cache-shared stub](../../../Glossary.md)。
- MachOKitExtensions 的 [MachOCodeReferences.md](https://github.com/MxIris-Reverse-Engineering/MachOKitExtensions/blob/main/Documentations/Internal/MachOCodeReferences.md)（`AddressPlace`）。
