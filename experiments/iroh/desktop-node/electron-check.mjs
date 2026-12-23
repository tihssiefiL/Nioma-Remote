// 验证 @number0/iroh 的 NAPI 预编译二进制能在 Electron 的 Node 运行时加载并工作。
// 运行：ELECTRON_RUN_AS_NODE=1 <Electron> electron-check.mjs
import { Endpoint, presetMinimal } from '@number0/iroh'

const builder = Endpoint.builder()
presetMinimal(builder)
builder.alpns([new TextEncoder().encode('nioma/remote/1')])
const endpoint = await builder.bind()
console.log(JSON.stringify({
  runtime: `electron-node ${process.versions.node}`,
  electron: process.versions.electron,
  binding: (await import('@number0/iroh')).__napiBindingTarget,
  id: endpoint.id().toString(),
  bound: endpoint.boundSockets(),
}))
await endpoint.close()
