// Run: node --test relay/
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { handle } from './worker.js'

const kv = () => {
  const m = new Map()
  return {
    get: async (k) => m.get(k) ?? null,
    put: async (k, v) => m.set(k, v),
    delete: async (k) => m.delete(k),
    m,
  }
}
const token = 'a'.repeat(64)
const req = (method, path, { auth, body } = {}) =>
  new Request(`https://relay.test${path}`, {
    method,
    headers: auth ? { authorization: `Bearer ${auth}` } : {},
    body: body === undefined ? undefined : typeof body === 'string' ? body : JSON.stringify(body),
  })

test('pair, claim once, then read the snapshot with the token', async () => {
  const env = { RELAY: kv() }
  assert.equal(
    (await handle(req('POST', '/pair', { auth: token, body: { code: '12345678' } }), env)).status,
    204,
  )
  const claimed = await handle(req('POST', '/claim', { body: { code: '12345678' } }), env)
  assert.deepEqual(await claimed.json(), { token })
  assert.equal(
    (await handle(req('POST', '/claim', { body: { code: '12345678' } }), env)).status,
    404,
  )

  assert.equal((await handle(req('GET', '/snapshot', { auth: token }), env)).status, 404)
  assert.equal(
    (await handle(req('PUT', '/snapshot', { auth: token, body: { v: 1 } }), env)).status,
    204,
  )
  assert.deepEqual(await (await handle(req('GET', '/snapshot', { auth: token }), env)).json(), {
    v: 1,
  })
  // the key is a hash, never the token itself
  assert.ok([...env.RELAY.m.keys()].every((k) => !k.includes(token)))
})

test('rejects bad tokens, codes and oversized snapshots', async () => {
  const env = { RELAY: kv() }
  assert.equal((await handle(req('GET', '/snapshot', { auth: 'short' }), env)).status, 401)
  assert.equal((await handle(req('GET', '/snapshot'), env)).status, 401)
  assert.equal(
    (await handle(req('POST', '/pair', { auth: token, body: { code: '123' } }), env)).status,
    400,
  )
  assert.equal((await handle(req('POST', '/claim', { body: 'not json' }), env)).status, 400)
  const big = JSON.stringify({ x: 'y'.repeat(20000) })
  assert.equal((await handle(req('PUT', '/snapshot', { auth: token, body: big }), env)).status, 400)
  assert.equal((await handle(req('GET', '/nope'), env)).status, 404)
})
