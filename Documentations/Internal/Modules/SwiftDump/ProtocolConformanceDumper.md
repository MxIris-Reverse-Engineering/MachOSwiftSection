# `ProtocolConformanceDumper`

> 类型参考文档（type reference），属于 [SwiftDump 模块](../SwiftDump.md)，随代码维护。读者：维护者。
> 文件：`Sources/Output/SwiftDump/Dumper/ProtocolConformanceDumper.swift`、`WitnessImplementationLines.swift`、`Dumpable/ProtocolConformance+Dumpable.swift`。

## 它是什么

`ProtocolConformanceDumper<MachO>` 把 `__swift5_proto` 里的一条遵循记录印成 `extension Type: Protocol where … { … }`，花括号里是 witness。它遵循 `ConformedDumper`：除了 `declaration` 和 `body`，还有 `typeName`（interface-type 拼写，用来查符号）、`fullTypeName`（带 resolver 自己的选项，用在头部）和 `protocolName`。

一条遵循在 dump 里有两种 body，取决于记录里有没有 resilient witness：

- **有 resilient witness**（遵循的是别的模块的协议，或协议本身是 resilient 的）：逐条 witness 印出它的实现。这是常见情况，也是符号归属最难的地方。
- **没有**：默认只印 `{}`。打开 `printConformancePWTAddress` 或给了 witness 实现的 provider 时，改为按协议要求的顺序逐条列出，每条带上 witness table 槽位。

## 用法与生命周期

```swift
let text = try await conformance.dump(using: configuration, in: machOFile).string
```

`DumpRequest` 按镜像里遵循记录的顺序逐条调用。宿主按声明拆文件时用的是 `dumpedTypeName(isFull: true, …)`：遵循按它扩展的类型命名，类型名要带 private discriminator，公开的 `dumpTypeName` 用 interface-type 选项，会丢掉它（提案 [0059](../../../Evolutions/0059-dump-declaration-identity.md)）。

## resilient witness 的符号归属

每条 witness 依次试：

1. 实现地址上的符号，经 `demangledSymbol(for:typeName:visitedNodes:in:)` 挑第一个「遵循类型是本类型、还没被认领」的。
2. 不行就看 witness 指向的协议要求：要求在别的镜像（`.symbol`）就 demangle 那个符号；在本镜像（`.element`）就先查要求地址上的符号，再查默认实现上的符号。命中默认实现时，`printMemberAddress` 打开的情况下加 `protocol-extension default` 标注：上面的地址注释是协议 extension 里的默认实现，不是遵循类型的代码（提案 [0007](../../../Evolutions/0007-extension-container-dedup-and-default-impl-attribution.md)）。
3. 还不行就印默认实现或实现的地址（`sub_…`），最后才是 `Symbol not found`。

第 1 步与第 2 步里的挑选**不是逐个 demangle 再打印比较**，而是 `SwiftSymbolIndexStore.symbols(for:ownedBy:ownerKind: .conformingType, printedWith: .interfaceType, in:)`：索引把一个地址的符号按遵循类型分组一次，之后每个遵循都从分组里取。identical code folding 能在一个 SwiftUI witness 地址上放上千个名字，而每个遵循都会再问这个地址，逐个处理是平方级的；这样的循环曾有四处（两处在索引 extension 与协议时，另两处就是这里和 `ProtocolDumper.validNode`），合起来占整个镜像打印时间的一半（提案 [0065](../../../Evolutions/0065-faster-lazy-definition-indexing.md)）。认领过的节点记在 `OrderedSet<StructuralNodeReferenceKey>` 里，同一个实现不会印给两条 witness。

## witness table 槽位与 witness 行

没有 resilient witness 时，第 i 条要求的槽位在 witness table pattern 偏移加 `(i + 1)` 个指针处（槽位 0 是遵循描述符）。每条先印 `Protocol Witness Table[i]` 地址注释（`printConformancePWTAddress`）和要求的 kind、`isAsync`、`isInstance`，再印要求的名字。

`DumperConfiguration.witnessImplementationProvider` 不为 nil 时（CLI 的 `dump --emit-witness-implementations`，SwiftSectionKit 用交叉引用分析建 provider），每条 witness 前再加几行 `Witness: …` 注释（提案 [0116](../../../Evolutions/0116-witness-implementation-references.md)）。问答在 `WitnessImplementationLines`：

```text
WitnessImplementationLines.answer(for:provider:in:)
├─ .slot(address)   → provider.content(ofWitnessTableSlotAt:)
│                      ├─ .boundSymbol(name) → "Witness: bound to …"
│                      ├─ .address(target)   → continue with target
│                      └─ nil                → "the slot's content could not be decoded"
├─ .record(address) → target
└─ ConformanceWitnessSites.entryCandidates(forWitnessAt:recordKind:in:)
   └─ provider.implementation(ofWitnessAt:) for each candidate
      ├─ found → "Witness: 0x… <name>" (+ "tail-calls", folding count, references)
      └─ none  → "(not the start of a function)"
```

只问函数类的要求：`WitnessRecordKind(requirementFlags:)` 对基协议、associated type、associated conformance 返回 nil。异步函数与 callee 分配的 coroutine 的槽位里放的是函数指针记录而不是代码，所以候选地址不止一个；要求在别的镜像、读不到 flags 时记为 `.unknown`，先当代码试、再当记录试。

拼写上的几条规则：folding 共享地址的其它符号只计数不列出（列出曾让 SwiftUI 的输出达到数百万行）；实现没有名字时才列它引用了什么；槽位填的是 `swift_deletedMethodError` 时解释为优化器删掉了没人调用的 witness。

## 契约与陷阱

- 按地址挑「属于这个遵循的符号」只走 `symbols(for:ownedBy:ownerKind:printedWith:in:)`，不要写逐个 demangle、搜索、打印的循环。
- `demangledSymbol(for:…)` 是 `package static`，直接用 `SwiftSymbolIndexStore.shared`，不经 `@Dependency(\.swiftSymbolIndexStore)`：测试里替换依赖碰不到这里。
- 遵循的类型和协议都是 private 时，头部上方的 source-file 注释两个都要考虑（提案 [0074](../../../Evolutions/0074-private-declaration-source-files.md)）。

## 测试

| 套件（`Tests/SwiftDumpTests/`） | 钉住什么 |
|---|---|
| `WitnessImplementationDumpTests` | 没有 provider 不印 witness 行、只问函数类要求、tail call 与 async 的写法、读不到 flags 时的退路、没有符号的 resilient witness、folding 只计数、`swift_deletedMethodError` 的解释（provider 是固定表的替身） |
| `SwiftFixtureDumpSnapshotTests` | 各类别的遵循整段输出，含 `defaultImplementationVariantsSnapshot`、`conditionalConformanceVariantsSnapshot` |
| `OpaqueWitnessDumpAnnotationTests` | 同一遵循的 associated type witness（`AssociatedTypeDumper`）里没展开的 opaque 引用注明所属声明、投影成员写出每一跳 |

## 相关文档

- [SwiftDump.md](../SwiftDump.md)、[ClassDumper](ClassDumper.md)。
- [SwiftSymbols.md](../SwiftSymbols.md)：按地址分组的符号查询。
- [CrossReferenceAnalysis.md](../CrossReferenceAnalysis.md)：witness 实现 provider 读代码的那一半。
