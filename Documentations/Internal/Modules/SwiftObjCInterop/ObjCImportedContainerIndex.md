# `ObjCImportedContainerIndex`

> 类型参考文档（type reference），属于 [SwiftObjCInterop 模块](../SwiftObjCInterop.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/SwiftObjCInterop/ObjCImportedContainerIndex.swift`；本文连带讲 `ObjCImportedMemberBuilder.swift`、`ObjCImportedMemberNodes.swift`、`ObjCImportedTypes.swift`、`ObjCSwiftTypeCompatibility.swift`、`ObjCImporterNaming.swift`、`ObjCImporterVerbs.swift`、`ObjCTypeEncoding.swift`、`ObjCInstanceVariableSwiftType.swift`。

## 它是什么

镜像里的 ObjC 类、category 与协议，按 Swift 导入它们的样子读出来，交给 SwiftDeclaration 的 `ObjCImportedClassDefinition` / `ObjCImportedCategoryDefinition` / `ObjCImportedProtocolDefinition`（提案 [0090](../../../Evolutions/0090-objc-imported-declarations.md)）。这条导入管线的第一步是 `ObjCImportedContainerIndex`：每个类与 category 一条 `ObjCImportedContainerRecord`，记方法（selector、方法表编码、IMP 偏移）、属性（名字与特性串）、采纳的协议、父类、Swift 位，**只存名字与编码**，不存 `NodeReference`。类按运行时名查，category 按 `uniqueName`（`NSView(NSTouchBar)`）查，协议记录沿用 [`ObjCProtocolRecord`](SwiftDeclaredObjCProtocolIndex.md#读-protocol_tobjcprotocolrecord)，同名时取 Swift 发出的那份。

镜像可能定义上千个类，所以 SwiftIndexing 只交出名字列表（`classRuntimeNames(in:)`、`categoryUniqueNames(in:)`），定义按需造、第一次打印时才建成员（见 [`SwiftDeclarationIndexer`](../SwiftIndexing/SwiftDeclarationIndexer.md#objc-导入声明的入口)）。

```text
ObjCImportedContainerIndex.classRecord(named:in:)       // names and encodings, per image
└─ ObjCImportedMemberBuilder                            // one ObjCImportedMember per method or property
   ├─ ObjCImporterNaming                                // the selector's Swift name
   ├─ ObjCTypeEncodingParser.methodType(from:matchingArgumentsOf:)
   ├─ ObjCImportedTypes                                 // encoding → Swift type tree
   └─ ObjCImportedMemberNodes                           // the demangle tree the printers print
```

## 读记录：只读类自己的表

- **导入一个类只读类自己的表。** dyld cache 预先把 category（含别的镜像的）附加到类上，类的表成了「多张表的表」，附加的 category 在前、类自己的那张在最后。导入的类像头文件那样只显示它的镜像声明的部分，所以用 `importedMethods(of:)` / `importedProperties(of:)` / `importedProtocolNames(of:)` 只取自己那张；`methods(of:)` 读全部，那是成员表要的，导入不用它。本镜像的 category 单独成记录，别的镜像的永远不属于它。
- **同镜像的 category 早被链接器并进了类。** 给本镜像的类写的 category（ObjC 的、Swift `extension` 编出来的、`@objc(Name) @implementation` 的）不会出现在 `__objc_catlist` 里，事后也分不出来；只有给别的镜像的类写的 category 还是 category。夹具（`ObjCImplementationFixture`）因此整个没有 `__objc_catlist`。
- 同一个 selector 只取第一次出现的（消息先到达的那张表），同名属性只取一次；同名的类保留第一个 class object。文件里 category 的目标类只有 bind 进来时才有名字，本镜像的类经指针读回名字。

## 建成员：`ObjCImportedMemberBuilder`

把一条记录建成 `ObjCImportedMember`，形状和编译器会 demangle 出来的成员符号一样，成员打印器照常打印。

- 属性排在 getter 的位置，getter 与 setter 不单列；不导入的 selector 跳过。
- 参数类型先取类采纳的协议里同一 selector 的扩展编码，参数个数对不上时退回方法表的编码，再对不上就不建这个成员。
- 所有权（`strong`、`@NSCopying`、`weak`、`unowned(unsafe)`）与是否要 `@objc(selector)` 也在这里定：导入出的 Swift 名字不一定是 SDK 给的那个，打印器用 `@objc(selector)` 钉住 selector。
- `ObjCImportedMemberNodes` 造方法、属性、subscript 的 demangle 树；Swift 声明的 `@objc` 协议的要求也经它建。

## 命名规则：`ObjCImporterNaming`

`ObjCImporterNaming`（词表在 `ObjCImporterVerbs`）移植自 Swift 仓库 `lib/Basic/StringExtras.cpp` 的 `omitNeedlessWords` 与 `lib/ClangImporter/ImportName.cpp`。它、`ObjCImporterVerbs` 与 `ObjCTypeEncoding` 三个文件不读 Mach-O。导入命名按 selector 的冒号数与编码的参数一一配对，所以编码必须先过 `ObjCTypeEncodingParser.methodType(from:matchingArgumentsOf:)`：参数个数对不上的编码不导入，类成员与协议要求两条路径都走它（体检第 2 条：协议要求那条路径曾漏掉这一步，个数对不上时越界崩溃）。

为类与 category 的成员，它还有三条只在那里用到的规则：

- 返回对象的类方法，selector 开头与类名末尾对得上时按工厂方法导入成初始化器（`ImportedName.Kind.factoryInitializer`，传 `factoryInitializerClassName`）；
- 属性名经 `importedPropertyName`：`BOOL` 属性取 getter 名，开头的缩写词改小写，再按属性的规则删减（不删本类型名）；
- error 约定只认 selector 里名为 `error` 的那一段。

## 类型：`ObjCTypeEncoding` 与 `ObjCImportedTypes`

`ObjCTypeEncoding` 解析 ObjC 方法与属性的类型编码，包括 Swift 发出的扩展编码（`@"NSString"`、`@"<NSCopying>"`、block 签名）。一个类型嵌在另一个里（指针的指向、数组的元素、block 的返回与参数）不超过 `ObjCTypeEncodingParser.maximumNestingDepth`（64）层，更深的编码读不出类型：解析与之后对结果的每次遍历都按层递归，一万个 `^` 曾让 512 KB 的线程栈溢出（2026-11-29 代码库体检第 13 条，`ObjCTypeEncodingNestingTests`）。

`ObjCImportedTypes` 把编码里的类型换成 Swift 的类型树：

- 对象是 `T!`，`NSString` 这类桥接成值类型；`ObjCBridgedStructures` 记哪些类导入成值类型，`@NSCopying` 据此判断。
- `r*` 即 `const char *` 是 `UnsafePointer<Int8>`，`*` 是 `UnsafeMutablePointer<Int8>`。
- C 数组照 ClangImporter 导入成元组，单元素的是元素本身；超过 4,096 个元素的导入不了，指针指向它时是 `OpaquePointer`；嵌套数组展开超过 65,536 个元素也按导入不了处理。
- 给 `@objc @implementation` 存储属性用的两个入口（提案 [0112](../../../Evolutions/0112-objc-ivar-type-recovery.md)：`Wvd` 被剥掉时从 ObjC 一侧还原类型）：`triviallyRepresentedTypeNode` 按「原样表示」读完整的 ivar encoding，不桥接，`id` 是 `AnyObject`；`bridgedTypeNode` 按导入规则读 `?` ivar 对应的 ObjC 属性类型。两者对 block、指向结构体的指针、位域等给不出确定类型的返回 `nil`。
- `ObjCInstanceVariableSwiftType` 组合这两条，`ambiguity` 记下 ObjC 一侧分不开的两种声明：编译器对 `weak` 与 `unowned(unsafe)` 都写 `W`、存储都写 `?`；只读的桥接值与只读的 `unowned(unsafe)` 类（ivar 只占一个指针时）也一样。打印端照旧印常见的读法，后面用注释写出另一种（2026-11-29 代码库体检第 2 条，更正了提案 0112 的一条前提）。

`ObjCImplementationClassFacts.objcProperty(storedIn:swiftPropertyName:)` 给出存储属性对应的 ObjC 属性（`V<ivar 名>`）。`-O` 下 setter 常被内联进 thunk、不留符号，可写与否、是否 `weak` 要看它的特性串，interface 因此不再把这样的属性打成 `let`。

## 与 Swift 一侧合并：`ObjCSwiftTypeCompatibility`

Swift 实现的类以 Swift 一侧为准（提案 [0096](../../../Evolutions/0096-swift-first-imported-declarations.md)），ObjC 成员按名字配给 Swift 成员时，`ObjCSwiftTypeCompatibility` 核对类型。只认明显对不上的两种，可能桥接的一律算相容，猜测永远不拒绝配对：

- 对象（`@`，block 除外）对实现它的模块**自己定义**的 struct / enum：`SceneHosting.ScenePresentationSettings` 不可能是 `-[SHScenePresentation settings]` 的返回值；别的模块的值类型可能桥接（`String`、`Data`、`UTType`），不判。
- 标量（整数、浮点、`BOOL`）对类或 existential。

它也是「同名的 Swift 属性是另一个声明」的证据：头文件标了 `NS_REFINED_FOR_SWIFT` 的属性在 Swift 里叫 `__name`，原名留给一个纯 Swift 的属性。比 selector 前用 `ObjCMemberShape.removingRefinedForSwiftPrefix` 去掉这个 `__`（见 [ObjCMemberTable](ObjCMemberTable.md#objcmembershape两套不同的规则)）。

## 测试

- SwiftObjCInteropTests：`ObjCImporterNamingTests`、`ObjCImporterNamingClassMemberTests`、`ObjCImportedMemberBuilderTests`（进程内的 AppKit）、`ObjCSwiftTypeCompatibilityTests`（SceneHosting 的符号）、`ObjCInstanceVariableSwiftTypeTests`、`ObjCTypeEncodingNestingTests`。
- SwiftInterfaceTests 的 `ObjCImportedDefinitionTests`（ObjC 声明导入成 Swift，含与 Swift 合并）、`ObjCImplementationInstanceVariableFactsTests`。

## 相关文档

- [SwiftObjCInterop.md](../SwiftObjCInterop.md)：所属模块的总结。
- [SwiftDeclaration.md](../SwiftDeclaration.md)：`ObjCImported…Definition` 三个定义类型。
- [ObjCImplementationClassRecognition.md](../../ObjCImplementationClassRecognition.md)。
