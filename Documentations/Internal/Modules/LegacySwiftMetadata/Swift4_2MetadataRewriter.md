# `Swift4_2MetadataRewriter`

> 类型参考文档（type reference），属于 [LegacySwiftMetadata 模块](../LegacySwiftMetadata.md)，随代码维护。读者：维护者。
> 文件：`Sources/ABI/LegacySwiftMetadata/Swift4_2/`。

## 它是什么

把 Swift 4.2（macOS 10.14–10.14.3）的元数据转写成 5.x 布局。4.2 是过渡布局：section、上下文链、mangled name 的写法都已接近 5.0，差别在各记录的字段。这一代大部分工作是逐字段换算，难的只有三处：私有类型的外层、只给取表函数的见证表、协议要求的名字。

`rewrite()` 的顺序见 [三段](../LegacySwiftMetadata.md#转写的三段)。旧记录在 `Models/`，每种一个文件；读取端从它们取值，是 `Swift4_2TypeList`、`Swift4_2DescriptorList`、`Swift4_2ReflectionRecords`、`Swift4_2ContextGraph`；写出端是 `Swift4_2ContextRewriter`、`Swift4_2ConformanceRewriter`、`Swift4_2ProtocolRewriter`，它们各自的 `newAddresses` 记着旧地址到新地址。

## 记录差在哪

| 记录 | 4.2 | 5.x | 怎样换 |
|---|---|---|---|
| 类型列表 | C 导入类型按目标文件重复登记 | 每个一次 | 去重 |
| 类型描述符 | 没有字段表指针 | 有 | 字段表自己写着是谁的：先按它引用的描述符地址配，C 类型和 `Array`、`String` 这种有标准缩写的按名字配 |
| 类型标志位 | 高 16 位的含义不同，其中一位说类型支不支持反射，不支持的本来就没有字段表；只对枚举看这一位 | | 方法表、弹性父类、负向成员、父类引用种类逐位搬；C typedef 与导入器合成的类型改写成名字后面的导入信息 |
| 类的父类 | 按种类解释的相对引用 | mangled name | 优先用字段表里的写法，泛型父类只有那里带实参；没有字段表时由引用合成 |
| 方法表条目 | 先实现、后标志 | 先标志、后实现 | 对调；没有 override table，登记 `methodOverrides` |
| 泛型约束 | 参数写成「作用域里的第几个」 | mangled name | 按各层的累计参数个数换算成 `x`、`q_`、`qd__` |
| 协议描述符 | ObjC 协议的形状，8 个绝对指针；长度字段恒为 72，实际更长，不可信 | 上下文描述符 | 整条重写；继承的协议写成签名里的约束 |
| 协议要求的种类 | 5、6、7 是 `materializeForSet`、关联类型、关联遵循 | 中间插进了 `read` | 后面的各加一；`materializeForSet` 当作 `modify` |
| 遵循 | 见证表可能要调函数才拿得到 | 直接引用 | 见下 |

三个容易写错的细节：

- **带关联类型的约束，参数序号要右移一位再用**：编译器写的就是 `ordinal << 1`，不移会印成别的参数。
- **约束里的关联类型写上声明它的协议**（`7ElementSTQz`，不是 `7ElementQz`），与 5.0 编译器一致。不写的话，同一条条件遵循在 10.14.3 与 10.14.4 的键不同，演进会报成一删一增。名字一律由 remangler 生成，不手拼。
- **继承了 ObjC 协议、或继承的协议已经限于类时，不再补 `AnyObject`**：5.x 不写能由别的约束推出的约束。

## 见证表

遵循记录里有一个种类：直接引用见证表，或者引用一个返回见证表的函数。不运行代码，由 `Swift4_2WitnessTableAccessor` 读函数开头的机器码，编译器只有三种写法：

- `lea rdi, [rip + …]`：指向运行时用来造表的 `GenericWitnessTable` 记录，见证表是它里面的一个相对引用；
- 前面多两条 `mov`（函数还要转交参数）的同一种；
- `lea rax, [rip + …]` 后返回：指向的就是见证表。

认出来以后还要核对：见证表的第一个字必须是这条遵循的描述符地址，否则按认不出处理，遵循保留、见证表留空，登记 `conformanceWitnesses`。

遵循别的镜像里的弹性协议时，方法不在见证表里，而在 `GenericWitnessTable` 后面的弹性见证列表，也一起转写。那里用派发函数的符号 `…Tj` 说明是哪条要求（5.x 用描述符符号 `…Tq`），所以打印见证时 `.dispatchThunk` 与 `.methodDescriptor` 一样要剥掉一层。

## 私有类型的外层

4.2 给私有类型套的匿名上下文，父上下文永远写成模块，`Seal<A>.State` 只剩 `State`。外层由 `Swift4_2EnclosureFinder` 依次从三处找，前面的优先：

1. **`_symbolic` 符号**：编译器给每个含引用的 mangled name 起的符号，写着被引用类型的完整名字。绝大多数靠它。
2. **类的 ObjC 运行时名**（`_TtC…`）：写着外面的每一层；泛型类和自己起了名字的类没有。
3. **多层泛型参数**：`Seal<A>` 的属性类型里写着它自己的参数时，这个类型就在 `Seal` 里面。几处说法不一致就不算。

三处都没有的按位置起名，登记 `enclosingTypes`；实际只有符号被剥光的 BusinessChat 有。它的内层匿名上下文留在原处，名字里的地址因此是原文件的地址。不要改成「猜它在类型列表里的前一个类型里」，那样约两成会猜错。

同一模块的两个文件可以各有一个同名的私有顶层类型（TeaUI 有两个 `ConfigurableSingleton`）。声明模型按名字存，会互相覆盖，所以这种类型的匿名上下文写上带 discriminator 的完整名字。

## 协议要求的名字

5.x 靠要求记录自己的符号 `…Tq` 起名。4.2 没有这种符号，但弹性协议的方法有派发函数 `…Tj`，两者只差后缀，`Swift4_2RequirementSymbols` 据此补出 `…Tq`，导出状态与派发函数相同。

- `materializeForSet` 补的名字要连访问器字母一起改（`vm…` → `vM…Tq`）。只换后缀的话，读的一侧不认得这种访问器，会把可写属性印成存储属性。
- 非弹性协议的方法没有派发函数，基协议、关联类型、关联遵循三种要求也没有名字。所以 `requirementNames` 对 4.2 总是登记，比较时按槽位去对。

## 追溯遵循

泛型类型的名字会写上实参的追溯遵循（既不在类型的模块里、也不在协议的模块里声明的）。4.2 写成 `<类型><协议><模块>g_`，5.x 的 demangler 只认 `<类型><协议><模块>yHCg_`，整个名字因此读不出来。

- **记录里的名字**由 `Swift4_2MangledName.respellingRetroactiveConformances()` 改：能去掉就去掉，因为 5.x 的编译器对 C 协议的这种遵循根本不写；后面还有东西按次序引用前面的内容、去掉会改变含义时，改成新写法保留。找一条遵循从哪里开始要反复重读整个名字，所以一个镜像的全部名字共用一份次数（`Swift4_2ShorteningBudget`，65,536 次）；用完之后遵循就留在名字里，照样读得出。10.14.3 只有 20 个名字要改。
- **成员符号**由 `Swift4_2SymbolRespeller` 改。一个成员除了符号没有别的痕迹，名字读不出，成员就没了：10.14.3 有 20 个这样的名字，TeaUI 的 `TwoLabelButton` 少掉 `touchesBegan` 就是因此。

`retroactiveConformances` 对 4.2 也总是登记：编译器替 C 类型生成的遵循，4.2 按 C 模块判断是不是追溯，5.0 起按它的 Swift 覆盖层判断，同一条遵循会多出标志。哪些 C 模块有覆盖层，单看文件不知道。

## 测试

现编样本用 `Swift4_2Assembly` 造记录、`UpgradedLibrary` 读回来，套件是 `Swift4_2…Tests`；坏记录在 `Swift4_2DamagedRecordTests`。真实文件是 `ArchivedSwift4_2TypeTests`、`ArchivedSwift4_2ConformanceTests`、`ArchivedSwift4_2SymbolTests`、`ArchivedSwift4_2FinalMemberTests`，以 10.14.4 的同名镜像为对照。
