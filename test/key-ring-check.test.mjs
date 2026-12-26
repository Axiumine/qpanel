// ops/backup/key-ring-check.mjs, run as the drill and the backup run it: the ring on standard input, the answer on the two
// outputs and the exit status. `gates.yml` runs this with Node's runner and asks 100% of lines, branches and functions; Node
// counts the script's own process too (NODE_V8_COVERAGE is inherited).
//
// Every key, plaintext and row here is made up for the run. The rows are written in the format of ADR-007, the one the script
// reads; `scripts/restore-drill-selftest.sh` pins that format to fixed vectors.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { createCipheriv, randomBytes, randomUUID } from 'node:crypto'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { after, describe, it } from 'node:test'
import { fileURLToPath } from 'node:url'

const SCRIPT = fileURLToPath(new URL('../ops/backup/key-ring-check.mjs', import.meta.url))
const FOLDER = mkdtempSync(join(tmpdir(), 'key-ring-check-'))
const PURPOSE = 'db_account.password'
const PLAINTEXT = `plaintext-${randomBytes(12).toString('hex')}`

const KEYS = { 1: randomBytes(32), 2: randomBytes(32), 10: randomBytes(32) }
const base64 = (version) => KEYS[version].toString('base64')
const ringText = (current, versions) =>
  JSON.stringify({ current, keys: Object.fromEntries(versions.map((version) => [String(version), base64(version)])) })
const RING = ringText(2, [10, 2, 1])

after(() => rmSync(FOLDER, { recursive: true, force: true }))

function seal(key, aad, plaintext) {
  const iv = randomBytes(12)
  const cipher = createCipheriv('aes-256-gcm', key, iv, { authTagLength: 16 })
  cipher.setAAD(Buffer.from(JSON.stringify(aad)))
  const ciphertext = Buffer.concat([cipher.update(plaintext), cipher.final()])

  return { iv, ciphertext, authTag: cipher.getAuthTag() }
}

/** One `secret` row as the drill writes it: a data key of its own, wrapped with the ring's key of this version. */
function secretRow(keyVersion) {
  const id = randomUUID()
  const dek = randomBytes(32)
  const wrapped = seal(KEYS[keyVersion], ['qpanel-secret-v1', 'dek', id, PURPOSE, keyVersion], dek)
  const value = seal(dek, ['qpanel-secret-v1', 'value', id, PURPOSE], PLAINTEXT)

  return {
    id,
    purpose: PURPOSE,
    version: String(keyVersion),
    iv: value.iv.toString('hex'),
    ciphertext: value.ciphertext.toString('hex'),
    authTag: value.authTag.toString('hex'),
    wrappedDek: Buffer.concat([wrapped.iv, wrapped.ciphertext, wrapped.authTag]).toString('hex')
  }
}

const line = (row) => [row.id, row.purpose, row.version, row.iv, row.ciphertext, row.authTag, row.wrappedDek].join(' ')

let files = 0
function rowsFile(...lines) {
  files += 1
  const path = join(FOLDER, `rows-${String(files)}`)
  writeFileSync(path, lines.map((text) => `${text}\n`).join(''))

  return path
}

/** Runs the script, and holds every run to the rule of the file: no key and no plaintext on either output. */
function check(ring, ...args) {
  const { status, stdout, stderr } = spawnSync(process.execPath, [SCRIPT, ...args], { input: ring, encoding: 'utf8' })

  for (const secret of [PLAINTEXT, ...Object.keys(KEYS).map(base64)]) {
    assert.ok(!`${stdout}${stderr}`.includes(secret), 'a key or a plaintext was printed')
  }

  return { status, stdout, stderr }
}

const refused = (message) => ({ status: 1, stdout: '', stderr: `key-ring-check: ${message}\n` })

/** The last hex digit changed. */
const flipped = (hex) => `${hex.slice(0, -1)}${hex.endsWith('0') ? '1' : '0'}`

describe('key-ring-check.mjs ring', () => {
  it('names the versions of a valid ring, in number order, and the current one', () => {
    assert.deepEqual(check(RING, 'ring'), { status: 0, stdout: 'key ring ok: versions 1,2,10, current 2\n', stderr: '' })
  })

  const key = base64(1)
  const rings = [
    ['is not JSON', `{ "current": 1, "keys": { "1": "${key}" `, 'the key ring is not valid JSON'],
    ['is a number', '1', 'the key ring is not a JSON object'],
    ['is null', 'null', 'the key ring is not a JSON object'],
    ['is a list', `["${key}"]`, 'the key ring is not a JSON object'],
    ['has no current version', `{ "keys": { "1": "${key}" } }`, 'the key ring has no valid "current" version'],
    ['has a current version of 0', `{ "current": 0, "keys": {} }`, 'the key ring has no valid "current" version'],
    ['has no keys', '{ "current": 1 }', 'the key ring has no "keys" object'],
    ['has null keys', '{ "current": 1, "keys": null }', 'the key ring has no "keys" object'],
    ['has a list of keys', `{ "current": 1, "keys": ["${key}"] }`, 'the key ring has no "keys" object'],
    ['has a version 01', `{ "current": 1, "keys": { "01": "${key}" } }`, 'a key version is not a positive integer'],
    ['has a key that is no text', '{ "current": 1, "keys": { "1": 5 } }', 'key version 1 is not a base64 string'],
    ['has base64 without its padding', `{ "current": 1, "keys": { "1": "${key.slice(0, -1)}" } }`, 'key version 1 is not canonical base64'],
    ['has a short key', '{ "current": 1, "keys": { "1": "AQEB" } }', 'key version 1 is not 32 bytes'],
    ['lacks the current key', `{ "current": 2, "keys": { "1": "${key}" } }`, 'the key ring has no key for its "current" version']
  ]

  for (const [label, ring, message] of rings) {
    it(`refuses a ring that ${label}`, () => {
      assert.deepEqual(check(ring, 'ring'), refused(message))
    })
  }
})

describe('key-ring-check.mjs secrets', () => {
  it('decrypts every row, past empty lines, and counts them and their key versions', () => {
    const rows = rowsFile(line(secretRow(2)), '', line(secretRow(1)), line(secretRow(2)))

    assert.deepEqual(check(RING, 'secrets', rows), {
      status: 0,
      stdout: 'decryption ok: 3 secret(s), key versions 1,2\n',
      stderr: ''
    })
  })

  const changes = [
    ['a key version the ring does not hold', () => ({ version: '3' })],
    ['another key version', () => ({ version: '1' })],
    ['a short wrapped data key', (row) => ({ wrappedDek: row.wrappedDek.slice(2) })],
    ['a short IV', (row) => ({ iv: row.iv.slice(2) })],
    ['a short tag', (row) => ({ authTag: row.authTag.slice(0, 16) })],
    ['a changed data key', (row) => ({ wrappedDek: flipped(row.wrappedDek) })],
    ['a changed ciphertext', (row) => ({ ciphertext: flipped(row.ciphertext) })],
    ["another row's id", () => ({ id: randomUUID() })],
    ['another purpose', () => ({ purpose: 'app_database_user.password' })]
  ]

  for (const [label, change] of changes) {
    it(`names the row that does not open, by id and key version: ${label}`, () => {
      const good = secretRow(2)
      const row = secretRow(2)
      const bad = { ...row, ...change(row) }

      assert.deepEqual(check(RING, 'secrets', rowsFile(line(good), line(bad))), {
        status: 1,
        stdout: '',
        stderr:
          `row ${bad.id} (key version ${bad.version}) did not decrypt\n` +
          'key-ring-check: 1 of 2 secret(s) did not decrypt with this key ring\n'
      })
    })
  }

  const whole = secretRow(2)
  const malformed = [
    ['has six fields', line(whole).split(' ').slice(1).join(' '), 'a row does not have seven fields'],
    ['has an id that is no UUID', line({ ...whole, id: 'x' }), 'a row id is not a canonical UUID'],
    ['has a purpose with no table', line({ ...whole, purpose: 'password' }), 'a row purpose is not of the form table.column'],
    ['has a key version of 0', line({ ...whole, version: '0' }), 'a row key version is not a positive integer'],
    ['has a field that is not hex', line({ ...whole, ciphertext: 'zz' }), 'a row has a field that is not hex']
  ]

  for (const [label, text, message] of malformed) {
    it(`refuses a rows file whose row ${label}`, () => {
      assert.deepEqual(check(RING, 'secrets', rowsFile(text)), refused(message))
    })
  }

  it('refuses a rows file with no row: it proves nothing', () => {
    assert.deepEqual(check(RING, 'secrets', rowsFile('')), refused('the rows file has no row'))
  })

  it('says no more than "unexpected failure" of an error that is not its own, such as a missing file', () => {
    assert.deepEqual(check(RING, 'secrets', join(FOLDER, 'missing')), refused('unexpected failure'))
  })
})

describe('key-ring-check.mjs, called wrongly', () => {
  const calls = [
    ['with no command', []],
    ['with an unknown command', ['rings']],
    ['with a rows file for ring', ['ring', 'rows']],
    ['with no rows file for secrets', ['secrets']],
    ['with an argument too many', ['secrets', 'rows', 'more']]
  ]

  for (const [label, args] of calls) {
    it(`prints the usage ${label}`, () => {
      assert.deepEqual(check(RING, ...args), refused('usage: key-ring-check.mjs ring | secrets <rows-file>, the key ring on standard input'))
    })
  }
})
