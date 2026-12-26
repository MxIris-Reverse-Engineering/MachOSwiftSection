# 代码库体检 2026-12-25

- **分支与提交**: `next` @ `2bfe0921`（审查时另含一批只改注释、文档与脚本的提交，后来没有落进 `next`；产品代码相同。工作树有 1 个未提交文件 `Tests/IntegrationTests/InspectionDumps/EvolutionTests.swift`，在不审的 `Tests/` 里，不影响本轮）
- **范围**: 改动集（自上次体检的 `4fe7a596` 起 434 个提交，生产模块新增约 6,700 行，其中 `SwiftThunkAnalysis` 占 4,403 行）；轮转深审 `SwiftPrinting`、`SwiftDeclarationRendering`、`SwiftDump`（上轮交接的三个，合计约 2.06 万行，都是第一次整模块深审）；全仓机械扫描
- **降级**: 没有 `.swiftlint.yml`，没跑 lint。结构类候选、补漏得到的第 12 条由主线程逐条回代码核对，没有另派独立 agent 复核。全部结论来自读码、编译器与运行时源码，以及已装的 `swift-section` 0.24.0 的输出；没有构建，没有跑测试
- **对照已裁决清单**: finder 与复核跳过 A94、A97、A98、A104–A116、A119–A124 等条目；A73（现场编译 fixture 的副本）的理由已部分失效，重新列出（见「重复代码」第 6 条）
- **流程**: 6 个 finder（改动集两个、`SwiftPrinting` 一个、渲染层与 dump 一个、结构、冗余）加 2 个复核，全部 medium effort；26 条严重候选进复核，确认 19 条，待确认 4 条，驳回 3 条；补漏加 1 条

## 总评

这一轮有 17 条确认的严重 bug 和 1 条待确认，比上轮的 14 条多，主要因为三个负责输出的模块第一次整模块深审：15 条在 `main` 与已发版本上早已存在。最该先处理的是第 1 条（进程内展开嵌套字段时，运行时拿空的实参缓冲区执行 thunk，宿主直接崩溃），其次是第 3 到第 5 条：正常系统框架的 interface 会静默丢掉参数类型、泛型约束和 `repeat each`，AppIntents 一份输出里就有上千行受影响。第 11 条是上轮修复带来的回归，第 8 条有一半也是，两条都已随 0.29.0 发布。改动集本身质量不错：4,400 行 thunk 分析的新代码只查出少见形状下的问题，规则计数没有变差。结构上要留意 `SwiftThunkAnalysis`，三个主要文件三周内都涨了一倍以上。

## 严重 bug

第 1–14 条正常编译器产出的二进制就会触发，第 15–17 条需要少见的编译器形状、没有找到真实样本。

### 1. 展开嵌套字段时，运行时用空的泛型实参执行 accessor thunk，宿主崩溃

- **位置**: `Sources/Output/SwiftDeclarationRendering/RuntimeFieldLayoutBackend.swift:393-401`（判据在 `:665-672`）；enum payload 从 `:366` 走到同一处
- **判定**: CONFIRMED
- **失败场景**: 进程内 `MachOImage`，打开展开字段偏移。`struct Box<T>: ~Copyable { let lock: Mutex<T> }`，另一个类型里有 `Box<Int>` 字段。`T` 相关的字段记录是 kind-9 引用（「类型要调用这个函数才知道」），`nodeContainsDependentReference` 只认三种依赖参数的节点，把它当成与泛型无关，于是第 400 行不带实参调用 `swift_getTypeByMangledNameInContext`。运行时直接执行 thunk（`MetadataLookup.cpp:2517-2523`，没有判空），thunk 从空缓冲区读实参，空指针解引用，`try?` 拦不住。
- **能复现吗**: 能，构造如上。编译器在字段类型恒为不可拷贝且部署目标低于 Swift 6.4 运行时，或旧运行时认不得字段的 mangling 时，会给字段记录发 kind-9。
- **新的还是旧的**: 旧的。`0107c8a4`（2026-06-13），那次提交本来就是为了避免这里 trap，漏了 kind-9。`main` 与已发版本都有。
- **值不值得修**: 修，优先级最高。RuntimeViewer 有展开字段偏移的开关，崩的是宿主。修法：判据把 `accessorFunctionReference` 也算作依赖，或改走 `LoadedImageThunkAnswers` 从文件里读。
- **以前修过吗**: 没有。`GenericArgumentSubstitution.md` §2.2 记了依赖类型会 `fatalError` 的同类危险，没提 kind-9，修时一并补上。

### 2. 父类来自 resilient 模块的泛型类，字段偏移读成 metadata 头里的指针

- **位置**: `Sources/ABI/MachOSwiftSection/Models/Type/Class/Metadata/FinalClassMetadataProtocol.swift:12-13`；使用处 `Sources/Output/SwiftDeclarationRendering/RuntimeFieldLayoutBackend.swift:93`
- **判定**: CONFIRMED（其中「转换时 trap」一半待确认）
- **失败场景**: `class Child<T>: ResilientBase { var x: Int }`，父类在另一个开了 library evolution 的模块。这种类的描述符里，字段偏移表的位置是相对值，运行时要再加 immediate members 的起点（`Metadata.h:4528-4536`），这里没加。进程内特化成 `Child<Int>` 后从 metadata 第 1 个字（父类指针）读起，偏移注释印出一个巨大的数；那个字最高位为 1（arm64e 签名指针）时，`numericCast` 还会 trap。
- **能复现吗**: 能，需要泛型类、跨模块 resilient 父类、进程内特化三者同时具备。非泛型子类的相对值恰好是 0，被当成「没有偏移表」返回空数组，只是少了注释；快照里 `ResilientChild` 的 `fieldOffsets: []` 就是这样来的，`StaticLayoutDependencyClosure.md:37` 把它解释成「向量本来就空」是错的。
- **新的还是旧的**: 旧的。`f515fab1`（2025-10-03），`main` 有。
- **值不值得修**: 修。同仓库 `Sources/ABI/MachOSwiftSection/Runtime/RuntimeFunctions.swift:82-90` 取泛型实参时已经写对，照抄即可；非泛型子类的注释会一并恢复。
- **以前修过吗**: 没有。

### 3. `_const` 与 `@const` 参数的类型整个消失

- **位置**: `Sources/Output/SwiftPrinting/NodePrintables/NodePrintable.swift:96-161`、`InterfaceNodePrintable.swift:124-142`
- **判定**: CONFIRMED
- **失败场景**: 参数写成 `_const String` 时，节点是 `.compileTimeLiteral`（`@const` 是 `.constValue`），interface 打印器五层分派都不认，最后什么也不写，也不报降级。AppIntents 印成 `init<A>(intent: A, …, systemImageName: ) where …`。
- **能复现吗**: 已看到。0.24.0 CLI 读本机 cache 的 AppIntents，一份输出里有 1,944 行出现 `: ,` 或 `: )`；同一批符号 `swift-demangle` 给出 `_const Swift.String`。`2bfe0921` 的分派表仍没有这两个分支。
- **新的还是旧的**: 旧的，分派表从 2025-08 起就缺。`main` 有。
- **值不值得修**: 修，两个分支即可（上游 `NodePrinter.swift:359-360` 有现成写法）。
- **以前修过吗**: 提案 0034（interface 打印器的节点种类对齐）做过一次全面核对，没有列出这两种。
- **同类实例**（未复核）: `.noDerivative`（上游 `NodePrinter.swift:540`）同样没有分支，没有找到实例；第 14 条是同一张表的另外两种。

### 4. 约束 extension 里的成员丢掉自己的约束

- **位置**: `Sources/Output/SwiftPrinting/NodePrintables/MemberDeclarationNodePrintable.swift:149`
- **判定**: CONFIRMED，范围比最初报的大
- **失败场景**: `printWhereClause` 用 `node.first(of: .dependentGenericSignature)` 搜整棵成员树，而第一个子节点是上下文，先命中 extension 的签名。编译器只在成员自己的签名里写 extension 之外的约束，两份互补，只印一份就丢了另一份。SwiftUICore 印出 `init<A1>(in: A1, …) where A: ViewInputPredicate, …`，少了 `A == StyleContextAcceptsPredicate<A1>, A1: StyleContext`。反过来，约束 extension 里声明的嵌套类型，其成员本来没有约束，会多印一份外层的。
- **能复现吗**: 已看到（0.24.0 CLI 读 SwiftUICore）；复核另用 `$sSa1aSQRzlE3fooyyqd__STRd__lF` 对照过符号。
- **新的还是旧的**: 旧的。`50e1c5aa`（2025-08-24），`main` 有。
- **值不值得修**: 修。注意不能只换成成员自己的签名：约束 extension 里的函数没有自己的 extension 块，extension 的约束要靠这里印，应当两份都印，嵌套类型的成员则只印自己的。
- **以前修过吗**: 没有。违反 `CLAUDE.md`「On a member's tree it rarely is」一条。
- **同类实例**: 第 13 条；全仓没有第三处。

### 5. 扩展带参数包的类型时，约束丢掉 `repeat each`

- **位置**: `Sources/Output/SwiftPrinting/SwiftDeclarationPrinter.swift:751-767`、`NodePrintables/DependentGenericNodePrintable.swift:250-253`；签名来自 `Sources/Analysis/SwiftInspection/SymbolicDemangler.swift:363-395`
- **判定**: CONFIRMED
- **失败场景**: extension 头的每条约束各建一个新的类型打印器，它的 `knownPackParameterNames` 是空的，参数包约束就按普通参数印。SwiftUICore 印出 `extension SwiftUI.TupleContent where A: SwiftUI.View`，同一份输出里类型头却是 `struct TupleContent<each A>`。
- **能复现吗**: 已看到（0.24.0 CLI 读 SwiftUICore）。
- **新的还是旧的**: 旧的，extension 头一直如此。`main` 有。
- **值不值得修**: 修。描述符里的 `isPackRequirement` 已经读到，`buildGenericSignature` 没有用；dump 路径用了，所以 dump 是对的。
- **以前修过吗**: 修过函数那一半（`9c281d4a`，2026-09-15），漏了 extension 头。

### 6. 父类来自 resilient 模块的类，VTable offset 把相对值当绝对槽号印

- **位置**: `Sources/Output/SwiftDeclarationRendering/ParentClassVTableCache.swift:40-42`、`Sources/Output/SwiftDump/Dumper/ClassDumper.swift:307`、`Sources/Declaration/SwiftDeclaration/Indexing/TypeDefinition/TypeDefinition+ClassDispatch.swift:23`
- **判定**: CONFIRMED
- **失败场景**: 类继承「另一个 library evolution 模块里的 Swift 类」并有自己的 vtable 方法，打开 `printVTableOffset`。描述符写的是相对值（`GenMeta.cpp:2262-2265`），运行时读取时要加起点（`Metadata.h:636-644`），三处都直接当绝对槽号。快照里 `ResilientChild` 的 `vTableOffset: 1` 会印成槽 1、2、3，落在 metadata 头部；再往下一层子类的 override 槽号跟着错。
- **能复现吗**: 能，dump 与 interface、离线与进程内都有；快照里就有现成的类。
- **新的还是旧的**: 旧的。`e4c2516f`（2026-03-22）与 `82f4a9eb`（2026-04-16），`main` 有。
- **值不值得修**: 修。进程内可以算出起点；离线要读父类所在的镜像，读不到时应标明是相对值，不要照印。
- **以前修过吗**: 没有。与第 2 条同根，建议一起修，在 ABI 层给一个「有 resilient 父类时返回相对值」的明确接口。

### 7. 一元运算符丢掉 `prefix` / `postfix`

- **位置**: `Sources/Output/SwiftPrinting/NodePrinter/FunctionNodePrinter.swift:61-62`
- **判定**: CONFIRMED
- **失败场景**: 三种运算符节点走同一分支，只写运算符本身。`static prefix func - (_: SwiftUI.Time) -> SwiftUI.Time` 印成 `static func - (_: SwiftUI.Time) -> SwiftUI.Time`，不是合法的 Swift 声明，也看不出是前缀还是后缀。
- **能复现吗**: 已看到（0.24.0 CLI 读 SwiftUICore 与 Combine）。
- **新的还是旧的**: 旧的。`c093b235`（2025-08-22），`main` 有。
- **值不值得修**: 修，节点种类就在手上，改动一行级别。
- **以前修过吗**: 没有。

### 8. 同名的 private 存储属性与计算属性：计算属性消失，存储属性拿错访问器

- **位置**: `Sources/Declaration/SwiftDeclaration/Indexing/Building/MemberDefinitionBuilder.swift:64-66`
- **判定**: CONFIRMED
- **失败场景**: A.swift 里 `final class Store { private lazy var cache: Foo = … }`，B.swift 里 `extension Store { private var cache: Bar { … } }`。同模块无约束 extension 的成员在符号里归到类型自身，两组访问器都落进来。变量已经按「名字 + 判别符」分组，存储属性这一支却只看名字、整组赋值，判别符较大的一组胜出，与哪个是存储属性无关。结果计算属性在哪里都不印；存储属性的地址、`final`、`@objc` 可能来自另一个属性；`lazy var` 的类型取自 getter，可能印成 `Bar`。
- **能复现吗**: 能，需要保留本地符号的 app 或 debug 构建。「两个文件可以各有同名 private 成员」是按语言规则推断的，没有实编。
- **新的还是旧的**: 一半一半。计算属性消失是旧的（`da9b8be2`，2026-08-22）；整组覆盖、存储属性丢掉自己的访问器是 `6c9bd6ea`（2026-12-04，修上轮第 4 条）新引入的，已随 0.29.0 发布。
- **值不值得修**: 修。上轮第 4 条的修法漏了这一支。
- **以前修过吗**: 同根问题修过三次：issue #115、2026-11-29 第 1 条、2026-12-04 第 2 与第 4 条，都是「名字丢了 private 判别符就把两个声明当成一个」。

### 9. dump 把协议默认实现的地址印成 witness 的实现

- **位置**: `Sources/Output/SwiftDump/Dumper/ProtocolConformanceDumper.swift:167-170`
- **判定**: CONFIRMED
- **失败场景**: 遵循类型自己实现了某个有默认实现的要求，而 witness 符号被剥掉。witness 记录带着自己的实现地址，代码却先看协议要求上的默认实现，印出 `sub_<默认实现地址>`。打开成员地址时，上一行 `Address:` 是对的，下一行是另一个函数。
- **能复现吗**: 能。dyld cache 或进程内读取时，跨镜像的要求能解析出来，系统框架又大多剥了本地符号，条件常见。
- **新的还是旧的**: 旧的，形状出自 2025-06 底到 07 初（`a9f019c1` 到 `b1bf4866`），`main` 有。只影响 dump。
- **值不值得修**: 修，两个分支对调；`Modules/SwiftDump/ProtocolConformanceDumper.md` 第 3 步的描述一并改。
- **以前修过吗**: 没有。

### 10. 进程内 `weak` / `unowned` 字段的 Type Layout 印成了去掉修饰后的布局

- **位置**: `Sources/Output/SwiftDeclarationRendering/RuntimeFieldLayoutBackend.swift:112`、`:145-150`、`:199-213`
- **判定**: CONFIRMED
- **失败场景**: `weak var owner: SomeClass?`，打开 `printTypeLayout`，进程内读取。运行时入口只返回 metadata，不返回存储修饰，拿到的是 `Optional<SomeClass>` 的布局。size 与 stride 相同，extra inhabitants 数错：weak 存储应为 0，印出来是引用类型的那个大数。离线读取器单独处理了这三种修饰，两条路径结论相反。
- **能复现吗**: 能，任何 `weak` 字段都行；离线侧已有测试钉着 0（`WholeTypeLayoutVsRuntimeTests.swift:227-232`）。
- **新的还是旧的**: 旧的。`23669b4c`（2025-12-22），`main` 有。
- **值不值得修**: 修，从字段的 mangled name 读修饰，按离线侧的规则给布局。
- **以前修过吗**: 只在离线侧做对过。

### 11. 泛型类型的 extension 里声明的类型，`==` 印两遍（上轮修复的回归）

- **位置**: `Sources/Declaration/SwiftDeclaration/Indexing/TypeDefinition/TypeDefinition+SynthesizedMembers.swift:135-147`（用在 `:158-168`）
- **判定**: CONFIRMED
- **失败场景**: `extension Array { struct Cursor: Equatable { … } }`、`extension Box where T: P { struct Nested: Equatable { … } }`，以及泛型类型方法里的 `Equatable` 局部类型（这一种后来证明不成立，见「修复」）。`namesSameDeclaration` 只逐层拆 structure / enum / class，到 `.extension` 或 `.function` 上下文就退回结构比较；参数类型的上下文带着泛型实参（`Array<A>`），成员上下文不带，于是不等，类型体里的 `==` 不再去掉，与 conformance extension 里的一份重复。
- **能复现吗**: 能。合成的 `==` 只在开了 library evolution 的模块里叫 `==`，系统框架都是这样；手写的 `==` 在任何模块里都会触发。复核用 `swift-demangle -expand` 核对过三种写法，两棵树确实不同。
- **新的还是旧的**: 新的。`6c9bd6ea`（2026-12-04，修上轮第 3 条），`main` 与 0.29.0 都有。
- **值不值得修**: 修，是回归而且改动小：同一批提交新增的 `Node.unboundNominal()` 已经处理了 extension 上下文，照它的走法即可，局部类型的函数上下文要另外补。
- **以前修过吗**: 就是上轮第 3 条的修复带来的；`MemberIdentityRecoveryTests` 只测了非泛型的顶层类型。

### 12. 同标签的 `init(rawValue:)` / `init(stringValue:)` 重载被一起删掉

- **位置**: `Sources/Declaration/SwiftDeclaration/Indexing/TypeDefinition/TypeDefinition+SynthesizedMembers.swift:195-200`、`:222-227`
- **判定**: CONFIRMED（补漏时由主线程核对，未做独立复核）
- **失败场景**: 遵循 `RawRepresentable` 的类型除了 witness，还手写了 `init(rawValue: Substring)`。去掉合成成员时只看标签是不是 `["rawValue"]`，两个都删；重载不是 witness，conformance extension 里也没有，于是哪里都不印。遵循 `CodingKey` 的类型上，`init(stringValue:)` 与 `init(intValue:)` 同理。
- **能复现吗**: 能，正常编译器产出即可。
- **新的还是旧的**: 旧的。`d704c609`（2026-04-15），`main` 有。
- **值不值得修**: 修，与第 11 条在同一个函数。`stringValue` 的参数固定是 `String`、`intValue` 是 `Int`；`rawValue` 的类型可以取自 `RawValue` 的 associated type witness，或只在恰有一个匹配时才删。
- **以前修过吗**: 上轮第 3 条给 `==`、`hash(into:)`、`encode(to:)`、`init(from:)` 加了参数类型核对，漏了这三个。

### 13. 约束 extension 的变量按错误的签名归堆

- **位置**: `Sources/Declaration/SwiftIndexing/SwiftDeclarationIndexer.swift:1125-1126`
- **判定**: CONFIRMED
- **失败场景**: 与第 4 条同一种整树搜索。类型声明在 `extension Array where A: Equatable` 里，又有 `extension Array.Foo where A: Hashable { var x: Int }`：先命中外层的签名，变量按 `A: Equatable` 归堆，印出错的 extension 头，约束不同的几个 extension 会并进同一块。
- **能复现吗**: 能，但源码形状少见；复核用 `$sSa1aSQRzlE3FooVAASHRzlE1xSivg` 对照过符号，没有找到真实实例。
- **新的还是旧的**: 旧的。`0d1781af`（2025-09-21），`main` 有。
- **值不值得修**: 修，与第 4 条一起，都改成读 extension 自己的签名。
- **以前修过吗**: 没有。A60 列过相邻的三处整树搜索，不含这一处。

### 14. `Builtin.FixedArray` 与 `Builtin.Borrow` 的类型印成空

- **位置**: `Sources/Output/SwiftPrinting/NodePrintables/TypeNodePrintable.swift:28-91`
- **判定**: CONFIRMED
- **失败场景**: libswiftCore 的 `struct InlineArray<let a: Int, B>` 印成 `var _storage: `，`Ref` 印成 `let builtin: `，类型为空。
- **能复现吗**: 已看到（0.24.0 CLI 读 libswiftCore）。普通代码写的是 `InlineArray`，不受影响，所以基本只影响标准库自己。
- **新的还是旧的**: 旧的。`main` 有。
- **值不值得修**: 修，两个分支（上游 `NodePrinter.swift:318`、`:322`），与第 3 条一起。
- **以前修过吗**: 提案 0034 把 `.builtinFixedArray` 列进「没有出现过，不实现」，并说常驻测试会在它出现时变红；测试扫的镜像不含 libswiftCore，所以没红。`PrinterNodeKindParity.md:17` 把 `var _storage: ` 记成已知症状。

### 15. 没认出版本检查时，把读得出的那一支当成无条件的类型

- **位置**: `Sources/Analysis/SwiftThunkAnalysis/Analysis/AccessorThunkAnalyzer.swift:281-287`
- **判定**: CONFIRMED（没有真实样本）
- **失败场景**: 检查函数的符号被剥、调用形状也不在已知的三种里，满足条件的一支读不出、回退的一支读得出。循环直接返回读得出的那支并标为无条件，印出旧系统上的回退类型，没有提示；`limitations` 全仓没有人读。
- **能复现吗**: 需要三个条件同时成立。前两个有真实样本（提案 0120 记的 Photos 两处、AgenticFeedbackUI 一处，现在两支都读得出，所以留占位）。
- **新的还是旧的**: 旧的。`1b1b60aa`（2026-09-12），`main` 有。
- **值不值得修**: 修。保留一支是为了缓存探测的热路径，那一支没有调用任何函数；另一支有调用却读不出时应当留占位，可以据此区分。
- **以前修过吗**: 提案 0120 堵了相邻的两种情形（两支都读出但不同、检查有名字但没读出），没堵这一种。

### 16. 「单次查找」回退不核对返回值还是不是那次调用的结果

- **位置**: `Sources/Analysis/SwiftThunkAnalysis/Analysis/AccessorThunkAnalyzer.swift:477-484`
- **判定**: CONFIRMED（没有真实样本）
- **失败场景**: 某一支是 `bl $sFooMa; str x0,[x19]; ldr x0,[x20]; ret`，返回的是另一个值，回退只查「恰好一次调用」和「从 `ret` 离开」，印成 `Foo`。求值器如今能直接认出本镜像的非泛型 accessor，泛型的在起名时被拒，所以这个回退还能起出名字的，基本只剩出错的情形。
- **能复现吗**: 需要少见的编译器形状。
- **新的还是旧的**: 旧的。`1b1b60aa`（2026-09-12），`main` 有。
- **值不值得修**: 修，最简单的是删掉回退，用 A/B 验证确认没有真实 thunk 依赖它。
- **以前修过吗**: 收紧过两次（`3658a331`、`4a8ad777`），都没管返回值被改写。

### 17. `ldp` 的第一个目标寄存器就是基址时，第二个字读错

- **位置**: `Sources/Analysis/SwiftThunkAnalysis/Analysis/ThunkTypeEvaluator.swift:471-472`
- **判定**: CONFIRMED（没有真实样本）
- **失败场景**: `ldp x0, x1, [x0]`：先给 `x0` 赋值，再用新的 `x0` 算第二个字的地址，硬件两个字都按旧基址取。多数情况读成未知、留占位；基址指向类 metadata 时会读成父类指针，印出父类。
- **能复现吗**: 指令形式合法而普通，没有找到 thunk 样本。
- **新的还是旧的**: 旧的。`1b1b60aa`（2026-09-12），`main` 有。
- **值不值得修**: 修，先读两个字再赋值，两行。
- **以前修过吗**: `383dad37`（2026-10-17）修过 write-back 时忘掉基址，不是这一处。

### 待确认

#### 18. thunk 的类型表达式没有大小上限，可以指数膨胀

- **位置**: `Sources/Analysis/SwiftThunkAnalysis/Analysis/ThunkTypeExpression.swift:15`、`AccessorThunkAnalyzer.swift:260-262`
- **判定**: PLAUSIBLE，只有刻意构造的源码或畸形二进制会触发
- **失败场景**: 直线代码反复把上一次的结果当两个实参再调一次双参数泛型 accessor，每层约 4 条指令、表达式翻倍；单个函数的解码上限是 160 条，约 39 层，即约 2^39 个节点。比较两棵树和建节点时宿主卡死，进程内路径此时还拿着读文件的锁。
- **能复现吗**: 机制成立；还缺一个手工构造的 thunk。
- **新的还是旧的**: 旧的。`1b1b60aa`（2026-09-12），`main` 有。
- **值不值得修**: 建议随第 15–17 条顺手加一个节点数上限。
- **以前修过吗**: 上轮第 12 条加了总步数上限，只管步数，不管大小。

## 规则

### 新增违规（上次体检以来）

| 规则 | 位置 | 说明 |
|------|------|------|
| 注释要自己写清理由，不靠读者去翻体检报告 | `Sources/` 里 17 处「2026-12-04 codebase audit, finding N」，例如 `AccessorThunkOwnerLayout.swift:20`、`MachOThunkEnvironment.swift:962`、`SwiftIndexEvents.swift:92`；上上轮留下的 2026-11-29 还有 8 处，`Tests/` 约 10 处 | 理由大多已写在同一条注释里，删掉括号即可 |
| `CLAUDE.md`「a cache first used later (while printing) says `follows: [.swiftSymbolStore]` or is never evicted」 | 新增 3 个：`MachOThunkEnvironment.swift:516`、`:713`，`ProtocolRequirementDescriptorIndex.swift:104`；同一个 `.thunkResolution` 组的老缓存 4 个，`DependentMemberProjection.swift:70/71` 与 `MultiPayloadEnumDescriptorCache.swift:32` 也没写 | 单补 `follows` 不够，根因见「代码异味」第 1 条 |

另外，第 4 条与第 13 条严重 bug 违反「On a member's tree it rarely is」，已在上面列出。

### 本轮新识别的存量违规（老代码，只计数）

| 规则 | 模块与位置 | 处数 | 引入 |
|------|-----------|------|------|
| 「take it from `GenericParameterDepthLayout`, never from the parent chain」 | SwiftDeclarationRendering：`Extensions/Node+OpaqueType.swift:781`，深度算不出时退回按父链计 depth 的 `AccessorThunkOwnerLayout(genericContext:)`，这个 init 自己的注释写明有一种形状会算错（上轮数过 SwiftThunkAnalysis 里的同一条退路） | 1 | `26553ea2`（2026-10-31） |
| 「Do NOT reintroduce `demangleAsNode` / `Node.create` on unbounded inputs」 | SwiftThunkAnalysis：`ThunkTypeNodeBuilder.swift` 里 10 处 `Node.create` 与 36 处 `Node.createTransient` 混用；带子节点的不进进程级缓存，实际留下的只有少量 index 叶子 | 10 | `1b1b60aa`（2026-09-12） |

### 存量计数

全仓（`Sources`，不含生成文件；`Plugins` 目录已随旧的 baseline generator 删除）。

| 规则 | 模块分布（本轮） | 本轮 | 上轮 | 变化 |
|------|------|------|------|------|
| 不用 `print` 打日志 | SwiftInspection 12（A96）、reader-benchmark 4（A85）、SwiftSectionFixtureSupport 4、SwiftDeclarationRendering 2（误报） | 22 | 23 | -1 |
| 不用 `FileHandle.standard*.write` | SwiftIndexing 1（注释） | 1 | 3 | -2（插件已删） |
| 单字母泛型参数（A82） | SwiftSectionTestingSupport 13、MachOSwiftSection 7、SwiftSectionUtilities 5、其余 11 | 36 | 42 | -6 |
| 单字母局部变量 | SwiftInspection 14、SwiftPrinting 7、其余 7 | 28 | 29 | -1 |
| 手写锁（信号） | SwiftDeclarationRendering 6、SwiftThunkAnalysis 5、其余 14 | 25 | 28 | -3；新增的 `LoadedImageThunkAnswers.swift:235` 见 A123 |
| 废弃转发器 | SwiftDeclaration 5、SwiftInterface 2、其余 4 | 11 | 12 | -1 |
| `"Swift.X"` 字面量（信号） | SwiftLayout 34、SwiftInterface 31、SwiftInspection 18、SwiftPrinting 1、SwiftSectionTestingSupport 1（新，期望文本） | 85 | 84 | +1（不违规） |
| 其余 16 条检查式 | 与上轮逐条相同 | — | — | 0 |

机械检查式在改动集新增行里只命中四处，都不违规：`OrFunctions.swift` 的两处单字母泛型来自模块改名（代码是 2025-11 的），`LoadedImageThunkAnswers.swift:235` 的锁加字典是 A123 已裁决的有意设计，`GenericSubstitutionBoundaryShapes.swift:119` 是测试期望文本。CLI flag、两份 `plugin.json` 的版本、文档索引都同步。

## 代码异味与层次

### 进程里第一个 indexer 不认领任何缓存，那个镜像的缓存一直不回收

- **位置**: `Sources/Declaration/SwiftIndexing/SwiftDeclarationIndexer.swift:313-330`；补丁在 `Sources/Output/SwiftDeclarationRendering/LoadedImageThunkAnswers.swift:283` 起
- **问题与代价**: `registerLiveOwner` 只认领「登记时已经注册的组」。第 313 行的 `@Dependency` 只存 key path，要到第 332 行才第一次碰 `SwiftSymbolIndexStore.shared`，而缓存是在这个单例创建时注册的。所以进程里第一个 `prepare()` 登记时，连符号索引这个组都可能还不存在，什么也没认领；它最后离开时什么也不回收，同一镜像之后的 indexer 又看到缓存已在，也不认领。RuntimeViewer 没有调用过 `evictImagesWithoutLiveOwners()`，第一个打开的镜像的符号索引会留到进程结束；`evolution` 并行准备多个版本时，抢在第一次触碰之前登记的几个版本都会这样。`LoadedImageThunkAnswers` 因为同一个缺口自己存了 `registeredGroups`、再手动算晚注册的组去驱逐，别处则靠各写各的 `follows`。
- **更简单的形状**: `SharedCacheRegistry`（MachOKitExtensions）改记「登记时已有条目的组」，回收时清掉其余全部组；`lateGroups` 与只为时序写的 `follows` 都能删。眼下的止血办法是在登记之前先碰一次 `SwiftSymbolIndexStore.shared`。
- **四问**: 读码确认，没有实测内存；`38428976`（2026-09-28），`main` 有；值得修，影响的是内存而不是输出；A120 写着「等注册表为晚注册的组改设计时一并处理」，这条是它没覆盖的新证据。`PerImageCacheEvictionTests` 先清过缓存、已碰过单例，照不出来。

### `SwiftThunkAnalysis` 三个文件三周涨了一倍以上

- **位置**: `Analysis/AccessorThunkAnalyzer.swift`（243 → 768 行）、`Analysis/ThunkTypeEvaluator.swift`（613 → 1,375 行）、`Resolution/MachOThunkEnvironment.swift`（435 → 976 行）
- **问题与代价**: 版本检查有两套识别机制并存，一套认指令形状，一套在调用处读寄存器，`analyze` 靠三份事实互相核对，每来一种编译器形状就再加一条规则，第 15 条正是从规则之间的缝里漏出来的。求值器一次运行的记录存三遍（实例字段、`Outcome` 字段、`finishedOutcome` 拷贝），加一种事实要改五处。环境类管着调用目标分类、数据符号分类、按镜像的缓存、跨镜像定位、泛型实参槽位五件事。
- **更简单的形状**: 形状识别只回答「哪个地址是检查函数」，参数、分支与次数统一由求值器在调用处记录；运行记录收成一个带 `merging` 的结构体；按镜像的事实抽成一个共享的 `ThunkImageFacts`。
- **四问**: 确认；2026-12-08 到 12-09 的提案 0120 集中长出来的；值得在下次给 thunk 分析加能力之前做；没处理过。

### 同一套寄存器语义写了四份

- **位置**: `ThunkTypeEvaluator.step`（`ThunkTypeEvaluator.swift:433`）、`ThunkRegisterTracker.apply`、`RuntimeHelperShapes.swift:296-348`、`AccessorThunkAnalyzer.swift:743`（`writesStackPointer`）
- **问题与代价**: 加一种 `ThunkOperation` 要改四张 switch，漏一张就会留着旧值。已经分叉：一次调用在 `ThunkRegisterTracker` 里忘掉 x0–x17，在 `RuntimeHelperShapes` 里还忘掉 x30。
- **更简单的形状**: 「写了哪些寄存器」做成 `ThunkOperation` 的属性，写栈指针由它推出。
- **四问**: 确认；第四份是 `a6623457`（2026-12-08）；改动小，建议与第 17 条一起做；没处理过。

### 成员地址模板在 interface 路径上只存不用

- **位置**: `Sources/Output/SwiftPrinting/SwiftDeclarationPrintConfiguration+Transformers.swift:13`、`SwiftDeclarationPrinter.swift:1238`
- **问题与代价**: `memberAddressTransformer` 被赋值后，整个 `SwiftPrinting` 没有一处读它。`interface --member-address-template …` 与 `--member-address-hex` 都被接受并打开地址注释，然后不生效；RuntimeViewer 的同名设置也一样。地址本身没错。
- **更简单的形状**: 闭包的输入从「只有偏移」改成「偏移加标注」，两条路径共用；接上之前，CLI 应当拒绝这两个选项。
- **四问**: 确认，0.24.0 CLI 上看到过；`87b826ff`（2026-03-01），`main` 有；值得修；提案 0084 第 208 行写过「另行处理」，一直没有后续。

### 依赖搜索路径靠向下转型从 resolver 里取

- **位置**: `Sources/Output/SwiftDeclarationRendering/Extensions/Node+OpaqueType.swift:448`、`DependentMemberProjection.swift:76`
- **问题与代价**: `(AccessorThunkResolution.effectiveResolver as? DisassemblingAccessorThunkResolver)?.searchPaths`：换任何别的 resolver，用户给的路径就静默退回默认值，按名展开会去宿主 cache 里找。
- **更简单的形状**: 搜索路径单独放一个 task-local，resolver 只管读 thunk。
- **四问**: 确认；`280c612d`（2026-09-14），`main` 有；目前正式路径只有一种 resolver，不急；没处理过。

### 离线找 multi-payload enum 描述符：逐个 enum 重扫整节，一条坏记录全军覆没

- **位置**: `Sources/Output/SwiftDeclarationRendering/StaticFieldLayoutBackend.swift:313-322`
- **问题与代价**: 每个 enum 都把 `__swift5_mpenum` 从头扫一遍并逐条 demangle，循环里的 `try` 直接抛出，坏记录之后的 enum 都查不到。进程内用的 `MultiPayloadEnumDescriptorCache` 就是为这两个问题写的，而且接受任何读取器。
- **更简单的形状**: 离线侧改用同一个缓存。
- **四问**: 确认；`1af4ea24`（2026-06-22），`main` 有；只供 `printSpareBitAnalysis` 用，目前只有测试支持打开它，所以不算严重；进程内侧修过，离线侧没跟上。

### 前几轮的条目

witness 站点的走法写两份、父链上限手抄、`SwiftDeclarationPrinter` 三份成员排序、`SwiftDeclarationIndexer` 阶段函数过长、`SwiftSymbolIndexStore` 一个文件管太多事、`SwiftDeclaredObjCProtocolIndex` 一半存一半现算、三份 `_TtP` 解码、进程内与离线嵌套特化各一份、`GenericSpecializer` 管五件事：都没有处理，本轮也没有逐条复核。「交叉引用的查询换算写在命令层」已随模块移出仓库而消失。

## 重复代码

### 1. dump 的成员段循环有 6 份

- **位置**: `StructDumper.swift:154-191`、`EnumDumper.swift:166-203`、`ClassDumper.swift:481-524`、`:530-568`、`:570-612`、`ObjCImplementationClassDumper.swift:307-346`（都在 `Sources/Output/SwiftDump/Dumper/`）
- **重复了什么**: 段标题、源文件注释、地址、导出状态、缩进、名字、尾换行。Struct 与 Enum 两份只差一行。`ClassDumper.body` 因此长到 366 行；三个 dumper 开头的存储与 init 也逐字相同。
- **该合并到哪里**: `TypedDumper` 扩展里一个 `memberSection(…)`，差异用闭包传。
- **四问**: 确认；`6a218ba5`（2025-06-27）起逐步抄出，`main` 有；值得做，加一种注释现在要改 6 处；没处理过。

### 2. 成员的紧凑存储在两个定义里各抄一份

- **位置**: `Sources/Declaration/SwiftDeclaration/Model/Definitions/ExtensionDefinition.swift:48-94`、`:190-232`，对照 `TypeDefinition.swift:142-188`、`:261-289`
- **重复了什么**: 8 个成员属性的 get / set / `_modify`、懒分配、按 key path 的 subscript，逐字相同。「空数组不分配」的 `_modify` 写得很微妙，修一处容易漏另一处。
- **该合并到哪里**: 一个共用的存储基类加一个引用宽的持有者；`DeclarationModelInstanceSizeTests` 钉着实例大小，不能多占。
- **四问**: 确认；新的，`1e7f85a2`（2026-12-09），`main` 有；建议趁还新合并；没处理过。

### 3. 泛型参数替换又手写了一遍

- **位置**: `Sources/Output/SwiftDeclarationRendering/RuntimeFieldLayoutBackend.swift:504-549`，对照 `Sources/Analysis/SwiftInspection/Extensions/Node+GenericSubstitutionScope.swift:75`；同类 `Sources/Declaration/SwiftDeclaration/Indexing/Building/WrappedPropertyRecovery.swift:106-139`
- **重复了什么**: 共用版本用显式栈、按身份记忆、没有变化的子树原样返回；手写的一份是递归，每次重建整棵树。
- **该合并到哪里**: 「参数换成什么」那段搬进闭包，其余删掉。
- **四问**: 确认；共用版本是 `465bc874`（2026-12-09）抽出来的，当时漏了这一处；值得做；没处理过。

### 4. Swift 与 ObjC 的 `evolution` 请求近乎同构

- **位置**: `Sources/Commands/SwiftSectionKit/Swift/ABIEvolutionRequest.swift:85-235` 对照 `ObjC/ObjCAPIRequests.swift:182-345`；命令层 `EvolutionCommand.swift:109-168` 对照 `ObjCEvolutionCommand.swift:96-150`
- **重复了什么**: 标签检查、报告分派、平台推断与它的错误类型。两边已经走样：带标注的输出写文件时，ObjC 一侧补尾换行，好让两个去处字节相同，Swift 一侧不补。
- **该合并到哪里**: 平台推断收成一个以拼写闭包为参数的函数；命令层抽一个共用的 option group。
- **四问**: 确认；`118246b2`（2026-10-03），`main` 有；收益中等，尾换行可以先单独修；没处理过。

### 5. 两个 fixture 的一次性编译器相同

- **位置**: `Sources/TestSupport/SwiftSectionTestingSupport/InitAccessorFixture.swift:271-369` 与 `ObservableMacroFixture.swift:186-284`
- **重复了什么**: 99 行里只差类型名和一个 `-enable-library-evolution`。
- **该合并到哪里**: 一个以编译参数为输入的共用类型。
- **四问**: 确认；`c4235c93`（2026-11-12），`main` 有；收益小；没处理过。

### 6. 现场编译 fixture 的副本：A73 的理由已部分失效

- **位置**: 仍有 34 个文件自己起 `/usr/bin/xcrun`，已有 62 个文件用 MachOKitExtensions 的 `FixtureCompiler`
- **重复了什么**: 起编译进程、先读完 stderr 再等退出、退出时清理。
- **该合并到哪里**: `FixtureCompiler`。要产出 `.swiftmodule` 的三个 fixture 和要先产 `.o` 的一个暂时迁不动；`ThunkOnlyMember`、`InitAccessor`、`ObservableMacro` 看起来可以迁，没有逐个试编。
- **四问**: 确认；基线既有；建议动到哪个迁哪个，A73 的裁决文字改成现状；A73 当时不修是因为没有共享的编译函数，现在有了。

### 7. 泛型实参缓冲区的排法写了四份

- **位置**: `MachOThunkEnvironment.swift:572` 与 `:955`、`AccessorThunkOwnerLayout.swift`、`RuntimeFieldLayoutBackend.swift:630`
- **重复了什么**: 「pack 长度字在前、key 参数在后、witness table 殿后」的槽位计算。上轮第 6 条的同一个错因此要在两处各修一次。
- **该合并到哪里**: `SwiftInspection` 里挨着 `GenericParameterDepthLayout` 放一个，四处都从它取槽。
- **四问**: 确认；最新一份是 `d054615e`（2026-12-08）；值得做，这类错误印出来的是看似真实的错类型；只逐处修过，没合并过。

### 8. 按镜像索引的外壳有 7 份

- **位置**: `Sources/Analysis/SwiftObjCInterop/` 的 `ObjCClassMethodIndex`、`ObjCImplementationClassIndex`、`ObjCProtocolAdoptionIndex`、`SwiftClassObjectIndex`、`SwiftClassWithoutClassObjectIndex`、`SwiftDeclaredObjCProtocolIndex`、`ObjCImportedContainerIndex`
- **重复了什么**: `storage(in:)`、`contains(in:)`、`remove(for:)` 三个方法。
- **该合并到哪里**: 一个协议给默认实现。
- **四问**: 确认；`main` 有；单份很短，优先级低；没处理过。

### 前几轮的条目

`MachOFile` 与 `MachOImage` 的 Swift 节访问、`AsyncFunctionPointer` 读取、`GenericContext+Dump` 两函数、ObjC 协议要求打印、`class_rw_t` → `class_ro_t`、测试支持转发读取器核对过仍在；enum tag 公式、ivar 关键字选择、ObjC selector 推导没有逐条核对。

## 死代码

排除动态引用时搜了本仓库 `Sources`、`Tests`、`Package.swift`、`Tuist/`，以及 RuntimeViewer、MachOKitUI、swift-disassembler、swift-decompiler、REAgent、HopperDecompiler 等下游仓库（排除构建目录与重复检出，并用 `MachOFile` 作对照确认搜得到东西）；连对照也没有命中的仓库不作依据。

| 位置 | 判定依据 | 引入 | 建议 |
|------|---------|------|------|
| `Sources/Symbols/SwiftSymbols/SwiftSymbolIndexStore.swift:368`、`:635`、`:656`、`:1387`、`:1397`：`protocolWitnessMemberSymbolRowsByKind` 整张表与两个公开查询 | 两个查询零调用；只有测试用的统计和一个手检测试读表。每个镜像建索引都填它并常驻内存 | `283af050`（2025-08-13） | 删表与查询；`setProtocolWitnessMemberSymbols` 里顺带写的 `typeInfoByName` 有人用，要留 |
| `Package.swift:94`、`:522`：`swift-async-algorithms` | 没有一处 `import AsyncAlgorithms`，最后一处在 `58820aa5`（2026-11-18）删掉 | — | 删，下游少拉一个包 |
| `Sources/Analysis/SwiftObjCInterop/ObjCClassHierarchy.swift:158-246` 的 `ObjCClassHierarchyProviding` 与 `ObjCClassHierarchyProviderStore`，以及只有测试用的 `SwiftIndexing/ObjCClassHierarchy+ClassInfoChain.swift` | 没有任何宿主登记，`ObjCMembers.swift:70` 每次都先问一个空的登记处 | `525eb6bd`（2026-09-20） | 先定去留再动：0.29.0 的更新说明让用户自己登记 provider，删就是撤公开接口 |
| 7 处废弃转发：`LayoutDependencySearchPath`、`SwiftInterface/DependencyPath.swift` 与对应的 init、`numUnderlyingTypeArugments`、`ExtensionDefinition.swift:269`、`ResolvedAssociatedTypeWitness.swift:56-60`、`ObjCProtocolRequirementDefinition.swift:54-60`、`SwiftDeclarationPrinter.swift:1322` | 本仓库（测试里 1 处除外）与下游零引用 | 2026-09-02 到 11-11 | 下个 minor 版一起删；`MetadataReader` 别名不能删，REAgent 在用 |
| `Sources/Support/SwiftSectionUtilities/StringBuilder.swift` 整个文件；`SubstitutionMap.swift:55` `finalSubstitution(for:)` | 零引用 | `64074929`（2025-05-20）、`f515fab1`（2025-10-03） | 删 |
| `Package.swift:453-507` 的 `MachOKitMain`、`MachOKitSPM`、`SwiftSyntaxMacrosTestSupport`、`SwiftTUI`、`TermKit` 五个声明；`:1087` `SwiftSectionFixtureSupport` 的 `SwiftSyntaxBuilder` 依赖 | 声明没有被任何 target 引用，后两个包根本不在依赖里；测试支持里没有 `import SwiftSyntaxBuilder` | `283bc588`（2025-05-06）、`0312b670`（2025-11-15） | 删 |
| 渲染层与 dump 的辅助：`Extensions/String+.swift` 的 `hasWeakPrefix`、`stripWeakPrefix`、`insertBracketIfNeeded`、`valueOrEmpty`；`superclassResolvedTypeReference`；`dumpDebugDescription`；`ConformedDumpable` 的 `dumpProtocolName` | 零调用（`dumpProtocolName` 只在注释里提到） | 2025-05 到 2025-12 | 删；`dumpProtocolName` 是公开接口，放到 minor 版 |
| 零散：`removeExportFilterScope`、`isReturnOptional`、`removeAllExtraDataProviders`、`BitMask` 的 `zeroMask` 与 `formSubtract`、`sizeRoundedUp`、`protocolClassConstraint(forQualifiedTypeName:)`、两处 `hasVTableOffset`、`RelativeContextPointerIntPair`、`protocolDescriptorRef`、测试支持的 `stdlibOpaqueInt8`、`stdlibInlineArrayInt3`、`failureDescriptions` | 零引用 | 2025-09 到 2026-09 | 一次清掉，公开的随 minor 版 |

上表里 `numUnderlyingTypeArugments`、`LayoutDependencySearchPath`、`dumpDebugDescription`、`isReturnOptional`、`protocolClassConstraint(forQualifiedTypeName:)` 五个是前几轮报过、仍未处理的，并在这里一起清。前几轮其余的条目按符号名核对都还在，只有 `BaselineFixturePicker` 的三个 picker 随 baseline generator 一起删掉了。`Package.swift` 里 MachOKitExtensions 3.4.0、3.6.0 与 MachOObjCSection 0.8.207、0.10.101、0.10.102 的版本说明还以已移走的交叉引用分析为理由，下次改依赖时顺手更新。

## 复核为 PLAUSIBLE、未达门槛的线索

后果不是崩溃、丢数据或安全问题，按门槛不列为发现；记在这里，供以后有证据时重新判断。

| 位置 | 机制 | 什么能证实它 |
|------|------|-------------|
| `Sources/Analysis/SwiftThunkAnalysis/Analysis/ThunkTypeEvaluator.swift:573-603`、`:624-627` | 只记比较用的寄存器编号，不记当时的值；`ccmp`、`tst` 这类会改标志位、又没有建模的指令也不清掉旧比较，`csel` 可能按过期的比较判定 | 一个比较之后、`csel` 之前改写了被比较寄存器的真实 thunk。改第 15–17 条时顺手修最划算 |
| `AccessorThunkAnalyzer.swift:359-368` | 靠形状认出的版本检查，不核对被判定的条件测的是不是它的返回值、立即数是不是 0；错了会把两支挂到相反的系统版本上 | 编译器固定生成「与 0 比较后立即分支」（`GenMeta.cpp:2857`），正常产物走不到；上轮已记过一次 |
| `Sources/Output/SwiftDeclarationRendering/Extensions/GenericContext+Dump.swift:165-172`、`:282-289`，同类 `SymbolicDemangler.swift:385-389` | 「两个参数包等长」的要求（`sameShape`）被印成 `repeat each A: B`，读作「A 遵循 B」 | 编一个 `Outer<each A>.Inner<each B>` 并让两个包等长，看描述符里有没有这条要求 |

被驳回的三条：`TypeNodePrintable.swift:570` 的缓存键（带实参的分支没有路径走得到）、`updateConfiguration` 不取快照（RuntimeViewer 已在自己那边用信号量把改配置和打印包成一步）、`TypedDumper.swift:196-199` 丢 `weak`（生产代码没有带特化 metadata 建 dumper 的地方）。

## 建议不修（用户确认后登记进已裁决清单）

用户已确认，登记为 [ReviewAdjudications](../../ReviewAdjudications.md) 的 A125。

| 发现 | 理由 | 重新判断的条件 |
|------|------|---------------|
| `ThunkTypeNodeBuilder.swift:247-255`：函数类型参数的 `@autoclosure` 经 thunk 读出时丢掉（`6fee530e`，2026-12-09） | 提案 0120 有意照运行时的写法，运行时把 metadata 变回名字时也不留这一位，保留它会让离线与进程内两条路径的答案不同；字段类型既经 thunk 构造、又含 `@autoclosure` 参数的情形极少 | 遇到真实样本，或进程内路径不再采用运行时的答案 |

## 修复（2026-12-26）

体检报告写完后，用户批准 18 条全修，`@autoclosure` 一条登记为不修（A125）。分支 `fix/codebase-audit-2026-12-25`。每条都先写测试，在只加了测试的 `next` 上跑红，修复后转绿；第 1 条红的样子是子进程里的 SIGSEGV，第 18 条是 30 秒看门狗的 SIGALRM，其余是断言失败。

- **第 1 条**：字段类型里有 accessor thunk 引用，也算「需要泛型实参」（`needsGenericArguments`），没有实参就不展开；原来展开时去掉实参、按裸名再试一次的退路换成 `metatypeIndependentOfGenericArguments(for:)`，只对确实不靠实参的类型试。测试 `RuntimeFieldCommentTests.expandingAFieldBehindAnAccessorThunkDoesNotRunItWithoutArguments`。
- **第 2 条**：`FinalClassMetadataProtocol` 读字段偏移时，父类来自 resilient 模块的类用运行时写下的 immediate members 起点加上描述符里的相对值。测试 `RuntimeFieldCommentTests` 的 `aFieldUnderAResilientSuperclassHasItsOffset`、`aFieldOfASpecializedClassUnderAResilientSuperclassHasItsOffset`；ABI 快照 `runtimeMetadata` 里两个这样的类从读不到偏移变成有值。
- **第 3 条**：`_const`、`@const`、`@noDerivative` 三种参数修饰印出来并保留类型。测试 `DeclarationSpellingInterfaceTests.aCompileTimeConstantParameterKeepsItsType`。
- **第 4 条**：`where` 子句先印成员所在 extension 的签名，再印成员自己的，不再在整棵树里取第一个签名。测试 `DeclarationSpellingInterfaceTests.aMemberOfAConstrainedExtensionKeepsItsOwnConstraints`，以及反过来的 `NodePrinterUnitTests.aMemberOfATypeNestedInAConstrainedExtensionTakesNoneOfTheExtensionsConstraints`。
- **第 5 条**：哪些参数是 pack 从被扩展类型的描述符读（`ParameterPackIndex`），打印时据此写 `repeat each`；同类型约束两边放进同一次展开。测试 `DeclarationSpellingInterfaceTests` 的 `aPackConstraintOfAnExtensionIsAnExpansion`、`aPackConstraintIsAnExpansionWhereTheSymbolDoesNotSaySo`、`aPackSameTypeRequirementExpandsBothSides`、`aPackOfATypeOfAnotherImageIsAnExpansionInTheExtensionDeclaringAType`。
- **第 6 条**：沿父类描述符把槽号的起点加出来（`Class.immediateMembersOffsetInWords(in:)`，算法照运行时的 `computeMetadataBoundsFromSuperclass`）；单独的文件里父类只有名字，注释写明是相对值（`VTableOffsetBase`）。第一版读的是运行时存下的起点，那个字在类第一次被用到之前是空的，同一个镜像并行打印与逐个打印的结果不一样，被 `ConcurrentDefinitionPrintingTests` 抓到，已改。测试 `ResilientDescriptorDumpTests` 的 `aSlotUnderAResilientSuperclassReadFromAFileIsMarkedRelative`、`aSlotUnderAResilientSuperclassReadInProcessIsTheMetadatas`。
- **第 7 条**：一元运算符按节点种类印 `prefix` / `postfix`。测试 `DeclarationSpellingInterfaceTests.aUnaryOperatorSaysWhichSideItStandsOn`；interface 快照随之变一行。
- **第 8 条**：同名的几组访问器按字段类型认出哪组属于存储属性，类型相同时再看访问器种类。测试 `MemberIdentityRecoveryTests.aStoredPropertyKeepsItsAccessorsBesideASameNamedPrivateComputedOne`。
- **第 9 条**：witness 自己的实现地址排在协议默认实现之前。测试 `ResilientDescriptorDumpTests.aWitnessWithoutASymbolShowsItsOwnAddress`。
- **第 10 条**：`weak` / `unowned` 字段印存储本身的布局。测试 `RuntimeFieldCommentTests.aQualifiedReferenceShowsItsStoragesLayout`。
- **第 11 条**：比较两个类型是否同一声明时沿每一层上下文走，extension 也算一层。测试 `MemberIdentityRecoveryTests.theEqualityWitnessOfATypeInAGenericContextLeavesTheBody`。
- **第 12 条**：`init(rawValue:)` 只在参数是该类型的 `RawValue` 时当合成成员去掉，`init(stringValue:)` / `init(intValue:)` 只认标准库的 `String` / `Int`。测试 `MemberIdentityRecoveryTests.anOverloadOfARawValueOrCodingKeyInitializerStaysInTheBody`。
- **第 13 条**：变量按自己所在 extension 的签名归堆。测试 `MemberIdentityRecoveryTests.anExtensionVariableIsFiledUnderItsOwnExtensionsConstraints`。
- **第 14 条**：`Builtin.FixedArray`、`Builtin.Borrow` 有了拼写。测试 `DeclarationSpellingInterfaceTests.aBuiltinFixedArrayFieldKeepsItsType`。
- **第 15、16 条**：调用返回了什么没人知道时，求值器给单独一个值（`unreadCallResult`）；靠它判定的分支、把它当答案返回的结果都不算数，单次查找的回退也据此确认返回值没被换掉。测试 `ThunkUnreadValueTests` 的 `aStrippedVersionCheckWithOneReadableArmAnswersNothing`、`anArmReturningAnotherValueThanItsCallsIsNotNamedAfterTheCall`；`aCacheProbeIsAnsweredByTheArmThatFillsIt` 保住原来就对的缓存探测。
- **第 17 条**：`ldp` 先读两个字再写寄存器。测试 `ThunkUnreadValueTests.aPairLoadedOverItsBaseReadsBothWords`。
- **第 18 条**：类型表达式超过 1024 个节点就放弃。测试 `ThunkUnreadValueTests.aTypeThatDoublesWithEveryCallIsGivenUp`。
- **更正第 11 条**：原文列的第三种写法「泛型类型方法里的 `Equatable` 局部类型」不成立，Swift 不允许在泛型类型的方法里声明类型，写测试时编译器直接拒绝。前两种写法成立。
- **横向排查**：第 8 条的同一处还把枚举的 case 当存储属性：`case title` 旁边的 `var title` 被归给 case，哪里都不印；枚举不再参加认领，一并修。第 12 条的第一版也踩了同一个坑，名为 `rawValue` 的 case 被当成说明原始类型的属性，合成的 `init(rawValue:)` 留在类型体里，由 Foundation 的 `SortDescriptor.AllowedComparison.CodingKeys` 对比发现（测试 `MemberIdentityRecoveryTests` 的 `aPropertySharingItsNameWithACaseStaysAProperty`、`aCaseNamedRawValueSaysNothingOfTheRawType`）。第 10 条在离线布局引擎里有同类，`Optional` 的 `unowned` / `unowned(unsafe)` 引用没有减去 `nil` 占掉的那个 extra inhabitant，外面再套一层枚举时大小算错，已一并修（测试 `OptionalUnownedReferenceLayoutTests.theStaticLayoutIsTheRuntimes`）。
- **修复时发现、没有修**：约束 extension 里声明的类型，有一部分在 interface 里丢掉成员，0.24.0 就是这样。成员按类型的节点查，节点里带着 extension 的签名，而符号与描述符对它的写法不总一样，查明的有七种，主要是这几种：唯一的泛型参数没有约束时，符号写完整签名、多一个参数个数；extension 在类型已有的约束上再加一条时，符号只写新加的，描述符列出全部；约束是 `Sendable` 这类标记协议时，描述符根本不记；外层类型的泛型实参在描述符里还绑着（Foundation 的 `Measurement.FormatStyle.ByteCount`、`AttributedStyle.ByteCount` 因此少了公开的 `init` 与 `format(_:)`）；关联类型在描述符里带着协议名、符号里没有（SwiftUICore 的 `RangeSet.IndexSequence`）；泛型参数是 `~Copyable` 的类型，两边对「在不在 extension 里」说法相反。标记协议那一种说明，照编译器的省略规则重写签名补不齐，要改的是比较的办法。用户批准单独立一份提案，slug 为 `members-of-types-in-constrained-extensions`。
- **顺带看到**：`--skip IntegrationTests` 按名字匹配，`NodePrinterIntegrationTests` 与 `OpaqueTypeRenderingIntegrationTests` 两套有断言的测试因此从不在标准的全量命令里跑；这次单独跑过，都通过。用户批准改名，现在叫 `NodePrinterDyldCacheTests` 与 `OpaqueTypeRenderingTests`，全量命令会跑到。
- **独立审查第 1 轮**：没参与修复的审查者读了整个分支，没有严重问题，报了 8 条，核实后全部修：
  - 第 1 条修过头，父类型不是泛型时也不展开 thunk 指代的字段。没有泛型实参就没有 thunk 会读的东西，只在父类型是泛型时才拦（`expandingAFieldOfATypeWithoutParametersGoesThroughAnAccessorThunk`）。
  - 第 8 条漏了只剩一组访问器的情况：优化后的私有存储属性没有访问器符号，另一个文件的同名计算属性就被当成它的。类型能断定不同的不再认领（`aPrivateComputedPropertyIsPrintedWhenTheStoredOnesAccessorsAreGone`）。
  - 第 6 条里 override 的相对槽号从声明该方法的那个类的成员起算，注释却说是本类的，现在写明 `relative to the overridden class's own members`（`anOverridesSlotReadFromAFileNamesTheClassItIsCountedFrom`）。
  - 第 15 条漏了经无栈帧的 helper 尾调用的版本检查，第 16 条漏了返回值来自更早一次调用的情况（`ThunkUnreadValueTests` 两条测试各加了参数）。
  - 第 10 条漏了 `unowned` 引用能否按位搬移：Objective-C 运行时可能计数的对象不能（`anUnownedReferencesStorageIsMovedAsTheRuntimeMovesIt`、`anUnownedGenericParameterIsMovedLikeAnyObject`）；离线引擎里 `Optional` 的 `unowned(unsafe)` existential 多算一个 extra inhabitant（`theStaticLayoutIsTheRuntimes` 加了参数）。
  - 成员排在 metadata 地址点之前的类，起点算错；现在的编译器不会产出这种类（`aSubclassesMembersStartWhereTheRuntimePutsThem`）。
- **独立审查第 2 轮**：换一个审查者重审全部改动，并复核第 1 轮的 8 条，都算修好。新报 10 条，修了 9 条：
  - 第 5 条的第一版把参数包标记补进了从描述符还原的签名，约束参数包的 extension 里声明的类型因此和成员的符号对不上、成员全丢，是这次修复带来的回归。改法见上面第 5 条（`aTypeInAnExtensionConstrainingAPackKeepsItsMembers`）。
  - 同一条只覆盖了「类型只有一个无约束的 pack 参数」，别的写法仍丢 `repeat each`；同类型约束只有左边展开。
  - 第 1 轮修复改了 `unreadCallResult` 的形状，一处测试没跟上，测试目标编不过。
  - 第 16 条的判据会误拒正确的情形：没有名字的 accessor 走热路径返回缓存字时，不再按调用命名（`anArmReturningItsCallsCachedWordIsNamedAfterTheCall`）。
  - 从单独的文件读时，override 与自有方法的相对槽号不是一个起点，却混在一起排序；现在 override 在前（`anOverridesSlotReadFromAFileNamesTheClassItIsCountedFrom`）。
  - 补上缺的测试：`@const`、`@noDerivative`、`Builtin.Borrow`（`aNodeAroundATypeKeepsTheType`），以及第 11 条的约束 extension 写法。
  - 不修 1 条：父类约束写在协议上的 `unowned` existential 仍说成不可按位搬移（A126）。
- **独立审查第 3 轮**：再换一个审查者，没有严重问题，报了 2 条，都修了，之后没有再审：
  - 同类型约束的一边自己带着展开时（`S.Element == (repeat each T)`），整条约束前面多印一个 `repeat`，是第 2 轮的修复带来的（`aRequirementHoldingAnExpansionIsNotExpandedItself`）。
  - 第 7 条漏了私有的一元运算符，它的名字在私有名节点里面（`aPrivateUnaryOperatorSaysWhichSideItStandsOn`）。
- **审查结束后又修 1 条，没有复审**：用真实框架对比审查前后的输出时，SwiftUI 有 4 个 `extension SwiftUI.TupleContent where …` 的头丢了 `repeat each`，是第 2 轮撤回旧改法带来的退步。别的镜像的类型没有描述符可读，现在从 extension 里声明的嵌套类型认出参数包（`aPackOfATypeOfAnotherImageIsAnExpansionInTheExtensionDeclaringAType`）；extension 里只有方法或属性时仍照普通参数印，是一直就有的局限。
- **审查前的验证**：Ultra，macOS 27.2.1，Xcode 27.2，MachOKit 0.57.100、MachOKitExtensions 3.13.0、MachOObjCSection 0.10.107。全量 `swift test --skip IntegrationTests` 2,761 条全部通过（1 条登记过的已知问题）。真实框架用修复前后的 release CLI 各跑 18 份 `dump` / `interface`（系统 cache 的 AppIntents、SwiftUICore、SwiftUI、libswiftCore、Combine、AppKit、Foundation，macOS 26.6 归档 cache 的 SwiftUICore、AppIntents，注释选项全开），差异都归得到上面各条：AppIntents 里 1,944 处空白的参数类型全部补上；枚举一处的修复让 SwiftUI 与 SwiftUICore 找回 6 个与 case 同名的计算属性，地址上确实是它们的 getter。进程内（`RenderingVerificationTests`）对 AppIntents、SwiftUICore、AppKit、Combine、Foundation 也做了修复前后对比，其中 AppIntents、Combine、Foundation 另开展开字段偏移再跑一遍：两边都没有崩溃，差异与离线读取相同，只多出 197 个 `weak` / `unowned` 字段的 `Type Layout`（extra inhabitant 数改为存储本身的）和 AppKit 一个 resilient 父类之后的字段偏移，后者与离线读取一致。修复前也没有崩溃，所以第 1 条的崩溃在这三个框架上不触发，它的证据是专门的测试。
- **审查后的验证**（`61f4db80`，环境同上）：全量 `swift test --skip IntegrationTests` 2,785 条、477 个 suite 全部通过（同一条已知问题），其中包括改名后不再被跳过的 `NodePrinterDyldCacheTests` 与 `OpaqueTypeRenderingTests`。三轮审查与之后那一条的新测试都在修复前的代码上跑过，除两条补覆盖缺口的（`theEqualityWitnessOfATypeInAGenericContextLeavesTheBody`、`aNodeAroundATypeKeepsTheType`，修复前就通过）以外，修复前都失败。真实框架拿审查前后的两版再比一次：release CLI 离线 18 份，进程内五个框架 32 份（含展开字段偏移），全部正常退出；只有 Foundation 的 `interface` 每份有 12 行（6 处）不同，都是参数包约束补上 `repeat each`，其余逐字相同。

## 下一轮

- **轮转候选**（从未整模块深审）：`SwiftInterface`（4,072）、`SwiftDiffing`（3,703）、`SwiftSectionKit`（3,396）、`SwiftSymbols`（2,598）、`swift-section`（2,329），合计约 1.6 万行；有余量再带上 `SwiftOutputTransformer`（1,527）、`SwiftPrivateDiscriminators`（829）、`SwiftSectionUtilities`（507）、`SwiftTypeNameResolution`（465）、`SwiftSectionMacros`（452）、`SwiftAttributeInference`（192）。
- **本轮没覆盖到的**: 测试支持里新增的 `ABIRecordWalk/` 只看了结构与冗余。
- **修复后的回归重点**: 第 8、11、12 条都在上轮修过的函数里。改 `TypeDefinition+SynthesizedMembers.swift` 与 `MemberDefinitionBuilder.swift` 时，测试要覆盖泛型外层、extension 上下文、局部类型三种形状。
