# 打印器 node kind parity：判据、缺口与常驻测试

> 本文是实现说明：讲清 `SwiftPrinting` 与上游 `Demangling` 包 `NodePrinter` 之间的 node kind 缺口为什么会静默产出非法 Swift、每个缺口按什么判据处理、以及那个常驻测试怎么用、allowlist 怎么维护。
> 决策记录见提案 [0034](../Evolutions/0034-interface-printer-node-kind-parity.md)。

## 失败模式：缺一个 case，输出就少一段，而且没人会发现

`InterfaceNodePrintable.dispatchPrintName` 依次问五个 `printNameIn*`，五个都返回 `false` 时**什么都不写**（早先这条路径还返回一个从没人读的 `nil`，提案 `node-printer-declaration-layer-and-context-roles` 删掉了那个返回值）。所以一个没有 `case` 的 node kind，渲染结果是空字符串——不是报错，不是占位符，是什么都没有。

这种空串在输出里表现为语法残缺：

| 空串出现的位置 | 看起来像 |
|---|---|
| 泛型实参 | `Foundation.Predicate<>` |
| 泛型实参之一 | `MixedScalarAndPack<Swift.Int, >` |
| 返回类型 | `func definition(of: …) -> ` |
| 字段类型 | `var _storage: ` |
| enum payload | `case type()` |

三件事叠加，使它极难被发现：**没有异常**（渲染照常完成）、**dump 路径是对的**（它用上游 `NodePrinter`，368 个 case 全有，所以两条路径的差异只在 interface 一侧）、**输出量大**（一份 SwiftUI interface 十万行，肉眼扫不出一个 `<>`）。

`accessor function at N` 那次（见 [AccessorFunctionReferenceRendering.md](AccessorFunctionReferenceRendering.md)）就是同一个模式的第一例，当时按单点修掉了。这一批把它当作一类来处理。

## 判据：一个缺失 kind 归哪一类

**不要**照着上游的 `case` 列表逐条补。上游 368 个 case 对我们 76 个，差值里绝大多数是 entity 与 SIL kind——一个类型打印器本就不该处理它们。判据是三条，按顺序：

1. **能从节点树算出合法 Swift** → 渲染成**合法 Swift**，不照抄上游拼写。上游 `NodePrinter` 服务于调试 demangle，`Pack{…}`、`Self.X == Y` 这类写法在那里是对的，在 `.swiftinterface` 里不能编译。
2. **信息不在二进制里，不可恢复** → 照抄上游占位符，**逐字一致**。两条路径必须拼写相同，快照归一化也认这个串。
3. **本就不该出现在类型位置** → 不实现，但要**有测试证明它不出现**，而不是默认它不出现。这就是下面 allowlist 的作用。

## 这一批处理的缺口

| kind | 判据 | 渲染成 | SwiftUI 实测 |
|---|---|---|---|
| `.pack` | 1 | 元素逗号分隔，无 `Pack{}` 包装 | 718 处 |
| `.constrainedExistential` + `…RequirementList` + `…Self` | 1 | primary associated type 语法 `any P<Y>` | 22 处 |
| `.index` | 1 | 序号数字 | 3337 处 |
| `.opaqueTypeDescriptorSymbolicReference` | 2 | `opaque type symbolic reference 0x…` | 16 处 |

2026-12-26 又补了五个，都按判据 1，由代码库体检发现：

| kind | 渲染成 | 在哪里出现 |
|---|---|---|
| `.compileTimeLiteral` | `_const T` | AppIntents 的参数，一份 interface 里有 1,944 行因此少了参数类型 |
| `.constValue` | `@const T` | 同一写法的新拼法，未见实例 |
| `.noDerivative` | `@noDerivative T` | 可微函数的参数，未见实例 |
| `.builtinFixedArray` | `Builtin.FixedArray<4, Element>` | libswiftCore 的 `InlineArray` |
| `.builtinBorrow` | `Builtin.Borrow<T>` | libswiftCore 的 `Ref` |

`.builtinFixedArray` 原来归在「没有出现过，不实现」，理由是常驻测试会在它出现时变红。它没有变红：那个测试扫的镜像里没有 libswiftCore。前两个则根本没进过那份候选清单，因为清单是照类型 kind 列的，而它们是参数上的修饰。

另外三处不是 kind 缺失，但属于同一类「interface 独有、dump 正确」的 parity 问题：

- **`printOpaqueType` 印错了孩子**：印 child 2（泛型实参表）而不是引用本身，于是单实参引用渲染成 conforming type 自己（`typealias B = ProbeClient.Outer`）——一个真实、全限定、错误的类型。改为**委托上游 printer**：child 0 是 entity 节点，类型打印器一个都不认，开写会印出 `<<opaque return type of >>`（中间是空的），比原状更糟；委托则天然与 dump 逐字一致。`.opaqueReturnTypeOf` 同理。（2026-09-18 起 `printOpaqueType` 先把按名字的引用拼成 textual interface 的 `@_opaqueReturnTypeOf("$s…", n) __<实参>`——签名里的引用永远是名字形式，不需要镜像——owner 命不了名时才委托上游；见 [OpaqueReturnTypeResolution.md](OpaqueReturnTypeResolution.md) §1.5。）
- **空泛型参数列表**：`printGenericSignature` 无条件写 `<`，extension 成员的参数全属于被扩展类型时，参数数为 0，印出 `init<>(windowID: String) where …`。上游同样无条件写，但 dump 路径从不走到这段代码，所以只有 interface 中招（122 处）。
- **dependent member 的 base 丢失**：`WritableKeyPath<A1, .Value>`。随 `.constrainedExistential` 修复连带消失（那棵树的返回类型原本整个是空的）。

## `repeat each` 的三处，和 `each` 为什么会丢

把 `.pack` 印出来之后，`Predicate<>` 变成了 `Predicate<Foundation.URL>`（对），但 `VariadicPack<>` 变成了 `VariadicPack<repeat A>`——**仍然不能编译**，源码是 `VariadicPack<repeat each Element>`。`each` 是被单独丢掉的一层，且丢在三个不同的地方。

共同点是：**参数引用本身不带 pack 标记**——`dependentGenericParamType` 在使用处与普通泛型参数一模一样。pack 性记在别处：声明那侧在签名的 `dependentGenericParamPackMarker`，使用那侧在展开节点的 count type。上游 `NodePrinter` 两处都不补（dump 印 `Pack{repeat A}`），因为它的产物是调试 demangle 而非源码。

### 使用位置：`repeat (each A)`

**节点自己就说了哪个是 pack，不需要推断。** `packExpansion` 有两个 children：child 0 是 pattern，child 1 是 **count type**——驱动这次展开的那个 pack。mangling 把三者依次写出来（`x_q_t` `q_` `Qp` = pattern、count type、展开算子）。所以 `repeat (T, each U)` 的 count type 就是 `U`，它正是要加 `each` 的那个，而 `T` 原样不动。

（这一点最初判断错了：第一版按「pattern 里只有一个 distinct 参数时那个必然是 pack」的启发式做，`repeat (T, each U)` 因为有两个参数而整个放弃。用户追问才发现 count type 一直摆在那里。行为上新做法严格更强，且更简单——不用扫 pattern。）

### 没有列出参数的签名：问类型自己的描述符

extension 头的 `where` 逐条约束打印，每条用一个新的打印器，手里没有名字表，于是 `extension Bundle where repeat each A: P` 印成 `where A: P`。`dependentGenericParamPackMarker` 帮不上忙：编译器只给签名列出来的参数写它，而 extension 的签名只在被扩展类型恰好有一个无约束参数时才列参数（`ASTMangler::gatherGenericSignatureParts`），`extension Table where repeat each Column: P`（`Table<Key, each Column>`）的符号里没有标记，成员在自己的约束里提到外层类型的 pack 时也没有。

所以哪些参数是 pack 从类型自己的描述符读：`ParameterPackIndex`（SwiftInspection）按镜像记下作用域里有 pack 的类型和这些 pack 的名字，按类型的印刷名查；打印 extension 头和成员时把名字交给打印器作名字表的初值。别的镜像的类型查不到，换两处问：conformance 的约束看要求上的 `isPackRequirement`；声明了类型的 extension 查它声明的类型，那些类型的作用域里也有被扩展类型的参数（SwiftUI 在 SwiftUICore 的 `TupleContent` 上就是这样）。extension 里只有方法、属性的，两处都问不到，照普通参数印。

第一版的做法是把标记补进从描述符还原的签名（`SymbolicDemangler.buildGenericSignature`），审查时发现它会丢成员：签名也是嵌套类型名字的一部分，补了标记，`Table` 的约束 extension 里声明的类型就和它成员的符号对不上了。

主语不是裸参数时照使用位置加括号：`repeat (each A).Element: P`。同类型约束两边在同一次展开里，只写一个 `repeat`：`repeat (each A).Mark == (each A1).Mark`。pack 已经在约束里面自己展开的不算（`A.Element == (repeat (each B))`），那是一条约束，不是每个元素一条。

### 多个 pack：两个来源正好互补

count type 只点名一个 pack，所以 `repeat (each A, each B)` 单靠它不够。补上的是**签名**那一侧：`printGenericSignature` 本来就要判断每个参数印不印 `each`，顺手把判定为 pack 的名字记进 `knownPackParameterNames`，后面打印参数类型时查这张表。

两个来源覆盖的正好是彼此的缺口，而且边界是编译器划的，不是估计出来的：

| 场景 | 签名在同一棵树里？ | 可能有几个 pack | 靠什么 |
|---|---|---|---|
| 类型的字段（`Mixed<T, each U>.x`） | 否——字段类型树不含签名 | **至多 1 个**（`generic type cannot declare more than one type pack`，编译器直接报错） | count type |
| 函数（`g<each A, each B>(…)`） | 是——签名与参数类型同属一个 `dependentGenericType`，同一个 printer 先后打印 | 多个 | 签名记下的名字表 |

所以「类型的字段拿不到签名」和「多个 pack 需要签名」这两件事永远不会同时发生。

### 顺带：same-shape requirement 不进 where 子句

`g<each A, each B>` 的签名里有一条 `dependentGenericSameShapeRequirement`。它在源码里**从不出现**——由 `repeat (each A, each B)` 隐含——而上游把它渲染成 `A.shape == B.shape`，不是 Swift 语法。这个打印器又没有它的 case，于是印成空串，产出一个后面什么都没有的 `where `。

改为在收集 requirement 时就排除它（`printableRequirementKinds`，三处打印点共用），而不是给它补一个 case：补 case 只会把非法语法印出来。

括号是**无条件**加的。`each` 比后缀绑定得紧，实测（`swiftc -typecheck`）：

| 写法 | 结果 |
|---|---|
| `repeat each T.Type` | ✗ `'each' cannot be applied to non-pack type '(each T).Type'` |
| `repeat each T?` | ✗ 同上 |
| `repeat (each T).Type` | ✓ |
| `repeat (each T)?` | ✓ |
| `P<repeat (each T)>` | ✓ |
| `repeat Box<(each T)>` | ✓ |

既然括号形式在四种位置全部合法，就不去判断父节点是不是后缀修饰符——少一条判断，少一个边界。代价是比源码多一对括号（`repeat (each A)` 对 `repeat each A`）。

### 声明位置：两个叠加的 bug

`printGenericSignature` 本来就有 pack 判断，`struct VariadicPack<each A>` 一直印对。但 `static func f<each A1>` 印成 `<A1>`，两个 bug 叠在一起才显形，各自单独都不可见：

1. **`dependentGenericParamType` 的 children 是 (depth, index)，比较时写反了**（`index == children[0]` / `depth == children[1]`）。depth == index 时照样成立——顶层泛型的每个参数都满足，所以全部样本都对。
2. **循环变量 `gpDepth` 是参数-count 节点的位置，不是参数的 depth**。名字那一行早就用 `depths` 解析了真实 depth（所以叫 `A1`），pack 查询却还在用 `gpDepth`。

于是嵌套一层的 pack 参数（depth 1、index 0）被拿去 depth 0 查，查不到，印成 `<A1>`——紧挨着它自己的 `repeat (each A1)`。两处都修掉，并让 pack、value、名字三者共用同一个 `resolvedDepth`。

复现用的是现场编译的两个 dylib（`Outer<T>.f<each A1>` 与顶层的 `acceptsAny<each A>`）：depth 0 的那个在修复前后都对，depth 1 的那个只有修复后才对。

### where 子句：第三个位置，第三种机制

`static func f<each A1>(…) where A1: StyleCtx` —— 源码是 `where repeat each A1: StyleCtx`，不加 `repeat each` 无法编译。

这里连 count type 都没有：requirement 的 subject 是一个**裸的** `dependentGenericParamType`，`repeat` 和 `each` 两个词都不在节点里。补齐它靠的正是上一节那张表——`printGenericSignature` 在判定 `<each A1>` 时已经把名字记下了，requirement 打印时查表即可。所以一旦有了签名级的名字表，这一处几乎是顺带的。

三个位置各用一种来源，这不是巧合，而是 mangling 只在三个不同的地方留了痕迹：

| 位置 | 源码 | 信息来自 |
|---|---|---|
| 声明 | `<each A>` | 签名的 `dependentGenericParamPackMarker` |
| 使用 | `repeat (each A)` | 展开节点的 count type |
| where 子句 | `where repeat each A: P` | 签名记下的名字表，加上外层类型描述符里的 pack |

**where 子句不加括号**，与使用位置不同：subject 是裸参数，后面没有任何后缀，`each` 没有可越过的东西。这也让函数与类型的 where 子句拼写终于一致（类型那侧一直是 `where repeat each A: StyleCtx`）。

三处打印点（conformance / sameType / layout requirement）统一走 `printRequirementSubject`。

## 为什么 `any P<Y>` 不需要查 protocol facts

`any P<…>` 在源码层**只能**用 primary associated type 语法写出来——Swift 不允许 `any P where …`。所以出现在 `constrainedExistential` 里的 same-type 约束，只可能来自那个语法，把约束的右侧读回来当实参即可，不必知道哪个关联类型是 primary。这与 opaque 类型那边的推断同源，理由写在 [OpaqueReturnTypeResolution.md](OpaqueReturnTypeResolution.md) §2.4。

需要 protocol facts 的只有**顺序**：多个 primary 时 requirement 列表是 canonical 排序而非声明顺序，`P<A, B>` 与 `P<B, A>` 从这里分不出来。那种情况降级为裸 `any P`，不猜——顺序错的实参列表是一个真实、错误、且能编译的类型。目前普查过的二进制里没有多约束样本；接 `ProtocolFactsResolver` 留作后续。

## 常驻测试：`NodeKindParityTests`

`Tests/SwiftPrintingTests/NodeKindParityTests.swift`。它是这一批真正的交付物——上面每一个缺口都是在十万行输出里用肉眼找了两遍找出来的，这个测试让下一个自己变红。

**做法是行为对比，不是 case 列表 diff**：遍历真实二进制的类型树，对每个节点用两个 printer 各印一次，报告「我们印空、上游印非空」的最深节点。不会因上游增删 case 而失效。

三个数据源缺一不可：field records 与 associated-type witness 直接携带类型树；**符号**携带方法签名，而返回类型和参数类型在那里面——`-> ` 这个症状没有别的来源，只用前两个源的普查会对 `.constrainedExistential` 报一个干净的假结论。

两级过滤：先只保留渲染带空串指纹（`<>`、`<, `、行尾 `-> `）的树，再在其中定位**最深**的空节点。没有第二级的话，一个缺口会连带指控它整条祖先链（`.type`、`.typeList`、`.boundGenericStructure`……都是我们处理了的 kind）。

### allowlist 怎么维护

`nonTypePositionKinds` 列出「合法地印空」的 kind 及理由，不在表上的印空即失败。**只减不增**是本意：加一条等于声称某个 kind 永远不需要在类型内部打印，这个声称要经得起读。

当前条目及理由：`.function` / `.variable` / `.extension`（entity scaffolding，各自有专门的 printer）、`.argumentTuple`（函数签名结构，`FunctionNodePrinter` 管）、`.tupleElementName`（`printTuple` 内联消费，从不单独分发）、`.firstElementMarker` / `.number`（function-signature specialization 元数据，不是类型）。

### 它确实会红

摘掉 `.pack` 的 case 跑一次，退出码 1，消息直接点名 `Pack ×716` 并给出上游拼写。**新增或修改这个测试后必须做一次这个验证**——一个不会失败的 parity 测试比没有更糟，因为它把「没人看」伪装成「已验证」。

## 不在这一批里的

**extension 头部的空尖括号**（`extension Swift.Optional<>.ChildTableColumn`，SwiftUI 56 处）：改动前后逐字相同，走的是 extension 头部渲染路径（上游 printer 配 `.interfaceTypeBuilderOnly`），与类型打印器的 kind 覆盖无关，被这一批的普查顺带捞出来而已。

**已于 2026-12-14 修好，修在 swift-demangling**：约束 extension 里的类型挂在 extension 上下文下，`SymbolicDemangler` 从描述符拼出的签名只有约束、没有参数个数，打印器隐藏 where 子句后签名就只剩 `<>`。swift-demangling 的 `removeBoundGeneric` 现在连 extension 上下文的签名一起不印，名字成了 `Swift.Optional.ChildTableColumn`。见证按名字挑选，名字带 `<>` 时挑不中，SwiftUI 里这类类型的一致性 extension 原先多是空的 `{}`，现在也拿到了成员。interface 里只剩 SwiftUICore 的空参数包 `AnimatableValues<>`，那是对的。`dump` 输出不用 `removeBoundGeneric`，里面同来源的 `<>`（如 `GenericRequirementTest<>.init`）还在。经过见 [ProjectEvolutionLog](ProjectEvolutionLog.md)「extension 上下文的名字不再带空尖括号」。

**多 primary associated type 的 `any P<A, B>` 排序**：降级为裸 `any P`，理由见上。需要接 `ProtocolFactsResolver` 才能定序，没有样本，同样等单独批次。
