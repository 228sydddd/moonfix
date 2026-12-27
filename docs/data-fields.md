# MoonFIX 0.2.2：二进制字段与互操作验证

相对 0.1.0，新增 `parse_bytes`、`encode_bytes`、`data_fields` 和 `Field::octets`。修复 SOH 截断、文件与标准输入转码、字典只查首个长度、可选组和多条目组误判、序号上溢以及错误帧内嵌报文误计。编解码器也更严格：空普通值、前导零标签、缺失或重复的 MsgType、不相邻或长度不符的 Data 都会报错。

## 复现

在仓库根目录使用 MoonBit `moonc 1.0.0-rc3+59b6157b9`（匹配的 core）、Node.js、Python 3.8+、curl 与 JDK 17。以下是 POSIX 命令；正常退出码均为 0。

```sh
for t in wasm wasm-gc js; do
  moon check --target "$t" --deny-warn
  moon test --target "$t" --deny-warn
  moon build --target "$t" --deny-warn
done
python3 interop/capture.py
python3 interop/verify.py
```

`data_test.mbt` 中的 Logon 两组对照只改变 96 的三个负载字节；后面仍有 `141=N`。`41 42 43` 和 `41 01 42` 的 BodyLength 都是 81，CheckSum 分别是 `041` 和 `231`。二者分别做固定向量解码和编码比对。`interop/capture.py` 由 Python 独立生成 9/10，给 CLI 输入含伪帧、NUL、多个 SOH 和高位字节的连续帧；95/96 横跨 64 KiB 读取边界。比较文件与标准输入的完整输出，断言偏移、长度、序号及异常退出码。

## FIX 4.4 字段覆盖

以 QuickFIX v1.15.1 和 QuickFIX/J 2.3.2 的 FIX44 字段类型交叉核对。9 和 383 是长度类型但不引出 Data。每行的“三目标”表示在 wasm、wasm-gc、js 分别用 00 至 FF 共 256 字节检查配对、负载、后继字段及编码；“CLI”是上述两种输入方式。此表验证 wire 格式，**不**表示每种 Data 都可以出现在同一业务消息里。

| Length/Data | Data 字段 | 三目标 | CLI |
|---|---|---|---|
| 90/91 | SecureData | 通过 | 通过 |
| 93/89 | Signature | 通过 | 通过 |
| 95/96 | RawData | 通过 | 通过 |
| 212/213 | XmlData | 通过 | 通过 |
| 348/349 | EncodedIssuer | 通过 | 通过 |
| 350/351 | EncodedSecurityDesc | 通过 | 通过 |
| 352/353 | EncodedListExecInst | 通过 | 通过 |
| 354/355 | EncodedText | 通过 | 通过 |
| 356/357 | EncodedSubject | 通过 | 通过 |
| 358/359 | EncodedHeadline | 通过 | 通过 |
| 360/361 | EncodedAllocText | 通过 | 通过 |
| 362/363 | EncodedUnderlyingIssuer | 通过 | 通过 |
| 364/365 | EncodedUnderlyingSecurityDesc | 通过 | 通过 |
| 445/446 | EncodedListStatusText | 通过 | 通过 |
| 618/619 | EncodedLegIssuer | 通过 | 通过 |
| 621/622 | EncodedLegSecurityDesc | 通过 | 通过 |

## 双向样本

`interop/QuickFixProbe.java` 使用 QuickFIX/J 创建 Logon (A) 和 Logout (5)。`interop/exchange.mbt.in` 作为独立 JS 程序读取原始字节，核对 Data、序号和 Logon 的 141，把 34 从 6 改为 7 后重新编码。Python 独立复算 9 和 10，Java 重新解析、执行字典验证、比对类型、序号、长度、负载及后续标志。样本由脚本在临时目录生成并清理。测试的是 QuickFIX **Java 实现**，不代表运行过 C++ 引擎，也不是对所有业务报文或会话的一致性认证。

| 消息 | Data 十六进制 | 帧字节数 | 9 | 10 输入 → 输出 | 双向 |
|---|---|---:|---:|---|---|
| Logon | 41 01 42 00 01 80 FF 3D 01 | 109 | 87 | 182 → 183 | 通过 |
| Logout | 41 01 42 00 01 C3 A9 3D 01 | 111 | 89 | 085 → 086 | 通过 |

## 第三方来源、许可与分发

- [FIX Trading Community FIX 4.4](https://www.fixtrading.org/standards/fix-4-4/) 为协议参考；字段编号、名称用于识别协议。未附标准正文、官方字典或供应商数据。标准及资料的权利仍归原权利人，不适用本项目许可证。
- [QuickFIX v1.15.1](https://github.com/quickfix/quickfix/blob/v1.15.1/spec/FIX44.xml) 仅用于核对字段。[QuickFIX/J 2.3.2](https://github.com/quickfix-j/quickfixj/tree/QFJ_RELEASE_2_3_2) 的 core 与 messages-fix44 仅在测试时使用；两项目各自适用 QuickFIX Software License 1.0。若另行再分发，须按相应版本条款保留版权、条件、免责声明、必要致谢，遵守命名及背书限制。测试还使用 [SLF4J API 1.7.36](https://www.slf4j.org/license.html)（MIT，分发须保留版权与许可）。`verify.py` 从 Maven Central 临时取得三个 JAR 并校验固定 SHA-256；也可指定本地 `QF_JARS` 目录。源码包不含 JAR、上游代码、XML、上游夹具或其生成表。
- [MoonBit core](https://github.com/moonbitlang/core) 使用 Apache-2.0 及组件 NOTICE；[Node.js](https://github.com/nodejs/node/blob/main/LICENSE) 主体是 MIT，内含组件另有条款。构建、运行与测试工具由使用者提供，不嵌入本源码包。若另发编译产物或工具，需按实际包含的代码附上对应许可证、版权与 NOTICE 等声明。
- MoonFIX 自有实现、测试和示例使用 [Apache-2.0](../LICENSE)。AI 辅助开发、测试和文档；`moon info` 从项目代码生成公共接口。没有复制 MoonSBE 源码。

## 0.1.2 修复与回归

- 省略无数据的可选字段对，拒绝零长度 Data；长度为 1 的 NUL 或 SOH 仍是有效负载。扁平重复组按条目检查必填字段。
- 会话在生成可编码的应答后才推进状态。补齐高序号登录、重传时间、Reject 引用和序号重置检查。
- 文件与标准输入按相同的字节偏移报告错误。坏帧恢复区分 Data 中的嵌入帧和实际后续消息；缺少可靠边界时的限制见[协议行为说明](protocol-behavior.md)。
- 可用 `moon test --target js --deny-warn` 运行 `edge_test.mbt`、`boundary_test.mbt` 等回归，再用 `python3 interop/capture.py` 检查文件、标准输入及截断恢复。其他目标与互操作命令见上文。

## 0.1.1 发布时的测试日志摘录（非当前工作树）

```text
moon test --target wasm --deny-warn
Total tests: 65, passed: 65, failed: 0.
moon test --target wasm-gc --deny-warn
Total tests: 65, passed: 65, failed: 0.
moon test --target js --deny-warn
Total tests: 65, passed: 65, failed: 0.
python3 interop/capture.py
90/91 file+stdin OK offset,length,seq (0, 397, 1)
93/89 file+stdin OK offset,length,seq (399, 397, 2)
95/96 file+stdin OK offset,length,seq (798, 65937, 3)
212/213 file+stdin OK offset,length,seq (66737, 399, 4)
348/349 file+stdin OK offset,length,seq (67138, 399, 5)
350/351 file+stdin OK offset,length,seq (67539, 399, 6)
352/353 file+stdin OK offset,length,seq (67940, 399, 7)
354/355 file+stdin OK offset,length,seq (68341, 399, 8)
356/357 file+stdin OK offset,length,seq (68742, 399, 9)
358/359 file+stdin OK offset,length,seq (69143, 400, 10)
360/361 file+stdin OK offset,length,seq (69545, 400, 11)
362/363 file+stdin OK offset,length,seq (69947, 400, 12)
364/365 file+stdin OK offset,length,seq (70349, 400, 13)
445/446 file+stdin OK offset,length,seq (70751, 400, 14)
618/619 file+stdin OK offset,length,seq (71153, 400, 15)
621/622 file+stdin OK offset,length,seq (71555, 400, 16)
OK: nested frame, truncation, length overflow, checksum, gap, order, zero/max seq, empty, usage, 64 MiB+1
python3 interop/verify.py
MoonFIX read QuickFIX/J tag=96 seq=6
MoonFIX read QuickFIX/J tag=355 seq=6
96 in bytes: 109 BodyLength: 87 CheckSum: 182
96 out bytes: 109 BodyLength: 87 CheckSum: 183
355 in bytes: 111 BodyLength: 89 CheckSum: 085
355 out bytes: 111 BodyLength: 89 CheckSum: 086
QuickFIX/J validated MoonFIX output: A tag=96 seq=7
QuickFIX/J validated MoonFIX output: 5 tag=355 seq=7
```

## 0.1.3：让字典校验与线上字节一致

- `length_tag` 留空不会禁用 16 对标准字段的检查。例如 `95=2` 后接三个字节 `41 01 42`，即使 96 未显式声明 95，也会得到 `InvalidLengthPair`。标准配对不可改绑；消息必须同时允许两端，组内依次排列 Length、Data。
- `35` 必须是唯一的首个正文字段。手工构造的消息也检查 BeginString、普通字段里的 SOH 和非字节码元。
- `95=X`、`354=X` 和 `93=X` 的非数字值报告 `InvalidField`，保留出错字节位置；非法 `9=X` 才属于 `InvalidBodyLength`。紧跟坏帧的正常帧被恢复时，坏帧的诊断不得落在正常帧内。
- 运行 `moon test --target js --deny-warn` 可复核字典、编码和数值边界；`python interop/capture.py` 同时验证文件和标准输入、每个截断位置的恢复结果及错误偏移。

## 0.1.4：入站消息与损坏抓包

手工构造的消息也必须满足编码器的结构检查。`session_test.mbt` 覆盖空或错位的 MsgType、错误的 Length/Data 以及合法的二进制入站消息。`python interop/capture.py` 另测损坏帧内密集的 `8=`、截断的首字段和多方向交错序号，比较文件及 stdin 输出，检查恢复位置。公开 API 不变。

## 0.1.5：抓包恢复与输出边界

`boundary_test.mbt` 检查字节上限落在首字段或 BodyLength 内时，审计不会把负载中的消息计入序号。`python interop/capture.py` 还覆盖帧头缺失但字段边界清晰的 16 对 Length/Data、大量重叠的错误长度声明，以及标准输出暂不可写后继续输出的顺序与内容。

## 0.2.0：损坏行恢复与会话回包

`interop/capture.py` 在 16 对 Length/Data 前插入损坏行，核对文件和标准输入的实际记录与偏移。`session_test.mbt` 从 Logon 开始连续生成回包，重新编码并审计收发标识、类型和序号；另测冲突地址、恢复状态以及未确认的 TestRequest 不会被新请求覆盖。

## 0.2.1：双向补缺与控制消息重放

`recovery_test.mbt` 模拟双方同时丢失消息并交叉请求重发，验证响应顺序、重叠 GapFill 和重放控制消息的状态隔离。`capture_test.mbt` 核对重放登录不改变审计基线。

## 0.2.2：截断负载与重发范围诊断

`boundary_test.mbt` 覆盖空字段后遇到截断的 EncodedText、恰好在负载末尾结束的输入及跨边界的后继消息。`python interop/capture.py` 对 16 对 Length/Data 分别核对文件和标准输入：负载内的完整消息不能被计入，跨出声明范围的真实后继仍可恢复。`recovery_test.mbt` 和 `session_test.mbt` 验证重发请求的错误类型与具体标签。
