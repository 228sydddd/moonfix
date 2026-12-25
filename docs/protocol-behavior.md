# MoonFIX 协议行为说明

本文界定当前实现的可观察行为，避免把 FIX 4.4 子集误认为完整引擎。公共类型和函数签名以 `pkg.generated.mbti` 为准；验证命令见 `../README.md`。

## 消息 framing

`parse_bytes` 对单帧 `Bytes` 解码，`encode_bytes` 返回原始字节。`parse_message`、`encode_message` 和 `audit_capture` 保留字符串入口：U+0000 至 U+00FF 各表示一个字节，不做 UTF-8 转码。`Field::octets` 取回字节。BeginString 使用 ASCII；业务字符集由调用方解释。`35` 必须在正文首位且唯一。普通字段非空，不能包含 SOH；标准 Data 必须紧跟对应 Length，精确取完声明的字节再检查 SOH。Length 必须为正。没有可选数据时应省略整对字段；长度为 1、值为 NUL（`00`）是合法数据，与长度为 0 不同。详见[字段表](data-fields.md)。

`8/9/10` 由编码器生成，9 为 9 的结束符之后至 10 之前的字节数，10 为该字段前全部字节求和模 256 的三位十进制。手填长度不符、保留标签、非法标签或非字节码元会被拒绝。解码偏移按字节从 0 计，编码字段错误以字段下标定位。解码默认上限为每帧 1 MiB、正文 16,384 个字段；可用 `ParseLimits` 调整，不是编码大小承诺。

## 字典与重复组

Dictionary 由调用方构造，MoonFIX 不随包分发交易场所字典。validate_dictionary 检查定义自身的一致性，并拒绝同一消息中重复或相互重叠的组标签；validate_message 对消息类型、允许/必需字段、字段重复、枚举和值类型及 Length/Data 配对生成 ValidationIssue。

parse_group 使用调用方提供的 count tag、delimiter、成员顺序和最大条目数，要求 count 唯一且为正，delimiter 是成员列表首项，实际成员范围与声明条目数一致，返回各条目字段及组后首个字段下标。组内必填项逐条检查；可选组不出现时不要求其成员。单例字段从第二次出现开始报重复。当前组模型不支持嵌套递归组。

## 会话 reducer

apply_inbound 是确定性状态转换：输入旧 SessionState 与一条消息，结果是新状态及有序 SessionAction。它不执行 socket I/O、等待或定时器。Logon 要求唯一的 `EncryptMethod(98)=0` 和有效 `HeartBtInt(108)`；其他加密方式不受支持。Logon 的 `ResetSeqNumFlag(141)` 只能出现一次且值为 `Y` 或 `N`；`Y` 要求入站序号为 1，在接收端回复中确认该标志，重置双方计数后以序号 1 完成请求和应答，下一入站和出站序号均为 2。SequenceReset 的 GapFill 模式（`123=Y`）遵守普通入站序号顺序；Reset 模式（`123=N` 或省略）忽略 `MsgSeqNum` 的会话顺序判定，但要求 `NewSeqNo` 大于当前期望序号并推进状态。该 reducer 不实现完整交易生命周期。

登录前不处理其他消息的跳号。首条合法 Logon 序号过高时，先应答 Logon，再请求从原期望值至该序号（含）的恢复，保留入站期望值等待补齐。已激活时拒绝第二次 Logon。Reject 要求一个正整数 `RefSeqNum(45)`。出站动作在返回新状态前验证可编码性。

`43=Y` 要求有效的 `OrigSendingTime(122)`。若提供 `SendingTime(52)`，必须唯一且有效，不能早于原始时间。时间比较保留至 12 位小数，短精度补零，非标准精度需双方约定。闰秒仅检查月末 UTC 23:59 的时间窗口，不校对历史闰秒表。

## Capture 审计与 CLI

`audit_capture` 从字节串 capture 中恢复消息边界；允许消息间 CR/LF，遇损坏数据尝试向后重同步，并报告 framing 错误及可识别的序号缺口、重复和乱序。仅当 `35=A`、`141=Y` 且 `34=1` 同时成立时，capture 审计才把该 Logon 识别为方向性序号基线重置；消息记录在 JSONL 中以 `reset_seq_num` 标记。JSONL 的每行是 message 或 finding 对象。

审计按 BeginString、SenderCompID 和 TargetCompID 区分方向，标识缺失或重复的消息不推进序号。重置登录按数字判断序号（`0001` 与 `1` 相同）。正常 GapFill 与 Reset 都按 `NewSeqNo(36)` 设置下一期望值，Reset 忽略当前帧序号的相对高低。无效的重置目标不改变基线。损坏数据前的 CR/LF 不计入错误区段。

外层长度与校验和正确而内部字段非法或超过帧长限制时，整帧跳过。外层损坏时尝试重同步：已识别的 Length/Data 范围内不单独计入完整的嵌套帧；若下一候选跨出该范围且长度与校验和成立，可从它继续。若文件已结束、余下字节仍属于声明范围，则保守停止。长度字段本身损坏或输入有歧义时，不保证恢复所有后续消息。

Node.js CLI 读取一个文件或用 `-` 读取标准输入，最大 64 MiB；无 finding 返回 0，有审计 finding 返回 1，用法错误返回 2。文件访问失败由 Node.js 报告。按 64 KiB 分块保留字节，读完后在内存中审计；不是网络客户端。

## 验证边界

测试由本项目构造的消息和边界样例组成，覆盖三个 MoonBit target（wasm、wasm-gc、js）。QuickFIX/J 2.3.2 双向样例覆盖 Logon 和 Logout，未通过 FIX Trading Community 一致性认证；不能据此推断完整 FIX 4.4 互操作性。
