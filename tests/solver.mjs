/**
 * Solver of tests/solver.sh: it answers over TLS to the one question that the
 * command asks. "docker kill -s USR1" makes it speak another version.
 */
import { readFileSync } from 'node:fs'
import { createServer } from 'node:https'

const key = readFileSync('/solver/key', 'utf8')
const certificate = { key: readFileSync('/solver/key.pem'), cert: readFileSync('/solver/cert.pem') }
let version = '1.0'
process.on('SIGUSR1', () => (version = '9.0'))

createServer(certificate, (request, response) => {
  const isKnown = request.headers.authorization === `Bearer ${key}`
  const limits = {
    calculationSeconds: 600,
    repairMilliseconds: 3000,
    requestBytes: 5_000_000,
    decompressedBytes: 20_000_000,
    sessions: 5000,
    teachers: 1000,
    groups: 2000,
    profiles: 5000,
    rooms: 1000,
    keptCalculations: 5,
  }
  const capabilities = {
    engineVersion: '0.1.0',
    protocolVersions: [version],
    kinds: ['timetable'],
    preferences: [{ code: 'profile_gaps', weight: 10 }],
    limits,
  }
  console.log(request.url, isKnown)
  response.writeHead(isKnown ? 200 : 401, { 'content-type': 'application/json' })
  response.end(JSON.stringify(isKnown ? capabilities : { code: 'unauthorized' }))
}).listen(8443)
