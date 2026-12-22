# SwiftTypeNameResolution 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。

## 模块定位

SwiftTypeNameResolution 是打印器与 [swift-type-indexing](https://github.com/MxIris-Reverse-Engineering/swift-type-indexing) 之间的适配层。打印器（`SwiftPrinting`）只定义几个提问的角色：`ModuleNameResolving`（`__C.NSString` 属于哪个模块）、`CImportedNameResolving`（一个 C 名字在 Swift 里叫什么）、`MovedTypeModuleResolving`（被 `@_originallyDefinedIn` 搬过家的 Swift 类型现在声明在哪个模块）。本模块用 swift-type-indexing 的 `TypeDatabase` 回答它们，于是 `__C.UICellConfigurationState` 印成 `UIKit.__UICellConfigurationState`，`CoreGraphics.CGFloat` 印成 `CoreFoundation.CGFloat`。

SDK 索引本身（读模块 interface、API notes、依赖镜像的 ObjC 名字）在 swift-type-indexing 包里，说明在它的 [TypeIndexingPipeline.md](https://github.com/MxIris-Reverse-Engineering/swift-type-indexing/blob/main/Documentations/Internal/TypeIndexingPipeline.md)；它从本仓库搬出去的经过见提案 [0105](../../Evolutions/0105-swift-type-indexing-package.md)。本模块留在本仓库的是：知道本仓库读取器与 Swift metadata 的那部分，比如镜像导出了哪些 CF 类型、根镜像的描述符引用了哪些 CF 类。

**只在 macOS 上有内容**：每个源文件都包在 `#if os(macOS)` 里，`TypeIndexing` 和 `ObjCTypeIndexing` 也只在 macOS 上作为依赖（它们要 sourcekitd 和 SDK）。provider 与两个解析器还标着 `@available(macOS 13.0, *)`。本仓库里唯一的调用方是 `SwiftSectionKit` 的 `InterfaceRequest`，只在 `interface --resolve-c-module-names` 或 `--resolve-moved-type-modules` 时挂上；`dump`、`diff`、`snapshot`、`evolution` 不挂任何类型名解析器。

## 从哪读起

1. `SwiftInterfaceBuilderTypeNameProvider.swift`：一站式入口，看 `init`、`setup()` 与 `declaredTypeNameSources(root:dependencies:)` 怎么组装数据库。
2. `TypeDatabaseTypeNameResolver.swift`、`TypeDatabaseMovedTypeModuleResolver.swift`：三个角色各自怎么转给 `TypeDatabase`。
3. `CFDeclaredTypeNames.swift`、`ImageDeclaredTypeNames.swift`：私有 CF 类型的来源，配合提案 [0108](../../Evolutions/0108-private-cf-type-modules.md) 读。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| builder 的 provider | `SwiftInterfaceBuilderTypeNameProvider.swift` | 按二进制的平台建 `TypeDatabase`，按依赖集索引，作为 `SwiftInterfaceBuilder` 的 extra data provider 同时扮演三个角色 |
| 打印器的解析器 | `TypeDatabaseTypeNameResolver.swift`、`TypeDatabaseMovedTypeModuleResolver.swift` | 可以直接经 `addTypeNameResolver(_:)` 挂到 `SwiftDeclarationPrinter` 上，不经 builder |
| 镜像声明的类型名 | `CFDeclaredTypeNames.swift`、`ImageDeclaredTypeNames.swift` | 实现 swift-type-indexing 的 `DeclaredTypeNameSource`：镜像导出的 CF 类型，以及 ObjC 名字加 CF 类型合成的一个来源 |

## 重要类型

- `SwiftInterfaceBuilderTypeNameProvider`：`init?` 读 `LC_BUILD_VERSION` 映射到 `SDKPlatform`，没有就返回 nil（没有平台就没有 SDK 可查）；`resolutions` 选做哪几件事（`SDKTypeNameResolutions.cImportedModules`、`.movedTypeModules`），没被要求的角色一律答 nil。`setup()` 只索引二进制实际链接的 SDK 模块（module filter 按依赖镜像的模块名），第一次跑一个 SDK 要生成这些模块的 interface；只要搬家模块时用一个什么都不选的 filter，不碰 sourcekitd。`supplementaryAPINotesURLs` 是用户补的类型映射，在 SDK 的 API notes 之后加载、覆盖它们（提案 [0010](../../Evolutions/0010-community-type-mapping-bundles.md)，格式见 [SupplementaryTypeMappings.md](../../SupplementaryTypeMappings.md)）。
- `TypeDatabaseTypeNameResolver`：模块名与 Swift 名两个问题；`ImportedTypeNameCategory.init(_:)` 把打印器的类别一一映射过去。几个打印器可以共用一个数据库（`TypeDatabase` 是 actor）。
- `TypeDatabaseMovedTypeModuleResolver`：带上二进制构建时的 SDK 版本（`LC_BUILD_VERSION` 的 `sdk`）。用 macOS 14 SDK 构建的 SwiftUI 自己声明 `View`，所以只有用 macOS 15 及以后的 SDK 构建的镜像，`SwiftUI.View` 才印成 `SwiftUICore.View`（提案 [0107](../../Evolutions/0107-moved-swift-type-modules.md)）。
- `CFDeclaredTypeNames`：按 CF 的约定，导出 `_<Name>GetTypeID` 就说明镜像定义了 `<Name>Ref`；私有函数带前导下划线时同时给出去掉下划线的名字（`__LSASNGetTypeID` → `_LSASNRef`、`LSASNRef`）。
- `ImageDeclaredTypeNames`：一个依赖镜像的 ObjC 名字（MachOObjCSection 的 `ObjCDeclaredTypeNames`）与 CF 类型合成一个来源。

## 关键契约

- **`TypeDatabase` 每个镜像路径只留第一个来源**，同路径的第二个会被静默跳过。所以依赖镜像必须登记成一个 `ImageDeclaredTypeNames`，不能分别登记 ObjC 名字和 CF 类型；根镜像只登记 CF 类型（它不在 module filter 里）。
- **来源的顺序就是查找顺序**：先根镜像的 CF 类型（根自己定义的类型算它自己的），再按依赖顺序逐个依赖镜像。只有 SDK 的 interface 与 API notes 都没归属的名字才查这些来源。
- **CF 导出只用来定位，不用来判定**：一个 `GetTypeID` 导出只有在根镜像的 foreign class 描述符证实它是 CF 类时才认领名字（`cfTypedefNames(referencedBy:)`：C 导入、从 typedef 提升、不是 related entity 的 class 描述符，取 ABI 名或描述符自己的名字）。否则 `_CFGetTypeID` 会给出不存在的 `CFRef`，或者一个导出碰上同名但不是 CF 类的 typedef。
- **搬家模块只用于显示**：它只改打印出来的模块名，永远不能进查找键，也不能进 diff、snapshot、evolution 的路径，那些按 mangled 名比较，mangling 里保留的是原来的模块。
- **失败是可选值，不是错误**：provider 建不出来时由 `InterfaceRequest` 报警告并照常输出；依赖镜像的 ObjC 元数据读不出时 `TypeDatabase` 记日志、跳过这个镜像。

## 测试锚点

`Tests/SwiftTypeNameResolutionTests/`：`TypeDatabaseTypeNameResolverTests` 钉住类别映射、构建平台到 SDK 的映射、模块名与 Swift 名的回答；`TypeDatabaseMovedTypeModuleResolverTests` 钉住按镜像的 SDK 版本回答、只开搬家模块时不答 C 导入问题、默认 `resolutions` 不变；`CFDeclaredTypeNamesTests` 钉住文件与进程内镜像给出同样的 typedef 名、CoreSVG 声明 `CGSVGDocumentRef`；`ImageDeclaredTypeNamesTests` 钉住一个来源同时列出 ObjC 类与 CF 类型；`PrivateCFTypeModuleTests` 端到端钉住私有 CF 类型印在导出它的镜像下、根自己定义的印在根的模块下、不是 CF 类的 typedef 不被认领、不挂 provider 时保持裸名。

## 相关文档

- [SwiftPrinting.md](SwiftPrinting.md)：解析器的几个角色与打印器在哪里提问。
- [SwiftInterface.md](SwiftInterface.md)：`SwiftInterfaceBuilder` 与 extra data provider。
- 提案 [0105](../../Evolutions/0105-swift-type-indexing-package.md)（索引搬成独立包）、[0106](../../Evolutions/0106-c-imported-type-name-spelling.md)（C 导入类型印 Swift 名）、[0107](../../Evolutions/0107-moved-swift-type-modules.md)（搬家的 Swift 类型）、[0108](../../Evolutions/0108-private-cf-type-modules.md)（私有 CF 类型的模块）、[0010](../../Evolutions/0010-community-type-mapping-bundles.md)（补充 API notes）。
- swift-type-indexing 的 [TypeIndexingPipeline.md](https://github.com/MxIris-Reverse-Engineering/swift-type-indexing/blob/main/Documentations/Internal/TypeIndexingPipeline.md)。
