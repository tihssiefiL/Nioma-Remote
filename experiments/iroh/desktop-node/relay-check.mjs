// 验证"私有中继显式配置、不回落公共中继"：先用 n0 预设（含公共中继 + 发现），再用自定义 relayMode 覆盖。
// 用法：node relay-check.mjs [custom relay url]
import { Endpoint, RelayMode, presetN0 } from '@number0/iroh'

const relayUrl = process.argv[2] ?? 'https://relay.example.invalid./'
const builder = Endpoint.builder()
presetN0(builder)
builder.relayMode(RelayMode.customFromUrls([relayUrl]))
builder.alpns([new TextEncoder().encode('nioma/remote/1')])
const endpoint = await builder.bind()
console.log(`[relay] custom=${relayUrl}`)
await new Promise(resolve => setTimeout(resolve, 6000))
console.log(`[relay] homeRelayStatus=${JSON.stringify(endpoint.homeRelayStatus())}`)
// 确认 n0 公共中继是否出现：显式覆盖后不应该出现。
const urls = endpoint.homeRelayStatus().map(item => item.url)
const usesPublic = urls.some(url => url.includes('relay.n0.iroh.link'))
console.log(`[relay] usesPublicN0Relay=${usesPublic}`)
await endpoint.close()
process.exit(usesPublic ? 1 : 0)
