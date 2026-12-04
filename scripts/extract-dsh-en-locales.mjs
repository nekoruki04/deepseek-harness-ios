import fs from 'node:fs'
import path from 'node:path'

const root = '/workspace/deepseek-harness-ios/upstream'
const skipDir = new Set(['tests', 'node_modules', 'test-support', 'dist', 'coverage'])

function walk(dir, out = []) {
  for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, ent.name)
    if (ent.isDirectory()) {
      if (!skipDir.has(ent.name)) walk(p, out)
    } else if (/\.tsx?$/.test(ent.name) && !p.endsWith('.d.ts')) out.push(p)
  }
  return out
}

function sliceBalanced(src, start) {
  const open = src[start]
  const close = open === '{' ? '}' : open === '[' ? ']' : null
  if (!close) return null
  let depth = 0, i = start, inS = null, esc = false, tmpl = 0
  while (i < src.length) {
    const c = src[i]
    if (inS) {
      if (esc) { esc = false; i++; continue }
      if (c === '\\') { esc = true; i++; continue }
      if (inS === '`' && c === '$' && src[i + 1] === '{') { tmpl++; i += 2; continue }
      if (inS === '`' && c === '}' && tmpl) { tmpl--; i++; continue }
      if (c === inS && tmpl === 0) inS = null
      i++
      continue
    }
    if (c === '"' || c === "'" || c === '`') { inS = c; i++; continue }
    if (c === '/' && src[i + 1] === '/') { while (i < src.length && src[i] !== '\n') i++; continue }
    if (c === '/' && src[i + 1] === '*') {
      i = src.indexOf('*/', i + 2)
      if (i < 0) return null
      i += 2
      continue
    }
    if (c === '{' || c === '[') depth++
    else if (c === '}' || c === ']') {
      depth--
      if (depth === 0) return src.slice(start, i + 1)
    }
    i++
  }
  return null
}

function stripTs(expr) {
  let s = expr
  s = s.replace(/\s+as\s+const\b/g, '')
  s = s.replace(/\s+satisfies\s+[^,;]+$/g, '')
  // (a: Type, b: Type): Ret =>  → (a, b) =>
  s = s.replace(/\(([^)]*)\)\s*:\s*[A-Za-z0-9_.<>,\s\[\]|&]+?\s*=>/g, (_, params) => {
    const clean = params.split(',').map(p => p.trim().replace(/:.*$/, '').trim()).filter(Boolean).join(', ')
    return `(${clean}) =>`
  })
  return s
}

function evalExpr(expr, scope) {
  const keys = Object.keys(scope)
  const vals = keys.map(k => scope[k])
  return Function(...keys, `"use strict"; return (${stripTs(expr)});`)(...vals)
}

function extractBindings(src) {
  const bindings = []
  const re = /(?:export\s+)?const\s+([A-Za-z_$][\w$]*)\s*(?::\s*[^=]+)?=\s*/g
  let m
  while ((m = re.exec(src))) {
    const name = m[1]
    let i = m.index + m[0].length
    while (i < src.length && /\s/.test(src[i])) i++
    const start = src[i]
    if (start === '{' || start === '[') {
      const body = sliceBalanced(src, i)
      if (!body) continue
      bindings.push({ name, kind: 'object', text: body })
    } else if (start === '"' || start === "'" || start === '`') {
      // string literal
      let j = i + 1, esc = false
      while (j < src.length) {
        const c = src[j]
        if (esc) { esc = false; j++; continue }
        if (c === '\\') { esc = true; j++; continue }
        if (c === start) { j++; break }
        j++
      }
      bindings.push({ name, kind: 'string', text: src.slice(i, j) })
    }
  }
  return bindings
}

const fileCache = new Map()
function loadFileScope(file, stack = []) {
  const abs = path.resolve(file)
  if (fileCache.has(abs)) return fileCache.get(abs)
  if (stack.includes(abs)) return {}
  if (!fs.existsSync(abs)) return {}
  const src = fs.readFileSync(abs, 'utf8')
  const scope = {}
  fileCache.set(abs, scope)
  const nextStack = stack.concat(abs)

  // relative imports first
  const importRe = /import\s+(?:(\w+)|\{([^}]+)\}|\*\s+as\s+(\w+))\s+from\s+['"](\.[^'"]+)['"]/g
  let im
  while ((im = importRe.exec(src))) {
    const spec = im[4].replace(/\.ts$/, '')
    const resolved = resolveImport(abs, im[4])
    if (!resolved) continue
    const dep = loadFileScope(resolved, nextStack)
    if (im[1]) Object.assign(scope, { [im[1]]: dep[im[1]] ?? dep.en ?? dep })
    else if (im[3]) scope[im[3]] = dep
    else {
      for (const raw of im[2].split(',')) {
        const part = raw.trim()
        if (!part || part.startsWith('type ')) continue
        const [imported, alias] = part.split(/\s+as\s+/).map(s => s.trim())
        scope[alias || imported] = dep[imported]
      }
    }
  }

  // special known packages
  if (src.includes('@deepseek-ai/dsh-commands/builtin')) {
    const builtinPath = path.join(root, 'packages/interaction/commands/src/builtin.ts')
    const dep = loadFileScope(builtinPath, nextStack)
    scope.builtinCommandTokens = dep.builtinCommandTokens
  }

  for (const b of extractBindings(src)) {
    try {
      scope[b.name] = evalExpr(b.text, scope)
    } catch (e) {
      // leave undefined; caller reports
      scope['__error_' + b.name] = String(e)
    }
  }
  return scope
}

function resolveImport(fromFile, spec) {
  const base = path.resolve(path.dirname(fromFile), spec)
  for (const c of [base, base + '.ts', base + '.tsx', path.join(base, 'index.ts')]) {
    if (fs.existsSync(c) && fs.statSync(c).isFile()) return c
  }
  return null
}

function findNS(file, src) {
  const ns = src.match(/(?:export\s+)?const\s+NS\s*=\s*['"]([^'"]+)['"]/)
  if (ns) return ns[1]
  const map = src.match(/interface\s+LocaleNamespaceMap\s*\{[^}]*?^\s*['"]?([A-Za-z0-9_.-]+)['"]?\s*:/m)
  if (map) return map[1]
  const reg = src.match(/locale\.register\(\s*['"]([^'"]+)['"]/)
  if (reg) return reg[1]
  const rel = path.relative(root, file).replaceAll('\\', '/')
  if (rel.endsWith('packages/client/locale/src/locales/en.ts')) return 'common'
  if (rel.endsWith('packages/client/locale/src/locales/settings.ts')) return 'settings.locale'
  if (rel.includes('ui-context-menu') && rel.endsWith('locales.ts')) return 'contextMenu'
  if (rel.endsWith('login-locales.ts')) return 'loginPage'
  if (rel.endsWith('anonymous/locales.ts')) return 'remotePairingAnonymous'

  // search package for const NS
  let dir = path.dirname(file)
  let pkg = dir
  while (pkg !== root && !fs.existsSync(path.join(pkg, 'package.json'))) pkg = path.dirname(pkg)
  const hits = []
  const walkDir = (d) => {
    if (!fs.existsSync(d)) return
    for (const ent of fs.readdirSync(d, { withFileTypes: true })) {
      const p = path.join(d, ent.name)
      if (ent.isDirectory()) {
        if (!skipDir.has(ent.name)) walkDir(p)
      } else if (/\.tsx?$/.test(ent.name) && !ent.name.endsWith('.d.ts')) {
        const t = fs.readFileSync(p, 'utf8')
        for (const m of t.matchAll(/(?:export\s+)?const\s+NS\s*=\s*['"]([^'"]+)['"]/g)) hits.push(m[1])
        for (const m of t.matchAll(/locale\.register\(\s*['"]([^'"]+)['"]/g)) hits.push(m[1])
      }
    }
  }
  walkDir(path.join(pkg, 'src'))
  const uniq = [...new Set(hits)]
  if (uniq.length === 1) return uniq[0]
  if (uniq.length > 1) return uniq // ambiguous
  return null
}

function flattenStrings(obj, prefix = '', acc = {}) {
  if (typeof obj === 'string') { acc[prefix] = obj; return acc }
  if (obj && typeof obj === 'object' && !Array.isArray(obj)) {
    for (const [k, v] of Object.entries(obj)) {
      flattenStrings(v, prefix ? `${prefix}.${k}` : k, acc)
    }
  }
  return acc
}

const localeFiles = walk(path.join(root, 'packages')).filter(f => {
  const base = path.basename(f)
  return /locale/i.test(base) || /\/locales\//.test(f)
})

const results = []
const errors = []

for (const file of localeFiles) {
  const src = fs.readFileSync(file, 'utf8')
  const rel = path.relative(root, file).replaceAll('\\', '/')
  const hasDict = /export\s+const\s+(en|guideEn|frequencyEn|recommendationEn|zoomEn|loginLocales|dictionaries|pairingLocales)\b/.test(src)
  if (!hasDict) continue

  const scope = loadFileScope(file)
  const nsInfo = findNS(file, src)
  const ns = Array.isArray(nsInfo) ? nsInfo.join('|') : nsInfo

  const exportsToTake = []
  if (scope.en && typeof scope.en === 'object') exportsToTake.push(['en', scope.en])
  if (scope.guideEn) exportsToTake.push(['guideEn', scope.guideEn])
  if (scope.frequencyEn && !scope.en) exportsToTake.push(['frequencyEn', scope.frequencyEn])
  if (scope.recommendationEn && !scope.en) exportsToTake.push(['recommendationEn', scope.recommendationEn])
  if (scope.zoomEn && !scope.en) exportsToTake.push(['zoomEn', scope.zoomEn])
  if (scope.loginLocales?.en) exportsToTake.push(['loginLocales.en', scope.loginLocales.en])
  if (scope.dictionaries?.en && !scope.en) exportsToTake.push(['dictionaries.en', scope.dictionaries.en])
  // pairing is usually spread into remote-connection en; still capture if standalone
  if (rel.includes('pairing-locales') && scope.en) {
    // already in exportsToTake
  }

  for (const [exp, val] of exportsToTake) {
    if (scope['__error_' + exp.split('.')[0]]) {
      errors.push({ file: rel, name: exp, error: scope['__error_' + exp.split('.')[0]] })
      continue
    }
    const dict = flattenStrings(val)
    const strs = Object.fromEntries(Object.entries(dict).filter(([, v]) => typeof v === 'string'))
    const non = Object.entries(dict).filter(([, v]) => typeof v !== 'string')
    results.push({ file: rel, export: exp, ns, keys: Object.keys(strs).length, nonString: non.map(([k]) => k), dict: strs })
  }

  // report eval errors for en
  for (const key of Object.keys(scope)) {
    if (key.startsWith('__error_') && ['en', 'guideEn', 'frequencyEn', 'recommendationEn', 'zoomEn', 'loginLocales', 'dictionaries'].includes(key.slice(8))) {
      if (!errors.some(e => e.file === rel && e.name === key.slice(8))) {
        errors.push({ file: rel, name: key.slice(8), error: scope[key] })
      }
    }
  }
}

// also get zh for reference when possible
const out = { results, errors }
fs.writeFileSync('/tmp/dsh-i18n/extract-raw.json', JSON.stringify(out, null, 2))
console.log('wrote extract-raw.json', 'results', results.length, 'errors', errors.length)
for (const e of errors) console.log('ERR', e.file, e.name, e.error)
