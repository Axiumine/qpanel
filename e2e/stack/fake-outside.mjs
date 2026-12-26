// Preloaded (`node --import`) into the processes that call outside: the domain service (up.sh) and the domain reminder
// command it runs (mail-sink.mjs). The stack has no network, so those calls end here: a mail (SocketLabs) is sent on, as it is,
// to the stack's mail server on 127.0.0.1:8025 (mail-sink.mjs); the place search (Nominatim) answers from the list below.
const PLACES = [
  { display_name: 'Falkenstein, Vogtlandkreis, Saxony, Germany', lat: '50.4777', lon: '12.3649' },
  { display_name: 'Helsinki, Uusimaa, Finland', lat: '60.1699', lon: '24.9384' },
  { display_name: 'Milan, Lombardy, Italy', lat: '45.4642', lon: '9.1900' }
]

const realFetch = globalThis.fetch
const json = (body) => new Response(JSON.stringify(body), { status: 200, headers: { 'content-type': 'application/json' } })

globalThis.fetch = async (input, init) => {
  const url = new URL(input instanceof Request ? input.url : input)

  if (url.host === 'inject.socketlabs.com') return realFetch(`http://127.0.0.1:8025${url.pathname}`, init)

  if (url.host === 'nominatim.openstreetmap.org') {
    const query = (url.searchParams.get('q') ?? '').toLowerCase()
    return json(PLACES.filter((place) => place.display_name.toLowerCase().includes(query)))
  }

  return realFetch(input, init)
}
