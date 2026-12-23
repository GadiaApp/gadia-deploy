// Run with the image of Gadia, before the tools of the database and of the
// backups: writes the authority that signed the certificate of the database
// and, for a backup, the settings as a server with Compose expects them.
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { rootCertificates } from 'node:tls'

const { APP_VERSION, DB_SSL_CA_BASE64, SETTINGS } = process.env
writeFileSync(
  '/work/ca.pem',
  DB_SSL_CA_BASE64 ? Buffer.from(DB_SSL_CA_BASE64, 'base64') : rootCertificates.join('\n')
)

if (SETTINGS) {
  const settings = JSON.parse(SETTINGS)
  for (const name of readdirSync('/secrets')) {
    // The address of this database means nothing elsewhere
    if (name.startsWith('.') || (name.startsWith('DB_') && name !== 'DB_PASSWORD')) continue
    settings[name] ??= readFileSync(`/secrets/${name}`, 'utf8')
  }
  const lines = Object.entries(settings).map(([name, value]) => {
    if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(name) || /[\r\n]/.test(value)) {
      console.error(`Erreur : le réglage ${name} n'est pas sur une seule ligne.`)
      process.exit(1)
    }
    return `${name}=${value}\n`
  })
  mkdirSync('/backup/config/certs', { recursive: true })
  writeFileSync('/backup/config/gadia.env', lines.join(''), { mode: 0o600 })
  writeFileSync('/work/version', APP_VERSION ?? 'inconnue')
}
