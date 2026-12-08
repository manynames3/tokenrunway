// TokenRunway relay: carries the Mac's limit readings to the watch.
//
// The Mac holds a random 256-bit token and PUTs its latest snapshot under it,
// and the watch GETs it with the same token. To get the token onto the watch, the
// Mac registers a short-lived 8-digit pairing code, which the watch trades for
// the token once. KV holds only a hash of each token as the key.
//
//   POST /pair      Bearer <token>, {"code":"12345678"}  -> 204   (code lives 10 min)
//   POST /claim     {"code":"12345678"}                  -> {"token": "..."} once
//   PUT  /snapshot  Bearer <token>, JSON body            -> 204
//   GET  /snapshot  Bearer <token>                       -> the JSON, or 404

const TOKEN = /^[0-9a-f]{64}$/
const CODE = /^[0-9]{8}$/
const MAX_SNAPSHOT = 16 * 1024

const json = (body, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json', 'cache-control': 'no-store' },
  })

const bearer = (req) => {
  const t = (req.headers.get('authorization') || '').replace(/^Bearer /, '')
  return TOKEN.test(t) ? t : null
}

const hash = async (s) => {
  const d = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(s))
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, '0')).join('')
}

const body = async (req) => {
  const text = await req.text()
  if (text.length > MAX_SNAPSHOT) return null
  try {
    return JSON.parse(text)
  } catch {
    return null
  }
}

export async function handle(req, env) {
  const { pathname } = new URL(req.url)
  const route = `${req.method} ${pathname}`

  if (route === 'POST /pair') {
    const token = bearer(req)
    const b = await body(req)
    if (!token || !b || !CODE.test(b.code)) return json({ error: 'bad request' }, 400)
    await env.RELAY.put(`code:${b.code}`, token, { expirationTtl: 600 })
    return new Response(null, { status: 204 })
  }

  if (route === 'POST /claim') {
    const b = await body(req)
    if (!b || !CODE.test(b.code)) return json({ error: 'bad request' }, 400)
    const token = await env.RELAY.get(`code:${b.code}`)
    if (!token) return json({ error: 'unknown or expired code' }, 404)
    await env.RELAY.delete(`code:${b.code}`)
    return json({ token })
  }

  if (pathname === '/snapshot') {
    const token = bearer(req)
    if (!token) return json({ error: 'unauthorized' }, 401)
    const key = `snap:${await hash(token)}`
    if (req.method === 'PUT') {
      const b = await body(req)
      if (!b || typeof b !== 'object') return json({ error: 'bad snapshot' }, 400)
      // a snapshot nobody refreshes for a week is dropped
      await env.RELAY.put(key, JSON.stringify(b), { expirationTtl: 7 * 86400 })
      return new Response(null, { status: 204 })
    }
    if (req.method === 'GET') {
      const snap = await env.RELAY.get(key)
      return snap
        ? new Response(snap, {
            headers: { 'content-type': 'application/json', 'cache-control': 'no-store' },
          })
        : json({ error: 'no snapshot yet' }, 404)
    }
  }

  return json({ error: 'not found' }, 404)
}

export default { fetch: handle }
