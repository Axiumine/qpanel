// Preloaded into the domain service by up.sh (`node --import`). The stack has no network, so the two calls that service
// makes to the outside are answered here, in its own process: a mail (SocketLabs) is kept, and served to the specs on
// 127.0.0.1:8025; the place search (Nominatim) answers from the list below.
import { createServer } from 'node:http'

const PLACES = [
  { display_name: 'Falkenstein, Vogtlandkreis, Saxony, Germany', lat: '50.4777', lon: '12.3649' },
  { display_name: 'Helsinki, Uusimaa, Finland', lat: '60.1699', lon: '24.9384' },
  { display_name: 'Milan, Lombardy, Italy', lat: '45.4642', lon: '9.1900' }
]

const mails = []
const realFetch = globalThis.fetch
const json = (body) => new Response(JSON.stringify(body), { status: 200, headers: { 'content-type': 'application/json' } })

globalThis.fetch = async (input, init) => {
  const url = new URL(input instanceof Request ? input.url : input)

  if (url.host === 'inject.socketlabs.com') {
    for (const message of JSON.parse(String(init.body)).messages) {
      mails.push({ to: message.to[0].emailAddress, subject: message.subject, text: message.textBody })
    }
    return json({ ErrorCode: 'Success', TransactionReceipt: 'e2e', MessageResults: [] })
  }

  if (url.host === 'nominatim.openstreetmap.org') {
    const query = (url.searchParams.get('q') ?? '').toLowerCase()
    return json(PLACES.filter((place) => place.display_name.toLowerCase().includes(query)))
  }

  return realFetch(input, init)
}

createServer((_request, response) => {
  response.setHeader('content-type', 'application/json')
  response.end(JSON.stringify(mails))
})
  .listen(8025, '127.0.0.1')
  .unref()
