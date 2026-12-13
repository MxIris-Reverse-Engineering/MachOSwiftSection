# SwiftSectionMacros 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。

## 模块定位

SwiftSectionMacros 是 ABI 层的宏插件（`Sources/Support/SwiftSectionMacros/`，SwiftPM 的 `.macro` target，只依赖 swift-syntax）。它实现两个宏，都为了省掉 ABI 模型里成百上千处一模一样的样板：

| 宏 | 声明在 | 实现 | 贴在哪 |
|---|---|---|---|
| `@ResolvableLocatableLayoutWrapper` | `MachOSwiftSection` 的 `Utils/ResolvableLocatableLayoutWrapper.swift` | `ResolvableLocatableLayoutWrapperMacro` | 每个 descriptor / metadata / 记录的 wrapper struct（98 处） |
| `@Layout` | `SwiftSectionUtilities` 的 `Macros/Layout.swift` | `LayoutMacro` | 布局协议，如 `ContextDescriptorLayout`、`TypeContextDescriptorLayout`、`StructMetadataLayout`（31 个文件） |

插件入口是 `MachOMacroPlugin.swift` 里的 `MachOMacroPlugin`，这个名字是 target 改名为 SwiftSectionMacros 之前留下的。宏的**声明**不在本模块：`@ResolvableLocatableLayoutWrapper` 要在 `conformances:` 里写出 MachOKit 与 MachOKitExtensions 的协议，只有 `MachOSwiftSection` 看得到它们（提案 [0087](../../Evolutions/0087-resolvable-locatable-layout-wrapper-macro.md)）；`@Layout` 不涉及这些协议，留在 `SwiftSectionUtilities`（`package`，本包之外用不到）。

## 从哪读起

1. 先看一个宿主怎么写：`Sources/ABI/MachOSwiftSection/Models/Type/Struct/StructDescriptor.swift`（一个 `@ResolvableLocatableLayoutWrapper` 加一个 `Layout`）与 `Models/ContextDescriptor/ContextDescriptorLayout.swift`（一个 `@Layout` 协议）。
2. 再读 `ResolvableLocatableLayoutWrapperMacro.swift`：两个角色，各几十行。
3. `LayoutMacro.swift` 只在新增布局协议、或要查某个 `offset(of:)` 为什么算出那个数时才需要读。

## `@ResolvableLocatableLayoutWrapper`

```swift
import MachOKit
import MachOBase

@ResolvableLocatableLayoutWrapper
public struct MethodDescriptor {
    public struct Layout: LayoutProtocol {
        public let flags: MethodDescriptorFlags
        public let implementation: RelativeDirectRawPointer
    }
}
```

- **member 角色**生成 `LocatableLayoutWrapper` 的三项存储要求：`var layout: Layout`、`let offset: Int`、`init(layout:offset:)`，访问级别与宿主相同。宿主自己已经写了其中某项，就跳过它并发一条 warning；贴在 struct 以外的声明上报 error。
- **extension 角色**补上宿主还没有的遵循。声明里的 `conformances:` 写出整条协议链（`LocatableLayoutWrapper, Resolvable, LayoutWrapper, Equatable, Sendable`），编译器只把缺的那些交给宏，宏生成一个 `extension X: <缺的协议> {}`。宿主声明成某个细化协议（`MetadataProtocol`、`ContextDescriptorProtocol`、`TopLevelDescriptor`……）时，那个协议本身带着 `Layout` 约束，必须写在声明处，宏这时什么也不补。
- **宿主文件必须 `import MachOKit`。** 展开出的扩展写着 `LayoutWrapper`，这个名字只有 MachOKit 导出，`MachOBase` 不再导出；漏了报「cannot find type 'LayoutWrapper' in scope」，位置指在宏展开里，看不出是哪个文件缺 import。
- **为什么写出整条链**：只写顶上两个协议时，Swift 6.3 下 `TypeMetadataRecord.layoutSize` 在一个文件里报「requires that 'TypeMetadataRecord' conform to 'LayoutWrapper'」，同一行在另一个文件里能编过，取决于编译顺序。

`LayoutWrapper` 对 `Layout` 是 `@dynamicMemberLookup`，所以宿主不需要、也不应该再写只转发字段的属性。

## `@Layout`

贴在布局协议上，把协议里的 `var` 要求当作字段，按声明顺序给它的**直接**字段算偏移，生成：

- peer：`public enum <协议名>Field`，每个字段一个 case（没有字段时是 `__empty`），附一个静态的 `_cachedOffsets`。
- extension：实例与静态的 `offset(of:)`、`pointer(from:of:)`。member 角色在协议里声明同样的要求。

调用方写 `layout.offset(of: .parent)` 或 `ClassMetadataObjCInterop.Layout.offset(of: .flags)`；每层协议各有自己的字段枚举，重载按枚举类型区分。`SwiftObjCInterop`、`SwiftThunkAnalysis` 也直接用它取字段偏移。

它的算法很朴素，有三个前提，违反了不报错、只会算错：

- **不补对齐**：偏移是前面各字段 `MemoryLayout<字段类型>.size` 的累加。只适用于天然对齐的布局。
- **父协议取继承列表的最后一项**：起点是它的 `<父协议名>Field._cachedOffsets.endOffset`（最后一项是 `LayoutProtocol` 时从 0 开始）。继承列表里把别的协议写在最后，起点就错了。
- **具体的 `Layout` struct 要按协议里的顺序存储字段**：宏只看协议，不看遵循它的 struct。

另一种并存的写法是 MachOKitExtensions 的 `offset(of: \.field)`（key path 加 `MemoryLayout.offset(of:)`），它看的是具体 struct 的真实布局，没有上面三个前提；`resolvedDirectOffset(from:)` 用的就是它。

## 关键契约

- 宏只生成存储和遵循，不生成任何读取逻辑；读取写在宿主的扩展里，签名是 `in context: some ReadingContext`。
- 改宏的展开会改动 98 个宿主的公开 API。`PublicMemberScanner`（覆盖检查读源码，不读宏展开）专门把宏生成的 `layout` / `offset` 加回期望集合，改动生成的成员时要同步它。

## 测试锚点

本仓库没有宏展开的快照测试，宏由用它的代码间接钉住：

- `LayoutTests`（MachOSwiftSectionTests）：`ContextDescriptor.Layout` 与 `TypeContextDescriptor.Layout` 的 `@Layout` 字段偏移。
- `RecordLayoutRelationTests.layoutStructsHaveTheRuntimeSizes`：各 `Layout` struct 的大小等于运行时的大小。
- `ABIModelCoverageTests.everyPublicMemberIsDescribedOrHandWritten`：经 `PublicMemberScanner`，宏宿主的 `layout` / `offset` 仍在覆盖契约里。
- 整个 `MachOSwiftSection` 能编译本身就是 extension 角色与 `import MachOKit` 要求的检查。

## 相关文档

- [MachOSwiftSection.md](MachOSwiftSection.md)、[MachOSwiftSection/ContextDescriptorWrapper.md](MachOSwiftSection/ContextDescriptorWrapper.md#契约与陷阱)：宿主一侧的规矩。
- 提案 [0027-locatable-layout-wrapping-macro](../../Evolutions/0027-locatable-layout-wrapping-macro.md)（引入宏，当时叫 `@LocatableLayoutWrapping`，只生成存储）、[0087-resolvable-locatable-layout-wrapper-macro](../../Evolutions/0087-resolvable-locatable-layout-wrapper-macro.md)（改名并补上遵循）。两份提案里的 target 名 `MachOMacros` 即现在的 SwiftSectionMacros。
