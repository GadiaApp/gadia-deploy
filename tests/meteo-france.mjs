/**
 * Météo-France of tests/weather.sh, loaded inside the application: the real address is asked, but
 * nothing leaves the computer. The file /weather/state says how it answers.
 */
import { EventEmitter } from 'node:events'
import { readFileSync } from 'node:fs'
import https from 'node:https'
import { syncBuiltinESMExports } from 'node:module'
import { Readable } from 'node:stream'

const HOST = 'public-api.meteofrance.fr'
const real = https.request
const read = (name) => readFileSync(`/weather/${name}`, 'utf8').trim()

https.request = (target, options, listener) => {
  if (new URL(target).hostname !== HOST) return real(target, options, listener)
  const isKnown = options.headers.apikey === read('key')
  const status = read('state') === 'down' ? 500 : isKnown ? 200 : 401
  const answer = Readable.from([Buffer.from('<gml:tupleList> 0.5 </gml:tupleList>')])
  Object.assign(answer, { statusCode: status, headers: {}, headersDistinct: {} })
  const request = new EventEmitter()
  request.end = () => setImmediate(() => listener(answer))
  return request
}
syncBuiltinESMExports()
