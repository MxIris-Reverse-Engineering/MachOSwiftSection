# `ContextDescriptorWrapper`

> 类型参考文档（type reference），属于 [MachOSwiftSection 模块](../MachOSwiftSection.md)，随代码维护。读者：维护者。
> 文件：`Sources/ABI/MachOSwiftSection/Models/ContextDescriptor/`（`ContextDescriptorWrapper.swift`、`ContextDescriptorProtocol.swift`、`ContextWrapper.swift` 等）、`Models/Type/TypeContextDescriptorWrapper.swift`、`TypeContextWrapper.swift`、`TypeContextDescriptorProtocol.swift`，以及各 kind 自己的目录（`Module/`、`Extension/`、`Anonymous/`、`OpaqueType/`、`Protocol/`、`Type/Struct|Enum|Class/`）。

## 它是什么

Swift 的每个声明上下文（模块、extension、匿名上下文、协议、opaque type、类型）在二进制里都有一个 context descriptor，开头是同样的两个字段：一个 flag word（低 5 位是 kind）和指向父上下文的相对指针。`ContextDescriptorWrapper` 是按 kind 分派的枚举，六个 case 对应六种 descriptor：

```swift
public enum ContextDescriptorWrapper {
    case type(TypeContextDescriptorWrapper)   // .enum / .struct / .class
    case `protocol`(ProtocolDescriptor)
    case anonymous(AnonymousContextDescriptor)
    case `extension`(ExtensionContextDescriptor)
    case module(ModuleContextDescriptor)
    case opaqueType(OpaqueTypeDescriptor)
}
```

它是一个家族里最常被传来传去的那个。整个家族分四层：

| 层 | 类型 | 作用 |
|---|---|---|
| descriptor struct | `StructDescriptor`、`ClassDescriptor`、`ProtocolDescriptor`……，外加只有公共头的 `ContextDescriptor` | 一个 `Layout` 加一个 `offset`，由 `@ResolvableLocatableLayoutWrapper` 生成存储 |
| 协议链 | `ContextDescriptorProtocol` → `NamedContextDescriptorProtocol` → `TypeContextDescriptorProtocol`；每个 kind 还有自己的 `…DescriptorProtocol` | 按 `Layout` 约束提供共有的读法：`parent(in:)`、`genericContext(in:)`、`name(in:)`、`fieldDescriptor(in:)` |
| 分派枚举 | `ContextDescriptorWrapper`、`TypeContextDescriptorWrapper`（三种类型）、`ValueTypeDescriptorWrapper`（struct 与 enum） | 先读公共头看 kind，再按具体布局读 |
| 高层类型 | `Struct`、`Enum`、`Class`、`Protocol`、`ExtensionContext`、`ModuleContext`、`AnonymousContext`、`OpaqueType`，及其枚举 `ContextWrapper` / `TypeContextWrapper` | 读完 descriptor 后面全部 trailing objects，成为一个值 |

## 用法与生命周期

```swift
let context = machO.context
let descriptorWrapper: ContextDescriptorWrapper = ...    // e.g. from machO.swift.contextDescriptors

if let typeDescriptor = descriptorWrapper.typeContextDescriptor {
    let name = try typeDescriptor.name(in: context)
    let fieldDescriptor = try typeDescriptor.fieldDescriptor(in: context)
}

var parent = try descriptorWrapper.parent(in: context)    // SymbolOrElement<ContextDescriptorWrapper>?
while let resolvedParent = parent?.resolved {
    parent = try resolvedParent.parent(in: context)
}

let typeWrapper = try TypeContextWrapper.forTypeContextDescriptorWrapper(
    descriptorWrapper.typeContextDescriptorWrapper!,
    in: context
)                                                         // reads every trailing object
```

所有成员都是值类型，读出来就不再碰 reader；只有 `offset` 把它和 reader 绑在一起（口径见 [`SwiftSectionRepresentable`](SwiftSectionRepresentable.md#偏移的口径)）。要在进程内按指针读同一个 descriptor，用 `asPointerWrapper(in: machOImage)` 换成以指针位模式为 `offset` 的副本，再在 `InProcessContext.shared` 里读。

## 分派：`resolve(at:in:)`

`ContextDescriptorWrapper.resolve(at:in:)` 先把地址读成只有公共头的 `ContextDescriptor`，按 `flags.kind` 再读一次具体类型；kind 认不得（包括 `ContextDescriptorFlags.kind` 的兜底值 `.unknown`）抛 `ResolutionError.invalidContextDescriptor`。`TypeContextDescriptorWrapper` 与 `ValueTypeDescriptorWrapper` 同理，只接受各自的 kind。

三个枚举都另有一个返回 `Self?` 的 `resolve` 重载：吞掉错误、用 `#log(.error, …)` 记一行，答 `nil`。经 `RelativeContextPointer`（`RelativeSymbolOrElementPointer<ContextDescriptorWrapper?>`）解出的父上下文走的是这个重载，所以一个读坏的父上下文表现为「没有父上下文」，而不是整条读取抛错。需要知道为什么失败时，直接调返回非可选值的那个。

## 父链

`ContextDescriptorProtocol.parent(in:)` 对模块和空指针答 `nil`，否则返回 `SymbolOrElement<ContextDescriptorWrapper>`：父上下文在本镜像时是 `.element`，在别的镜像、槽是 bind 时是 `.symbol`，带着 bind 的符号名。离线读一个嵌套在别的模块类型里的 extension 或类型，走到 `.symbol` 就该停，`resolved` 是 `nil`。

沿父链走的循环都要数步。`moduleContextDescriptor(in:)` 和 `TargetGenericContext` 的初始化超过 `ContextDescriptorParentChain.maximumLength`（256）就抛 `MachOSwiftSectionError.parentChainTooLong`：编译器写出的链只有几层，只有坏数据里指回自身的父指针会更长，不设上限的循环会一边走一边追加、永不结束（2026-11-29 代码体检的第 6 条发现）。新写的父链循环照这个样子加计数。

`isCImportedContextDescriptor(in:)` 沿父链找到模块，看它的名字是不是 `CImportedModuleNames` 里的 `__C` / `__C_Synthesized`；这两个名字是本模块自己的常量，`ManglingPrefixTests` 钉住它们和 demangler 一致。

## 类型 descriptor 的附加信息

`TypeContextDescriptorProtocol` 在公共头之后多了 `name`、`accessFunctionPtr`、`fieldDescriptor` 三个字段：

- `fieldDescriptor(in:)` 读 `__swift5_fieldmd` 里这个类型的字段记录。
- `metadataAccessorFunction(in:)` 在 reader 给得出运行时指针时（`context.runtimePointer(at:)`，即进程内）返回可调用的 accessor，离线答 `nil`，不读内存。调用见 [`MetadataWrapper`](MetadataWrapper.md)。
- `typeImportInfo(in:)`：`hasImportInfo` 置位时，名字字符串之后接着一串以空串结尾的字符串，是 ClangImporter 导入类型的身份信息（提案 [0023](../../../Evolutions/0023-type-import-info-identity.md)）。
- `typeGenericContext(in:)` 与 `genericContext(in:)`：前者带类型专有的 header（实例化 cache 与 pattern 的偏移），后者是去掉这部分的通用形态。见 [`TargetGenericContext`](TargetGenericContext.md)。

flag word 的 kind-specific 一半（高 16 位）经 `ContextDescriptorFlags.kindSpecificFlags` 按 kind 解成 `TypeContextDescriptorFlags` / `ProtocolContextDescriptorFlags` / `AnonymousContextDescriptorFlags`。`ContextDescriptorProtocol` 是 `@dynamicMemberLookup` 到 `ContextDescriptorFlags` 的，`descriptor.isGeneric` 读的就是 flag。

## trailing objects 的读法

descriptor 的定长部分之后，按 flag 有一串可选的尾随记录。高层类型的初始化方法照运行时头文件里 `TrailingObjects<…>` 的顺序逐段读，用一个 `currentOffset` 往后推：

```swift
var currentOffset = descriptor.offset + descriptor.layoutSize
if let genericContext {
    currentOffset += genericContext.size               // the generic context comes first
}
if descriptor.hasVTable {
    let header: VTableDescriptorHeader = try context.readWrapperElement(at: try context.addressFromOffset(currentOffset))
    currentOffset.offset(of: VTableDescriptorHeader.self)
    // read header.vTableSize method descriptors, advance by as many
}
```

每个文件开头的注释抄着运行时的 `TrailingObjects` 列表，改动前先对照。`Class` 的最长：resilient superclass、两种 metadata 初始化、vtable、override table、ObjC resilient class stub、canonical prespecialization 三件套、invertible protocol set、singleton metadata pointer、default override table。`Protocol` 的需求签名之后是需求列表，`baseRequirement`（`ProtocolBaseRequirement`）读的是第一个需求**前面**一个 `ProtocolRequirement` 大小处，不是一段独立的 trailing object，读它不推进 `currentOffset`。`ProtocolConformance` 不是 context descriptor，但读法一样。

**descriptor 是紧排的。** 编译器写 context descriptor 时不在 trailing objects 之间补对齐，所以 `currentOffset.offset(of:)` 只加 `MemoryLayout.size`。只有运行时自己也对齐的几处显式 `align(to: 4)`：generic context 的参数数组之后、条件 invertible 计数之后、协议的需求签名之后。照 C++ `TrailingObjects` 的 `alignAddr` 给每段补对齐反而会读错。运行时分配的 metadata 不一样，它的 trailing objects 按自然对齐（`FunctionTypeMetadata+TrailingObjects.swift`）。

## 契约与陷阱

- **写 wrapper 只写 `Layout`**：`@ResolvableLocatableLayoutWrapper` 生成 `layout` / `offset` / `init(layout:offset:)`，文件要 `import MachOKit`（[SwiftSectionMacros.md](../SwiftSectionMacros.md)）。`LayoutWrapper` 对 `Layout` 是 `@dynamicMemberLookup`，`descriptor.numFields` 已经能读，不要再写只转发字段或只把字段转成 `Int` 的属性；同名不同类型的属性会遮住动态成员。动态成员查找穿不过 existential，遍历 `any …Protocol` 的代码要一个真正的协议成员。
- **字段位置两种写法**：`offset(of: \.field)`（MachOKitExtensions 的 `LocatableLayoutWrapper`，按 key path 和 `MemoryLayout.offset(of:)`）和 `layout.offset(of: .field)`（`@Layout` 宏给布局协议生成的字段枚举）。前者在 key path 不是存储属性时强制解包失败。
- **`resolvedDirectOffset(from:)` 只接受具体 `Layout` 的存储属性 key path**：在泛型上下文里对布局协议构造的 key path 指向 witness，查不到偏移，背后的强制解包会在运行时 trap，所以共享实现不能用它，每个遵循者自己调。它给的永远是直接读法，relative-indirectable 字段要先排除 `isIndirect`。已经有具名 `…Offset` 属性（`implementationOffset` 等）的，调用方用那个，不在调用处重算。
- **约束扩展里调协议要求会绑到无约束的 witness**：`where Pointee: OptionalProtocol` 的扩展里调一个同时是协议要求的方法，拿到的是协议要求，不是旁边的约束重载。必须每条路径都跑的检查写在私有 helper 里，由约束重载调用（MachOPointers 的 `RelativeDirectPointerProtocol` 就是这样，背景见 [ReadingContextAbstraction.md](../../ReadingContextAbstraction.md) 的「约束扩展里的空指针 guard」）。
- **kind 会随编译器增长**：`ContextDescriptorFlags.kind` 认不得时是 `.unknown`，分派枚举把它当错误，不当某个已知 kind。

## 测试

| 套件 | 钉住什么 |
|---|---|
| `ABIModelSnapshotTests` 的 `contextDescriptors` 记录族 | 每个 context descriptor 及其 trailing objects 的全部公开成员，文件与镜像两种 reader 一致 |
| `LayoutTests` | `ContextDescriptor` 与 `TypeContextDescriptor` 的 `@Layout` 字段偏移 |
| `RecordLayoutRelationTests.layoutStructsHaveTheRuntimeSizes` | 各 `Layout` struct 的大小等于运行时的大小 |
| `MetadataPredicateTests.aStructDescriptorIsTheStructCaseOfEveryWrapper` | 同一个 struct descriptor 在三个分派枚举里都落到 struct case |
| `MetadataPredicateTests.importedDecimalIsACTypedefNamedNSDecimal` | `typeImportInfo(in:)` 读出 C typedef 的身份 |
| `InProcessContextReadingTests` | `everyProtocolReadInProcessHasTheFilesName`、`theModuleReadInProcessHasTheFilesName`：经 `asPointerWrapper(in:)` 在进程内读的结果与文件一致 |
| `MalformedDescriptorTests` | 认不得的 kind、越界的计数读成「没有」而不是让进程停下 |

## 相关文档

- [MachOSwiftSection.md](../MachOSwiftSection.md)：所属模块的总结。
- [SwiftSectionRepresentable.md](SwiftSectionRepresentable.md)：descriptor 从哪来。
- [TargetGenericContext.md](TargetGenericContext.md)：泛型 context，trailing objects 的第一段。
- 提案 [0026](../../../Evolutions/0026-missing-abi-structures.md)（补齐五组缺失的 ABI 结构）、[0087](../../../Evolutions/0087-resolvable-locatable-layout-wrapper-macro.md)（样板宏）、[0057](../../../Evolutions/0057-reading-context-migration.md)（读取接口统一到 `ReadingContext`）。
