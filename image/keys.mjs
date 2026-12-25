/**
 * Prints the secrets of a new instance, ready to be written in its settings.
 * No value needs quotes.
 */
import { randomBytes } from 'node:crypto'

const secrets = {
  APP_KEY: randomBytes(32).toString('base64'),
  MFA_KEY_BASE64: randomBytes(32).toString('base64'),
  DB_PASSWORD: randomBytes(32).toString('hex'),
}
for (const [name, value] of Object.entries(secrets)) console.log(`${name}=${value}`)
