// 实验用最小 RPC：一条双向流承载一次 JSON 请求/响应（客户端写完即 finish）。
export const ALPN = new TextEncoder().encode('nioma/remote/1')
export const PROTOCOL_VERSION = 1

const encoder = new TextEncoder()
const decoder = new TextDecoder()

export async function writeJson(send, value) {
  await send.writeAll(encoder.encode(JSON.stringify(value)))
  await send.finish()
}

export async function readJson(recv, limit = 1 << 20) {
  const bytes = await recv.readToEnd(limit)
  return JSON.parse(decoder.decode(bytes))
}

/** 客户端：向服务端打开一条双向流并取回响应。 */
export async function request(conn, method, params) {
  const stream = await conn.openBi()
  await writeJson(stream.send, { v: PROTOCOL_VERSION, id: `${Date.now()}-${Math.random()}`, method, params })
  return readJson(stream.recv)
}

/** 服务端：处理一条已建立连接上的所有请求流。 */
export async function serve(conn, handler) {
  for (;;) {
    let stream
    try {
      stream = await conn.acceptBi()
    } catch {
      return
    }
    void (async () => {
      try {
        const call = await readJson(stream.recv)
        const reply = await handler(call)
        await writeJson(stream.send, reply)
      } catch (error) {
        console.log(`[server] stream error: ${error?.stack ?? error}`)
        await stream.send.reset(BigInt(1)).catch(() => {})
      }
    })()
  }
}

export function describePaths(conn) {
  return conn.paths().map(path => ({
    selected: path.isSelected,
    ip: path.isIp,
    relay: path.isRelay,
    remoteAddr: path.remoteAddr,
    rttMs: Math.round(path.rttMs * 10) / 10,
  }))
}
