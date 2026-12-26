# Draft - 找回约束 extension 里的类型丢掉的成员

- **状态**: Accepted
- **作者**: JH
- **创建日期**: 2026-12-26
- **最后更新**: 2026-12-26
- **所属愿景**: 无
- **关联提案**: 无。排在 2026-12-25 代码库体检的修复之后，用到它写的同一声明比较
- **实现分支 / PR**: `feature/members-of-types-in-constrained-extensions`，从 `next` 切出
- **配套文档**: 待定 —— 落地时登记实现说明的链接
- **网页版**: 同目录同名的 `.html`

## 摘要

在带约束的 extension 里声明的类型，`interface` 与 `dump` 会漏掉它的方法、初始化器和计算属性，类型体里只剩存储字段。Foundation 的 `Measurement.FormatStyle.ByteCount` 就少了公开的 `init` 与 `format(_:)`。改好之后这些成员照常印在类型体里，已有的输出不变。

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
- **两边的写法有七种不同**，第 5 种出自 SwiftUICore 的 `RangeSet.IndexSequence`，其余用下面的小样本逐一确认：

  | # | 情形 | 符号 | 描述符 |
  |---|---|---|---|
  | 1 | 类型只有一个无约束的泛型参数 | 完整签名，多一个参数个数 | 只有约束 |
  | 2 | extension 在类型已有约束上再加一条 | 只写新加的 | 全部列出 |
  | 3 | 约束是 `Sendable` 这类标记协议 | 有这条约束 | 根本不记 |
  | 4 | 外层类型绑着泛型实参（`where Element == Int`） | 外层是裸名 | 外层带实参 |
  | 5 | 约束落在关联类型上 | `A.Stride`，不带协议 | `A.Strideable.Stride`，带协议 |
  | 6 | 泛型参数是 `~Copyable` 的类型，`where Value: ~Copyable` 的 extension 里的类型 | 写成在 extension 里 | 直接挂在类型下 |
  | 7 | 同一类型，不写 `~Copyable` 的 extension 里的类型 | 直接挂在类型下 | 写成在 extension 里 |

- **编译器的规则**（`lib/AST/ASTMangler.cpp` 的 `gatherGenericSignatureParts`、`appendExtension`，Swift 6.4）：签名只写父类型签名推不出的那几条，父类型恰好只有一个无约束参数时例外、写完整签名；`IRGen` 的 `addGenericRequirements` 对标记协议直接跳过。
- **照编译器的规则重写签名走不通**：第 3 种的约束描述符里没有，还原不出来；第 2 种要判断「一条约束能否由父类型的签名推出」，等于重写类型检查器的一部分。
- **忽略签名不会认错类型**：Swift 不允许同一个模块在两个约束不同的 extension 里声明同名类型。样本：`extension Box where Element: First { struct Inner {} }` 与 `extension Box where Element: Second { struct Inner {} }` 放在一起，`swiftc -typecheck` 报 `invalid redeclaration of 'Inner'`。不同模块的 extension 可以各有一个，所以模块名必须参与比较；不同文件的同名私有类型靠私有判别符区分，它也照旧参与。
- **已有的可用代码**：`TypeDefinition+SynthesizedMembers.swift` 里的局部函数 `namesSameDeclaration` 沿每层上下文比较、去掉泛型实参，差的只是签名还要逐字相同。
- **验证过什么**
  - 小样本 `Causes`（情形 1、2、3、4，另加两个对照）：对照的两个类型成员都在，其余 6 个全空；`dump` 与 `interface` 表现一致。
  - 小样本 `Inverse`（情形 6、7，另加关联类型、`==`、`AnyObject` 三种约束）：`InExtension`、`InCopyableExtension`、`Deep`、`Same`、`Layout` 全空；直接写在类型体里的 `InBody` 成员没丢，但被当成 extension 的成员列出。
  - **推测**：`Span.BorrowingIterator` 属于情形 6（它在 `where Element: ~Copyable` 的 extension 里），没有单独拆开看它的描述符。

## 提议方案

**比较类型时，只比「是不是同一个声明」，不比两边怎么写它的约束。** 规则：

1. 去掉每一层的泛型实参。
2. extension 与它扩展的类型在同一个模块时，把它当成那个类型本身。
3. extension 在别的模块时，比模块名和被扩展的类型，不比签名。
4. 名字、私有判别符、类型种类、最外层模块照旧逐字比较；函数、闭包这类局部上下文照旧按结构比较。

**查找时先精确比，再按上面的规则比。** 一个堆里只有一项、又精确相等，直接返回，绝大多数查找止于此。否则把堆里所有「同一声明」的项合起来返回：它们既然是同一个类型，合并就是对的。

**所有按类型节点对应的地方共用这一条规则**，包括查找、`override` 的归属、`@Observable` 的识别，以及判断 `==` 是不是编译器合成的那一处。

### 非目标

- **不改类型的名字和键**：`TypeName`、ABI 快照的键都保持原样，只有查找变宽。
- **不改从描述符还原签名的方式**：它决定 extension 头怎么印，也进快照的键。
- **不合并 extension 块**：给这类类型另写的 extension，块的键仍按符号的写法，可能与遵循声明分成两块；成员都在，只是分开印。

## 改动地图

| 文件 / 类型 | 动作 | 改什么 | 为什么 | 步骤 |
|---|---|---|---|---|
| `Sources/Symbols/SwiftSymbols/DemanglingNode+SameDeclaration.swift` | 新增 | `namesSameDeclaration(as:)` | 一条规则，所有模块共用 | 1 |
| `Tests/SwiftSymbolsTests/SameDeclarationTests.swift` | 新增 | 七种写法判为同一声明；不同模块、不同判别符、不同名字判为不同 | 钉住规则的两面 | 1 |
| `Sources/Symbols/SwiftSymbols/SwiftSymbolIndexStore.swift` | 修改 | 10 处 `first(where: structurallyEquals)` 换成一个私有查找函数 | 找回成员；消掉重复 | 2 |
| `Tests/SwiftInterfaceTests/ConstrainedExtensionTypeMembersTests.swift` | 新增 | 现编样本，`interface` 与 `dump` 里七种类型的成员都在 | 端到端 | 2 |
| `Sources/Declaration/SwiftDeclaration/Indexing/Building/OverrideSymbolMatcher.swift` | 修改 | 声明上下文与类的比较改用共用规则 | 这类类里的 `override` 一样认不出 | 3 |
| `Sources/Declaration/SwiftDeclaration/Indexing/TypeDefinition/TypeDefinition+ObservableMacro.swift` | 修改 | 同上 | 这类 `@Observable` 类折叠不了 | 3 |
| `Sources/Declaration/SwiftDeclaration/Indexing/TypeDefinition/TypeDefinition+SynthesizedMembers.swift` | 修改 | 删掉局部的 `namesSameDeclaration`、`unboundNode`，改用共用的 | 去重；合成的 `==` 在这类类型里也认得出 | 3 |
| `Documentations/Internal/Modules/SwiftSymbols.md`、`ProjectEvolutionLog.md`、`CLAUDE.md` | 修改 | 写明两边写法的七种差异与比较规则 | 下一个写查找的人别再用 `structurallyEquals` 比类型 | 4 |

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
+   DemanglingNode.namesSameDeclaration(as:)
~   SwiftSymbolIndexStore              memberSymbols, methodDescriptorMemberSymbols,
                                       objcThunkMemberSymbols, specializedInitializerSymbols,
                                       thunkAttributeMembers, typeInfo
  SwiftDeclaration
~   OverrideSymbolMatcher
~   TypeDefinition+ObservableMacro
~   TypeDefinition+SynthesizedMembers
-     namesSameDeclaration (local)
-     unboundNode (local)
```

## 界面原型图

无。命令行与库的文本输出，没有界面。

## 详细设计

```swift
extension DemanglingNode {
    /// Whether this type and `other` are one declaration, whatever either says
    /// about the extension it is declared in.
    ///
    /// A symbol and a context descriptor spell that extension differently: the
    /// mangler leaves out what the extended type's own signature implies, the
    /// descriptor leaves out marker protocols, and either may put a type of a
    /// noncopyable generic in an extension where the other does not. Swift
    /// lets one module declare a name once in all its extensions of a type, so
    /// the extending module and the names decide.
    package func namesSameDeclaration(as other: some DemanglingNode) -> Bool
}

extension SwiftSymbolIndexStore {
    /// What is filed under the type `node` names, among the types printed
    /// alike. The one entry of an exact match is the common case; past it,
    /// every spelling of the declaration counts.
    private func entries<Entry>(
        for node: some DemanglingNode,
        among entriesByTypeNodeIndex: OrderedDictionary<NodeStore.NodeIndex, Entry>,
        in storage: Storage
    ) -> [Entry]
}
```

比较沿上下文由内向外走，每一步先规整两边的节点再比：

- `type`、`boundGeneric…` 取它包着的声明；
- `extension(M, T, 签名?)` 里 `T` 的最外层模块就是 `M` 时，取 `T`；否则比 `M`，再比 `T`；
- `structure` / `enum` / `class` 等具名声明：种类相同、名字节点结构相同，再走到各自的上下文；
- 其余种类（模块、函数、闭包、匿名上下文）：结构相同。

最外层模块从 `T` 一路取到 `module` 节点；取不到（局部类型）时按别的模块处理，照样比较 `M`。

## 影响

### 源码兼容性（source compatibility）

纯新增。公开的查找接口签名不变，原来返回空的情形现在返回成员。

### 下游影响

- 本仓库：`SwiftSymbols`、`SwiftDeclaration`，经它们到 `SwiftDump`、`SwiftPrinting`、`SwiftInterface`、`SwiftDiffing`。
- RuntimeViewer、swift-decompiler、MachOKitUI：重新编译即可，这类类型的成员会多出来。
- **ABI 对比**：类型的键不变，但旧快照里没有这些成员，拿旧快照与新二进制比会报「新增」。体检的修复已经把快照格式版本升到 15，还没发版；两者进同一个版本就不用再升，否则要升到 16。

### 文档与示例（条件项）

release note 写一句：在带约束的 extension 里声明的类型不再丢成员。

## 落地步骤

1. **共用的同一声明比较** —— 改动地图第 1、2 行
   - 依赖：无
   - 行为：
     - 七种写法差异各一对节点，判为同一声明
     - 两个模块各自的 extension 里的同名类型，判为不同
     - 两个文件里同名的私有类型，判为不同
     - 名字相同、种类不同（struct 与 enum），判为不同
   - 验收：`swift test --skip IntegrationTests --filter SameDeclarationTests` → 退出码 0
   - 证据：（实现时填）
2. **查找改用它** —— 第 3、4 行
   - 依赖：步骤 1
   - 行为：
     - 七种类型的 `init`、方法、计算属性都印在 `interface` 的类型体里
     - `dump` 同样列出它们
     - 两个文件里同名的私有类型仍各印各的成员
   - 验收：先在没有第 3 行改动的提交上跑 `ConstrainedExtensionTypeMembersTests`，看到失败；改后退出码 0
   - 证据：（实现时填）

C1. **检查点：系统库的公开成员回来了** —— 依赖：步骤 2
   - 验收：`swift-section interface --uses-system-dyld-shared-cache -n Foundation` → 两个 `struct ByteCount` 体内都有 `init(` 与 `func format(_:`；SwiftUICore 的 `struct IndexSequence` 有 `func makeIterator()`；libswiftCore 的 `struct BorrowingIterator` 有 `init(`
   - 证据：（实现时填）

3. **其余三处比较** —— 第 5、6、7 行
   - 依赖：步骤 1
   - 行为：
     - 这类类里覆盖父类方法的成员带 `override`
     - 这类 `@Observable` 类照常折叠
     - 这类类型合成的 `==` 不印在类型体里，手写的照印
   - 验收：对应三条新测试先失败、改后通过；`MemberIdentityRecoveryTests` 全过
   - 证据：（实现时填）
4. **真实框架对比与文档** —— 第 8 行
   - 依赖：步骤 2、3
   - 行为：除了多出成员，系统框架的输出与改前逐字节相同
   - 验收：Foundation、SwiftUICore、SwiftUI、AppKit、AppIntents、Combine、libswiftCore 改前改后各跑 `dump` 与 `interface`，差异全是这类类型新增的成员；SwiftUICore 的 `interface` 用时变化在 3% 以内；全量测试退出码 0
   - 证据：（实现时填）

## 实测结果

实现后填写。

## 后续项

- **标记协议的约束补回 extension 头**：`extension Free where Element: Sendable` 现在印成没有约束。符号里有这条约束，可以从同一类型的符号取回；它会改变 extension 的分组与快照的键，另起一份。
- **extension 块的归并**：非目标里说的「分成两块」，等上一条一起做更省事，它们改的是同一个键。

## 决策日志

| 日期 | 变更 | 说明 |
|------|------|------|
| 2026-12-26 | Created as Draft | 修体检发现时撞见，用户决定单独立提案。可选工序：用了带验收，没用独立方案对比、做小实验 |
| 2026-12-26 | 否掉「照编译器规则重写签名」 | 标记协议的约束描述符里没有，还原不出；省略规则要做约束推理 |
| 2026-12-26 | 标记协议的约束不在本次补 | 用户决定列为后续项，本次只找回成员 |
| 2026-12-26 | Accepted | 用户批准，体检修复推送后接着实现。可选工序：带验收照提案跑；四步都小，在当前会话里逐步做，不派 subagent、不并行 |
