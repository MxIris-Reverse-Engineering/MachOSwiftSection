# SwiftObjCInterop 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`SwiftObjCInterop/`](SwiftObjCInterop/) 目录下。模块从 SwiftInspection 拆出的来历见提案 [0089](../../Evolutions/0089-swift-objc-interop-module.md)。

## 模块定位

本模块回答「一个 Swift 类型在 Objective-C 一侧留下了什么」：Swift 类的 class object（`__objc_classlist` 与 `class_ro_t`）、`@objc @implementation` 类、Swift 里声明的 `@objc` 协议（`protocol_t`）、类的 ObjC 方法表与祖先链、把 selector 翻回 Swift 名字的 ClangImporter 命名规则，以及镜像里的 ObjC 类、category 与协议按 Swift 导入它们的样子读出的成员。dump 与 interface 里的 `@objc`、`override`、`@objc(selector)`、`@objc @implementation`、改过的 ObjC 类名、`@objc` 协议与 ObjC 协议遵循，都从这里取事实。

它紧挨在 SwiftInspection 之上，用到 SwiftInspection 的只有三样：`SymbolicDemangler`（从描述符造类型名）、`NodeTypeNaming`（节点 → 限定名）与 `GenericParameterDepthLayout`（泛型类的参数分层）；SwiftInspection 反过来不用本模块的任何东西。MachOObjCSection 从这一层进入 Swift 侧的模块栈，SwiftInspection 及其以下都不依赖它。

消费方：SwiftThunkAnalysis 的 `ObjCMembers` 造成员表（联结要解码 thunk，所以造表在那里、表在这里）；SwiftLayout 排 Swift 子类的字段时，改过运行时名的类的 `instanceStart` 从 `SwiftClassObjectIndex` 取，existential 布局认 `@objc` 协议时靠 `SwiftDeclaredObjCProtocolIndex` 认出源码改过名的那些；SwiftDeclaration 与 SwiftIndexing 把事实写进声明模型；SwiftDump、SwiftPrinting、SwiftDeclarationRendering 打印它们；TypeRelationships 配对一个类的 ObjC 与 Swift 两面时，Swift 类的运行时名从 `SwiftClassObjectIndex` 取；SwiftSectionKit 的 `dump` 有自己的 ObjC 段。

## 从哪读起

1. 读 [`ObjCClassHierarchy`](SwiftObjCInterop/ObjCClassHierarchy.md)：一个类的方法表与祖先链从哪来（宿主的接缝，或库自己的 `ObjCClassMethodIndex`），独立文件的链怎么经 `ObjCAncestorResolver` 走完。
2. 再读 [`ObjCMemberTable`](SwiftObjCInterop/ObjCMemberTable.md) 与造它的 [`ObjCMembers`](SwiftThunkAnalysis/ObjCMembers.md)：`@objc` / `override` / 显式 selector 三个事实怎么落到一张表上。
3. 改「ObjC 声明长成什么样的 Swift」，从 [`ObjCImportedContainerIndex`](SwiftObjCInterop/ObjCImportedContainerIndex.md) 的导入管线读起；改 `@objc` 协议，读 [`SwiftDeclaredObjCProtocolIndex`](SwiftObjCInterop/SwiftDeclaredObjCProtocolIndex.md)。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| Swift 类在 ObjC 一侧的样子 | `SwiftClassObjectIndex`、`SwiftClassWithoutClassObjectIndex`、`CustomObjCClassName`、`ObjCRuntimeNames`、`ClassHierarchyDumper` | 改过运行时名的类、每个非泛型 Swift 类的运行时名、没有 class object 的类、运行时名与 Swift 节点互转 |
| `@objc @implementation` 类 | `ObjCImplementationClassIndex`、`ObjCImplementationClassFacts`、`ObjCInstanceVariableSwiftType` | 认出纯 ObjC class object 形态的 Swift 类，配 ivar 与 `Wvd` 符号 |
| ObjC 协议 | `SwiftDeclaredObjCProtocolIndex`、`ObjCProtocolAdoptionIndex`、`ObjCProtocolRecord`、`ObjCProtocolRequirements` | 没有描述符的 `@objc` 协议、没有 conformance record 的协议遵循 |
| 方法表、祖先链与成员 | `ObjCClassHierarchy`、`ObjCClassMethodIndex`、`ObjCAncestorResolver`、`ObjCMember`、`ObjCMemberShape` | 宿主接缝与库自己的读取器、依赖闭包里的祖先、成员表的值 |
| 命名规则与类型编码 | `ObjCImporterNaming`、`ObjCImporterVerbs`、`ObjCTypeEncoding` | ClangImporter 命名规则的移植与类型编码解析，不读 Mach-O |
| ObjC 声明导入成 Swift | `ObjCImportedContainerIndex`、`ObjCImportedMemberBuilder`、`ObjCImportedMemberNodes`、`ObjCImportedTypes`、`ObjCSwiftTypeCompatibility` | 类、category、协议按 Swift 导入的样子建成员 |
| 公共 | `SharedCacheEvictionGroup+SwiftObjCInterop`、`Extensions/MachORepresentableWithCache+ObjCReaderKinds` | 三个淘汰分组；`objcImplementationClassReader` |

两块没有单独成篇的：

- **`@objc @implementation` 类**（提案 [0046](../../Evolutions/0046-objc-implementation-class-recognition.md)）：SE-0436 的这种类编出来是纯 ObjC class object，没有 Swift 的 nominal type descriptor 与 field descriptor。`ObjCImplementationClassIndex` 联合 `__objc_classlist` 与符号表认出它们，给出 `ObjCImplementationClassFacts`：证据分 definitive 与 inferred 两档，ivar 按偏移值与 `Wvd` 符号配对，还有方法表。`Wvd` 被剥掉的存储属性由 `ObjCInstanceVariableSwiftType` 还原类型（见 [`ObjCImportedContainerIndex`](SwiftObjCInterop/ObjCImportedContainerIndex.md#类型objctypeencoding-与-objcimportedtypes)）。实现说明 [ObjCImplementationClassRecognition.md](../ObjCImplementationClassRecognition.md)。
- **`ClassHierarchyDumper`**（`@_spi(Internals)`，已废弃）：沿 Swift 类的元数据一路走进 ObjC 父类，列出整条继承链，只用于进程内的 `MachOImage`，泛型类没有答案。改用 [TypeRelationships](TypeRelationships.md) 的 `RelationshipGraph.superclassChain(of:)`。同一文件里 `ObjCClass64` 的几个协议遵守不属于它，照常使用。

## 重要类型

- [`ObjCClassHierarchy`](SwiftObjCInterop/ObjCClassHierarchy.md)：成员恢复需要的 ObjC 一侧事实；连带 `ObjCClassHierarchyProviding` 接缝、`ObjCClassMethodIndex`、按 Swift 名字找类（`SwiftClassObjectIndex`、`SwiftClassWithoutClassObjectIndex`、`ObjCRuntimeNames`）与 `ObjCAncestorResolver`。
- [`ObjCMemberTable`](SwiftObjCInterop/ObjCMemberTable.md)：一个类的成员表，`ObjCMember` 的三档证据、按符号查找、名字档推断、`ObjCMemberShape` 的两套规则。
- [`SwiftDeclaredObjCProtocolIndex`](SwiftObjCInterop/SwiftDeclaredObjCProtocolIndex.md)：`@objc` 协议的配对、`protocol_t` 的读法、协议遵循、要求怎么起名。
- [`ObjCImportedContainerIndex`](SwiftObjCInterop/ObjCImportedContainerIndex.md)：ObjC 声明导入成 Swift 的管线、命名规则、类型编码与类型。

## 关键契约

- **SwiftInspection 不依赖本模块。** 新的 ObjC 侧代码放在这里，放回 SwiftInspection 会让它重新依赖 MachOObjCSection。
- **按名字查 Swift 类的 ObjC 侧查找，查不到时回退到 `SwiftClassObjectIndex`**：改过运行时名的类，按 Swift 名字推出的运行时名查不到。见 [按 Swift 名字找类](SwiftObjCInterop/ObjCClassHierarchy.md#按-swift-名字找类)。
- **运行时名读成 Swift 类节点一律经 `NodeTypeNaming.swiftClassNode(fromRuntimeName:)`**，不写 `hasPrefix("_Tt")`：文件里的 category 可能以 `_$s…CN`（Swift 4.2 是 `_$S…CN`）指名。
- **链没读全就不下否定结论**：`isAncestorChainComplete` / `isAdoptedProtocolSetComplete` 为假时，「不是 override」「不是继承来的 selector」都只是证明不了。
- **按镜像的索引都是 `SharedCache`**，淘汰分组在 `SharedCacheEvictionGroup+SwiftObjCInterop.swift`：`objcImplementationClasses`、`objcHierarchy`、`objcAncestorResolver`，三个分组的字符串从 SwiftInspection 时期起没变。持有符号索引里的东西的缓存在创建处声明跟随 `swiftSymbolStore`（0.25.0 之前叫 `symbolStore`，那个名字现在属于 MachOKitExtensions 的 C/C++ 符号索引）；只存名字与编码的三个（`SwiftDeclaredObjCProtocolIndex`、`ObjCProtocolAdoptionIndex`、`ObjCImportedContainerIndex`）不声明。
- **build closure 经 `objcImplementationClassReader` 转型读取器**：得到 `MachOFile`、`MachOImage`，或宿主包装器底下的那个读取器，不写 `as? MachOFile` / `as? MachOImage`。`ObjCImplementationClassReading` 是本模块自己的协议，外面的包装器无法遵循。
- **导入一个类只读类自己的表；同镜像的 category 早被链接器并进了类。** 见 [读记录](SwiftObjCInterop/ObjCImportedContainerIndex.md#读记录只读类自己的表)。
- **日志的 subsystem 仍是 `com.machoswiftsection.swift-inspection`**：RuntimeViewer 按 subsystem 与 category 过滤日志流，拆模块时有意没改。

## 测试锚点

- `Tests/SwiftObjCInteropTests/`：命名规则、导入成员、类型编码与 ivar 类型、协议索引与要求、两个类索引，各套件归属见各类型文档的「测试」一节。
- 经过 dump 与 interface 的端到端：SwiftDumpTests 的 `ObjCMemberDumpTests`、`SwiftDeclaredObjCProtocolDumpTests`、`CustomObjCClassNameDumpTests`；SwiftInterfaceTests 的 `ObjCMemberRecoveryTests`、`ObjCImplementationClassRecognitionTests`、`CustomObjCClassNameInterfaceTests`、`ObjCImportedDefinitionTests`（含与 Swift 合并）。
- 缓存：SwiftIndexingTests 的 `PerImageCacheEvictionTests`（淘汰）；SwiftInspectionTests 的 `DyldCacheTwinImageTests`（同一构建在两个 dyld cache 里不串用 `ObjCClassMethodIndex` 的缓存）。

## 相关文档

- 各子系统的提案：[0046](../../Evolutions/0046-objc-implementation-class-recognition.md)（`@objc @implementation`）、[0047](../../Evolutions/0047-objc-ancestor-override-recovery.md)（祖先链与 `override`）、[0048](../../Evolutions/0048-objc-member-selector-recovery.md)（成员与显式 selector）、[0049](../../Evolutions/0049-objc-ancestor-dependency-closure.md)（祖先链走依赖闭包）、[0052](../../Evolutions/0052-objc-custom-class-name.md)（改过的 ObjC 类名）、[0078](../../Evolutions/0078-objc-classes-without-class-objects.md)（没有 class object 的类）、[0079](../../Evolutions/0079-swift-declared-objc-protocols.md)（Swift 声明的 `@objc` 协议）、[0090](../../Evolutions/0090-objc-imported-declarations.md)（ObjC 声明导入成 Swift）、[0096](../../Evolutions/0096-swift-first-imported-declarations.md)（Swift 实现的类以 Swift 一侧为准）、[0112](../../Evolutions/0112-objc-ivar-type-recovery.md)（ivar 类型还原）。
- 实现说明：[ObjCImplementationClassRecognition.md](../ObjCImplementationClassRecognition.md)、[ObjCMemberRecovery.md](../ObjCMemberRecovery.md)、[ThunkOnlyObjCMembers.md](../ThunkOnlyObjCMembers.md)、[CustomObjCClassNames.md](../CustomObjCClassNames.md)、[ClassesWithoutClassObjects.md](../ClassesWithoutClassObjects.md)、[SwiftDeclaredObjCProtocols.md](../SwiftDeclaredObjCProtocols.md)。
- 联结方法表与 Swift 成员的那一半：[SwiftThunkAnalysis.md](SwiftThunkAnalysis.md)。
