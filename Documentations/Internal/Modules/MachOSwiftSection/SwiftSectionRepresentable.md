# `SwiftSectionRepresentable`

> 类型参考文档（type reference），属于 [MachOSwiftSection 模块](../MachOSwiftSection.md)，随代码维护。读者：维护者。
> 文件：`Sources/ABI/MachOSwiftSection/Protocols/SwiftSectionRepresentable.swift`、`MachOFile+Swift.swift`、`MachOImage+Swift.swift`、`Protocols/MachOSwiftSectionRepresentableWithCache.swift`、`Extensions/MachORepresentable+.swift`、`Utils/MachOSwiftSectionName.swift`。

## 它是什么

`SwiftSectionRepresentable` 是 `machO.swift` 的类型：一组 `get throws` 属性，每个属性把一个 `__swift5_*` section 读成一组记录。遵循它的是两个几乎逐字相同的 struct，`MachOFile.Swift`（离线读文件，含 dyld cache 里的镜像）和 `MachOImage.Swift`（读当前进程里已加载的镜像），各自只持有它的 reader。

`MachOSwiftSectionRepresentableWithCache` 把它和 reader 拴在一起：`MachORepresentableWithCache & Readable`，再加一个 `var swift: SwiftSection`。`MachOFile` 与 `MachOImage` 都遵循，上层写成泛型 `some MachOSwiftSectionRepresentableWithCache` 就能两种 reader 通吃。宿主自己的包装类型 reader（`MachOReaderWrapper`）不遵循它，上层经 `SwiftInspection` 的 `swiftSectionReader` 先拆出底下的 reader 再用。

## 用法与生命周期

```swift
let machO: MachOFile = ...
let context = machO.context

for typeDescriptor in try machO.swift.typeContextDescriptors {
    let parent = try typeDescriptor.parent(in: context)
    let genericContext = try typeDescriptor.typeGenericContext(in: context)
}

let conformances = try machO.swift.protocolConformances   // reads every trailing object up front
```

每次访问都重新读 section，没有缓存：`MachOFile.Swift` / `MachOImage.Swift` 是每次 `machO.swift` 新造的值，属性是计算属性。要多次用的结果由调用方留着，`SwiftDeclarationIndexer.prepare()` 就是读一遍四个 section、建完模型后把数组扔掉。

两类属性的代价不同：

- `…Descriptors` 只读记录本身，得到 descriptor wrapper（`typeContextDescriptors`、`protocolDescriptors`、`protocolConformanceDescriptors` 等）。
- `types`、`protocols`、`protocolConformances`、`associatedTypes`、`builtinTypes` 在此基础上对每条记录建高层类型，读出全部 trailing objects（`TypeContextWrapper.forTypeContextDescriptorWrapper`、`Protocol(descriptor:in:)`、`ProtocolConformance(descriptor:in:)`）。

## section 怎么读成记录

`section(for:)`（`Extensions/MachORepresentable+.swift`）先在 `__TEXT` 段里按名字找，找不到再扫全部 section；都没有就抛 `MachOSwiftSectionError.sectionNotFound`，并带上镜像里所有 section 的名字。找到后检查对齐：section 头里的 `align` 必须是 2（4 字节对齐），否则抛 `invalidSectionAlignment`。

section 的内容有五种形状，各有一个私有读法：

| 读法 | section | 记录 |
|---|---|---|
| `_readTypeMetadataRecords` | `__swift5_types`、`__swift5_types2` | `TypeMetadataRecord`，4 字节一条，带 `TypeReferenceKind` 的相对指针 |
| `_readProtocolRecords` | `__swift5_protos` | `ProtocolRecord`，4 字节一条，relative-indirectable 指针 |
| `_readRelativeDescriptors` | `__swift5_proto` | 一列 `RelativeDirectPointer<ProtocolConformanceDescriptor>` |
| `_readDescriptors` | `__swift5_assocty`、`__swift5_builtin`、`__swift5_mpenum`、`__swift5_capture`、`__swift5_fieldmd` | 变长记录首尾相接，按每条的 `actualSize` 前进 |
| `_readFixedSizeRecords` | `__swift5_acfuncs` | 定长记录本身，按 `layoutSize` 切 |

变长记录的类型遵循 `TopLevelDescriptor`，默认 `actualSize` 等于 `layoutSize`，带尾随数组的自己算（`FieldDescriptor`、`CaptureDescriptor`、`AssociatedTypeDescriptor`、`MultiPayloadEnumDescriptor`）。`actualSize` 算错，后面每一条都会错位，`RecordLayoutRelationTests` 里的「相邻两条相距正好一个大小」就是防这个的。

`MachOSwiftSectionName` 列出 16 个 section 名，其中 `__swift5_reflstr`、`__swift5_typeref`、`__swift5_replace`、`__swift5_replac2`、`__swift5_entry`、`__constg_swiftt` 没有对应的属性：它们的内容是经别的记录里的相对指针读到的，不需要整段切。

## 偏移的口径

`_sectionOffsetAndSize` 是两个实现唯一不同的地方，它决定了这个镜像里所有 wrapper 的 `offset` 是什么意思：

- **独立的 `MachOFile`**：`section.offset`，即文件偏移。
- **dyld cache 里的 `MachOFile`**（`machO.cache` 不为空）：`section.address - sharedRegionStart`，即未 slide 的虚拟地址减去 shared region 起点。它**不是**任何一个 sub-cache 文件里的偏移。
- **`MachOImage`**：section 加上 slide 后的地址到 `machO.ptr`（mach header）的距离。

一个 descriptor 的 `offset` 只在读出它的那个 reader 里有意义，跨 reader 比较或换算都要先换回地址。cache 里另外还有三种偏移口径：`segment.fileOffset` / `headerStartOffsetInCache`（sub-cache 文件偏移）、`MachOFile.fileOffset(of:)`（文件口径，**不是** `readElements(offset:)` 那个偏移的反函数）、`FullDyldCache.address(of:)`。混用不报错，只会读到相邻镜像里一个看似合理的地址。要从 cache 偏移换算时用 `resolveRebase(fileOffset:)`。

绝对指针（`Pointer<…>`，例如 `ValueMetadataLayout.descriptor`）经 reader 的 `resolveOffset(at:)` 换算，`MachOFile` 一侧走的是文件口径的 `fileOffset(of:)`，和上面 cache 镜像的偏移口径不一致；仓库根的 `CLAUDE.md` 把 `ValueMetadataProtocol.descriptor(in:)` 在 cache 镜像上失败（`offsetOutOfBounds`）记为已知缺口。ABI 模型自己的读取都经相对指针，碰不到它；离线读绝对指针的代码要自己避开。

## 跨镜像与读坏的记录

`TypeMetadataRecord.contextDescriptor(in:)` 照运行时 `getContextDescriptor()` 按 `TypeReferenceKind` 分支：ObjC 的两种 kind 不会出现在这个 section，答 `nil`；间接记录的槽是 **bind** 时也答 `nil`。bind 的槽要等 dyld 加载时才填，离线读出来的是一个偏移 0 处的假 descriptor，它的 `invalidContextDescriptor` 曾让整个 `__swift5_types` 列表一起失败（iOS 26.5 模拟器的 `libswiftSynchronization` 引用 `Swift.Optional`，dump 出来一个类型都没有）。这个判断走 `context.bindRebaseResolver`，不对 reader 做类型转换。

`__swift5_types2` 装的是不可复制（`~Copyable`）的类型，用 `try?` 读，没有这个 section 是常态；只有它、没有 `__swift5_types` 的镜像，类型全从它来。它在却读不出时这里不说，要知道就问 `MachOFile.Swift.hasUnreadableSecondTypeList`。其余 section 读失败就整个属性抛错，由调用方决定当成空的还是中止。

## 契约与陷阱

- 新增 section 访问器要在 `MachOFile.Swift` 和 `MachOImage.Swift` 两边都加，再加进 `SwiftSectionRepresentable`；协议是两者同步的唯一保证。
- 从偏移换地址一律 `context.addressFromOffset(_:)`，不要自己加 `machO.ptr` 或 slide。
- 别把一个 reader 读出的 wrapper 拿到另一个 reader 的 context 里读：偏移口径不同，读出来的是别处的字节。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `ABIModelSnapshotTests`（`MachOSwiftSectionTests/ABIModelSnapshots/`） | 每个记录族从 `machO.swift` 的一个全镜像列表出发，文件与镜像两种 reader 读出的记录逐字相同 |
| `RecordLayoutRelationTests`（`Semantics/`） | `consecutiveFieldDescriptorsAreSpacedByTheirSize`、`consecutiveCaptureDescriptorsAreSpacedByTheirSize`、`consecutiveAccessibleFunctionRecordsAreOneLayoutApart`：section 切得对 |
| `BoundTypeMetadataRecordTests`（`ReadingContextRelocationTests.swift`） | 独立模拟器库里 bind 出去的类型记录读成 `nil`，不拖垮整个列表 |
| `StandaloneFileReadingTests` | 独立文件的读取来自文件自己的映射，不因路径指向 dyld cache 而读错 |
| `FileMappingTests` | 读一个 cache 的大量镜像时文件描述符数量有上限 |

## 相关文档

- [MachOSwiftSection.md](../MachOSwiftSection.md)：所属模块的总结。
- [ContextDescriptorWrapper.md](ContextDescriptorWrapper.md)：这里读出的 descriptor 怎么用。
- [ReadingContextAbstraction.md](../../ReadingContextAbstraction.md)：`machO.context` 与 `InProcessContext`。
- [SwiftIndexing/SwiftDeclarationIndexer.md](../SwiftIndexing/SwiftDeclarationIndexer.md)：主要消费者，读四个 section 建声明模型。
