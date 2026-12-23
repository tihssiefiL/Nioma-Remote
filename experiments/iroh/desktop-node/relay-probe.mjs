import * as iroh from '@number0/iroh'
const builder = iroh.Endpoint.builder()
iroh.presetN0(builder)
builder.alpns([Buffer.from('nioma/remote/1')])
const ep = await builder.bind()
console.log('endpoint', ep.id().toString())
const keys = Object.getOwnPropertyNames(Object.getPrototypeOf(ep))
console.log('relay-related api:', keys.filter(k => /relay|online|net/i.test(k)).join(', '))
for (let i = 0; i < 6; i++) {
  await new Promise(r => setTimeout(r, 1500))
  const status = await ep.homeRelayStatus()
  if (status?.length) { console.log('homeRelayStatus', JSON.stringify(status)); break }
  if (i === 5) console.log('homeRelayStatus still empty after 9s')
}
console.log('addr', ep.addr().toString().slice(0, 400))
process.exit(0)
