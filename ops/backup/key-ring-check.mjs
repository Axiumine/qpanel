#!/usr/bin/env node
// key-ring-check.mjs — proves a backed-up master key ring, with nothing but Node.
//
//   key-ring-check.mjs ring                 < key-ring.json         validates the ring and prints its versions
//   key-ring-check.mjs secrets <rows-file>  < key-ring.json         decrypts every row of the file with the ring
//
// The rows file has one `secret` row per line, seven fields separated by single spaces:
//   id purpose key_version iv ciphertext auth_tag wrapped_dek        (the four binary ones in hex)
// It holds ciphertext and wrapped data keys only, which are useless without the ring.
//
// ⚠️ This is an independent reading of the stored format (ADR-007, qpanel-common `secretCipher.mts`), on purpose: a
// recovery that depends on the application code is not a recovery. The format is permanent, and the known-answer
// test of qpanel-common and `scripts/restore-drill-selftest.sh` both pin this file to the same vectors.
// ⚠️ It prints counts, key versions and row ids. Never a key, never a plaintext, and a failure says which row and
// nothing about why: GCM does not tell the causes apart either.
import { createDecipheriv } from 'node:crypto'
import { readFileSync } from 'node:fs'

const FORMAT_TAG = 'qpanel-secret-v1'
const KEY_LENGTH = 32
const IV_LENGTH = 12
const TAG_LENGTH = 16
const WRAPPED_DEK_LENGTH = IV_LENGTH + KEY_LENGTH + TAG_LENGTH
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/
// `<table>.<column>`. Not the list of today's purposes: the AAD binds a row to its purpose, so a wrong one fails to
// decrypt anyway, and a purpose added later must not break the drill.
const PURPOSE = /^[a-z][a-z0-9_]*\.[a-z][a-z0-9_]*$/

class CheckError extends Error {}

function fail(message) {
  throw new CheckError(message)
}

/** The ring of qpanel-common's `parseMasterKeyRing`: `{ current, keys: { "<version>": "<base64>" } }`, 32-byte keys. */
function parseRing(text) {
  let data
  try {
    data = JSON.parse(text)
  } catch {
    fail('the key ring is not valid JSON')
  }
  if (typeof data !== 'object' || data === null || Array.isArray(data)) fail('the key ring is not a JSON object')
  const { current, keys } = data
  if (!Number.isSafeInteger(current) || current < 1) fail('the key ring has no valid "current" version')
  if (typeof keys !== 'object' || keys === null || Array.isArray(keys)) fail('the key ring has no "keys" object')
  const ring = new Map()
  for (const [name, value] of Object.entries(keys)) {
    if (!/^[1-9][0-9]*$/.test(name)) fail('a key version is not a positive integer')
    if (typeof value !== 'string') fail(`key version ${name} is not a base64 string`)
    const key = Buffer.from(value, 'base64')
    if (key.toString('base64') !== value) fail(`key version ${name} is not canonical base64`)
    if (key.length !== KEY_LENGTH) fail(`key version ${name} is not ${String(KEY_LENGTH)} bytes`)
    ring.set(Number(name), key)
  }
  if (!ring.has(current)) fail('the key ring has no key for its "current" version')
  return { current, keys: ring }
}

function open(key, iv, aad, ciphertext, tag) {
  const decipher = createDecipheriv('aes-256-gcm', key, iv, { authTagLength: TAG_LENGTH })
  decipher.setAAD(aad)
  decipher.setAuthTag(tag)
  const head = decipher.update(ciphertext)
  try {
    return Buffer.concat([head, decipher.final()])
  } finally {
    head.fill(0)
  }
}

/** True when the row opens: the data key unwraps under its key version, then the value opens under the data key. */
function rowOpens(ring, row) {
  const kek = ring.keys.get(row.keyVersion)
  if (kek === undefined || row.wrappedDek.length !== WRAPPED_DEK_LENGTH) return false
  if (row.iv.length !== IV_LENGTH || row.authTag.length !== TAG_LENGTH) return false
  let dek
  let value
  // No `return` inside the `try`: V8 then counts an unreachable block before `finally`, which no test can cover (ADR-094).
  let opens = true
  try {
    dek = open(
      kek,
      row.wrappedDek.subarray(0, IV_LENGTH),
      Buffer.from(JSON.stringify([FORMAT_TAG, 'dek', row.id, row.purpose, row.keyVersion])),
      row.wrappedDek.subarray(IV_LENGTH, IV_LENGTH + KEY_LENGTH),
      row.wrappedDek.subarray(IV_LENGTH + KEY_LENGTH)
    )
    value = open(dek, row.iv, Buffer.from(JSON.stringify([FORMAT_TAG, 'value', row.id, row.purpose])), row.ciphertext, row.authTag)
  } catch {
    opens = false
  } finally {
    dek?.fill(0)
    value?.fill(0)
  }
  return opens
}

function parseRows(text) {
  const rows = []
  for (const line of text.split('\n')) {
    if (line === '') continue
    const fields = line.split(' ')
    if (fields.length !== 7) fail('a row does not have seven fields')
    const [id, purpose, version, iv, ciphertext, authTag, wrappedDek] = fields
    if (!UUID.test(id)) fail('a row id is not a canonical UUID')
    if (!PURPOSE.test(purpose)) fail('a row purpose is not of the form table.column')
    if (!/^[1-9][0-9]*$/.test(version)) fail('a row key version is not a positive integer')
    for (const hex of [iv, ciphertext, authTag, wrappedDek]) {
      if (!/^([0-9a-f]{2})+$/.test(hex)) fail('a row has a field that is not hex')
    }
    rows.push({
      id,
      purpose,
      keyVersion: Number(version),
      iv: Buffer.from(iv, 'hex'),
      ciphertext: Buffer.from(ciphertext, 'hex'),
      authTag: Buffer.from(authTag, 'hex'),
      wrappedDek: Buffer.from(wrappedDek, 'hex')
    })
  }
  return rows
}

function main(argv) {
  const [command, rowsFile, ...rest] = argv
  if (rest.length > 0 || (command !== 'ring' && command !== 'secrets') || (command === 'ring') !== (rowsFile === undefined)) {
    fail('usage: key-ring-check.mjs ring | secrets <rows-file>, the key ring on standard input')
  }
  const ring = parseRing(readFileSync(0, 'utf8'))
  const versions = [...ring.keys.keys()].sort((a, b) => a - b)
  if (command === 'ring') {
    console.log(`key ring ok: versions ${versions.join(',')}, current ${String(ring.current)}`)
    return
  }
  const rows = parseRows(readFileSync(rowsFile, 'utf8'))
  if (rows.length === 0) fail('the rows file has no row')
  const failed = rows.filter((row) => !rowOpens(ring, row))
  if (failed.length > 0) {
    for (const row of failed) console.error(`row ${row.id} (key version ${String(row.keyVersion)}) did not decrypt`)
    fail(`${String(failed.length)} of ${String(rows.length)} secret(s) did not decrypt with this key ring`)
  }
  const used = [...new Set(rows.map((row) => row.keyVersion))].sort((a, b) => a - b)
  console.log(`decryption ok: ${String(rows.length)} secret(s), key versions ${used.join(',')}`)
}

try {
  main(process.argv.slice(2))
} catch (error) {
  // Only this file's own messages are printed: any other error (a read, a Node internal) is named by its class.
  console.error(`key-ring-check: ${error instanceof CheckError ? error.message : 'unexpected failure'}`)
  process.exitCode = 1
}
