# `SwiftInterfaceEntryCatalog` 与条目的成员

> 类型文档，属于 [SwiftInterface 模块](../SwiftInterface.md)。来历与取舍见提案 [draft-member-addresses-and-type-interface](../../../Evolutions/draft-member-addresses-and-type-interface.md)。

## 它是什么

宿主不印整份 interface，而是列出一个镜像的类型，点一个看一个。这需要两条规则：镜像的 Swift 一侧有哪些条目，一个条目印哪些定义。它们原来在 RuntimeViewer 里、写成两段互不检查的代码，现在只有这一份：

- `SwiftInterfaceEntry`：列表里的一项。一个类型、一个协议，或这个镜像给别的镜像的类型加的东西；嵌套的类型与协议是它的子条目。
- `SwiftInterfaceDefinition`：一个条目印的一块，对应打印器的五种顶层定义。
- `SwiftInterfaceEntryCatalog`：从 `prepare()` 过的索引器算出条目，`definitions(of:)` 给出一个条目的各块，`entries(for:)` 按名字找条目。
- `SwiftInterfaceMember`：一块里的一个成员，带实现它的函数与地址，由 `SwiftInterfaceDefinition.members(in:)` 列出。

使用者：`InterfaceRequest.typeName`（`interface --type`）与 `MembersRequest`（`members`）、RuntimeViewer 的侧边栏与成员列表。

```swift
let catalog = SwiftInterfaceEntryCatalog(indexer: builder.indexer)
for entry in catalog.entries {
    let definitions = catalog.definitions(of: entry)
    let text = try await builder.printer.printDefinitions(definitions)
    let members = try definitions.flatMap { try $0.members(in: machO) }
}
```

## 哪个条目管什么

- **本镜像声明的类型或协议，什么都在自己的条目里**：声明、extension、协议遵守、分类采纳的 Objective-C 协议。
- **别的镜像的类型，这个镜像加的东西另成条目**，extension 与遵守各一个。只有分类采纳协议的类也有遵守条目。
- **从 C 导入的类型两边都有**。镜像里只有一份描述符拷贝，所以 Clang importer 随拷贝合成的遵守留在类型条目里，镜像自己写的 extension 与遵守另成条目。判断依据在 `SwiftInterfaceEntryGrouping`。
- **声明在 extension 里的类型与协议是被扩展类型的子条目**。索引器把它们挂在 extension 下，因为它们的父 context 是 extension；而印这块 extension 的是类型的条目。
- **协议的默认实现只出现一次**。顶层协议的由打印器跟在声明后面印（`printsDefaultImplementationExtensionsAfterDeclaration`），嵌套协议与声明在 extension 里的协议印在花括号里，后面跟不了 extension，由目录另列成块。取这份列表之前要先索引协议：开了 library evolution 的模块里，有些默认实现只有协议自己的索引遍才找得到。

## 契约

- **所有条目的定义合起来，恰好是整份 interface 在全局量之后印的那些，每个一次。** `SwiftInterfaceBuilder.printRoot()` 的分块是同一批定义的另一种排法，两边对不上就是漏印或重复印。`InterfaceEntryContractTests` 按打印事件逐个计数，跑 SwiftFixture、几个现编的 fixture 与 Combine；设环境变量 `SWIFT_SECTION_LARGE_SYSTEM_IMAGES` 时加跑 libswiftCore、Foundation、AppKit、SwiftUICore 与 SwiftUI。
- **用户做的泛型特化不在目录里。** 宿主自己包一个 `.type(_:)` 交给打印器或成员列表。
- **宿主要导出过滤时先装 `installExportFilterScope(types:protocols:)`**，与绕过 `printRoot()` 的其他宿主一样；经 `SwiftInterfaceBuilder.printEntries(_:of:)` 打印的不用自己装。

## 成员列表

- **有符号才在列。** 每个成员至少有一份实现，镜像没留符号的不列。接口里带地址注释的，成员列表里都有；反过来列表多两种接口不印的：折叠掉的宏生成成员、属性包装器合成的存储与投影。类的 `init` 以分配实例的那个函数（`…fC`）在列；子类调用的那个（`…fc`）声明模型没有收，列表里也没有，`Kind.initializer` 目前用不到。
- **协议要求也列，`isRequirement` 为 `true`**，地址是描述符里那条记录的，不是代码。`members` 命令把它们去掉。
- **`static` 存储属性的存储也算一份实现**，role 是 `storage`：那是数据的地址。接口的地址注释印它，不列就会对不上。
- **地址只是属性，不当身份**：链接器把相同的函数体折叠到一起，两个成员可以同一个地址，两个都列。

## 成员的键

`identifier` 由 `MemberIdentifier`（`SwiftDeclaration`，`package`）一处算出，打开 `SwiftDeclarationPrintConfiguration.marksMembers` 时，打印器给这个成员的文本包的 `AnnotationRegion.Kind.member(_:)` 用的是同一个键，所以从一行文本能找到成员，从成员也能找到它的位置。

| 成员 | 键 |
|---|---|
| 函数、initializer、变量、下标 | 第一个函数符号的 mangled 名；`static` 存储属性跳过存储，取第一个 accessor |
| 存储属性、枚举 case | `field:<名字>` |
| `deinit` | `deinit` |
| 关联类型、协议遵守里的 `typealias` | `associatedtype:<名字>` |
| `@objc` 协议的要求 | `requirement:-<selector>` 或 `requirement:+<selector>` |

- **只在一块定义里唯一。** 协议的一个默认实现满足两条要求时，类型的两块遵守都会列它。跨块比较要带上是哪一块。
- **有标记、没有列表项的**：枚举 case、关联类型、没留 accessor 的存储属性、`@objc` 协议的要求。它们没有代码。
- **没有标记的**：符号被剥掉的协议要求（打印成注释，没有可用的键）、全局函数与变量（不属于任何条目）、按 Objective-C 方法改写出来的导入声明（归 `ObjCInterfaceBuilder` 管）。

## 测试

- `SwiftInterfaceEntryCatalogTests`：上面每条归组规则一个用例，`InterfaceEntryFixture` 现编。
- `SwiftInterfaceMemberTests`：成员与键，地址逐个对照 fixture 自己的符号表与系统 cache 的导出表。
- `InterfaceEntryContractTests`：条目与整份 interface、地址注释与成员列表、标记的键与成员列表，三处互相对照。
- `MembersRequestTests`、`InterfaceTypeRequestTests`（SwiftSectionKit）：名字怎么找、怎么分组、报告怎么写。

## 相关文档

- [`SwiftInterfaceBuilder`](SwiftInterfaceBuilder.md)：整份 interface 的分块。
- [`SwiftDeclarationPrintConfiguration`](../SwiftPrinting/SwiftDeclarationPrintConfiguration.md)：六个 `marks…` 开关。
- [TypeRelationships](../TypeRelationships.md)：按名字找类型；一个镜像两种语言合并的类型列表 `declaredTypes(inImageAt:)`。
