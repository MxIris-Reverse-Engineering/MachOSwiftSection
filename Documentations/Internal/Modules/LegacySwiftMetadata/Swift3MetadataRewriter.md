# `Swift3MetadataRewriter`

> 类型参考文档（type reference），属于 [LegacySwiftMetadata 模块](../LegacySwiftMetadata.md)，随代码维护。读者：维护者。
> 文件：`Sources/ABI/LegacySwiftMetadata/Swift3/`；符号改名的入口在 `Symbols/OldManglingNormalizer.swift`。

## 它是什么

把 Swift 3.0–4.0（macOS 10.12–10.13.6）的元数据转写成 5.x 布局。这一代与 5.x 差得远：没有完整的类型列表，没有协议列表，描述符没有父上下文，类没有方法表，协议没有要求列表。缺的东西大半要从两处补：描述符里写全的旧 mangled name，和符号。

因此它与 4.2 的转写有两点不同：

- **`Swift3Mangling` 是中心。** 写进新文件的每个名字都从它出来，做法永远一样：demangle 旧名字，把树改成 5.x 对同一个声明的树（`currentNode(for:spelledAs:)`），再 mangle。同一个类型不论出现在记录、字段还是符号里，拼法都相同，否则成员挂不到类型上。
- **符号表要先读再改名**：类型、字段类型、见证、C 类型的依据都来自旧符号。`OldManglingNormalizer` 最后才跑，跑在前面会让它们全部落空。

## 找类型

没有一份完整的列表。`Swift3TypeFinder` 依次从四处找，每个描述符取一次：

1. `__swift2_types`：只列没有遵循任何协议的类型。
2. `__swift2_proto`：遵循记录。直接指向描述符，或指向类型的元数据、类对象，再从元数据里找到描述符。
3. `__objc_classlist`：两处都没有的类。10.13.6 的 `DonationAccountWatcher` 有字段表而没有类型列表，它的类只能从这里找到。
4. 描述符自己的符号（3.x 是 `__TMn…`，4.0 是 `__T0…Mn`）：既没有遵循、编译器也没列出的类型只剩这个。

前三处不靠符号，所以剥掉符号的文件也找得到绝大多数。元数据里的描述符是**从字段自己算起的 64 位距离**，不是绝对指针；5.x 是指针，dyld 的 rebase 信息里没有这个槽。转写时把它改写成新记录的地址，没有新记录的写 0。

Core Foundation 的类没有描述符，5.x 却在每个有它的遵循的镜像里写一个，`Swift3ContextRewriter.emitCoreFoundationClass(_:swiftName:)` 按需补上。

## 父上下文与泛型

描述符的名字是完整的旧 mangling，`Swift3Declaration` 从树里读出它声明在模块、类型还是 extension 里，是不是私有或局部。外层类型在本镜像有描述符时指向它，没有就读不出这个类型，会登记。外层最多跟 50 层，声明在 extension 里时被扩展的类型也一样：名字的深度由文件决定，坏文件可以写到几千层，再深就只丢这一条。私有类型的匿名上下文写上带原 discriminator 的完整名字。所以这一代从不登记 `enclosingTypes`。

泛型参数只记自己新增的个数，5.x 要累计个数，由 `Swift3TypeGraph` 从外到内加起来。两件事无从得知：`where` 子句（只知道要几个见证表，登记 `genericRequirements`），和被 same-type 约束钉死、因而不计入个数的参数。

## 字段

编译器默认给每个用 Swift 声明的类型写字段表，3.0 起就是这样，普通 app 与 framework 里都有。例外是 10.12 的系统库：它们编译时关掉了反射，一个反射 section 都没有。

- **有 `__swift3_fieldmd`**：按类型名字符串与描述符配对，记录换上新名字后整份重写。协议与 `@objc` 协议的条目也在里面，还有用到的 ObjC 类；C 的结构体与枚举没有。记录头有两种，按编译器版本选：4.0 起 16 字节，与 5.x 相同；3.0、3.1 是 12 字节，没有父类那一格（`Swift3Layout.FieldDescriptor`）。反射用的名字总是写明关联类型属于哪个协议，描述符的名字只在参数遵循几个协议时才写，所以声明在 `extension Box where Content: Sequence, Content.Element == Int` 里的类型两处名字不同：字符串对不上时，再按去掉这些协议之后的树配对（`Swift3Mangling.comparableNode(ofTypeMangledAs:)`）。
- **没有（10.12 的系统库，其余文件里的 C 类型）**：描述符里有一串字段名，`Swift3FieldRewriter` 据此造字段表，类型由 `Swift3StoredPropertySymbols` 从符号取：先看字段偏移的符号，只有存储属性才有；再看 getter 的符号。getter 可能是 extension 里另一个同名私有属性的，所以查到两个不同类型时算没有。
- **都没有就留空**，登记 `fieldTypes`，印成 `/* type not recorded */`。10.12.6 的存储属性约一成、10.13.6 约一成六是这样，标准库都不到 3%；C 结构体的成员没有访问器符号，就属于这种。
- **枚举 case 的负载类型**在没有字段表时只存在于一段代码里，一律没有记录；哪几个 case 有负载是知道的，带负载的排在前面。
- **没有字段名的枚举**是 C 枚举或 `@objc` 枚举：它的值可以不是任何一个 case，编译器不写名字，5.x 也不给它字段表，不算没有记录。

### 类的父类

`Swift3ContextRewriter.superclassName(of:)` 从两处取，谁都不全：

- **为反射写的记录**带泛型实参，也只有它说得出「没有父类」。4.0 写在字段表里。3.0.1–3.1 的字段表没有这一格，写成 `__swift3_assocty` 里一条特殊的记录：协议是 `AnyObject`，关联类型叫 `super`，值就是父类。`Swift3SuperclassRecords` 把它们挑出来，它们不是关联类型，不进新的 `__swift5_assocty`，读不出也不算 `associatedTypeWitnesses`。
- **类对象**里有父类的指针，ObjC 类用它的名字。父类带泛型实参、或类自己是泛型时，这一格要等运行时来填，文件里是空的。

记录说没有就是没有，不再看类对象：标准库的 `_SwiftNativeNSArray` 在源码里没有父类，类对象里却是运行时的 `_SwiftNativeNSArrayBase`。3.x 里「没有」要靠推断：有字段表、没有 `super` 记录，而文件里别的类有。一条 `super` 都没有的文件当成 3.0.0 编的，它不写这种记录，于是仍看类对象，类对象也没有才登记 `superclasses`。

### 捕获记录

`__swift3_capture` 记闭包捕获了什么，名字照样换新。例外是捕获了 ObjC block 的闭包：那里写的是 SIL 层的函数类型（`XFdCb_…`），5.x 的写法不同，改不出来，这一个名字留空并登记一条跳过的记录。本库不打印捕获，所以不影响输出。

### `var` 还是 `let`

哪种记录都不说属性是 `var` 还是 `let`。规则是：读得到 getter 而没有 setter 的当 `let`，其余当 `var`（没有任何符号时也当 `var`，多数属性是变量）。setter 没有留下符号的 `var` 会被误印成 `let`，这只影响打印。

`lazy var count` 的存储在 5.0 及更早的编译器里叫 `count.storage`（5.1 起是 `$__lazy_storage_$_count`），转写时照抄，由读的一侧用 `SwiftInspection` 的 `LazyStorageName` 换回属性名。它的类型没有记录时，`interface` 印 getter 的类型；`dump` 只说记录里有什么，仍印「没有记录」。

## 协议与遵循

协议同样没有列表：从遵循记录、它们继承的协议、描述符符号三处取并集。继承关系与是否限于类有记录；要求没有，新记录里要求数是 0，登记 `protocolRequirements`，打印时说明「没有记录」，不印成空协议。

遵循记录都直接给出见证表。见证表没有长度，也不说哪一格是什么，所以**由哪些成员实现只有符号知道**：`Swift3ConformanceWitnesses` 把表读到下一个符号或第一个不是指针的字为止，其中有见证符号（3.x 是 `__TTW…`，4.0 是 `__T0…TW`）的函数才算见证，写成 5.x 的弹性见证。一张表里的函数一个都没有名字时登记 `conformanceWitnesses`。

本镜像自己的协议不列见证：5.x 也只在见证表里有它们，读的一侧不给起名。标准库的遵循因此几乎都列不出成员，5.x 的标准库同样如此。

`__swift3_assocty` 的布局与 5.x 相同，只是名字要换，协议名从「遵循它的值的类型」改成协议自己的 mangled name。3.x 的这个 section 里还混着[类的父类](#类的父类)，要先挑出来。10.12 的系统库没有这个 section。

## 旧符号改名

符号是成员唯一的痕迹，比较两个版本时又以它为键，所以一个成员在新旧文件里必须同名。不改名，10.13 与 10.14 之间每个成员都是一删一增；而 4.0 的访问器写法 demangler 根本不认（标准库约 16% 的符号），这些成员会直接消失。

`OldManglingNormalizer` 逐个改，改完再 demangle 一次，与原来的树不同就不采用。**改不了的保留原名、只写一条日志，不算丢弃的记录**：标准库里剩下的 3% 左右几乎全是编译器的辅助函数，不声明任何东西。`_Tt…` 是给 ObjC 运行时的名字，5.x 也这样写，不动。

树上的差别由 `CurrentSpellingRewriter` 逐个节点改，完整清单在 `Swift3Mangling.currentNode(for:spelledAs:)` 的注释里。主要的几类：

- **参数标签**从参数元组移到单独的标签表；唯一的无标签参数不再包一层元组；3.x 的方法类型（uncurried）改成普通函数类型。
- **4.0 的访问器写法**：变量 `v`、getter `fg`、下标当作名叫 `subscript` 的变量，4.1 起是 `vp`、`vg`、`i`。`Swift3Mangling+Accessors.swift` 不做整串替换——标识符里也可能有这两个字母——而是先照原样读，demangler 停在哪里，就把刚读过的那个操作符换成新写法再读一遍。
- **`AnyObject`** 在 3.x 是协议，后来是「限于类」的约束，排在同一个类型的协议约束之前；3.x 按协议所在模块的名字排，所以改完要挪位置。协议继承 `AnyObject` 也改成这条约束。
- **`T!`** 以前是单独的类型 `ImplicitlyUnwrappedOptional<T>`，4.2 起就是 `Optional<T>`，嵌在别的类型里也一样。这个 enum 自己仍在旧标准库里，它的描述符、成员与遵循保留原名。换不换看类型所在的父节点，不看类型自己：同一棵子树可以在名字里出现几次。
- **C 类型的名字与种类**、**遵循与受约束扩展**，见下面两节。

有两处差别出在 demangler，而不在旧名字本身，整理树时在本库补上：

- swift-demangling 读 3.x 的约束时，被约束的参数外面少一层 `Type`，Swift 自己的旧 demangler 有。不补，标准库里带约束的名字改写后读回来对不上，只能保留旧名。
- 4.0 的名字总带一张标签表，哪怕是空的；没有参数的函数在 5.x 没有这张表，要去掉。

这两处上游以后改好了也不冲突。

**改不出来的一件事**：闭包能不能逃逸。4.2 起不能逃逸的闭包另有写法，旧名字里都一样，只能登记 `escapingClosures`，由比较去忽略。

## C 类型的名字

4.0 及更早，C 类型的 mangling 写的是它在 Swift 里的名字（`DispatchQueue`、`ComparisonResult`）；4.2 起写 C 名和种类（`OS_dispatch_queue`、`NSComparisonResult`；`CGContext` 是 typedef `CGContextRef`）。旧文件不记录 C 名，所以由 `Swift3ImportedTypeNames` 查表。在转写时改而不留给比较去对，是因为改过以后打印、关系图与比较一起变对；而比较时只能把 C 类型换成占位去配，会有分不清的情况。

- **表的范围**是 10.12.6 与 10.13.6 的镜像里出现过的全部 C 类型，新名字读自 10.14.3、10.14.4、10.15.7 的符号与描述符。按种类分成类、协议、结构体与枚举、错误结构体、成员类型五张。
- **ObjC 类的通用规则**：表里没有、而镜像引用了带 `NS` 前缀的同名类时，就是那个类（`FileManager` → `NSFileManager`）。
- **镜像自己引用或定义了同名的 ObjC 类时不改**：app 自己的 `Bundle` 不是 Foundation 的。值类型没有这种依据，只按名字查。
- **种类**：C 枚举在 Swift 里可能不是枚举，mangling 一律写成结构体。错误结构体（`CKError`）与它的错误码枚举（`CKErrorCode`）是两个类型，结构体写成「为某个枚举生成的实体」。
- **查不到的保留 Swift 名**，不报错。

**改了表要复核。** 核对脚本与它们读的清单在 `/Volumes/DerivedData/Agents.noindex/claude/Probes/LegacySwiftMetadata/measurements/`，都只读，方法是：

1. `check_imported_type_table.py <Swift3ImportedTypeNames.swift>` 从源码里解析出这几张表，套到两个旧系统出现过的每个 C 类型上，列出改完以后在三个新系统里都找不到的。列出来的要么是真的没有后继，要么是表写错了。
2. `renamed_member_pairs.py <Swift3ImportedTypeNames.swift> <库名>…` 把旧成员的树按表改名，再与 10.14.3 的成员配对，看还有哪些只差一个 C 类型名。

脚本不在时照同样的办法重写即可：第一步问「改名后的类型在后来的系统里存不存在」，第二步问「改名后还有没有只差名字的成员」。自动测试 `ArchivedSwift3ImportedTypeTests` 钉住第一步。

## 遵循与受约束扩展

旧编译器在这两处写得比后来多，`Swift3KnownConformances` 先读一遍见证表符号，收集改写要用的两样事实：每个泛型类型自己的约束，和哪些遵循是编译器生成的。

- **泛型类型的遵循以前带着类型的整个签名，现在不带。** 那时没有条件遵循，所以签名里只有类型自己的约束，一律去掉。不去掉，见证对不上遵循，10.13.6 的 `_JSONKeyedDecodingContainer` 等类型的成员会整批读不到。
- **受约束扩展以前写全部约束，现在只写类型自己没有的。** 类型自己的约束从它任何一条遵循的旧名字里读（就是上一条去掉的那份）；协议的只有 `Self: P`。别的镜像里的类型没有遵循可读，只有标准库的 `Dictionary`、`Set`（第一个参数 `Hashable`）与 `Range`、`ClosedRange`（`Comparable`）在 `CurrentSpellingRewriter` 里写死，其余保留全部约束。规则照 4.2 编译器的 `ASTMangler::appendGenericSignature`：多个参数的类型从不写参数个数；只有一个参数、自己又没有约束的类型（`Array`）是例外，至今写全套。
- **编译器替 C 类型生成的遵循属于 C，不属于写着的模块。** 旧名字写的是 C 模块名，与同名的 Swift 库分不开；4.2 起写成 `SC`，协议也来自 C 时写 `So`。判据是**见证表符号没有导出**：编译器在每个用到的镜像里各生成一份，不需要导出，手写而公开的会导出。10.13.6 与 10.14.3 能对上的 304 条里没有例外。10.12.6 只有一个方向成立——没导出的一定是生成的，而三个错误枚举（`AVError`、`CKErrorCode`、`CNErrorCode`）生成的遵循也导出了，于是当成手写的、保留原名。镜像一个 Swift 符号都没导出时不用这条规则。

元数据里的扩展上下文不带 `where` 子句：受约束扩展里的类型也算在 `genericRequirements` 里，比较时按 [`ContainerKeyAlignment`](../SwiftDiffing.md#没有记录的信息怎样参与比较) 去配。

## 测试

现编样本用 `Swift3Assembly`（按 `Swift3Release` 选 3.x 或 4.0 的写法），套件是 `Swift3…Tests` 与 `OldManglingNormalizerTests`，期望的新名字取自 10.14.3 或 10.14.4 的同一声明。3.x 的反射记录在 `Swift3ReflectionTests`。真实文件是 `ArchivedSwift3…Tests`：类型、协议、遵循、存储属性的个数，标准库符号的改名比例，C 类型的名字除了列明的例外都在后来的系统里找得到，受约束扩展的签名与后来一致。10.12 的系统库没有反射记录，所以 `ArchivedSwift3ReflectionTests` 另读一个用 3.0.2 编的 app，即 10.14 beta 1 的 `MRT.app` 和它自带的 Swift 库。
