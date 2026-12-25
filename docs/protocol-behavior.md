# MoonFIX 协议行为说明

本文界定当前实现的可观察行为，避免把 FIX 4.4 子集误认为完整引擎。公共类型和函数签名以 `pkg.generated.mbti` 为准；验证命令见 `../README.md`。

## 消息 framing

`parse_bytes` 对单帧 `Bytes` 解码，`encode_bytes` 返回原始字节。`parse_message`、`encode_message` 和 `audit_capture` 保留字符串入口：U+0000 至 U+00FF 各表示一个字节，不做 UTF-8 转码。`Field::octets` 取回字节。BeginString 使用 ASCII；业务字符集由调用方解释。`35` 必须在正文首位且唯一。普通字段非空，不能包含 SOH；标准 Data 必须紧跟对应 Length，精确取完声明的字节再检查 SOH。编解码层可保留零字节的成对值，业务规则由字典约束。详见[字段表](data-fields.md)。

`8/9/10` 由编码器生成，9 为 9 的结束符之后至 10 之前的字节数，10 为该字段前全部字节求和模 256 的三位十进制。手填长度不符、保留标签、非法标签或非字节码元会被拒绝。解码偏移按字节从 0 计，编码字段错误以字段下标定位。解码默认上限为每帧 1 MiB、正文 16,384 个字段；可用 `ParseLimits` 调整，不是编码大小承诺。

## 字典与重复组

Dictionary 由调用方构造，MoonFIX 不随包分发交易场所字典。validate_dictionary 检查定义自身的一致性，并拒绝同一消息中重复或相互重叠的组标签；validate_message 对消息类型、允许/必需字段、字段重复、枚举和值类型及 Length/Data 配对生成 ValidationIssue。

parse_group 使用调用方提供的 count tag、delimiter、成员顺序和最大条目数，要求 count 唯一、成员定义无歧义且实际成员范围与声明条目数一致，返回各条目字段及组后首个字段下标。当前组模型不支持嵌套递归组。

## 会话 reducer

apply_inbound 是确定性状态转换：输入旧 SessionState 与一条消息，结果是新状态及有序 SessionAction。它不执行 socket I/O、等待或定时器。Logon 要求唯一的 `EncryptMethod(98)=0` 和有效 `HeartBtInt(108)`；其他加密方式不受支持。Logon 的 `ResetSeqNumFlag(141)` 只能出现一次且值为 `Y` 或 `N`；`Y` 要求入站序号为 1，在接收端回复中确认该标志，并将双方下一序号重置为 1。SequenceReset 的 GapFill 模式（`123=Y`）遵守普通入站序号顺序；Reset 模式（`123=N` 或省略）忽略 `MsgSeqNum` 的会话顺序判定，但要求 `NewSeqNo` 大于当前期望序号并推进状态。该 reducer 不实现完整交易生命周期。

## Capture 审计与 CLI

`audit_capture` 从字节串 capture 中恢复消息边界；允许消息间 CR/LF，遇损坏数据尝试向后重同步，并报告 framing 错误及可识别的序号缺口、重复和乱序。仅当 `35=A`、`141=Y` 且 `34=1` 同时成立时，capture 审计才把该 Logon 识别为方向性序号基线重置；消息记录在 JSONL 中以 `reset_seq_num` 标记。JSONL 的每行是 message 或 finding 对象。

外层长度与校验和正确而内部字段非法时，跳过该帧，避免把负载内的有效帧当成下一条记录；外层损坏时只能尝试重同步。

Node.js CLI 读取一个文件或用 `-` 读取标准输入，最大 64 MiB；无 finding 返回 0，有审计 finding 返回 1，用法错误返回 2。文件访问失败由 Node.js 报告。按 64 KiB 分块保留字节，读完后在内存中审计；不是网络客户端。

## 验证边界

测试由本项目构造的消息和边界样例组成，覆盖三个 MoonBit target（wasm、wasm-gc、js）。QuickFIX/J 2.3.2 双向样例覆盖 Logon 和 Logout，未通过 FIX Trading Community 一致性认证；不能据此推断完整 FIX 4.4 互操作性。
