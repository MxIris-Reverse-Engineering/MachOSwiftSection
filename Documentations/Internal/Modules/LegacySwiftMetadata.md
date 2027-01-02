# LegacySwiftMetadata 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。
> 本文是模块的总结；重要类型各有一篇类型文档，在 [`LegacySwiftMetadata/`](LegacySwiftMetadata/) 目录下。提案：[0129-legacy-swift-metadata](../../Evolutions/0129-legacy-swift-metadata.md)；读取端的写法见 [legacy-reader-record-wrappers](../../Evolutions/draft-legacy-reader-record-wrappers.md)。

## 模块定位

LegacySwiftMetadata 让本库读得了 Swift 5.0 之前的编译器写的文件。macOS 10.12 到 10.14.3 的系统框架用 Swift 3.0–4.2 编译，元数据的 section 名与记录布局都与 5.0 起的不同；不经过本模块去读，得到的是 0 个类型，而且不报错。

做法是**转写（rewriting），不是逐处兼容**：打开文件时先认出布局，旧的就在内存里生成一份等价文件——代码与数据原样保留，类型、协议、遵循等记录按 5.x 布局重写一份追加在末尾，再把列表与 section 名指过去。之后所有功能读的都是这份副本，不知道它原来是旧的。这样 5.x 的读取路径不用为旧布局加判断；3.0 那种缺父上下文、缺字段表的格式，也只在一处补齐，不必让每个使用方各自处理。

- **上游**：只依赖 `MachOSwiftSection`（借它的 5.x 布局结构体）、`Demangling`、`MachOBase`、`MachODependencies` 与 MachOKit。
- **下游**：`SwiftInspection`（回答「这个镜像没有记录什么」）、`SwiftInterface`（换算成快照用的那组信息）、`SwiftSectionKit`（请求加载文件时转写）、`SwiftSectionFixtureSupport`（测试样本与归档系统）。对外是一个 library product；宿主（例如 RuntimeViewer）自己打开文件时，在打开处加一次 `upgradingSwiftMetadata()` 就能支持旧文件，不加则行为不变。

## 从哪读起

1. `MachOFile+UpgradingSwiftMetadata.swift` 的 `upgradingSwiftMetadata(dependencies:)`：整个模块的入口，从认布局到打开副本只有一屏。
2. `Swift4_2MetadataRewriter.rewrite()` 与 `Swift3MetadataRewriter.rewrite()`：两代转写各自的步骤，顺序写在注释里。先读 4.2 的，它的旧记录与 5.x 最接近。
3. 旧记录长什么样，看 `Swift4_2/Models/` 与 `Swift3/Models/`：每种记录一个文件，布局与「这个引用指向什么」都在里面，写法与 `MachOSwiftSection` 的 `Models/` 相同。
4. 要改字节怎么读写，读 [`LegacyImage`](LegacySwiftMetadata/LegacyImage.md)；要改 4.2 读什么，读 [`Swift4_2MetadataRewriter`](LegacySwiftMetadata/Swift4_2MetadataRewriter.md)；要改 3.0–4.0 读什么、旧符号怎么改名，读 [`Swift3MetadataRewriter`](LegacySwiftMetadata/Swift3MetadataRewriter.md)。

## 代次与系统版本

`SwiftMetadataLayoutVersion` 按「第一个用这种布局的版本」命名。先看 section 名：有 `__swift5_*` 是 `v5_0`，有 `__swift4_*` 是 `v4_2`。再早的几代共用 `__swift2_*` 与 `__swift3_*`，要看 `__objc_imageinfo` 里编译器写的版本字节。

| 代次 | 编译器 | 版本字节 | 出现在 | 能不能读 |
|---|---|---|---|---|
| `v1_0` | Swift 1.x、2.x | 1–3 | 系统框架里没有 | 不支持 |
| `v3_0` | Swift 3.0、3.1 | 4 | macOS 10.12–10.12.6 | 转写 |
| `v3_0` | Swift 4.0 | 5 | macOS 10.13–10.13.6 | 转写 |
| `v4_1` | Swift 4.1 | 6（section 仍是旧名） | iOS 11.3–11.4 | 不支持 |
| `v4_2` | Swift 4.2 | 6（section 已改名） | macOS 10.14–10.14.3 | 转写 |
| `v5_0` | Swift 5.0 起 | 7 | macOS 10.14.4 起 | 原样返回 |

- **3.0 与 4.0 是同一套布局**：类型、协议、遵循三种记录的字段完全相同。名字的写法不同（`_T` 与 `_T0`），反射记录里字段表的头也不同（3.x 没有父类那一格，父类写在 `__swift3_assocty` 里），所以转写时另有一个 `Swift3Mangling.Grammar` 区分两者。
- **认不出就报错，不猜**：有旧 section 而没有版本字节、或字节对不上，抛 `undeterminedLayout`。`swiftMetadataLayoutVersion` 为 `nil` 只有一个意思：文件里没有 Swift 元数据。
- **没有任何 Swift section 的文件也可能要转写**：只有函数和常量的库（10.12.6 的 Dispatch、IOKit 等，10.13.6 的 GLKit、XPC 等）没有 section 可认，但符号仍是旧名字，读的一侧认不出，会显示成空的。`SwiftMetadataLayoutVersion.forSymbolsWithoutMetadata(in:)` 凭版本字节 4、5 把它们也交给 3.0–4.0 的转写，只为改符号名。不能转写的（别的架构、cache 里的镜像、结构坏了的文件）照旧原样返回、不报错，因为文件里没有东西说明它有旧符号。

## 转写的三段

两代转写器都遵循同一个顺序，写新的一代也要守住：

1. **全部读完。** 类型、协议、遵循、字段、符号先读进内存。一条记录能不能转写，常取决于它引用的别的记录（类型的外层、约束里的协议），所以在写任何东西之前就要定下来。
2. **追加新记录。** 新记录写在文件末尾，旧记录原样留着、仍然读得到，因为后写的记录还要回头读它们。协议可能被任何记录引用，所以先占好地址（`ContextEmitter.reserveProtocol(_:)`），最后才补全。
3. **改原地的引用。** 列表、类的元数据、见证表、mangled name 里的符号引用这时才指向新记录；然后是符号表与导出表；section 改名放在最后。

第三段一旦开始，从列表出发就再也找不到旧记录。把读取挪到这之后，读到的是改了一半的文件。

几条贯穿始终的规则：

- **函数地址不变。** 代码没有移动，`--emit-member-addresses` 印的仍是原文件的地址；只有描述符自己的地址落在追加区域里。
- **只补有依据的内容。** 旧文件里推得出来的就补，例如从名字推父上下文、从取表函数推见证表；推不出来的留空并登记进 `UnrecordedSwiftFacts`，不冒充成「没有」。
- **一条记录坏了只丢这一条**，登记进 `UpgradedSwiftMetadataSource.skippedRecords` 并写日志；列表本身或文件结构坏了才整体抛 `malformedRecord`。
- **转写必须是确定的。** 副本的 UUID 由内容派生，追加记录的先后不能由 `Set` 或 `Dictionary` 的遍历顺序决定，否则同一个文件每次得到不同的 UUID，按镜像的缓存就全部落空。

## 怎样读一条旧记录

读取端分三层，与 5.x 的 ABI 层同一种写法：

- **记录**（`Models/`）：`@ResolvableLocatableLayoutWrapper` 加一个 `Layout`，字段写出自己的类型——指针、标志位。记录自己的方法回答引用指向什么，例如 `descriptor.conformingType(in: image.context)`。
- **模型**（`Swift4_2Context`、`Swift4_2Conformance`、`Swift3NominalType` 等）：从记录取值，做跨记录的校验，给转写步骤用。
- **读取接口**（`LegacyImageContext`）：让 `LegacyImage` 充当 `ReadingContext`。越界检查与累计上限照旧，读到的是改写之后的内容。

写新的读取代码时守住这几条：

- **不要用 `MachOFile.context` 读旧文件**，用 `image.context`：前者没有越界检查的错误与累计上限，也看不到写进去的内容。
- **先认种类，再整条读。** 一条记录要全部落在文件里才读得出，而地址可能指向别的、更短的东西：ObjC 类对象只有 40 字节（先读 `AnyClassMetadataObjCInterop`），ObjC 协议与 Swift 协议只有开头相同（`swiftProtocol(at:in:)` 先只读 flags），元数据可能只有种类一个字（先读 `Metadata`），上下文描述符长短不一（先读 `ContextDescriptor`），关联类型路径以一个零字收尾。
- **Swift 类的元数据不整条读，只取要用的字段**：`ClassMetadataObjCInterop.address(of:inRecordAt:)` 与 `value(of:inRecordAt:in:)`。这里用到的最后一个字段是描述符指针，它后面的东西缺了不该算坏；整条读会让这样的类悄悄留着指向旧描述符的指针。
- **记录自己报的个数与大小，先判断合不合理，再拿去相乘。** 损坏的关联类型记录能让乘积超出 `Int`，进程会终止；`image.record(at:sectionEnd:where:)` 的 `where` 就是为这个准备的。
- **布局没变过的记录直接用 `MachOSwiftSection` 的类型，但只取字段与地址。** 它们继续往下解析的方法按 5.x 布局读后面的东西，例如 `TypeMetadataRecord.contextDescriptor(in:)`、`FieldDescriptor.records(in:)`。
- **包装值是快照。** 写过之后要再看，就重新读；跨步骤保存的只有地址。
- **从文件读的枚举经可选的原始值**，不把 `enum` 直接放进 `Layout`：坏文件里未知的数不是合法的 `enum` 值。例外是取值铺满了所有位的，例如 `Swift3NominalTypeKind`。
- **只有标志位、没有距离的引用是坏记录**，抛 `UnreadableRecordError`；全零才是空。
- **`RecordFields` 只给写入用。** 读取端用了它，`LegacyRecordReadingScanTests` 会失败。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| 识别与入口 | `SwiftMetadataLayoutVersion.swift`、`MachOFile+UpgradingSwiftMetadata.swift`、`LegacyMetadataRewriter.swift`、`UpgradedSwiftMetadataSourceStore.swift`、`SkippedSwiftMetadataRecord.swift` | 认布局、选转写器、错误类型、「没有记录」的类别、副本记得自己从哪来 |
| 字节 | `Image/` | [`LegacyImage`](LegacySwiftMetadata/LegacyImage.md)：按地址读写、追加、借用 section 头、派生 UUID、从内存打开；`LegacyImageContext` 让记录包装读得了它；`RecordFields` 按布局结构体的 key path 取字段地址，只给写入用 |
| 依赖镜像 | `LegacyDependencyProvider.swift` | 到原文件所在的系统里打开它链接的旧镜像，只读不转写 |
| 写 5.x 记录 | `Emission/` | `ContextEmitter` 与各 `…Specification`：两代转写共用同一套输出，不知道内容从哪种布局读来 |
| 4.2 | `Swift4_2/` | [`Swift4_2MetadataRewriter`](LegacySwiftMetadata/Swift4_2MetadataRewriter.md) 与它的读取端；`Models/` 是 13 种旧记录 |
| 3.0–4.0 | `Swift3/` | [`Swift3MetadataRewriter`](LegacySwiftMetadata/Swift3MetadataRewriter.md)：没有类型列表、没有父上下文，大半信息从名字和符号里来；`Models/` 是 8 种旧记录 |
| 符号 | `Symbols/` | `SymbolTableRewriter`（连同 `SymbolList`、`ExportTrie`）改写符号表与导出表；`OldManglingNormalizer` 给 3.0–4.0 的符号换上 5.x 的名字 |

## 没有记录的信息

`UnrecordedSwiftFacts` 说的是「这种布局没有地方写、或这个文件里读不出」的信息。使用方遇到缺了一样东西，要先问它是不是没有记录，不能当成源码里没有。上层经 `SwiftInspection` 的 `unrecordedSwiftFacts` 问；比较时怎样用见 [ABIEvolutionDesign.md](../ABIEvolutionDesign.md#首轮落地后的增量第八批-旧布局没有记录的信息)。

「总是」指那一代的文件一律登记，不看内容；其余的只在满足条件时登记。

| 类别 | 没有记录的是什么 | 4.2 | 3.0–4.0 |
|---|---|---|---|
| `methodOverrides` | 哪些方法重写了父类的：没有 override table | 总是 | 总是 |
| `virtualMethods` | 类里哪些方法可以重写：没有方法表 | — | 总是 |
| `protocolRequirements` | 协议的要求 | — | 总是 |
| `protocolConstraints` | 协议的父类约束与关联类型的 `where` 约束（继承的协议有记录） | 总是 | 总是 |
| `retroactiveConformances` | 5.x 会把哪些遵循算作追溯的 | 总是 | 总是 |
| `requirementNames` | 部分协议要求的名字；要求本身在 | 总是 | —（连要求都没有） |
| `escapingClosures` | 函数收的闭包能不能逃逸 | — | 总是 |
| `genericRequirements` | `where` 子句里的约束 | 有约束读不出时 | 文件里有泛型类型时 |
| `fieldTypes` | 某些存储属性或 case 负载的类型 | 类型有字段、或支持反射的枚举有 case，却没有字段表时；字段记录坏了或字段类型读不出时 | 没有字段表的类型，有属性的类型查不到、或枚举有负载时；字段表里的类型读不出时 |
| `enclosingTypes` | 某些私有类型声明在哪里 | 三条线索都没有时 | —（名字里写全了） |
| `superclasses` | 某些类的父类 | 读不出时 | 哪里都没写时 |
| `conformanceWitnesses` | 遵循由哪些成员实现 | 见证表或见证读不出时 | 见证表读不出，或里面的函数一个都没有名字时 |
| `associatedTypeWitnesses` | 遵循给关联类型指定的类型 | 见下 | 见下 |

- **`associatedTypeWitnesses`**：有遵循、却没有 `fieldmd` 也没有 `assocty` 的文件登记它，那说明编译时关掉了反射；只有 `typeref` 不算数，4.2 把约束和被扩展类型的名字也放在里面。关联类型记录坏了、或里面的名字读不出，也登记。10.12.6 的系统库全是前一种，同一个编译器编的普通 app 都有反射；10.13 起的系统库没有这种情况。只缺 `assocty` 而有别的反射 section 的库是真的没有关联类型，不登记。
- **登记得准很要紧。** 多登记一类，演进里那一类的真实变化就报不出来；少登记一类，就会报出成片的假变化。例如 C 枚举与 `@objc` 枚举没有字段表是编译器本来就不写，不算 `fieldTypes`：4.2 看描述符里「支持反射」那一位，3.0–4.0 看枚举有没有写 case 的名字。结构体不看那一位：`simd` 里自己指定对齐的类型也没有字段表，但 4.0 的描述符里有属性名，不登记就会显示成被删。
- **新加一类要改三处**：`UnrecordedSwiftFacts`（位值只增不改，它按数字编码）、`SwiftDiffing` 的 `ABIUnrecordedFacts`（连同持久化用的名字与报告里的说法），以及 `SwiftInterface` 里唯一的换算表 `ABIUnrecordedFacts+UnrecordedSwiftFacts.swift`。漏掉换算表，比较就永远听不到这一类。

## 印出来是什么样

- 字段类型没有记录：`var state: /* type not recorded */`，有负载的 case 是 `name(/* type not recorded */)`。
- 协议没有要求记录：协议体里有一行 `// The binary does not record the requirements of this protocol`，不印成空协议。
- 私有类型不知道声明在哪：按位置起名 `Tea.(CodingKeys in $1a2b3c)`，上面一行 `// Private or local type whose enclosing declaration the binary does not record`。
- `final`：没有 override table 时，没有方法描述符的成员可能是 `final`，也可能是重写，所以有父类的类不推断 `final`；3.0–4.0 连方法表都没有，任何类都不推断。判断在 `SwiftInspection` 的 `Class.canRecoverFinalMembers(in:)`，声明模型与 dump 都问它。
- 遵循的成员：4.2 与 3.0–4.0 都只列得出**别的镜像的协议**的见证。本镜像自己的协议，见证只在见证表里，读的一侧不给它们起名，5.x 的文件也一样；所以标准库里标准库协议的遵循列不出成员，这不是漏读。

## 读取端认得旧名字的地方

转写能改本镜像里的名字，改不了绑定到别的镜像的符号名，所以有几处读取代码自己要认旧写法：

- `SymbolicDemangler._buildContextManglingForSymbol`：旧遵循可以经槽指到别的镜像的类型元数据，绑定名是 `__TMSi`、`__T0SiN`。它去掉文件里多出的那个下划线再解析（`String.demanglableSymbolName`，下一条也用它），并接受类型元数据的符号；认不出就会丢掉整条遵循。
- `NodeTypeNaming.swiftClassNode(fromRuntimeName:)`：除了 `_$s…CN`，还认 4.2 的 `_$S…CN`、4.0 的 `__T0…CN`、3.x 的 `__TMC…`。

## 不支持的情形

错误类型是 `SwiftMetadataUpgradeError`，文案说清是什么布局、为什么读不了，不会返回空结果。经 `SwiftSectionKit` 的请求抛出时外面包一层 `UnreadableSwiftMetadataError`，在前面写上输入的路径。

| 情形 | 错误 | 文案 |
|---|---|---|
| Swift 1.x、2.x、4.1 | `unsupportedLayout` | `The Swift metadata is in the layout of Swift 4.1, which is not supported.` |
| 4.2 之前的布局，又看不出是哪一代 | `undeterminedLayout` | `The Swift metadata is in a layout from before Swift 4.2, and the file does not record which compiler wrote it.` |
| x86_64 以外的旧文件 | `unsupportedArchitecture` | `The Swift metadata is in a layout from before Swift 5.0, which is only supported for x86_64, not …` |
| dyld shared cache 里的旧镜像（iOS 12.1 及更早） | `insideDyldSharedCache` | `The Swift metadata of '…' is in a layout from before Swift 5.0, which is not supported inside a dyld shared cache.` |
| 列表或文件结构坏了 | `malformedRecord` | `The Swift metadata cannot be upgraded: the record at 0x… of … is malformed.` |

`members`、`hierarchy`、`relationships` 还能从 Objective-C 一侧回答，所以不因此失败：给一条警告，只读 Objective-C 那一侧。`objc` 的各个请求从不转写。

## 已知的不足

**读不出来，或读错了**

- **4.2 的 `override` 印不出来，重写的 `class func` 印成 `static func`。** 4.2 没有 override table，`class` 关键字又靠方法描述符判断。类的元数据里其实有完整的方法槽，落在父类区段又指向本类函数的就是重写，可以由此推出，但没有做。影响所有有父类的类；重写 Objective-C 方法的不受影响，那由 ObjC 方法表回答。
- **声明在按关联类型加约束的扩展里的类型，3.x 与 4.0 的关联类型记录对不上它的遵循。** 反射用的名字写全了关联类型属于哪个协议，描述符的名字没有。字段记录按去掉协议后的名字配对，关联类型记录没有这样做，这样的遵循不印 `typealias`。
- **恰好有 `wrappedValue` 成员的类型会被当成 property wrapper。** 印属性时，`PropertyWrapperTypeCatalog` 只看有没有这个访问器，而 property wrapper 是 Swift 5.1 才有的。只影响碰巧用了这个名字的类型，`var _x: T` 可能印成 `@T var x`。
- **3.0–4.0 的 `interface` 把每个闭包参数都印成 `@escaping`。** 旧名字里能逃逸与不能逃逸的闭包写法相同，读出来一律是能逃逸的。比较时忽略这一点，印出来的声明没有改。
- **3.0–4.0 的 `let` 与 `var` 是推断的，会有少量印错。** 哪种记录都没写，只能看有没有 setter：有 getter 而没有 setter 的当 `let`，两者都没有符号的当 `var`。只影响打印，比较不看这一项。
- **`hierarchy` 说不出哪个依赖转写不了。** 它为了找某个类型声明在哪里，会把 3.0–4.0 的依赖先转写再查导出表；转写失败的照原样查，查不到就只说没有依赖声明这个类型。
- **关系图往下查 3.x 的子类不全。** 绑定到 `__TMC…` 的父类能认出是谁，但从类名推不出这种符号的写法，`RelationshipGraph.classSymbols(ofClassNamed:)` 的表里就没有它。结果是从子类往上查找得到父类，从父类往下列会漏掉别的镜像里的 3.x 子类。

- **3.0–4.0 里，声明在别的镜像的泛型类型的扩展里的类型，整个读不出来。** 例如 `extension Array { struct Cursor {} }`：扩展要知道被扩展类型的参数个数，那只在声明它的镜像里。这样的类型不在输出里，只在跳过的记录里留一条，和后一版比较时显示成新增。10.12.6 与 10.13.6 的系统镜像里没有这种类型，第三方 app 可能有。

**会在演进里报出假变化**

- **10.13 的三个 `@objc` 枚举的 case 显示成被删。** 4.0 给它们写了字段表（105、52、4 个 case），10.14 起编译器不再写。10.14 那一步因此多出约 161 条 case 被删；真正的枚举没有变。
- **Swift 3 的函数只收一个没有标签的元组时，读成收几个参数。** `func f(_ size: (width: Int, height: Int))` 与 `func f(width: Int, height: Int)` 在 3.x 里是同一个名字，印出来的标签是错的，跨到 4.0 起报成一删一增。系统库里没有找到这样的成员。
- **Swift 3 里同时限于类又遵循一个协议的参数，它的关联类型名多带着协议。** 3.x 把 `AnyObject` 也算成协议，协议多于一个就把协议名写进关联类型；4.0 起不写。`func f<T: AnyObject & Sequence>(_: T.Iterator)` 因此报成一删一增。10.12.6 的系统库里没有这种组合。
- **坏文件里读不出的协议继承关系会显示成被删。** 4.2 的协议继承了一个记录坏掉的协议时，只写一条跳过的记录，不登记成「没有记录」。
- **闭包收一个元组还是收几个参数，3.0–4.0 的写法分不清。** 到 4.2 分得清了，这样的成员报成一删一增。三个系统库里只有一对（`Dictionary.filter`）。
- **Swift 3 早期编译器把闭包参数的标签写进名字，成员报成一删一增。** 10.12.6 写 `initialValue: (buffer: AnyObject, capacity: …) -> A`，4.0 起不写标签。带着标签，分不清是几个参数还是一个带标签的元组，所以照留。标准库 1 对、Foundation 2 对。
- **扩展的约束能由类型或协议的约束推出时，成员报成一删一增。** 这种约束 4.2 起省略，旧名字里照写；要推导就得知道协议的 `where` 子句，旧文件里没有。`libswiftCore` 与 `libswiftFoundation` 各几对，例如 `_ErrorCodeProtocol` 与 `_BridgedStoredNSError`。
- **类型在镜像里没有任何遵循时，它的受约束扩展保留全部约束。** 类型自己的约束只写在它的遵循名字里，没有遵循就分不出哪些是扩展加的。名字比 4.2 起的写法长，成员会报成一删一增；转写时记一条日志说有几个。标准库的 `Dictionary`、`Set`、`Range`、`ClosedRange` 不受影响，它们的约束写死在 `CurrentSpellingRewriter` 里；剩下的是扩展别的镜像里的其他泛型类型。
- **对照表里没有的 C 类型保留 Swift 名。** 表只收了 10.12.6 与 10.13.6 系统库用到的，第三方 app 自己的 C 类型不在里面，跨到 4.2 时名字对不上。
- **与表里重名的 C 值类型会被误改。** 表里的结构体与枚举只按名字换。类能靠镜像里的 `_OBJC_CLASS_$_…` 判断是不是同一个，值类型没有这种依据。
- **8 个错误结构体的名字没有真实文件作证**：`CBATTError`、`CBError`、`CLError`、`EKError`、`GKError`、`LAError`、`MCError`、`WKError`。没有哪个系统镜像写过它们，名字由 API notes 与 ClangImporter 的命名规则推出；错了的话，签名里用到它们的成员会报成一删一增。
- **第三方 app 里手写而不公开的 C 类型遵循，会被当成编译器生成的。** 判据是见证表符号有没有导出，不公开的手写遵循同样不导出。系统库里没有这种情况。

**健壮性**

- **坏文件里许多符号共用一段极长的名字时，读符号名没有总量上限。** 正常的字符串表每个名字写一次；坏文件可以让大量符号的名字从同一段兆字节长的字符串的不同位置开始。改名那一步（`SymbolList.definitionNames(withPrefix:)`）有上限，按地址与按前缀取符号的两处只对相同的起点去重。后果是慢、占内存，不会读越界。
- **绑定信息里有一个不认识的特殊库序号时，进程会在 MachOKit 里终止。** 5.x 的旧式绑定信息也一样；MachOKit 已修，等它发版后抬高依赖下限。
- **特制的 3.x 文件用嵌套几万层的旧名字，可能让栈溢出。** swift-demangling 读 `_T` 开头的旧名字是递归的，没有深度上限，要在上游修。正常编译出的名字不会这样。
- **调试版读嵌套约 140 层以上的扩展名字也会栈溢出，发布版不会。** 栈溢出在 swift-demangling 把名字写回去的那一步（`Remangler.mangleExtension`），它自己的深度上限没有拦住。发布版的命令行读两万层的名字 6.6 秒读完，没有崩溃。

**看着像缺陷，其实是文件如此**

- **10.13 的标准库在演进里缺一段成员。** 那一版没有给透明内联（`@_transparent`）的成员导出符号，`Int` 在 10.12.6 有 43 个、10.13.6 有 21 个、10.14.3 有 60 个符号。没有漏读。

## 加一代布局

以 Swift 4.1 为例（`v4_1` 已经认得出，只是没有转写器）。它夹在 4.0 与 4.2 之间：section 仍是 `__swift2_*`、`__swift3_*`；类型描述符仍没有父上下文、名字写全，只是种类单独成了一个字段；协议描述符多了要求列表。先对照编译器的发布 tag 看清每种记录的字段（`include/swift/ABI/MetadataValues.h`、`Metadata.h`（4.1 及更早在 `include/swift/Runtime/`）、`lib/IRGen/GenMeta.cpp`、`GenProto.cpp`），再决定照哪一代抄。

**1. 新写哪几个文件**，放在自己的目录（例如 `Swift4_1/`）：

| 文件 | 内容 | 照谁写 |
|---|---|---|
| `Models/Swift4_1….swift` | 每种变过的记录一个包装，`Layout` 的字段顺序与文件一致，引用指向什么由它自己的方法回答；没变过的用 `MachOSwiftSection` 的类型 | 协议照 `Swift4_2/Models/Swift4_2ProtocolDescriptor.swift`，类型描述符名字写全、没有父上下文，照 `Swift3/Models/Swift3NominalTypeDescriptor.swift` |
| 读取端的模型 | 从记录取值并校验，不写任何东西；读不出就抛 `UnreadableRecordError` | `Swift4_2Protocol.swift`、`Swift3NominalType.swift` |
| `Swift4_1MetadataRewriter.swift` | 遵循 `LegacyMetadataRewriter`，按上面的三段排步骤 | 类型部分照 `Swift3MetadataRewriter`，协议要求部分照 `Swift4_2ProtocolRewriter` |

`Image/`、`Emission/`、`Symbols/SymbolTableRewriter.swift` 直接复用，不要为新的一代改输出端。符号要不要改名单独判断：4.1 的前缀仍是 `_T0`，访问器却已是新写法；受约束扩展只写新增约束的规则 4.1 就有了，C 类型写 C 名、不逃逸的闭包另有写法则到 4.2 才有（`lib/AST/ASTMangler.cpp`）。所以 `OldManglingNormalizer` 只有一部分适用，而 `escapingClosures` 仍要登记。

**2. 接上**：在 `SwiftMetadataLayoutVersion.rewriterType` 里返回新转写器；识别规则要改的话改 `detected(in:)`。`UpgradingSwiftMetadataTests` 与 `LegacySwiftMetadataRequestTests` 里把这一代当作「不支持」的用例要一起改，各命令 `--help` 与插件 skill 里的版本范围也是。

**3. 登记哪些「没有记录」**：对着上面的表逐类问「这一代的编译器有没有写」。一律没写的在 `rewrite()` 的结果里总是登记；看内容才知道的，在读到缺口的那一处登记。拿不准时先在真实文件上量：同一个库跨到下一代的 `diff` 里，如果某一类成片地一删一增，就是少登记了。

**4. 自动测试的样本现编**：旧编译器在现在的机器上跑不起来，样本是汇编。`SwiftSectionFixtureSupport/LegacyMetadata/` 的 `LegacyMetadataFixture` 把每个 section 写成 C 文件里的顶层 `__asm__`，用现在的 clang 编成 `x86_64-apple-macosx10.14` 的 dylib，`compilerABIVersion` 写进 `__objc_imageinfo`；给新的一代写一个 `Swift4_1Assembly`，照 `Swift4_2Assembly` 或 `Swift3Assembly`，每种记录一个函数。要测依赖镜像时用 `LegacySystemRoot` 搭一个系统目录。每个 section 开头自带一个标签，按地址数符号的记录不要放在第一条，前面垫一条 `.long 0`。

**5. 拿真实文件核对**：归档在 `/Volumes/DyldSharedCaches/<平台>/<版本>/`，macOS 11 之前是 `DyldCacheRoot/` 下的单个文件；测试经 `ArchivedSystem` 读，套件标 `.enabled(if: ArchivedSystem.isArchiveAvailable, …)`，没有归档的机器会跳过。至少核对这几样：类型、协议、遵循的个数与列表一致，没有丢弃的记录；名字两两不同；同一个库与下一代的 `diff` 没有成片的假增删；抽几个函数的地址与原文件相同。4.1 只出现在 iOS 11.3–11.4 的 dyld shared cache 里，要先能把镜像从 cache 里解成单个文件，本模块现在不接受 cache 里的镜像，也只转写 x86_64。

## 测试锚点

`Tests/LegacySwiftMetadataTests/`，分两类：

- **现编样本**，任何机器都跑：`SwiftMetadataLayoutVersionTests`（认布局）、`UpgradingSwiftMetadataTests`（入口的契约、UUID、各种错误）、`LegacyImageTests`、`LegacyImageContextTests`（读取接口的越界、上限、槽位与引用）、`SegmentEndRecordTests`（短的记录落在段末尾）、`LegacyRecordReadingScanTests`（读取端不用 `RecordFields`）、`SymbolTableRewriterTests`、`ExportTrieTests`；4.2 的 `Swift4_2TypeTests`、`Swift4_2GenericTests`、`Swift4_2ProtocolTests`、`Swift4_2ConformanceTests`、`Swift4_2PrivateTypeTests`、`Swift4_2SymbolTests`、`Swift4_2RetroactiveConformanceTests`、`Swift4_2DamagedRecordTests`；3.0–4.0 的 `Swift3TypeTests`、`Swift3FieldTests`、`Swift3ReflectionTests`、`Swift3ProtocolTests`、`Swift3ConformanceTests`、`Swift3ConformanceNameTests`、`Swift3ImportedTypeTests`、`Swift3ManglingTests`、`OldManglingNormalizerTests`、`LazyPropertyTests`；打印与快照 `UnrecordedFactPrintingTests`、`UnrecordedFactsSnapshotTests`、`ClosureComparisonTests`。
- **归档的真实系统**，名字以 `Archived` 开头的套件，只有存着归档的机器跑。其中 `ArchivedUpgradeSnapshotTests` 给三个系统的每个旧文件（共 125 个）记一行：副本的 UUID、没有记录的类别、跳过的条数。UUID 由全部内容派生，所以它一变，就是转写出的内容变了。只改读取端时它必须不变；有意改输出时用 `SNAPSHOT_TESTING_RECORD=all` 重录，并在提交里说明变了什么。

命令这一层在 `SwiftSectionKitTests` 的 `LegacySwiftMetadataRequestTests`、`LegacyClassMemberRequestTests`、`LegacyFieldRequestTests` 与 `SwiftSectionCommandTests` 的 `LegacySwiftMetadataCommandTests`；比较规则在 `SwiftDiffingTests` 的 `ABIUnrecordedFactsTests.swift`。

## 相关文档

- [ABIEvolutionDesign.md](../ABIEvolutionDesign.md)、[ABIDiffDesignAndLimitations.md](../ABIDiffDesignAndLimitations.md)：没有记录的信息怎样参与比较。
- [SwiftSectionKit/MachOSource.md](SwiftSectionKit/MachOSource.md)：各请求怎样加载旧文件。
- [SwiftInspection.md](SwiftInspection.md)：`unrecordedSwiftFacts` 与 `canRecoverFinalMembers(in:)`。
- [TestSupport.md](TestSupport.md)：旧布局样本与归档系统。
- 术语「转写」「没有记录」见 [Glossary.md](../../Glossary.md)。
