# `ObjCMemberTable`

> 类型参考文档（type reference），属于 [SwiftObjCInterop 模块](../SwiftObjCInterop.md)，随代码维护。读者：维护者。
> 文件：`Sources/Analysis/SwiftObjCInterop/ObjCMember.swift`（`ObjCMember` 与 `ObjCMemberTable`）；本文连带讲 `ObjCMemberShape.swift`。

## 它是什么

`ObjCMemberTable` 是一个类的 ObjC 成员表：方法表的每一项联结到实现它的 Swift 成员，`@objc`、`override` 与显式 selector 三个事实放在一处（提案 [0047](../../../Evolutions/0047-objc-ancestor-override-recovery.md)、[0048](../../../Evolutions/0048-objc-member-selector-recovery.md)）。表是一个值，在本模块；**造表**的是 SwiftThunkAnalysis 的 [`ObjCMembers`](../SwiftThunkAnalysis/ObjCMembers.md)，因为第二档联结要解码 thunk，Capstone 在那一层。

| 成员 | 内容 |
|---|---|
| `hierarchy` | 造表用的 [`ObjCClassHierarchy`](ObjCClassHierarchy.md)；dump 打印的祖先链取自它 |
| `membersByImplementationSymbolName` | Swift 符号名 → `ObjCMember`；符号是成员的 `To` thunk（`$s…FTo`，二进制保留时），否则是剥掉符号的 thunk 被发现引用的成员实现本身 |
| `unattributedMethods` | 联结不到任何 Swift 符号的方法：IMP 没有符号，代码也不引用类里的成员（函数体被内联了） |

## `ObjCMember`：一条事实

`ObjCMember` 记 `className`（方法表所在类的 `class_ro_t` 名；给别的镜像的类写的 category，是目标类）、`selector`、`isClassMethod`、`overriddenAncestorClassName`（最近一个也实现了这个 selector 的祖先，有它就是 override）、`evidence` 与 `hasExplicitSelector`。

`Evidence` 分三档，前两档联结了符号，第三档只凭名字：

- `thunkSymbol`：成员的 `To` thunk 符号就在 IMP 上，没剥符号的二进制。
- `thunkReference`：IMP 没有符号（OS 框架剥掉了 thunk），但它的代码调用或算出成员自己的实现符号，且成员名是 importer 对这个 selector 的拼法。
- `selectorName`：两者都不是，IMP 的代码不引用任何 Swift 符号（函数体被内联，只剩一个 `super` 调用），而类里恰好只有一个成员的名字是这个 selector 的拼法。**总会产出**（索引记下它找到的），但它是**名字证据**，采不采纳由消费者定：interface 打印器只在被要求时采纳（`SwiftDeclarationPrintConfiguration.infersObjCOverridesFromSelectorNames`），dump 总会渲染并写明证据。

`isInferredFromSelectorName` 判第三档；`isJoinedOverride` 是「联结上的 override」，成员定义上的 `isOverride` 只数这一种，名字档由消费者经 SwiftDeclaration 的 `ResolvedObjCMemberFacts` 采纳。

`hasExplicitSelector` 表示 selector 与编译器从 Swift 名字推出的不同，源码写了 `@objc(name)`。override 与 `@objc` 协议 witness 永不置位（selector 是继承来的），整条祖先链与每个采纳的协议没读全时也永不置位（没读到的那个可能就是来源）。只经 **setter** 联结上的属性要用 `withoutExplicitSelector()` 清掉这一位：setter 的 selector（`setName:`）不是属性上的 `@objc(name)` 会拼的样子。

## 查找

成员定义按自己的符号名查表：

- `member(forMemberSymbolNamed:)`：函数或 accessor 的实现符号。ObjC 入口是同一个名字后面加 `To`；剥过符号的入口按实现本身归档，两种都试。
- `member(forAllocatorSymbolNamed:)`：初始化器给的是**分配入口**的符号（`…fC`），而 ObjC 的 `init…` 方法的 IMP 是**初始化入口**的 thunk（`…fcTo`），剥过符号的 thunk 调的是初始化入口（`…fc`），所以先把后缀换掉再查，最后才按原名查。

`overrides` 与 `unattributedOverriddenMethods` 是 `override` 恢复读的两个视图。

## 名字档：`inferredOverrides(forMemberShapes:)`

在没联结上的**覆盖型**方法上做推断：对每一个，找出形状是它的 selector 的 importer 拼法的成员（key 由调用方选，一个 key 可以带几个形状，比如属性的 getter 和 setter）；恰好一个就归给它，两个就什么都不归属，名字从不替人挑。产出的 `ObjCMember` 证据是 `selectorName`。

调用方是 SwiftDeclaration 的 `ObjCMemberMatcher`，它总会在两档联结之后跑这一步，但只把结果写进成员的 `objcMember`，**不写 `@objc` 属性**：紧接着的 `final` 恢复把这个属性读成 `@objc dynamic` 的证据，消费者没采纳的判断会粘在定义上收不回来。subscript 不参与，ObjC 的 subscript selector（`objectAtIndexedSubscript:`）从来不是 Swift `subscript` 的拼法。

## `ObjCMemberShape`：两套不同的规则

`ObjCMemberShape(demangledSymbol:)` 从成员符号读出它在 selector 层面的形状：方法与初始化器的基名、实参标签与参数个数，accessor 的属性名，编译器折进 selector 的效果（`throws` / `async`），是否类型级、哪个类型声明它。subscript 的 accessor 对应固定的 selector，取哪一对看下标类型。读它的是两套**不同的**规则：

- `isConsistent(withSelector:isClassMethod:)`：把 Clang **importer** 的命名规则正向套用，这个 Swift 名字可能是 importer 从那个 selector 做出来的吗？天生有损（`encode(with:)` 来自 `encodeWithCoder:`），所以只当第二档联结的**把关**，以及名字档的全部证据。
- `defaultSelector()` / `isDefaultSelector(_:)`：**编译器**从 Swift 声明的 `@objc` 成员名推导 selector 的规则（移植自 Swift 仓库 `lib/AST/Decl.cpp` 的 `AbstractFunctionDecl::getObjCSelector` 与 `VarDecl::getDefaultObjCSetterSelector`），确定且精确。方法表里的 selector 与它不同，就是写了 `@objc(name)`。

头文件标了 `NS_REFINED_FOR_SWIFT` 的成员在 Swift 里叫 `__name`，`removingRefinedForSwiftPrefix` 去掉这个 `__`（属性名、方法基名、初始化器第一个标签）再比 selector。

## 测试

- SwiftInterfaceTests 的 `ObjCMemberRecoveryTests`，SwiftDumpTests 的 `ObjCMemberDumpTests`、`ThunkOnlyObjCMemberDumpTests`：三档证据与三个事实的端到端，含 fixture 的 `.optimizedStripped` 变体。
- SwiftObjCInteropTests 的 `ObjCImporterNamingTests`：`isConsistent` 背后的 importer 规则。

## 相关文档

- [SwiftObjCInterop.md](../SwiftObjCInterop.md)：所属模块的总结。
- [`ObjCMembers`](../SwiftThunkAnalysis/ObjCMembers.md)：怎么造这张表。
- [SwiftDeclaration.md](../SwiftDeclaration.md)：`ObjCMemberMatcher` 与 `ResolvedObjCMemberFacts`。
- [ObjCMemberRecovery.md](../../ObjCMemberRecovery.md)、[ThunkOnlyObjCMembers.md](../../ThunkOnlyObjCMembers.md)。
