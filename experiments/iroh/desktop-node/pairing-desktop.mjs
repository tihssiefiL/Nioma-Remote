// 配对与身份闭环验证（P1 第二轮）：
// - 桌面身份（Endpoint 密钥）持久化在 --state 目录（文件 0600）。
// - 生成短时一次性配对码；手机凭码发起配对请求；桌面在 stdin 输入 y 显式确认后才登记设备。
// - 已登记设备可调用 hello/ping；未登记设备只能 pair/request 与 pair/status。
// - stdin: y=批准当前待确认请求 n=拒绝 code=新配对码 devices=列出设备 revoke <id>=解除绑定 quit=退出
// 用法：node pairing-desktop.mjs [--lan] [--relay <url>] [--state <dir>] [--name <desktop>] [--auto-approve]
import { randomBytes, randomInt } from 'node:crypto'
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import {
  Endpoint, EndpointTicket, RelayMode, presetMinimal, presetN0,
} from '@number0/iroh'
import { ALPN, describePaths, serve } from './rpc.mjs'

const args = process.argv.slice(2)
function option(name, fallback) {
  const index = args.indexOf(name)
  return index >= 0 ? args[index + 1] : fallback
}
const stateDir = option('--state', '/tmp/iroh-pair-state')
const relayUrl = option('--relay')
const lan = args.includes('--lan')
const autoApprove = args.includes('--auto-approve')

mkdirSync(stateDir, { recursive: true })
const statePath = join(stateDir, 'desktop.json')
const state = existsSync(statePath)
  ? JSON.parse(readFileSync(statePath, 'utf8'))
  : { secretKey: randomBytes(32).toString('hex'), devices: [] }
state.devices ??= []
function saveState() { writeFileSync(statePath, JSON.stringify(state, null, 2), { mode: 0o600 }) }
saveState()

const builder = Endpoint.builder()
if (relayUrl) {
  presetMinimal(builder)
  builder.relayMode(RelayMode.customFromUrls([relayUrl]))
} else if (lan) {
  presetMinimal(builder)
} else {
  presetN0(builder)
}
builder.secretKey(Buffer.from(state.secretKey, 'hex'))
builder.alpns([ALPN])
const endpoint = await builder.bind()
const endpointId = endpoint.id().toString()
const ticket = EndpointTicket.fromAddr(endpoint.addr()).toString()

const emit = (type, payload = {}) => console.log(`EVENT ${JSON.stringify({ type, ...payload })}`)
const registered = (deviceId) => state.devices.some((device) => device.id === deviceId)

/** 当前有效的配对会话：一次性配对码 5 分钟有效。 */
let pairing
function newPairing() {
  pairing = {
    code: String(randomInt(0, 1_000_000)).padStart(6, '0'),
    sessionId: randomBytes(8).toString('hex'),
    expiresAt: Date.now() + 5 * 60 * 1000,
    attempts: 0,
  }
  emit('pairing_code', { code: pairing.code, sessionId: pairing.sessionId, expiresAt: pairing.expiresAt })
  return pairing
}

/** 待桌面确认的配对请求：requestId → 请求记录。 */
const pending = new Map()
/** deviceId → 该设备现有连接（撤销时全部断开）。 */
const connections = new Map()

function approve(requestId) {
  const entry = pending.get(requestId)
  if (!entry || entry.status !== 'pending' || Date.now() > entry.expiresAt) {
    emit('pair_approve_failed', { requestId })
    return
  }
  entry.status = 'approved'
  state.devices.push({ id: entry.deviceId, name: entry.name, pairedAt: Date.now() })
  saveState()
  emit('pair_approved', { requestId, deviceId: entry.deviceId, name: entry.name })
}

function deny(requestId) {
  const entry = pending.get(requestId)
  if (entry) entry.status = 'denied'
  emit('pair_denied', { requestId })
}

function revoke(deviceId) {
  state.devices = state.devices.filter((device) => device.id !== deviceId)
  saveState()
  const owned = connections.get(deviceId)
  if (owned) {
    for (const conn of owned) {
      try { conn.close(1n, new TextEncoder().encode('revoked')) } catch { /* 已关闭 */ }
    }
    connections.delete(deviceId)
  }
  emit('revoked', { deviceId })
}

function firstPending() {
  const now = Date.now()
  for (const entry of pending.values()) {
    if (entry.status === 'pending' && entry.expiresAt <= now) entry.status = 'expired'
  }
  return [...pending.values()].find((entry) => entry.status === 'pending')
}

async function handleRequest(conn, call) {
  const deviceId = conn.remoteId().toString()

  // pair/status 对已登记与未登记设备都开放（批准后设备立即变为已登记，轮询仍要能拿到结果）。
  if (call.method === 'pair/status') {
    const entry = pending.get(call.params?.requestId)
    if (!entry) return { ok: true, result: { status: 'expired' } }
    if (entry.status === 'pending' && Date.now() > entry.expiresAt) entry.status = 'expired'
    if (entry.status === 'approved') {
      return { ok: true, result: { status: 'approved', device: { id: entry.deviceId, name: entry.name } } }
    }
    return { ok: true, result: { status: entry.status === 'pending' ? 'pending' : 'expired' } }
  }

  // 未登记设备：只允许配对相关方法。
  if (!registered(deviceId)) {
    if (call.method === 'pair/request') {
      const params = call.params ?? {}
      if (!pairing || pairing.code !== params.code || Date.now() > pairing.expiresAt) {
        return { ok: false, error: { code: 'REMOTE_PAIRING_INVALID', message: '配对码无效或已过期' } }
      }
      pairing.attempts += 1
      if (pairing.attempts > 5) {
        return { ok: false, error: { code: 'REMOTE_PAIRING_LOCKED', message: '配对尝试过多' } }
      }
      const requestId = randomBytes(6).toString('hex')
      pending.set(requestId, {
        requestId,
        deviceId,
        name: String(params.name ?? '未命名设备'),
        sessionId: pairing.sessionId,
        createdAt: Date.now(),
        expiresAt: Date.now() + 2 * 60 * 1000,
        status: 'pending',
      })
      emit('pair_request', { requestId, deviceId, name: String(params.name ?? '未命名设备') })
      if (autoApprove) setTimeout(() => approve(requestId), 1000)
      return { ok: true, result: { requestId, status: 'pending_confirmation' } }
    }
    return { ok: false, error: { code: 'REMOTE_DEVICE_UNKNOWN', message: '设备未配对或已撤销' } }
  }

  switch (call.method) {
    case 'hello':
      return { ok: true, result: { protocolVersion: 1, methods: ['hello', 'ping', 'pair/request', 'pair/status'], desktopId: endpointId } }
    case 'ping':
      return { ok: true, result: { pong: call.params?.text ?? '', from: endpointId } }
    default:
      return { ok: false, error: { code: 'REMOTE_METHOD_UNKNOWN', message: `unknown ${call.method}` } }
  }
}

/** 已登记设备建立的连接：收到 hello 等请求时再次校验登记状态（撤销后的旧连接不可继续用）。 */
async function handleConnection(conn) {
  const deviceId = conn.remoteId().toString()
  if (!connections.has(deviceId)) connections.set(deviceId, new Set())
  connections.get(deviceId).add(conn)
  emit('connection', { deviceId, registered: registered(deviceId), paths: describePaths(conn) })
  conn.closed().then((reason) => {
    connections.get(deviceId)?.delete(conn)
    emit('connection_closed', { deviceId, reason })
  }).catch(() => {})
  await serve(conn, (call) => handleRequest(conn, call))
}

const line = createInterface({ input: process.stdin, terminal: false })
line.on('line', (raw) => {
  const text = raw.trim()
  if (text === 'y') {
    const entry = firstPending()
    if (entry) approve(entry.requestId)
    else console.log('[desktop] 没有待确认的配对请求')
  } else if (text === 'n') {
    const entry = firstPending()
    if (entry) deny(entry.requestId)
  } else if (text === 'code') {
    newPairing()
  } else if (text === 'devices') {
    emit('devices', { devices: state.devices })
  } else if (text.startsWith('revoke ')) {
    revoke(text.slice('revoke '.length).trim())
  } else if (text === 'quit') {
    process.exit(0)
  }
})

newPairing()
console.log(`[desktop] id=${endpointId} bound=${JSON.stringify(endpoint.boundSockets())}`)
console.log(`READY ${JSON.stringify({ id: endpointId, ticket, code: pairing.code, sessionId: pairing.sessionId })}`)

for (;;) {
  const incoming = await endpoint.acceptNext()
  if (!incoming) break
  const accepting = await incoming.accept()
  const conn = await accepting.connect().catch((error) => {
    console.log(`[desktop] accept failed: ${error}`)
    return null
  })
  if (!conn) continue
  void handleConnection(conn)
}
