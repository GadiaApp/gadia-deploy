/**
 * Mail server of tests/mail.sh: it speaks SMTP over TLS, keeps what it
 * receives in its logs and sends nothing. Its answer to a wrong password
 * repeats it, as some real servers do.
 */
import { readFileSync } from 'node:fs'
import { createServer } from 'node:tls'

const password = readFileSync('/smtp/password', 'utf8')
const certificate = { key: readFileSync('/smtp/key.pem'), cert: readFileSync('/smtp/cert.pem') }

createServer(certificate, (socket) => {
  let buffer = ''
  let isBody = false
  const say = (line) => socket.write(`${line}\r\n`)

  const answer = (line) => {
    const command = line.toUpperCase()
    if (command.startsWith('EHLO')) return say('250-smtp\r\n250 AUTH PLAIN')
    if (command.startsWith('AUTH PLAIN')) {
      const given = Buffer.from(line.slice(11), 'base64').toString().split('\0')[2]
      return say(given === password ? '235 Welcome' : `535 Wrong password ${given}`)
    }
    if (command.startsWith('RCPT TO:<REFUSED@')) return say('550 Unknown user')
    if (command === 'DATA') {
      isBody = true
      return say('354 Go on')
    }
    say('250 OK')
  }

  socket.on('error', () => socket.destroy())
  socket.on('data', (chunk) => {
    buffer += chunk
    for (;;) {
      const end = isBody ? '\r\n.\r\n' : '\r\n'
      const index = buffer.indexOf(end)
      if (index < 0) return
      const part = buffer.slice(0, index)
      buffer = buffer.slice(index + end.length)
      if (isBody) {
        console.log(part)
        isBody = false
        say('250 Kept')
      } else answer(part)
    }
  })
  say('220 smtp')
}).listen(465)
