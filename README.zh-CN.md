# MoonFIX

[English](README.md)

MoonFIX 是使用 MoonBit 编写的经典 FIX 4.4 TagValue 协议库和离线 capture 审计工具。它解析 SOH 分隔的帧，检查 `BodyLength` 和 `CheckSum`，并提供调用方自备字典验证、扁平重复组解析、确定性会话状态转换与 JSON Lines capture 报告。

当前源码严格区分空数据和 NUL 字节：可选 Data 没有内容时省略整对字段。审计遇到损坏报文时只做尽力恢复。详见[协议行为与边界](docs/protocol-behavior.md)。

## 使用场景

- 网关和客户端开发者：将入站帧解析为保序字段，并编码带正确 framing 字段的出站消息。
- 集成 QA 工程师：把消息交给纯函数会话 reducer，在不连接交易对手时检查当前支持的 Logon、心跳、序号缺口、重发和 GapFill 行为。
- 运维与工具作者：审计保存的原始 capture，并在脚本中消费稳定的 JSONL 消息与 finding；存在 finding 时退出状态为 1。

这些场景来自既有 FIX 集成工作流，不代表用户访谈或生产交易验证。

## 已实现范围

- 保留字段顺序的 TagValue 解析与编码；检查字节边界、字段数、大小、`BodyLength`、终止字段和校验和。
- 调用方提供字典后，可验证消息类型、必填/重复标签、枚举、值类型及 Length/Data 配对。
- 扁平重复组解析，检查 delimiter、成员顺序和条目上限。
- 对当前实现的 Logon/Logout、心跳/TestRequest、序号缺口、ResendRequest 和 SequenceReset 分支执行纯状态转换。Logon 要求 `EncryptMethod=0`；`ResetSeqNumFlag=Y` 会重置双向序号，并区分 GapFill 与 Reset 的序号处理。
- capture 重同步、消息间 CR/LF、序号缺口/重复/乱序诊断及确定性 JSONL 输出。
- Node.js 文件及标准输入 CLI：审计干净退出 0，有 finding 退出 1，用法错误退出 2。

## 边界与限制

MoonFIX 不实现 Socket/TLS、交易场所连接、订单执行、FIXT 或 FIX 5.x、完整 Orchestra 编译器、分发字典、嵌套重复组、完整定时器/会话生命周期或二进制 SBE。0.2.2 对全部 16 对标准 Length/Data 按字节读取，负载内的 SOH 不分隔字段。CLI 对文件和标准输入均限制为 64 MiB。业务字典由调用方提供，项目不捆绑字典。已与 QuickFIX/J 双向验证两类消息，不等于全量认证；未经独立验证，不应接入真实交易链路。可观察行为见[协议行为说明](docs/protocol-behavior.md)。

## 安装与环境

```sh
moon add 228sydddd/moonfix@0.2.2
```

库在 `wasm`、`wasm-gc` 和 `js` 目标上检查。文件及标准输入 CLI 需要 Node.js 和 MoonBit JavaScript 目标；库无外部 MoonBit 运行时依赖。

## 库 API 示例

在空目录新建 `moon.mod`，写入 `name = "demo/check"`，再执行上面的 `moon add`。创建 `moon.pkg` 和 `main.mbt`：

`moon.pkg`

```text
import {
  "228sydddd/moonfix",
}

pkgtype(kind: "executable")
```

`main.mbt`

```moonbit
fn main {
  let pair = @moonfix.data_fields(96, b"A\x01B").unwrap()
  let logon = @moonfix.message("FIX.4.4", [
    { tag: 35, value: "A" }, { tag: 49, value: "SENDER" },
    { tag: 56, value: "TARGET" }, { tag: 34, value: "1" },
    { tag: 52, value: "20261212-09:30:00" },
    { tag: 98, value: "0" }, { tag: 108, value: "30" },
    pair[0], pair[1], { tag: 141, value: "N" },
  ])
  let wire = @moonfix.encode_bytes(logon).unwrap()
  let decoded = @moonfix.parse_bytes(wire).unwrap()
  guard decoded.fields[8].octets().unwrap() == b"A\x01B" else { abort("Data") }
  guard decoded.fields[9].tag == 141 else { abort("next field") }
  let state = @moonfix.new_session_state("FIX.4.4", 1, 1).unwrap()
  let next = @moonfix.apply_inbound(state, decoded).unwrap().state
  println("141=" + decoded.fields[9].value + "; next=" + next.next_inbound_seq.to_string())
}
```

运行 `moon run . --target js`，输出 `141=N; next=2`。示例只对已知样本使用 `unwrap`；不可信输入请匹配 `Err` 并查看 `offset` 和 `detail`。`data_fields` 根据原始字节数创建一对字段。直接传入不匹配的长度会报错，不会悄悄改写。

调用方可按对端配置构造 `Dictionary` 交给 `validate_message`。`apply_inbound` 返回新状态及有序动作，不执行 I/O；活动会话可通过 `send_heartbeat`、`send_resend_request` 生成消息，每次用返回的新状态继续。 [API](pkg.generated.mbti) · [0.2.2: 字段表、复现、许可](docs/data-fields.md)

对端提供完整的 CompID（49/56）后，回复会交换收发方向。模拟输入仍可同时省略两个标识。真实发送时间由调用方提供。同一会话只能有一个待确认的 `TestRequest`。**升级到 0.2.0：**直接构造 `SessionState` 时，未绑定的会话请补上 `outbound_comp_ids: None`，恢复已绑定会话时填写 `Some((本端标识, 对端标识))`。使用 `new_session_state` 无需改动。

即使 `accepted=false`，也要按顺序执行返回的动作。普通高序号消息由调用方保留，补齐缺口并轮到该序号时再提交。已产生 `ResendRequested` 的高序号重发请求不要重交，先响应对端再发本端的补缺请求。重放的控制消息不会触发登录、登出或探测应答。

## Capture CLI

在项目根目录运行：

```sh
moon run cmd/main --target js -- examples/heartbeat.fix
# POSIX shell (binary pipe)
cat examples/heartbeat.fix | moon run cmd/main --target js -- -
```

每行输出一个 `message` 或 `finding` JSON 对象，可交给 `jq` 等工具处理。输入是 SOH 分隔的原始 capture，消息间可有 CR/LF，不是以空格分隔的 dump。文件访问由 Node.js `node:fs` 提供。其他目标可使用库 API，但该文件及标准输入 CLI 不支持它们。

## 验证

```sh
moon info
moon fmt --check
moon check --target wasm
moon check --target wasm-gc
moon check --target js
moon test --target wasm
moon test --target wasm-gc
moon test --target js
moon build --target wasm
moon build --target wasm-gc
moon build --target js
moon check cmd/main --target js --deny-warn
moon build cmd/main --target js
moon run cmd/main --target js -- examples/heartbeat.fix
```

测试覆盖 framing 边界、校验和错误、字典错误、重复组、会话转换、capture 重同步和序号审计。示例由项目编写，不包含第三方 fixture。

## 参考与许可

TagValue、字段和会话行为参考 FIX Trading Community 的 FIX 4.4 资料。QuickFIX/J 仅在互操作测试中外部加载，不是运行时依赖。本仓库不分发标准全文、第三方字典、上游源码或上游 fixture。

MoonSBE 是相邻项目，处理 FIX SBE XML schema、二进制 codec 和代码生成；MoonFIX 处理经典 FIX 4.4 TagValue、调用方字典、会话处理及原始 capture。MoonFIX 不实现 SBE，也不使用或复制 MoonSBE 源码和 fixture。边界查重记录见[此处](docs/competition/duplicate-check.md)。

Apache-2.0，见 [LICENSE](LICENSE)。实现、测试和文档由 AI 工具辅助生成；贡献者应审阅协议行为、边界和参考合规性。
