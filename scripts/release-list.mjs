// Writes the list of versions that "gadia update" reads: the former list, with
// one more version.
// Usage: release-list.mjs <former list, or ""> <version> <image> <from>
// "from" is the oldest version that can be updated directly to this one.
import { readFileSync } from 'node:fs'

const VERSION = /^\d{1,9}\.\d{1,9}\.\d{1,9}$/
const IMAGE = /^ghcr\.io\/gadiaapp\/gadia@sha256:[0-9a-f]{64}$/

const compare = (first, second) => {
  const [a, b] = [first, second].map((version) => version.split('.').map(Number))
  return a[0] - b[0] || a[1] - b[1] || a[2] - b[2]
}

const check = (entry) => {
  const { version, image, from } = entry ?? {}
  if (!VERSION.test(version)) throw new Error(`"${version}" is not a version for schools`)
  if (!IMAGE.test(image)) throw new Error(`${version}: the image must be the one of Gadia, with its digest`)
  if (!VERSION.test(from) || compare(from, version) > 0) throw new Error(`${version}: "from" is not an older version`)
  return entry
}

try {
  const [former, version, image, from] = process.argv.slice(2)
  const list = former === '' ? { format: 1, versions: [] } : JSON.parse(readFileSync(former, 'utf8'))
  if (list.format !== 1 || !Array.isArray(list.versions)) throw new Error('the former list cannot be used')
  const notes = `https://github.com/GadiaApp/gadia-deploy/releases/tag/v${version}`
  const versions = [...list.versions.filter((entry) => entry?.version !== version), { version, image, from, notes }]
  versions.forEach(check)
  versions.sort((a, b) => compare(a.version, b.version))
  console.log(JSON.stringify({ format: 1, versions }, null, 2))
} catch (error) {
  console.error(`release-list: ${error.message}`)
  process.exit(1)
}
