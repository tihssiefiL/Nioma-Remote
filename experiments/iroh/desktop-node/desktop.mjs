// 桌面端模拟：打印自己的 EndpointId 与 ticket，接受 ALPN nioma/remote/1 的连接并回答 hello/ping。
// 用法：node desktop.mjs [--lan] [--relay-off]
//   --lan       只用 presetMinimal（无中继、无公共发现，仅直连地址）
//   --relay-off presetN0DisableRelay（有发现地址但不用中继）
import { randomBytes } from 'node:crypto'
import {
  Endpoint, EndpointTicket, RelayMode, presetMinimal, presetN0, presetN0DisableRelay,
} from '@number0/iroh'
import { ALPN, request as _unused, describePaths, serve } from './rpc.mjs'

void _unused

const lan = process.argv.includes('--lan')
const relayOff = process.argv.includes('--relay-off')
const relayArg = process.argv.indexOf('--relay')
const relayUrl = relayArg >= 0 ? process.argv[relayArg + 1] : undefined

const builder = Endpoint.builder()
if (relayUrl) {
  // 显式私有中继：不加载公共发现，只走给定的中继地址，不回落公共中继。
  presetMinimal(builder)
  builder.relayMode(RelayMode.customFromUrls([relayUrl]))
} else if (lan) presetMinimal(builder)
else if (relayOff) presetN0DisableRelay(builder)
else presetN0(builder)
builder.alpns([ALPN])
const endpoint = await builder.bind()
// n0 模式下等首页中继就绪（最多 10 秒），验证无需账号即可连上公共中继。
if (!lan) {
  await Promise.race([endpoint.online(), new Promise(resolve => setTimeout(resolve, 10000))])
}

const id = endpoint.id().toString()
const ticket = EndpointTicket.fromAddr(endpoint.addr()).toString()
const bound = endpoint.boundSockets()
console.log(`[desktop] mode=${relayUrl ? `custom-relay:${relayUrl}` : lan ? 'lan' : relayOff ? 'n0-no-relay' : 'n0'}`)
console.log(`[desktop] id=${id}`)
console.log(`[desktop] bound=${JSON.stringify(bound)}`)
console.log(`[desktop] relay=${JSON.stringify(endpoint.homeRelayStatus())}`)
console.log(`READY ${JSON.stringify({ id, ticket, mode: lan ? 'lan' : relayOff ? 'n0-no-relay' : 'n0', bound })}`)

let connectionSeq = 0

async function handleConnection(conn) {
  const seq = ++connectionSeq
  const remoteId = conn.remoteId().toString()
  console.log(`[desktop] conn#${seq} remote=${remoteId} alpn=${new TextDecoder().decode(conn.alpn())}`)
  await serve(conn, async (call) => {
    const reply = (() => {
      switch (call.method) {
        case 'hello':
          return { ok: true, result: { protocolVersion: 1, methods: ['hello', 'ping'], desktopId: id } }
        case 'ping':
          return { ok: true, result: { pong: call.params?.text ?? '', from: id } }
        default:
          return { ok: false, error: { code: 'REMOTE_METHOD_UNKNOWN', message: `unknown ${call.method}` } }
      }
    })()
    console.log(`[desktop] conn#${seq} ${call.method} ok=${reply.ok}`)
    return reply
  })
}

for (;;) {
  const incoming = await endpoint.acceptNext()
  if (!incoming) break
  const accepting = await incoming.accept()
  console.log(`[desktop] incoming alpn=${new TextDecoder().decode(await accepting.alpn())}`)
  const conn = await accepting.connect().catch((error) => {
    console.log(`[desktop] accept failed: ${error}`)
    return null
  })
  if (!conn) continue
  // 模拟"配对确认"：连接建立后桌面记下对端 id，随后按正常 RPC 处理。
  console.log(`[desktop] paths=${JSON.stringify(describePaths(conn))}`)
  void handleConnection(conn)
}

void randomBytes
