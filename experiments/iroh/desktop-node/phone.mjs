// 客户端模拟（手机端）：凭桌面给出的 ticket 连接并调用 hello/ping。
// 用法：node phone.mjs <ticket> [--lan] [--bad-id]
//   --lan     presetMinimal（无中继、无发现）
//   --bad-id  把 ticket 的 EndpointId 换成别的，验证连接被拒绝
import {
  Endpoint, EndpointAddr, EndpointId, EndpointTicket, RelayMode, presetMinimal, presetN0,
} from '@number0/iroh'
import { ALPN, describePaths, request } from './rpc.mjs'

const ticketText = process.argv[2]
const lan = process.argv.includes('--lan')
const badId = process.argv.includes('--bad-id')
const relayOnly = process.argv.includes('--relay-only')
const relayArg = process.argv.indexOf('--relay')
const relayUrl = relayArg >= 0 ? process.argv[relayArg + 1] : undefined
if (!ticketText) {
  console.error('usage: node phone.mjs <ticket> [--lan] [--bad-id]')
  process.exit(2)
}

const ticket = EndpointTicket.fromString(ticketText)
const target = ticket.endpointAddr()
const expectedId = target.id().toString()

const builder = Endpoint.builder()
if (relayUrl) {
  presetMinimal(builder)
  builder.relayMode(RelayMode.customFromUrls([relayUrl]))
} else if (lan) presetMinimal(builder)
else presetN0(builder)
builder.alpns([ALPN])
const endpoint = await builder.bind()
console.log(`[phone] id=${endpoint.id().toString()} mode=${lan ? 'lan' : 'n0'}`)
console.log(`[phone] target id=${expectedId} direct=${JSON.stringify(target.directAddresses())} relay=${target.relayUrl() ?? 'none'}`)

let wrongId
if (badId) {
  const other = Endpoint.builder()
  presetMinimal(other)
  const otherEndpoint = await other.bind()
  wrongId = otherEndpoint.id()
  await otherEndpoint.close()
}
const addr = badId
  ? new EndpointAddr(wrongId, target.relayUrl(), target.directAddresses())
  : relayOnly
    ? new EndpointAddr(target.id(), target.relayUrl(), [])
    : target

try {
  const conn = await endpoint.connect(addr, ALPN)
  const remoteId = conn.remoteId().toString()
  console.log(`[phone] connected remote=${remoteId} match=${remoteId === expectedId}`)
  console.log(`[phone] paths=${JSON.stringify(describePaths(conn))}`)
  const hello = await request(conn, 'hello')
  console.log(`[phone] hello=${JSON.stringify(hello)}`)
  const ping = await request(conn, 'ping', { text: '来自手机的实验请求' })
  console.log(`[phone] ping=${JSON.stringify(ping)}`)
  await conn.close(0n, new TextEncoder().encode('done'))
} catch (error) {
  console.log(`[phone] connect failed: ${error}`)
  process.exitCode = 1
} finally {
  await endpoint.close()
}
