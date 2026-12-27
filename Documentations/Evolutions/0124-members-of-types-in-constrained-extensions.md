# 0124 - 找回约束 extension 里的类型丢掉的成员

- **状态**: Implemented
- **作者**: JH
- **创建日期**: 2026-12-26
- **最后更新**: 2026-12-27
- **所属愿景**: 无
- **关联提案**: 无。排在 2026-12-25 代码库体检的修复之后，用到它写的同一声明比较
- **实现分支 / PR**: `feature/members-of-types-in-constrained-extensions`，从 `next` 切出，已合进 `next`
- **配套文档**: [SwiftSymbolIndexStore](../Internal/Modules/SwiftSymbols/SwiftSymbolIndexStore.md#解析某一个类型必须用带-node-的重载)
- **网页版**: 同目录同名的 `.html`

## 摘要

在带约束的 extension 里声明的类型，`interface` 与 `dump` 会漏掉它的方法、初始化器和计算属性，类型体里只剩存储字段。Foundation 的 `Measurement.FormatStyle.ByteCount` 就少了公开的 `init` 与 `format(_:)`。改好之后这些成员照常印在类型体里；`dump` 还找回了给 C 类型写的 extension 成员。

## 动机

- **公开 API 静默缺失**：输出里没有任何提示，读的人会以为这个类型就只有这些成员。至少从 0.24.0 起就是这样，2026-12-25 体检的修复没有动它。
- **系统库里查得到的例子**（macOS 27.2，把导出符号与 0.24.0 的 `interface` 输出逐个类型对照）：

  | 镜像 | 类型 | 缺的公开成员 |
  |---|---|---|
  | Foundation | `Measurement.FormatStyle.ByteCount` | `init(style:…)`、`format(_:)`、`attributed` |
  | Foundation | `Measurement.AttributedStyle.ByteCount` | `init(…)`、`format(_:)` |
  | SwiftUICore | `RangeSet.IndexSequence` | `makeIterator()` |
  | libswiftCore | `Span.BorrowingIterator` | `init(…)` |

- **自己编的程序受影响更大**：系统库剥掉了非公开符号，只看得见公开的那几个；没剥符号的二进制里，非公开的类型也会丢。下面「验证过什么」的两个小样本共 14 个类型，丢了 11 个。

## 前期调研

- **现状代码怎么走的**
  - 符号这边：`SwiftSymbolIndexStore.processMemberSymbol` 把成员按「类型的印刷名 → 类型节点」两级归堆。印刷名用 `.interfaceTypeBuilderOnly`，它不印 extension 的签名和绑定的泛型实参（`NodePrinter.printExtension` 的注释写明了），所以两边的印刷名一样。
  - 描述符这边：`SymbolicDemangler.demangleContext` 从 extension 描述符拼出节点，签名由 `buildGenericSignature` 逐条还原。
  - 查找时先按印刷名找到堆，再用 `structurallyEquals` 逐个比节点。节点里带着签名，写法差一点就整个查不到，返回空数组，不报错。同样的比较在 `SwiftSymbolIndexStore.swift` 里写了 10 处，`OverrideSymbolMatcher` 与 `TypeDefinition+ObservableMacro` 各有一处。
  - `dump` 还多一层：三个 dumper 查成员用的名字按 `.interface` 印，带着 extension 的签名，C 类型又不带 `__C`，和索引的键（`.interfaceTypeBuilderOnly`）对不上。约束 extension 里的类型，以及导入的 ObjC 类的 extension 里的类型，在 `dump` 里连堆都找不到。
- **两边的写法有七种不同**，第 5 种出自 SwiftUICore 的 `RangeSet.IndexSequence`，其余用下面的小样本逐一确认：

  | # | 情形 | 符号 | 描述符 |
  |---|---|---|---|
  | 1 | 类型只有一个无约束的泛型参数 | 完整签名，多一个参数个数 | 只有约束 |
  | 2 | extension 在类型已有约束上再加一条 | 只写新加的 | 全部列出 |
  | 3 | 约束是 `Sendable` 这类标记协议 | 有这条约束 | 根本不记 |
  | 4 | 被扩展的类型嵌在另一个泛型类型里（`extension Outer.Middle where Value == Int`、`where Value: Marker`） | 外层是裸名 `Outer.Middle` | 外层带实参 `Outer<Int>.Middle`、`Outer<A>.Middle` |
  | 5 | 约束落在关联类型上 | `A.Stride`，不带协议 | `A.Strideable.Stride`，带协议 |
  | 6 | 泛型参数是 `~Copyable` 的类型，`where Value: ~Copyable` 的 extension 里的类型 | 写成在 extension 里 | 直接挂在类型下 |
  | 7 | 同一类型，不写 `~Copyable` 的 extension 里的类型 | 直接挂在类型下 | 写成在 extension 里 |

- **编译器的规则**（`lib/AST/ASTMangler.cpp` 的 `gatherGenericSignatureParts`、`appendExtension`，Swift 6.4）：签名只写父类型签名推不出的那几条，父类型恰好只有一个无约束参数时例外、写完整签名；`IRGen` 的 `addGenericRequirements` 对标记协议直接跳过。
- **照编译器的规则重写签名走不通**：第 3 种的约束描述符里没有，还原不出来；第 2 种要判断「一条约束能否由父类型的签名推出」，等于重写类型检查器的一部分。
- **忽略签名不会认错类型**：Swift 不允许同一个模块在两个约束不同的 extension 里声明同名类型。样本：`extension Box where Element: First { struct Inner {} }` 与 `extension Box where Element: Second { struct Inner {} }` 放在一起，`swiftc -typecheck` 报 `invalid redeclaration of 'Inner'`。不同模块的 extension 可以各有一个，所以模块名必须参与比较；不同文件的同名私有类型靠私有判别符区分，它也照旧参与。
- **已有的可用代码**：`TypeDefinition+SynthesizedMembers.swift` 里的局部函数 `namesSameDeclaration` 沿每层上下文比较、去掉泛型实参，差的只是签名还要逐字相同。
- **验证过什么**
  - 小样本 `Causes`（情形 1、2、3、4，另加两个对照）：`interface` 里对照的两个类型成员都在，其余 6 个全空；`dump` 里 8 个全空，原因见上面多出来的那一层。
  - 小样本 `Inverse`（情形 6、7，另加关联类型、`==`、`AnyObject` 三种约束）：`InExtension`、`InCopyableExtension`、`Deep`、`Same`、`Layout` 全空；直接写在类型体里的 `InBody` 成员没丢，但被当成 extension 的成员列出。
  - `Span.BorrowingIterator` 按情形 6 处理后成员找回，与它写在 `where Element: ~Copyable` 的 extension 里相符。

## 提议方案

**比较类型时，只比「是不是同一个声明」，不比两边怎么写它的约束。** 规则：

1. 去掉每一层的泛型实参。
2. extension 与它扩展的类型在同一个模块时，把它当成那个类型本身。
3. extension 在别的模块时，比模块名和被扩展的类型，不比签名。
4. 名字、私有判别符、类型种类、最外层模块照旧逐字比较；函数、闭包这类局部上下文照旧按结构比较。

**查找时先精确比，再按上面的规则比。** 一个堆里只有一项、又精确相等，直接返回，绝大多数查找止于此。否则把堆里所有「同一声明」的项合起来返回：它们既然是同一个类型，合并就是对的。

**名字印成语法糖时换一个名字再查**：`extension Array.Segment where …` 里的类型，描述符给 `Array` 绑着实参，名字印成 `[A].Segment.X`，符号那边是 `Swift.Array.Segment.X`，两边连堆都不同。只在外层绑着实参、第一次又没查到时，去掉语法糖再查一次。`dump` 与 `interface` 里另外三处按印刷名对应类型的地方（`override` 槽位、`distributed`）两边都改印不带语法糖的名字。

**所有按类型节点对应的地方共用这一条规则**，包括查找、`override` 的归属、`@Observable` 的识别，以及判断 `==` 是不是编译器合成的那一处。

**`dump` 用索引的键查成员**：三个 dumper 的查找名改按 `.interfaceTypeBuilderOnly` 印。顺带找回导入的 ObjC 类的 extension 里那些类型的成员。

**特化出来的定义照旧不取成员**：`Box<Int>` 的名字绑着实参，符号里的成员是按泛型参数写的（`init(value: A)`），印进去是错的。改前靠名字对不上才没有取，放宽之后要明确写出来：特化定义的名字和描述符自己的名字不同时，不查成员符号。

### 非目标

- **不改类型的名字和键**：`TypeName`、ABI 快照的键都保持原样，只有查找变宽。
- **不改从描述符还原签名的方式**：它决定 extension 头怎么印，也进快照的键。
- **不合并 extension 块**：给这类类型另写的 extension，块的键仍按符号的写法，可能与遵循声明分成两块；成员都在，只是分开印。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/Symbols/SwiftSymbols/NodeReference+SameDeclaration.swift` | 新增 | `namesSameDeclaration(as:)`，以及逐个比较实参的 `namesSameType(as:)` | 一条规则，所有模块共用 | 1、3 |
| `Sources/Symbols/SwiftSymbols/StructuralNodeReferenceKey.swift` | 修改 | 加 `namesSameDeclaration(as:)` | 查找函数只写一份，`Node` 与 `NodeReference` 两种查询都走它 | 1 |
| `Tests/SwiftSymbolsTests/SameDeclarationTests.swift` | 新增 | 七种写法判为同一声明；不同模块、不同判别符、不同名字判为不同 | 钉住规则的两面 | 1 |
| `Sources/Symbols/SwiftSymbols/SwiftSymbolIndexStore.swift` | 修改 | 10 处 `first(where: structurallyEquals)` 换成一个私有查找函数；名字印成语法糖时换名再查 | 找回成员；消掉重复 | 2 |
| `Sources/Output/SwiftDump/Dumper/{Struct,Enum,Class}Dumper.swift` | 修改 | 查找名改按 `.interfaceTypeBuilderOnly` 印 | 和索引的键一致，否则 `dump` 仍然查不到 | 2 |
| `Sources/Output/SwiftDump/Dumper/ClassDumper.swift`、`Sources/Output/SwiftPrinting/SwiftDeclarationPrinter+Headers.swift` | 修改 | `override` 槽位与 `distributed` 的类型名改按不带语法糖的写法比 | 嵌在 `Array` 里的类，名字两边印得不一样 | 2 |
| `Sources/Declaration/SwiftDeclaration/Indexing/TypeDefinition/TypeDefinition+Indexing.swift`、`TypeDefinition+MemberIndexing.swift` | 修改 | 绑了实参的特化定义不查成员符号 | 放宽比较后，未代换的成员会被取回来 | 2 |
| `Tests/SwiftSpecializationTests/SpecializedDefinitionMembersTests.swift` | 新增 | 进程内与离线特化、派生的嵌套类型都没有泛型类型的成员 | 钉住上一行 | 2 |
| `Sources/Declaration/SwiftIndexing/SwiftDeclarationIndexer.swift` | 修改 | 只改一处注释 | 原来的说法不再成立 | 2 |
| `Tests/SwiftSectionKitTests/ConstrainedExtensionTypeMembersTests.swift` | 新增 | 现编样本，`interface` 与 `dump` 里七种类型的成员都在；第 3 步的三条也在这里 | 端到端，两条输出路径用同一份样本 | 2、3 |
| `Sources/Declaration/SwiftDeclaration/Indexing/Building/OverrideSymbolMatcher.swift` | 修改 | 声明上下文与类的比较改用共用规则 | 这类类里的 `override` 一样认不出 | 3 |
| `Sources/Declaration/SwiftDeclaration/Indexing/TypeDefinition/TypeDefinition+ObservableMacro.swift` | 修改 | 同上 | 这类 `@Observable` 类会把源码自己的 `_x` 当成宏生成的存储 | 3 |
| `Sources/Declaration/SwiftDeclaration/Indexing/Building/MemberDefinitionBuilder.swift` | 修改 | 同名变量里挑存储属性时，类型先看结构相等，再看 `namesSameType(as:)` | 字段类型声明在这类 extension 里时挑错，存储属性印两遍、计算属性不印 | 3 |
| `Tests/SwiftIndexingTests/MemberIdentityRecoveryTests.swift` | 修改 | 加上一行的回归测试 | — | 3 |
| `Sources/Declaration/SwiftDeclaration/Indexing/TypeDefinition/TypeDefinition+SynthesizedMembers.swift` | 修改 | 删掉局部的 `namesSameDeclaration`、`unboundNode`，改用共用的 | 去重；合成的 `==` 在这类类型里也认得出 | 3 |
| `Documentations/Internal/Modules/SwiftSymbols.md` 与 `SwiftSymbols/SwiftSymbolIndexStore.md`、`SwiftDump/TypedDumper.md`、`ProjectEvolutionLog.md`、`AGENTS.md` | 修改 | 写明两边写法的七种差异与比较规则 | 下一个写查找的人别再用 `structurallyEquals` 比类型 | 4 |

## 架构图

```text
  type descriptor                         member symbol
        |                                       |
  SymbolicDemangler.demangleContext       processMemberSymbol
        |  extension(M, Box, <A: P, A: Q>)      |  extension(M, Box, <A: Q>)
        v                                       v
  printed name  "M.Box.Inner"   ======   bucket "M.Box.Inner"
        |                                       |
        +-------------------+-------------------+
                            v
          SwiftSymbolIndexStore  (10 lookups, one helper)
-           structurallyEquals            -> no match -> [] silently
+           1. structurallyEquals         -> the only entry: done
+           2. namesSameDeclaration(as:)  -> every entry that matches
                            |
                            v
              members of  M.Box.Inner
```

```text
  SwiftSymbols
+   NodeReference.namesSameDeclaration(as:)
~   StructuralNodeReferenceKey         namesSameDeclaration(as:)
~   SwiftSymbolIndexStore              memberSymbols, methodDescriptorMemberSymbols,
                                       objcThunkMemberSymbols, specializedInitializerSymbols,
                                       thunkAttributeMembers, typeInfo
  SwiftDeclaration
~   OverrideSymbolMatcher
~   TypeDefinition+ObservableMacro
~   TypeDefinition+SynthesizedMembers
~   MemberDefinitionBuilder            which variable a field stores: namesSameType(as:)
~   TypeDefinition.index(in:)          a specialization named by its arguments asks for no member symbols
-     namesSameDeclaration (local)
-     unboundNode (local)
  SwiftDump
~   StructDumper, EnumDumper, ClassDumper    interfaceName: the key the index files under
```

## 界面原型图

无。命令行与库的文本输出，没有界面。

## 详细设计

```swift
extension NodeReference {
    /// Whether this type and `other` are one declaration, whatever either says
    /// about the extensions and the generic arguments it is reached through.
    package func namesSameDeclaration(as other: NodeReference) -> Bool

    /// The same, for a type demangled outside a store.
    package func namesSameDeclaration(as other: Node) -> Bool
}

extension NodeReference {
    /// Whether two types are one, arguments, tuple elements and the like
    /// compared one by one, the declarations in them by `namesSameDeclaration`.
    package func namesSameType(as other: NodeReference) -> Bool
}

extension SwiftSymbolIndexStore {
    /// What the index files under the type `typeNode` names. `bucket` holds the
    /// entries of every type printed with a name. The one entry of an exact
    /// match is the common case; past it, every spelling of the declaration
    /// counts; and where `typeName` prints as sugar, so does the name without it.
    private func entries<Entry>(
        for typeNode: StructuralNodeReferenceKey,
        named typeName: String,
        in storage: Storage,
        bucket: (_ typeName: String) -> OrderedDictionary<NodeStore.NodeIndex, Entry>?
    ) -> [Entry]
}
```

比较沿上下文由内向外走，每一步先规整两边的节点再比：

- `type`、`boundGeneric…` 取它包着的声明；
- `extension(M, T, 签名?)` 里声明 `T` 的模块就是 `M` 时，取 `T`；否则比 `M`，再比 `T`；
- `structure` / `enum` / `class` 等具名声明：种类相同、名字节点结构相同，再走到各自的上下文；
- 其余种类（模块、函数、闭包、匿名上下文）：结构相同。

声明 `T` 的模块沿 `T` 的上下文往外找，先遇到 `extension` 就取它的模块，否则取最外层的 `module` 节点：`Array.Cursor` 写在模块 `Client` 的 extension 里，声明它的就是 `Client`。取不到（局部类型）时按别的模块处理，照样比较 `M`。

## 影响

### 源码兼容性（source compatibility）

纯新增。公开的查找接口签名不变，原来返回空的情形现在返回成员。

### 下游影响

- 本仓库：`SwiftSymbols`、`SwiftDeclaration`，经它们到 `SwiftDump`、`SwiftPrinting`、`SwiftInterface`、`SwiftDiffing`。
- RuntimeViewer、swift-decompiler、MachOKitUI：重新编译即可，这类类型的成员会多出来。特化定义照旧只有头部与存储字段。
- **ABI 对比**：类型的键不变，但旧快照里没有这些成员，拿旧快照与新二进制比会报「新增」。体检的修复已经把快照格式版本升到 15，还没发版；两者进同一个版本就不用再升，否则要升到 16。

### 文档与示例（条件项）

release note 写一句：在带约束的 extension 里声明的类型不再丢成员。

## 落地步骤

1. **共用的同一声明比较**（完成） —— 改动地图第 1、2、3 行
   - 依赖：无
   - 行为：
     - 七种写法差异各一对节点，判为同一声明
     - 两个模块各自的 extension 里的同名类型，判为不同
     - 两个文件里同名的私有类型，判为不同
     - 名字相同、种类不同（struct 与 enum），判为不同
   - 验收：`swift test --skip IntegrationTests --filter SameDeclarationTests` → 退出码 0
   - 证据：`48b6ac74` 的全量测试退出码 0，其中 `SameDeclarationTests` 全过
2. **查找改用它**（完成） —— 第 4–10 行
   - 依赖：步骤 1
   - 行为：
     - 七种类型的 `init`、方法、计算属性都印在 `interface` 的类型体里，struct、enum、class 都一样
     - 嵌在 `Array`、`Optional` 里的类型，它的约束 extension 里的类型也一样
     - `dump` 同样列出它们，导入的 ObjC 类的 extension 里的类型也一样
     - 两个文件里同名的私有类型仍各印各的成员
     - 嵌在 `Array` 里的类：`dump` 仍写出 `override` 槽位的成员名，`distributed actor` 仍写 `distributed`
     - 特化出来的定义（`Box<Int>`）仍然没有泛型类型的成员
   - 验收：先在只有测试的提交上跑 `ConstrainedExtensionTypeMembersTests`，看到失败；改后退出码 0
   - 证据：只有测试的提交上 `ConstrainedExtensionTypeMembersTests` 失败（退出码 1），`48b6ac74` 上通过。`SpecializedDefinitionMembersTests` 在改前通过、只放宽比较的提交上失败、最后通过

C1. **检查点：系统库的公开成员回来了**（通过） —— 依赖：步骤 2
   - 验收：`swift-section interface --uses-system-dyld-shared-cache -n Foundation` → 两个 `struct ByteCount` 体内都有 `init(` 与 `func format(_:`；SwiftUICore 的 `struct IndexSequence` 有 `func makeIterator()`；libswiftCore 的 `struct BorrowingIterator` 有 `init(`
   - 证据：两个 `ByteCount` 都有 `init(style:…)` 与 `format(_:)`；`IndexSequence` 有 `makeIterator()`，它的 `Iterator` 有 `next()`；`BorrowingIterator` 有 `init(_: Swift.Span<A>)` 与 `skip(by:)`

3. **其余几处比较**（完成） —— 第 11–15 行
   - 依赖：步骤 1
   - 行为：
     - 这类类里覆盖父类方法的成员带 `override`
     - 这类 `@Observable` 类照常折叠，源码自己写的 `_x` 不当成宏生成的存储
     - 这类类型里满足 `Equatable` 的 `==` 只印在协议遵循的 extension 里，旁边手写的重载留在类型体里
     - 存储属性的类型是这类类型、另一个文件里又有同名的私有计算属性时，各归各的
   - 验收：对应的新测试先失败、改后通过；`MemberIdentityRecoveryTests` 全过
   - 证据：改前 `override`、`@Observable`、`==`、同名私有属性四条都失败，`48b6ac74` 上通过；`MemberIdentityRecoveryTests` 全过
4. **真实框架对比与文档**（完成） —— 第 16 行
   - 依赖：步骤 2、3
   - 行为：除了多出成员，以及原来找不到访问器、按存储合成的包装属性改印真的访问器，系统框架的输出与改前逐字节相同
   - 验收：Foundation、SwiftUICore、SwiftUI、AppKit、AppIntents、Combine、libswiftCore 改前改后各跑 `dump` 与 `interface`，差异都归得到上一行；SwiftUICore 的 `interface` 用时变化在 3% 以内；全量测试退出码 0
   - 证据：18 份输出里 3 份相同，15 份有差异，逐处看过，见「实测结果」。SwiftUICore 的 `interface` 三次平均 CPU 时间 8.82 s → 8.84 s（+0.2%）。全量测试退出码 0

## 实测结果

环境：Ultra，macOS 27.2.1，Xcode 27.2。

- **全量测试**：`swift test --skip IntegrationTests` 在 `48b6ac74` 上 2,805 条、480 个 suite 全过，1 条登记过的已知问题。合进 `next` 之后，在合并提交 `376019f7` 上又跑一遍，2,862 条、491 个 suite 全过。
- **离线对比**（release CLI，系统 cache 的七个框架加 macOS 26.6 的 SwiftUICore、AppIntents，注释选项全开）：没有任何成员消失。

  | 框架 | `interface` 多出的行 | `dump` 多出的行 | 找回的例子 |
  |---|---|---|---|
  | Foundation | 52 | 1,798 | 两个 `ByteCount`；`NotificationCenter` 一族的消息类型 |
  | SwiftUICore | 114 | 1,034 | `RangeSet.IndexSequence`；三个时间数据源类的 `override func resolve` |
  | SwiftUI | 284 | 636 | `ForEach`、`Optional` 里声明的列表与表格行类型 |
  | Combine | 84 | 140 | `Result.Publisher` 的二十多个运算符 |
  | libswiftCore | 33 | 174 | `Span.BorrowingIterator`；`ClosedRange.Index` 的 `<` |
  | AppKit | 0 | 2,890 | 给 `NSAppKitVersion`、`NSCursorFrameResizePosition` 等 C 类型写的 extension 成员 |
  | AppIntents | 0 | 406 | `NSNull.NullResolver` |

- **`interface` 里换掉的行**：SwiftUI 102 行、SwiftUICore 17 行，都是属性包装器。原来找不到访问器，按 `_x` 合成并注明「访问器已剥掉」；现在印出真的访问器。
- **进程内对比**：五个框架共 32 份全部正常完成，多出的成员与离线逐份相同，没有成员消失。

## 后续项

- **标记协议的约束补回 extension 头**：`extension Free where Element: Sendable` 现在印成没有约束。符号里有这条约束，可以从同一类型的符号取回；它会改变 extension 的分组与快照的键，另起一份。
- **extension 块的归并**：非目标里说的「分成两块」，等上一条一起做更省事，它们改的是同一个键。
- **搬过模块的类型**：带 `@_originallyDefinedIn` 的类型，它的约束 extension 也标了这个属性时，符号里 extension 的模块是旧的、描述符里是新的，里面声明的类型仍然没有成员。样本复现成立，基线上就有。光看两棵树，分不清这种情形和「别的模块在 extension 里声明了同名类型」，放宽会把别人的成员印进来；要修得让描述符一侧知道被扩展的类型就在本镜像里。
- **另外三处同类比较**，都很窄、没有真实样本，基线上就有：两个同名私有属性的类型只差外层的实参（`Box<Int>.Inner` 与 `Box<String>.Inner`）时，存储属性仍可能挑错；`init(rawValue:)` 的参数类型与存储字段的类型按结构比（`TypeDefinition+SynthesizedMembers`），`rawValue` 的类型声明在这类 extension 里、访问器符号又没了时，合成的初始化器会多印一份；别的镜像里、声明在约束 extension 中的 property wrapper（`PropertyWrapperTypeCatalog.wrappedValueSymbolPrefix`），拿描述符的写法拼符号前缀，查不到。
- **`dump` 只给 `async throws` 的方法标 `distributed`**：它拿 thunk 的函数节点对方法的节点，thunk 一律是 `async throws`，别的方法对不上。改前就有，与本次无关。
- **折叠地址上的槽位认错名字**：同一地址上既有类自己的方法、又有这个类的约束 extension 里的方法时（链接器合并了相同的函数体），`declarationContextNode` 去掉了 extension 这一层，槽位可能记到 extension 的方法上，类自己的 `override` 就丢了。改前就有，与本次无关；修的时候要留意 `~Copyable` 泛型类，它自己的方法在符号里也带着 extension。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-26 | Created as Draft | 修体检发现时撞见，用户决定单独立提案。可选工序：用了带验收，没用独立方案对比、做小实验 |
| 2026-12-26 | 否掉「照编译器规则重写签名」 | 标记协议的约束描述符里没有，还原不出；省略规则要做约束推理 |
| 2026-12-26 | 标记协议的约束不在本次补 | 用户决定列为后续项，本次只找回成员 |
| 2026-12-26 | Accepted | 用户批准，体检修复推送后接着实现。可选工序：带验收照提案跑；四步都小，在当前会话里逐步做，不派 subagent、不并行 |
| 2026-12-26 | `dump` 的查找名一并改 | 实现时发现只放宽比较，`dump` 仍然查不到：它的查找名和索引的键印法不同。提案本来就要 `dump` 列出成员，不算扩大范围 |
| 2026-12-26 | 比较写在 `NodeReference` 上，不写成 `DemanglingNode` 的泛型扩展 | 叶子比较直接用现成的 `structurallyEquals`，不必再写一份逐节点比较；查询用 `StructuralNodeReferenceKey` 带进来 |
| 2026-12-26 | 端到端测试放 `SwiftSectionKitTests` | 那里能用同一份样本同时跑 `dump` 与 `interface` 请求 |
| 2026-12-27 | 存储属性的归属也改用同一声明比较 | 审查指出漏了一处同类比较，样本复现成立；这里要分辨泛型实参，所以结构相等优先 |
| 2026-12-27 | 名字印成语法糖时换名再查 | 审查指出 `Array`、`Optional` 里嵌着的类型连堆都找不到，样本复现成立；只在查找时处理，不改名字和键 |
| 2026-12-27 | 搬过模块的类型不在本次修 | 放宽比较会认错别的模块的同名类型，正确的修法要改描述符一侧，见后续项 |
| 2026-12-27 | 特化定义不取成员写成明确规则 | 审查指出放宽后 `Box<Int>` 会印出 `init(value: A)`；原来的「不取」只是名字碰巧对不上 |
| 2026-12-27 | 实现完成，待用户看过后收尾 | 四步与检查点都通过；审查三轮，第 3 轮的修复没有再审 |
| 2026-12-27 | 状态改为 Implemented，编号取 0124 | 用户批准推送，已合进 `next`。不配使用指南，比较规则写在配套的实现说明里；没有新术语 |
