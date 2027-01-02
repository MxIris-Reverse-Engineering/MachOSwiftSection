# `AccessLevelRecovery`

> 类型参考文档（type reference），属于 [SwiftInspection 模块](../SwiftInspection.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/SwiftInspection/AccessLevelRecovery.swift`、`StoredPropertySymbols.swift`、`RecoveredAccessLevel.swift`、`DescriptorExportVerdict.swift`；符号查询在 `Sources/Symbols/SwiftSymbols/SymbolExportLookup.swift`。

## 它是什么

从一个镜像的符号读出声明的访问级别。声明模型（索引时写进每个类型与成员）和 dump 问的是同一套规则，两边不会各说各的。为什么能读、各级别留下什么痕迹、拿苹果框架对答案的数字，在[访问级别恢复的提案](../../../Evolutions/0127-access-level-recovery.md)的「前期调研」。

| 结果 | 含义 |
|---|---|
| `public` | 模块外可见，是上限：`open`、`package`、`@usableFromInline internal` 与它没有区别，`@_spi` 不留痕迹 |
| `internal` | 模块内可见，或者是只编进调用方的公开函数（见「契约与陷阱」） |
| `fileprivate` | 文件内可见，含 `private`：编译器生成代码之前就把两者合并了 |
| `nonpublic` | 不公开，分不出是哪一级 |
| `limitedByEnclosingDeclaration` | 在私有类型或局部类型里面，自己的级别没有记录 |
| `undetermined` | 源码里能写级别，镜像没有依据 |
| 没有结果（`nil`） | 这里本来就不写级别：协议要求、枚举 case、`deinit`、extension 头、关联类型、函数里的局部类型本身、C 导入的类型与它的成员 |

`nonpublic` 是结论，`undetermined` 是没有判断，不要混。前三种印成关键字，后三种印成注释，`nil` 什么都不印，所以**没有标注只表示本来就不写级别**。新加一条打印声明的路径时，关键字与注释都要接上，`everyDeclarationThatTakesALevelIsMarked` 会扫出漏掉的。

`private` 与 `fileprivate` 分不开：同一份源码只换这个关键字，编出来逐字节相同。私有鉴别符按文件名算，两种级别写法一样。

## 依据，从强到弱

1. **自己的名字带私有鉴别符** → `fileprivate`。鉴别符只在最外层的私有声明上，所以私有类型、局部类型里面的成员一律 `limitedByEnclosingDeclaration`。剥掉符号的镜像里私有类型的名字不带鉴别符，这时看匿名上下文：描述符直接套在里面的是 `fileprivate`，再往里的与字段都由外层限定（`storedPropertyScope(of:named:in:)`）。C 导入的类型与它的成员没有结果：那是本镜像的副本，头文件里它是公开的。
2. **有 property descriptor 符号（`…MV`）** → `public`，**不看它导不导出**。编译器只给模块外能用 key path 写到的属性发它，链接器藏掉导出时符号还在。
3. **vtable 成员只看 method descriptor（`Tq`）与 dispatch thunk（`Tj`）**，不看方法本体的符号。没开 library evolution 的 `open` 类为了让别的模块能重新生成整张 vtable，把每个方法的本体都导出，`private` 的也一样。`Tj` 只给模块外可见的方法发，存在就够了。属性的访问器没有自己的槽位时（`init` 访问器、给 `~Copyable` 的值写的 `get`），跟着有槽位的那个读访问器判断。`Tq` 的名字被剥掉时，槽位从 vtable 的实现地址认：地址上只有一个符号才算，`async` 方法的槽位指向它的 async function pointer（`…Tu`），去掉后缀就是方法。判断类的成员之前先调 `forMembers(ofClassNamed:methodDescriptors:memberSymbolNames:in:)`，声明模型与 dump 都经它。
4. **其余成员，自己的符号导出** → `public`。
5. **有符号、都不导出** → `internal`，除非镜像藏了导出（见下）。
6. **存储属性一个访问器符号都没有** → `nonpublic`：公开的总有导出的 getter，不公开的在优化后会消失。类留着字段偏移符号（`…Wvd`），`~Copyable` 类型的属性留着 `read` 访问器，能分得更细；剥掉符号后，公开的 `@objc dynamic` 属性只剩 property descriptor。这几种都由 `SwiftSymbolIndexStore.storedPropertySymbols(for:node:in:)` 给出。类的非 `final` 属性在剥掉符号的镜像里没有访问器的实现符号，但 `Tq` 还在，名字去掉后缀就是访问器：`StoredPropertySymbols` 给没有折进访问器的字段查，包括 dump 的、特化的、和下一条说的那种类型的。

属性读到的那个访问器不一定是 getter：值不能复制时编译器只发 `read`（`…vr`），成员查找不收它，规则自己按名字补上，否则 `public private(set) var token: MoveOnly` 只剩一个不导出的 setter，会读成 `internal`。

**泛型参数可以是 `~Copyable` 或 `~Escapable` 的类型**，成员的符号写在一个 extension 里（`$s1H3BoxVAARi_zrlE7wrappedxvs`），索引也归在 `inExtension: true`。声明模型的字段因此没有折进访问器。`DemanglingNode.typeDeclaringMember` 认这种 extension：本模块的，约束只有对 `Copyable`、`Escapable` 的取消。源码里自己写的同样约束的 extension 与它同名，分不开。漏了这一步，这类类型的公开属性会全部读成「不公开」。

## 不接受否定结论的成员

下面这些拿不到肯定的依据时是 `undetermined`，印成 `// access: unknown`。

- **`@objc @implementation` 类里没有访问器的存储属性**：它可能是头文件声明的属性，经 ObjC 到达，没有依据说它不公开。字段偏移符号还在时看它：带私有鉴别符是 `fileprivate`，导出是 `public`（`accessLevel(ofPropertyStoredIn:in:)`，在 SwiftObjCInterop）。`lazy var` 不看，那个符号是它的存储的，编译器一律做成私有。
- **`override` 与 `@objc`**（`isReachedThroughAnotherDeclaration`）：它们经父类的 thunk 或 `objc_msgSend` 到达，自己的符号不导出说明不了问题。例外是 ABI 与被重写的方法不同、因而另有一条自己的 vtable 条目的 `override`（`haveVTableEntriesOfTheirOwn(_:)`）：它的 `Tq` 就是依据，照有槽位的成员判。属性与下标要每个访问器都有才算：给只读的属性补一个 `internal(set)` 的 setter，新条目是 setter 的，说明不了 getter。
- **它们所在的类可能把方法本体全部导出时**（`mayExportEveryMethodBody`）：两者都没有自己的 `Tq`，本体导出也不能算依据。看 `Tq` 不导出的方法：本体导出，就是这样的类；本体不导出，就不是；一个这样的方法都没有时按「可能」算。只有没开 library evolution 的模块才有这种类，按类所在的模块认（`hasDispatchThunks(ofModuleNamed:)`），不按镜像：一个镜像可以静态链进另一个开了的模块。
- **泛型参数可以是 `~Copyable` 的类，写在 extension 里的成员**（`mayBelongToAnUnknownClassBody`）：声明模型把它们放在 extension 里，那里不知道类的 vtable，没开 library evolution 时本体导出不算依据。类里的字段与 dump 不受影响。
- **`@objc` 协议**：没有自己的符号，只有私有的认得出。
- **协议 witness**：符号写的是协议要求的名字，不是实现的。遵循 extension 里的 `==`、`hash(into:)` 因此判不出（`setWitnessAccessLevels()`）。协议扩展里的默认实现也可能只剩某个遵循类型的 witness 符号（链接器把它与桩合并了），那时 witness 里写的遵循类型不是它的外层：私有类型的 witness 曾让 `TextRenderer.displayPadding` 印成「由外层限定」。协议的默认实现也会只剩这样一个桩：开了 library evolution 的模块给它做的转发函数以协议要求命名，自己的符号优化后可能没了（SwiftUICore 的 `TextRenderer.displayPadding`）。上下文是协议本身的成员因此不看符号；是属性时，先问默认实现自己的 property descriptor（名字写在协议的 extension 里），有就是 `public`，`TextRenderer.displayPadding` 就是这样认出来的。带约束的 extension 里的认不出，桩的名字不带约束。
- **别的模块的声明**：编译器把 `@_alwaysEmitIntoClient` 的函数复制进每个调用它的镜像，复制品从不导出，原函数却是公开的（Combine 里有 `Swift.withTaskCancellationHandler`）。镜像没有声明那个模块的任何类型，就算是复制来的（`SymbolExportLookup.isForeign(moduleNamed:)`）；一个类型都没声明的镜像，看它导出的函数属于哪个模块，复制品从不导出；连导出的函数也没有，就分不出自己的与复制来的，都不下否定结论。

## 镜像藏了导出

`SwiftSymbolIndexStore.Storage.hidesVisibleDeclarations`：有一个 property descriptor 或 dispatch thunk 存在却不导出，或者镜像一个 Swift 符号都不导出（App 主程序常见）。这时「不导出」不能证明是 `internal`，只有 resilient 类里占 vtable 槽位的成员仍能判 `internal`，因为它若公开必有 dispatch thunk；其余一律 `nonpublic`。没有 property descriptor 说明不了属性不公开：`mutating get`，容器或值是 `~Copyable`、`~Escapable`，公开了也没有。

Foundation 就是这种镜像：它的 `package` 声明被链接器藏掉。剥掉了本地符号的镜像看不出藏没藏，按没藏处理。

## 契约与陷阱

- **本模块里只编进调用方的公开函数读成 `internal`**（`@_alwaysEmitIntoClient`、`@export(implementation)`）：编译器给它的符号是 hidden 的弱定义，链接后弱定义的标记也没了，与 `internal` 无从分辨。macOS 27.2 的 SwiftUICore 有两个这样的公开方法，例如 `VectorArithmetic.scaled(by:)`。
- **`-enable-testing` 的库认不出来**：`internal` 的符号与 `public` 完全相同，全部判成 `public`。Xcode 的 Debug 默认如此。
- **成员自己的声明只在上下文之外找**（`memberDeclaration`）：整树搜索会走进上下文，局部类的上下文里有声明它的函数，`deinit` 的符号又没有自己的声明节点，于是那一行会写上外层函数的级别。
- **名字一次只查一遍**：`SymbolExportLookup` 拿着镜像的 storage，不要换回逐个调 `isExported(name:in:)`，那会每个名字取一次缓存锁。
- **调试条目不是符号**：`SymbolTable` 会给 STABS 条目的名字留一行，`presence(ofSymbolNamed:)` 已排除，直接查 `row(forName:)` 会把它当成「有这个符号」。
- **索引里的位置**：`TypeDefinition.recoverAccessLevels` 要在 `@objc` 与 `override` 都找齐之后、`orderedMembers` 复制成员之前，与 `final` 的恢复同一个位置。

## `DescriptorExportVerdict`

`ExportStatus` 的三条判定腿原来就写在声明模型里；dump 看不到那一层，所以判定搬到了这里，`ExportStatus` 只剩公开的六个值和换算。规则见 [`ExportStatus`](../SwiftDeclaration/ExportStatus.md#怎么判)。

## 测试

`AccessLevelRecoveryTests`（SwiftIndexingTests）：`AccessLevelFixture` 用六种方式做出同一份源码的库，含两份剥掉符号的，声明的名字开头就是它的真实级别，逐个比对。`AccessLevelInterfaceTests`（SwiftInterfaceTests）与 `AccessLevelDumpTests`（SwiftDumpTests）查写在哪里、关掉选项时输出不变；`AccessLevelRequestTests`（SwiftSectionKitTests）查两种输出说法一致；`AccessLevelSpecializationTests`（SwiftSpecializationTests）查特化沿用泛型类型的级别。
