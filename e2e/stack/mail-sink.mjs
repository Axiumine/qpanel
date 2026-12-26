// The stack's mail server, in a container of its own beside the services (up.sh). It stands in for SocketLabs: the
// processes that send mail post to it over HTTP (fake-outside.mjs points them here), it takes only the server id and key
// the stack was configured with, keeps each mail and serves them to the specs.
//
// It also plays the timer of the domain reminder: a spec asks, and the command the systemd unit runs
// (ops/deploy/systemd/qpanel-domain-reminders@.service) runs as a process of its own, with this container's environment,
// which is the unit's: PostgreSQL and mail, no Redis and no key.
import { spawn } from 'node:child_process'
import { createServer } from 'node:http'
import { text } from 'node:stream/consumers'

const RESOURCE = '/app/BEs/qpanel-admin-authenticated-resource'
const mails = []

/** What SocketLabs' Injection API answers: its verdict is `ErrorCode`, on a 200. */
const receive = ({ serverId, apiKey, messages }) => {
  if (String(serverId) !== process.env.SOCKETLABS_SERVER_ID || apiKey !== process.env.SOCKETLABS_SERVER_APIKEY) {
    return { ErrorCode: 'InvalidAuthentication' }
  }

  for (const { to, from, subject, textBody } of messages) {
    mails.push({ to: to[0].emailAddress, from: from.emailAddress, subject, text: textBody })
  }

  return { ErrorCode: 'Success', TransactionReceipt: 'e2e', MessageResults: [] }
}

const remind = () =>
  new Promise((resolve, reject) => {
    const command = spawn(
      process.execPath,
      ['--disable-sigusr1', '--import', '/app/e2e/stack/fake-outside.mjs', 'src/cli/domainReminders.mts'],
      { cwd: RESOURCE, stdio: ['ignore', 'pipe', 'pipe'], timeout: 120_000 }
    )
    let output = ''

    for (const stream of [command.stdout, command.stderr]) {
      stream.setEncoding('utf8').on('data', (chunk) => (output += chunk))
    }

    command.on('error', reject)
    command.on('close', (code) => resolve({ code, output }))
  })

const answer = async (request) => {
  if (request.method === 'POST' && request.url === '/api/v1/email') return receive(JSON.parse(await text(request)))
  if (request.method === 'POST' && request.url === '/domain-reminders') return await remind()

  return mails
}

createServer((request, response) => {
  answer(request).then(
    (body) => {
      response.setHeader('content-type', 'application/json')
      response.end(JSON.stringify(body))
    },
    (error) => {
      // Its name only: a mail holds a link that is a credential.
      console.error(`mail sink: ${error.name}`)
      response.statusCode = 500
      response.end()
    }
  )
}).listen(8025, '127.0.0.1')
