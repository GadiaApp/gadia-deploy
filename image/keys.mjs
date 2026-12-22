/**
 * Prints the secrets of a new instance, ready to be written in its settings.
 * No value needs quotes.
 */
import { generateKeyPairSync, randomBytes } from 'node:crypto'

const { privateKey, publicKey } = generateKeyPairSync('rsa', {
  modulusLength: 2048,
  privateKeyEncoding: { type: 'pkcs8', format: 'pem' },
  publicKeyEncoding: { type: 'spki', format: 'pem' },
})
const encode = (pem) => Buffer.from(pem).toString('base64')

const secrets = {
  APP_KEY: randomBytes(32).toString('base64'),
  MFA_KEY_BASE64: randomBytes(32).toString('base64'),
  JWT_PRIVATE_KEY_BASE64: encode(privateKey),
  JWT_PUBLIC_KEY_BASE64: encode(publicKey),
  DB_PASSWORD: randomBytes(32).toString('hex'),
}
for (const [name, value] of Object.entries(secrets)) console.log(`${name}=${value}`)
