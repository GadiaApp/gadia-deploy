// Prints the image of a version, then the names that must follow it: an old
// version that is corrected never takes the place of a newer one.
// Usage: stable-names.mjs <list of versions> <version>
import { readFileSync } from 'node:fs'

const [file, version] = process.argv.slice(2)
// In order, as written by release-list.mjs
const { versions } = JSON.parse(readFileSync(file, 'utf8'))
const entry = versions.find((other) => other.version === version)
if (!entry) {
  console.error(`stable-names: ${version} is not in the list`)
  process.exit(1)
}
const minor = version.split('.').slice(0, 2).join('.')
const names = []
if (versions.filter((other) => other.version.startsWith(`${minor}.`)).at(-1) === entry) names.push(minor)
if (versions.at(-1) === entry) names.push('stable')
console.log([entry.image, ...names].join(' '))
