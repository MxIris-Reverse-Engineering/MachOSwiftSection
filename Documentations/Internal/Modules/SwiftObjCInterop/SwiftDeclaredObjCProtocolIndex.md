# `SwiftDeclaredObjCProtocolIndex`

> 类型参考文档（type reference），属于 [SwiftObjCInterop 模块](../SwiftObjCInterop.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/SwiftObjCInterop/SwiftDeclaredObjCProtocolIndex.swift`；本文连带讲 `ObjCProtocolRecord.swift`、`ObjCProtocolAdoptionIndex.swift`、`ObjCProtocolRequirements.swift`。

## 它是什么

**Swift 里声明的 `@objc` 协议没有协议描述符**，`__swift5_protos` 从不列出它（提案 [0079](../../../Evolutions/0079-swift-declared-objc-protocols.md)）。它留下的是一条 kind 为 `ObjCProtocol` 的 `__swift5_fieldmd` 记录（`emitProtocolDecl` 在判断 `isObjC()` 之前就为模块声明的每个协议发一条），和一个装着要求的 ObjC `protocol_t`。`SwiftDeclaredObjCProtocolIndex` 按镜像把两者配成 `SwiftDeclaredObjCProtocol`：Swift mangling、限定名、证据（field descriptor，或运行时名）、配上的 `ObjCProtocolRecord`。

下游：SwiftIndexing 的 `indexObjCProtocols()` 据此造 `ObjCProtocolDefinition`；SwiftDump 的 `SwiftDeclaredObjCProtocolDumper` 打印它并经 `ObjCProtocolWitnesses` 找 witness；SwiftLayout 在 existential 布局里认 `@objc` 协议时，源码改过名的那些靠它认出来；`ObjCRuntimeNames` 把运行时名读回协议节点时也问它。

## 怎么配对

**哪些协议是本镜像的，看 `__swift5_fieldmd`，不看记录的 `IsSwift` 位。** Swift 给它**引用**的每个 Swift `@objc` 协议也发一份带这个位的记录；Objective-C 代码经生成的头文件引用 Swift 协议时，clang 还会发一份不带这个位的。两者的符号名不同（`_PROTOCOL_<name>` 与 `_OBJC_PROTOCOL_$_<name>`），一个镜像可能同时有两份，按名字配、优先取 Swift 的。

- 没改名的协议，配运行时名（`_TtP…`）demangle 出同一个限定名的记录。
- 改了名的（`@objc(Name)`），配运行时名就是自己 Swift 名的记录（常见的 `@objc(X) protocol X`），否则不配；`record` 为 `nil` 的协议 `hasExplicitObjCName` 为真。
- 不带反射元数据编译的镜像没有 field descriptor：运行时名 `_TtP…` 拼出本镜像某个模块的记录算本镜像的，改过名的协议就看不见了。这条路要沿每个描述符的父链走到模块；一个指回自己的父指针（只有坏二进制会有）曾让它永远走下去（2026-12-04 代码库体检第 8 条，`ObjCProtocolModuleNameCycleTests`）。

## 读 `protocol_t`：`ObjCProtocolRecord`

`ObjCProtocolRecord` 读四张方法表（必需 / 可选 × 实例 / 类）、属性表与扩展类型编码，按下标读整张表：MachOObjCSection 的 `extendedMethodTypes(in:)` 只返回第一条。扩展编码数组的每个槽是一个和通往它的字段一样的指针，文件里经读取器的 rebase 解析、进程内直接读。

扩展编码按方法在四张表里的位置一一对应，读不出的槽会让后面每个方法错配到别的方法的编码上，所以 `make` 逐个核对：擦掉类名、协议名与 block 签名后，扩展编码描述的签名要与方法表的编码相同（两边有一个解析不了就不作证），有一个对不上就整组不用（体检第 8 条）。部分读出的数组同样整组作废。

## 类对 ObjC 协议的遵循：`ObjCProtocolAdoptionIndex`

`@objc` 协议没有 witness table，编译器不为它发 conformance record；记录遵循的是 ObjC 元数据。编译器把声明写明的协议列进它为该声明发出的 class data 的协议表（`GenClass.cpp` 的 `visitConformances`），**同一模块里 extension 声明的遵循也折进类自己的 data**，所以 `class_ro_t` 也列它们；只有给**别的模块**的类写的 extension 才是 category、另外列出。`ObjCProtocolAdoptionIndex` 读这两处：`__objc_classlist` 里的 Swift 类、没有 class object 的 Swift 类（`SwiftClassWithoutClassObjectIndex`）、以及每个列了协议的 category。非 `@objc` 协议也贡献它继承的 `@objc` 协议（`impliedProtocolRuntimeNames`，只对本镜像自己的 Swift 协议可知）。

- **没有 Swift 代码进入的镜像一个 category 都不收**：`objc_image_info` 的 flags 第 8–15 位为 0（objc4 的 `containsSwift()` 为假），它的 category 全是 ObjC 代码写的。
- **有 Swift 的镜像收下每个带协议的 category，ObjC 代码写的也在内**：链接器把同一个类的 category 合成一个，名字取第一个、协议取并集，按名字或协议表都分不出是谁写的。
- 有 resilient 祖先的类的 category 指向类的 stub，读取器读不出它的名字，漏掉。
- 同名 private 类打印成同一个限定名时，这个名字不作任何一个的 key。

`adopterClassRuntimeNames(ofProtocolRuntimeName:in:)` 给出直接采纳某协议的类：镜像自己的类按采纳顺序在前，category 扩展的类在后。

## 要求怎么起名：`ObjCProtocolRequirements`

`ObjCProtocolRequirement` 把记录里的每个方法与属性变成一条要求（方法、初始化器、属性、subscript）。只剩 selector 的要求由 `ObjCImporterNaming` 起名，再用 `@objc(selector)` 钉住 selector。导入命名按 selector 的冒号数与编码的参数一一配对，所以编码必须先过 `ObjCTypeEncodingParser.methodType(from:matchingArgumentsOf:)`：参数个数对不上的不导入。类成员与协议要求两条路都走它；协议要求这条曾漏掉这一步，个数对不上时越界崩溃（体检第 2 条）。要求的 demangle 树经 `ObjCImportedMemberNodes` 建，与 ObjC 声明导入共用（见 [`ObjCImportedContainerIndex`](ObjCImportedContainerIndex.md)）。

## 测试

- SwiftObjCInteropTests：`SwiftDeclaredObjCProtocolIndexTests`（配对、改名、无反射元数据）、`ObjCProtocolRequirementBuilderTests`、`ObjCProtocolModuleNameCycleTests`（子进程加看门狗）。
- SwiftIndexingTests 的 `ObjCProtocolDefinitionIndexingTests`：文件、进程内镜像、剥过符号的文件读出同一个模型；`ObjCWrittenCategoryConformanceTests`：纯 ObjC 镜像的 category 不产生遵循。
- SwiftDumpTests 的 `SwiftDeclaredObjCProtocolDumpTests`：经 dump 的端到端，含 witness。

## 相关文档

- [SwiftObjCInterop.md](../SwiftObjCInterop.md)：所属模块的总结。
- [SwiftDeclaredObjCProtocols.md](../../SwiftDeclaredObjCProtocols.md)：实现说明。
- [`ObjCMembers`](../SwiftThunkAnalysis/ObjCMembers.md#objcprotocolwitnessesobjc-协议的-witness)：witness 怎么找。
