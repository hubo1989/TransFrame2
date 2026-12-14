// Fails the build when a page references an image that is not present in the synced
// public directory. VitePress only validates internal links, so images are checked here.
//
// Run through `npm run docs:check` (also part of `docs:build`).
import { readdir, readFile, stat } from 'node:fs/promises'
import { dirname, join, relative } from 'node:path'
import { fileURLToPath } from 'node:url'

const siteRoot = dirname(dirname(fileURLToPath(import.meta.url)))
const publicDir = join(siteRoot, 'public')
const skip = new Set(['node_modules', '.vitepress', 'public', 'scripts'])

async function markdownFiles(dir) {
  const entries = await readdir(dir, { withFileTypes: true })
  const files = []
  for (const entry of entries) {
    if (entry.name.startsWith('.') || skip.has(entry.name)) continue
    const full = join(dir, entry.name)
    if (entry.isDirectory()) files.push(...(await markdownFiles(full)))
    else if (entry.name.endsWith('.md')) files.push(full)
  }
  return files
}

const reference = /!\[[^\]]*\]\(([^)\s]+)/g
const missing = []
let checked = 0

for (const file of await markdownFiles(siteRoot)) {
  const text = await readFile(file, 'utf8')
  for (const match of text.matchAll(reference)) {
    const target = match[1]
    if (/^(https?:|data:)/.test(target)) continue
    const path = target.startsWith('/') ? join(publicDir, target) : join(dirname(file), target)
    checked += 1
    try {
      await stat(path)
    } catch {
      missing.push(`${relative(siteRoot, file)} -> ${target}`)
    }
  }
}

if (missing.length > 0) {
  console.error(`missing image references (${missing.length}):`)
  for (const entry of missing) console.error(`  ${entry}`)
  process.exit(1)
}

console.log(`image references checked: ${checked}, missing: 0`)
