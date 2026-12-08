# MachOSwiftSectionC 模块

> 模块参考文档（module reference），随代码维护。读者：维护者。

## 模块定位

MachOSwiftSectionC 是一个没有依赖的 C target（`Sources/ABI/MachOSwiftSectionC/`），给 Swift 一侧提供三样 Swift 写不出或调不到的东西：按 Swift 调用约定调用 metadata accessor 的桩、调用签名过的 value witness 函数的桩，以及 Swift 运行时入口函数的 `extern` 声明。它只在**进程内**有用：离线读文件的路径一个都不经过它。

三个 `.c` 文件改写自 Alejandro Alonso 的 Echo（MIT 许可，文件头保留了原版权声明），函数名统一加了 `swift_section_` 前缀。

直接 import 它的只有三处：`MachOSwiftSection`（`MetadataAccessorFunction`、`RuntimeFunctions`）、`SwiftInspection`（`RuntimeMetadataTypeBuilder`、`RuntimeEnumCaseProjector`）和测试支持 `SwiftSectionFixtureSupport`（`InProcessMetadataPicker`）。`Package.swift` 里另有这三个 target 声明对它的依赖。

## 从哪读起

1. 看 `include/MachOSwiftSectionC.h`：伞头文件，列出全部头文件。
2. 要调 accessor，读 [`MetadataWrapper`](MachOSwiftSection/MetadataWrapper.md#运行时调用) 里 `MetadataAccessorFunction` 一节，它是 `CallAccessor` 唯一的调用方。
3. 要加一个运行时函数，在 `include/Functions.h` 里按运行时的签名补 `extern` 声明，Swift 一侧 `import MachOSwiftSectionC` 后直接调。

## 子系统一览

| 子系统 | 文件 | 一句话 |
|---|---|---|
| accessor 调用 | `CallAccessor.c`、`include/CallAccessor.h` | `swift_section_callAccessor0…3` 与按缓冲区传参的 `swift_section_callAccessor`，以 `swiftcall` 调用约定调 accessor；C 结构 `MetadataResponse` |
| value witness 调用 | `ValueWitnessTable.c`、`include/ValueWitnessTable.h` | `ValueWitnessTable` / `EnumValueWitnessTable` 的 C 定义，及 `swift_section_vwt_*` 一组桩，第一个参数是表的地址 |
| 运行时入口 | `include/Functions.h`、`Functions.c` | `swift_conformsToProtocol`、`swift_getTypeByMangledNameInContext`、`swift_getTupleTypeMetadata` 等的 `extern` 声明；arm64e 上的 `__ptrauth_strip_asda` |

## 为什么要 C

- **accessor 用 Swift 调用约定，地址没有签名。** metadata accessor 是 `swiftcc` 函数，返回两个字的 `MetadataResponse`。C 一侧把地址转成带 `__attribute__((swiftcall))` 的函数指针类型再调。地址是从 descriptor 的相对指针算出来的裸地址，arm64e 上直接调会过不了指针认证，所以每个桩先用 `ptrauth_sign_unauthenticated(ptr, ptrauth_key_function_pointer, 0)` 签名。
- **value witness 函数指针带 `__ptrauth` 限定。** arm64e 上表里的每个函数指针都按槽签名（IA key、地址 diversity、每个槽一个 discriminator），头文件给每个成员写上 `__ptrauth_swift_value_witness_function_pointer(…)`，clang 在调用处校验。ClangImporter 不导入带 ptrauth 限定的成员，所以 Swift 看不到这些字段，只能经 `swift_section_vwt_*` 调。非 arm64e 上限定符编译成空，桩照样存在，宿主上的测试走的是与 arm64e 构建相同的调用路径。
- **运行时入口没有公开的 Swift 声明。** `Functions.h` 按运行时 C++ 签名用 `void *` 声明它们，链接时由 Swift 运行时提供。`swift_getExtendedFunctionTypeMetadata` 标了 `weak_import`，旧运行时上为空，`RuntimeMetadataTypeBuilder` 调它前先用 `dlsym` 确认存在。更新的入口（`swift_getBorrowTypeMetadata`）不写在这里，由 `RuntimeMetadataTypeBuilder` 在运行时用 `dlsym` 查，查不到就报不支持。

## 关键契约

- **新头文件要写进伞头文件 `MachOSwiftSectionC.h`。** 没有伞头文件时 SwiftPM 与 Tuist 把整个目录当作 umbrella，新加的头文件不改动任何已编译模块记录过的文件，Xcode 会一直复用旧模块，Swift 报新声明不在作用域里，也没有警告。
- **桩只给进程内用。** 传进来的必须是当前进程里有效的指针；离线的 `MachOFile` 拿不到 accessor（`metadataAccessorFunction(in:)` 答 `nil`）。
- **不要在 Swift 里绕过桩去读 value witness 的函数指针。** 读表里的数据字段（`size`、`stride`、`flags`）可以，指向表本身的签名指针经 `Pointer.resolve` 读进来时签名位已剥掉；调函数一律走 `swift_section_vwt_*`。

## 测试锚点

- `MachOSwiftSectionCUmbrellaHeaderTests.umbrellaHeaderIncludesEveryHeader`（MachOSwiftSectionTests）：伞头文件包含目录里的每个头文件。
- accessor 桩经 `ABIModelSnapshotTests.runtimeMetadata` 间接覆盖：运行时 metadata 一族就是调 SwiftFixture 类型的 accessor 读出来的。
- value witness 桩经 `RuntimeEnumCaseProjectorTests`（SwiftInspectionTests）覆盖；`Arm64eSignedVWTPointerTests`（SwiftInspectionTests）起真正的 arm64e 子进程，`swift test` 进程本身不校验指针签名。

## 相关文档

- [MachOSwiftSection.md](MachOSwiftSection.md)：主要使用者。
- [MachOSwiftSection/MetadataWrapper.md](MachOSwiftSection/MetadataWrapper.md)：accessor、`RuntimeFunctions` 与 value witness 签名的说明。
- 提案 [0004](../../Evolutions/0004-arm64e-signed-vwt-pointer-hardening.md)（arm64e 签名 VWT 指针）。
