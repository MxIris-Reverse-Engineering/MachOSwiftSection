# `PrivateDiscriminatorSourceFiles`

> 类型参考文档（type reference），属于 [SwiftPrivateDiscriminators 模块](../SwiftPrivateDiscriminators.md)，随代码维护。读者：维护者。
> 文件：`Sources/Declaration/SwiftPrivateDiscriminators/PrivateDiscriminatorSourceFiles.swift`、`PrivateDiscriminatorSourceFiles+KnownFileNames.swift`。

## 它是什么

`PrivateDiscriminatorSourceFiles` 是搜索本身：给一组 private discriminator、镜像路径和镜像声明的名字，拿候选文件名逐个算 MD5，对上的记下来。它是纯函数，构造即搜索，不持有镜像、不加锁；按镜像记住答案的是 [`PrivateDiscriminatorSourceFileIndex`](PrivateDiscriminatorSourceFileIndex.md)。想提高还原率，改的是这里。

discriminator 的值是 `MD5(模块名 + 源文件名)`（Swift `lib/AST/Module.cpp` 的 `SourceFile::getPrivateDiscriminator`），解不回去但可以猜：128 位摘要对上就是确认。

## 用法

```swift
let sourceFiles = PrivateDiscriminatorSourceFiles(
    recovering: ["_0F2B…"],
    imagePath: "/System/Library/Frameworks/SwiftUICore.framework/SwiftUICore",
    imageNames: [
        .init(printedName: "SwiftUI.EnabledKey", discriminators: ["_0F2B…"]),
    ]
)
if let sourceFile = sourceFiles.sourceFile(forDiscriminator: "_0F2B…") {
    print(sourceFile.moduleName, sourceFile.fileName, sourceFile.isSynthesized)
}
```

`ImageName` 是读者看到的名字（不带 discriminator）加上它读得到的私有声明的 discriminator（`DemanglingNode.privateDeclarations`）；同一个 discriminator 下的名字声明在同一个文件里，第 3 步靠这一点。

## 结果

`SourceFile` 带三样：文件名（`Enabled.swift`）、进了摘要的模块名（框架自己的名字 `SwiftUICore`，不一定是类型打印出来的 `SwiftUI`）、`isSynthesized`。编译器为一个文件合成的文件，discriminator 是那个文件自己的再接上 `SYNTHESIZED FILE` 的 MD5（`SynthesizedFileUnit::getDiscriminatorForPrivateDecl`），搜索顺带认出它们。

**结果只会「还原不出」，不会「还原错」。** 候选只决定找到多少；对上的摘要就是确认。所以按文本切词、拼文件名这些做法再粗糙，也只影响还原率。

## 五步候选

按代价从低到高，要的 discriminator 全部找到就停，下一步的候选不再构造：

1. **已知文件名**（`knownFileNames`）：苹果框架里出自公开仓库的代码的 Swift 文件名，其中有 OpenSwiftUI 重建的 SwiftUI。
2. **名字里的标识符与驼峰片段**：原样、去掉前导下划线，以及每一段连续的驼峰词，各接 `.swift`。`DefaultLayoutViewResponder` 给出 `Default`、`LayoutView`、`ViewResponder`……
3. **同一 discriminator 下名字的词两两拼 `类型+分类.swift`**：`DateTextStorage` 声明在 `Text+Date.swift`。
4. **片段接常见结尾词或复数**：第 2 步的片段后面接 `Additions`、`Utils`、`Helpers` 之类，或接 `s`。这些词都是 SwiftUICore 里别的步骤还原不出的文件名的末词。
5. **镜像里任一类型名接分类**：任一类型名放在第 3 步的词前面，`ObjectLocation` 声明在 `Binding+ObjectLocation.swift`。

还原不出的 discriminator 要把五步全部算完，所以最慢：Debug 构建里 SwiftUICore 一个要三四秒，一整个镜像的要几分钟。只问要显示的那些；要打印整个镜像时用 index 的批量入口一次问完。

类型注释里记着 macOS 26.7 的还原率：SwiftUICore 439 个里还原 408 个，SwiftUI 709 个里 576 个，Foundation 86 个里 84 个；不用已知文件名时是 382、561、64。

## 模块名

**镜像文件名在前。** 哈希用的是框架自己的名字（`SwiftUICore`），不是类型打印出来的 ABI 名（`SwiftUI`）。从镜像路径依次取：文件名本身、Xcode 给它起的模块名拼写（`My App` → `My_App`）、去掉库前缀后的名字（`libswiftAppKit.dylib` → `AppKit`）；ABI 名再从带私有声明的名字前缀里补上。局部类型的名字以类型开头（`Visitor #1 in SwiftUI.…`），第一个点之前不是标识符，不会被当成模块名。

**一个模块名是另一个的前缀时，同一段哈希输入有两种读法**：`SwiftUICoreGlue.swift` 既是 SwiftUICore 的 `Glue.swift`，也是 SwiftUI 的 `CoreGlue.swift`。一律按模块名的先后取前一种，结果不随候选的尝试顺序变。

## 内部结构

- `Candidates`：从名字里一次读出的模块名、全部标识符，以及每个 discriminator 下名字的标识符。index 读一次、存下来，之后每次搜索复用。
- `Search`：还在找的 discriminator（按摘要查）与已找到的答案。候选按片段（`NamePart`）带着字节，不拼成字符串就能算摘要；要找的按排序遍历，同样的输入每次搜索路径一样。
- `Digest128`：MD5 摘要存成两个字，查表时不必生成十六进制拼写。

## 已知文件名

`PrivateDiscriminatorSourceFiles+KnownFileNames.swift` 由 `Scripts/GenerateKnownSwiftSourceFileNames.sh` 生成，不手改。现在约 2000 个名字，来源写在文件头：OpenSwiftUI（SwiftUI 与 SwiftUICore）、swift-foundation、swift 的 `stdlib/public/` 与两代 Darwin overlay，只取文件名。这个清单是模块独立出来的原因：名字里读私有声明的轻量接口在 `SwiftInspection`，所有名字都要用；只有要反推的宿主才依赖这一大份清单。

## 测试

`Tests/SwiftPrivateDiscriminatorsTests/PrivateDiscriminatorSourceFilesTests.swift`：每条规则各一个用例，都不带已知文件名，期望值是在代码之外用 `md5 -s` 算的（从 RuntimeViewer 搬来）。

## 相关文档

- [SwiftPrivateDiscriminators.md](../SwiftPrivateDiscriminators.md)：所属模块的总结。
- 提案 [0063-private-declarations](../../../Evolutions/0063-private-declarations.md)：来历、取舍与还原率的实测。
