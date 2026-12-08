# `MetadataWrapper`

> 类型参考文档（type reference），属于 [MachOSwiftSection 模块](../MachOSwiftSection.md)，随代码维护。读者：维护者。
> 文件：`Sources/ABI/MachOSwiftSection/Models/Metadata/`（`MetadataWrapper.swift`、`MetadataProtocol.swift`、`Metadata.swift`、`FullMetadata.swift`、`MetadataKind.swift`、`MetadataAccessorFunction.swift`、`MetadataRequest.swift`、`MetadataResponse.swift`、`Headers/`），各种 metadata 的目录（`Type/*/Metadata/`、`TupleType/`、`Function/`、`ExistentialType/`、`ForeignType/`、`Heap/`、`DispatchClass/`），`ValueWitnessTable/` 与 `Runtime/RuntimeFunctions.swift`。

## 它是什么

descriptor 是编译器写进二进制的静态描述；metadata 是运行时代表一个具体类型的结构（`Any.Type` 的位模式就指向它）。`MetadataWrapper` 是按 metadata kind 分派的枚举，21 个 case，从 `class(ClassMetadataObjCInterop)`、`struct(StructMetadata)` 到 `task` / `job`。每个 case 的值都遵循 `MetadataProtocol`：

```swift
public protocol MetadataProtocol<HeaderType>: ResolvableLocatableLayoutWrapper where Layout: MetadataLayout {
    associatedtype HeaderType: ResolvableLocatableLayoutWrapper = TypeMetadataHeader
}
```

`Layout` 是 metadata 指针**之后**的部分（第一个字也就是 kind）。指针**之前**还有一段 header，类型由 `HeaderType` 指定：默认是 `TypeMetadataHeader`（layout string 与 value witness table 指针）；`OpaqueMetadata` 与 `TupleTypeMetadata` 是只有 value witness table 的 `TypeMetadataHeaderBase`；堆对象的 metadata（`HeapMetadataProtocol`，类就在其中）默认是 `HeapMetadataHeader`，在两者之间多一个 `destroy` 函数指针。`FullMetadata<Metadata>` 把两段拼成一个 `Layout`，从 `offset - HeaderType.layoutSize` 读起，经动态成员查找两段的字段都能直接读。

绝大多数 metadata 不在任何 section 里，是运行时按需造的，所以这一侧的大部分功能只在进程内可用。离线能读到的只有编译器预先写进二进制的那部分（singleton metadata、canonical prespecialization、generic metadata pattern）。

## 用法与生命周期

```swift
// From a live type
let structMetadata = try StructMetadata.createInProcess(SomeStruct.self)
let valueWitnessTable = try structMetadata.valueWitnesses(in: InProcessContext.shared)
let typeLayout = try structMetadata.typeLayout(in: InProcessContext.shared)

// From a type descriptor of a loaded image
let context = machOImage.context
if let accessor = try typeDescriptor.metadataAccessorFunction(in: context) {
    let response = try accessor(request: .init())
    let metadataWrapper = try response.value.resolve(in: InProcessContext.shared)
}
```

拿到 metadata 有三条路：

- `MetadataProtocol.createInProcess(_:)`：把 `Any.Type` 当作指针，在 `InProcessContext` 里读，`offset` 是指针的位模式。
- `MetadataProtocol.createInMachO(_:)`：找到这个类型所在的 `MachOImage`，`offset` 是到它 mach header 的距离；类型不在任何已加载镜像里时答 `nil`。
- `TypeContextDescriptorProtocol.metadataAccessorFunction(in:)` 得到 `MetadataAccessorFunction`，用 `callAsFunction(request:…)` 调用。泛型类型按参数个数传 metadata 与 witness table。离线答 `nil`。

拿到之后 `asMetadataWrapper(in:)` 按 kind 分派，`asFullMetadata(in:)` 读 header，`valueWitnesses(in:)` 读 value witness table，`typeContextDescriptorWrapper(in:)` 回到 descriptor（纯 ObjC 类答 `nil`）。

## kind 与分派

`MetadataKind` 照 `MetadataValues.h` 编码：`isNonHeap`（0x200）、`isRuntimePrivate`（0x100）、`isNonType`（0x400）三个位加一个序号。类的 metadata 第一个字是 isa 指针而不是 kind，所以 `MetadataKind.enumeratedMetadataKind(_:)` 把大于 `lastEnumerated`（0x7FF）的值都当成 `.class`；不大于 0x7FF 但认不得的值落到 `.lastEnumerated`，`MetadataWrapper.resolve(at:in:)` 对它抛 `MachOSwiftSectionError.unknownMetadataKind`，不猜。

`class` case 总是 `ClassMetadataObjCInterop`，即带 ObjC 互操作字段（`cache`、`vtable`、`data`）的布局，这是 Apple 平台的布局。`optional` 与 `errorObject` 都用 `EnumMetadata`，`task` 与 `job` 都用 `DispatchClassMetadata`。`borrow`（Swift 6.4 的 `Builtin.Borrow`）是运行时私有的，只能在进程内碰到。

## 运行时调用

`MetadataAccessorFunction` 与 `RuntimeFunctions` 是本模块里仅有的会执行代码的地方，都经 [MachOSwiftSectionC](../MachOSwiftSectionC.md)：

- `MetadataAccessorFunction` 持有 accessor 的地址，参数个数 0–3 时调 `swift_section_callAccessor0…3`，更多时把 metadata 与 witness table 依次排进一块缓冲区调 `swift_section_callAccessor`。C 一侧用 Swift 调用约定调它，arm64e 上先给地址签名。返回的 C 结构 `MetadataResponse` 按位转成同名的 Swift 结构（`value: Pointer<MetadataWrapper>` 加 `state`）。
- `RuntimeFunctions` 包装 `swift_getTypeByMangledNameInContext` / `…InEnvironment`、`swift_conformsToProtocol`、`swift_getAssociatedTypeWitness`。传 `in: machOImage` 的重载把 `offset` 加上镜像基址变成指针；不传的重载认为 `offset` 已经是指针的位模式（`InProcessContext` 读出的记录）。`getTypeByMangledNameInContext(_:specializedFrom:in:)` 从一个特化后的 metadata 推出 descriptor 指针与泛型实参数组：值类型的实参紧跟在 metadata `Layout` 之后，类的实参位置要从 descriptor 算，有 resilient superclass 时读运行时填好的 `immediateMembersOffset`。

## value witness table 与 pointer authentication

arm64e 上活 metadata header 里的 value witness table 指针是签名过的。`MetadataWrapper.valueWitnessTable(in:)` 与 `MetadataProtocol.valueWitnesses(in:)` 都经 `Pointer.resolve(in:)` 解引用，进程内读取时会剥掉指针的签名位（提案 [0004](../../../Evolutions/0004-arm64e-signed-vwt-pointer-hardening.md)）；不要改成裸指针运算。value witness table 里的函数指针也是签名的，Swift 一侧不调它们，要调时走 `MachOSwiftSectionC` 的 `swift_section_vwt_*`（`SwiftInspection` 的 `RuntimeEnumCaseProjector` 就是这样用 `getEnumTag` / `destructiveInjectEnumTag`）。

`swift test` 进程即使按 arm64e 构建也不强制校验签名，签名槽读回来是裸的，「套件在 arm64e 上过了」证明不了什么；要验证就起一个真正的 arm64e 子进程。

## 契约与陷阱

- **泛型读取的结果落进 Optional 会多读一个 tag byte 。** `context.readElement(at:)` 这类泛型读取若在 Optional 处推断类型，读的是 Optional 的内存形状，即字段加一个 tag byte，那个字节非零时答 `nil`。从返回 Optional 的函数直接返回、赋给可选变量、`guard let x: T = try? …`、`flatMap` 闭包都会这样。先读进标注了非可选类型的局部变量（或 `… as T`）再包。运行时往往不写那个填充字节，症状随内存分配时有时无：`FunctionTypeMetadataTests` 曾单独跑通过、全量跑失败。`EnumMetadataProtocol.payloadSize(descriptor:in:)` 是照这个规矩写的样板。
- **离线答 `nil` 不是错误。** `metadataAccessorFunction(in:)` 在 `MachOFile` 上永远是 `nil`；要离线的布局事实去 `SwiftLayout`。
- **`MetadataRequest` 的第 8 位表示「非阻塞」。** 运行时把这一位叫 `NonBlocking_bit`，`isBlocking` 读写的是它的取反：原始值 0 是「complete、阻塞」，也就是编译出的代码为 `T.self` 传的那个值，`MetadataRequest()` 与 `.completeAndBlocking` 都是它；`MetadataRequest(state: .abstract, isBlocking: false)` 是 0x1FF。2026-12 之前这里没有取反，`.completeAndBlocking` 发出去的是非阻塞请求，`GenericSpecializer` 与 `RuntimeMetadataTypeBuilder` 都受影响；`MetadataRequestTests` 现在对照运行时的定义钉住每个原始值。它还是唯一保留手写位操作的 flag word：要 setter，`@BitField` 的第一版不生成（提案 [0085](../../../Evolutions/0085-abi-flag-words-bit-field.md)）。
- **`typeContextDescriptorWrapper(in:)` 先把 `offset` 换成地址**：进程内的空 metadata 在这一步就抛错，不会按某个 kind 往下读。

## 测试

| 套件（`Tests/MachOSwiftSectionTests/`） | 钉住什么 |
|---|---|
| `ABIModelSnapshotTests.runtimeMetadata` | 经 SwiftFixture 的 metadata accessor 读到的 metadata；只在快照记下的 macOS 版本上与快照比对，别处只查稳定性 |
| `OptionalAccessorReadTests` | `extendedFlagsIgnoreTheByteAfterTheFlagWord`、`payloadSizeIgnoresTheByteAfterTheSizeWord`：Optional 读取陷阱 |
| `MetadataPredicateTests` | `structTestsMetadataIsAStructPointingBackAtItsDescriptor`、`classTestsMetadataIsSwiftTypeMetadataPointingBackAtItsDescriptor`、`aValueWitnessTablesTypeLayoutIsItsOwnFields` |
| `InProcessContextReadingTests` | `structMetadataReadInProcessMatchesTheImage`、`enumMetadataReadInProcessMatchesTheImage` |
| `SpecializedMangledNameResolutionTests` | `getTypeByMangledNameInContext(_:specializedFrom:in:)` 按特化的实参解出字段类型 |
| `Fixtures/` 下的手写套件 | tuple、function、existential、metatype 等 fixture 造不出的 metadata，遵循 `HandWrittenCoverage` |
| `FlagWordDecodingTests.functionTypeReadsItsConventionFromItsOwnBits` | 函数类型的调用约定从自己的位读 |

`Arm64eSignedVWTPointerTests`（SwiftInspectionTests）起一个真正的 arm64e 子进程验证签名指针的读法。

## 相关文档

- [MachOSwiftSection.md](../MachOSwiftSection.md)：所属模块的总结。
- [MachOSwiftSectionC.md](../MachOSwiftSectionC.md)：accessor 与 value witness 的 C 桩。
- [ContextDescriptorWrapper.md](ContextDescriptorWrapper.md)：metadata 指回的 descriptor。
- 提案 [0004](../../../Evolutions/0004-arm64e-signed-vwt-pointer-hardening.md)（arm64e 签名 VWT 指针）、[0012](../../../Evolutions/0012-in-process-metadata-type-builder.md)（`RuntimeMetadataTypeBuilder`，从节点造活 metadata 的上层消费者）。
