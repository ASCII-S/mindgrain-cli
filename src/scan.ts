import { createHash } from 'node:crypto'
import fs from 'node:fs'
import path from 'node:path'
import { matches, type Config } from './config.ts'
import { load, type Entries, type Known } from './docs.ts'
import { fingerprint, parseDoc, type Meta, type Qa } from './markdown.ts'

export type Item = {
  id: string
  path: string
  question: string
  /** 只有出过的题才有；卡片的答案在正文里，由 agent 自己读 */
  answer?: string
  /** metadata：给笔记出的题；card：文件名就是问题 */
  from: 'metadata' | 'card'
  hash: string
  /** 直接前置知识所在的文档 */
  prereqs: string[]
}
export type Problem = { path: string; message: string }
export type Scan = { files: number; items: Item[]; missing: string[]; skipped: number; stale: string[]; problems: Problem[]; docs: Known[]; entries: Entries }

export const AGENT_FILES = new Set(['CLAUDE.md', 'AGENTS.md', 'GEMINI.md', 'README.md'])
const norm = (p: string) => p.split(path.sep).join('/').normalize('NFC').replace(/^\.\//, '').replace(/\/+$/, '')
export const inFolder = (file: string, folder: string) => {
  const f = norm(folder)
  return f === '.' || f === '' || file === f || file.startsWith(`${f}/`)
}

/** exclude 只写名字时，排除任意层级的同名文件夹；写路径时只排除那一个。 */
const excluded = (file: string, rule: string) => {
  const r = norm(rule)
  return r.includes('/') ? inFolder(file, r) : `/${file}`.includes(`/${r}/`)
}

/** 列出 Markdown 文件，跳过隐藏文件夹和符号链接。返回相对路径。 */
export function listMarkdown(vault: string, dir = ''): { rel: string; abs: string }[] {
  return fs.readdirSync(path.join(vault, dir), { withFileTypes: true })
    .filter((e) => !e.name.startsWith('.') && e.name !== 'node_modules')
    .sort((a, b) => (a.name < b.name ? -1 : 1))
    .flatMap((e) => {
      const rel = path.join(dir, e.name)
      if (e.isDirectory()) return listMarkdown(vault, rel)
      return e.isFile() && e.name.endsWith('.md') ? [{ rel: norm(rel), abs: path.join(vault, rel) }] : []
    })
}

export const cardId = (rel: string) => `c-${createHash('sha256').update(rel).digest('hex').slice(0, 10)}`

/** 读元数据里的问答；格式不对时抛错。 */
export function readReview(meta: Meta): Qa[] | null {
  if (meta.review === undefined || meta.review === null) return null
  if (!Array.isArray(meta.review)) throw new Error('review 应为列表')
  return meta.review.map((r: unknown, i) => {
    const { id, q, a } = (r ?? {}) as Record<string, unknown>
    if ([id, q, a].some((v) => (typeof v !== 'string' && typeof v !== 'number') || !String(v).trim())) {
      throw new Error(`review 第 ${i + 1} 条缺少 id、q 或 a`)
    }
    return { id: String(id), q: String(q), a: String(a) }
  })
}

/** 元数据 prerequisites 里写的名字，去掉 [[ ]]、别名和小节。 */
export function prereqNames(meta: Meta): string[] {
  const raw = meta.prerequisites
  if (raw === undefined || raw === null) return []
  const bad = () => new Error('prerequisites 应为链接列表，例如 ["[[某张卡片]]"]')
  // 手写时常漏掉引号，YAML 会把 [[卡片]] 读成嵌套列表；含逗号的会被拆开，无法还原，只能报错
  const text = (x: unknown): string => {
    if (typeof x === 'string') return x
    if (Array.isArray(x) && x.length === 1) return text(x[0])
    throw bad()
  }
  return (Array.isArray(raw) ? raw : [raw]).map(text)
    .flatMap((x) => [...x.matchAll(/\[\[(.+?)\]\]/g)].map((m) => m[1]!).concat(x.includes('[[') ? [] : x))
    .map((x) => x.split(/[|#]/)[0]!.trim()).filter(Boolean)
}

/** 按 Obsidian 的方式把链接名对应到文档：先看完整路径，再看文件名；只写了后半截路径的也认。 */
export function linkResolver(paths: string[]): (name: string) => string | undefined {
  const key = (p: string) => p.normalize('NFC').replace(/\.md$/, '').toLowerCase()
  const full = new Map(paths.map((p) => [key(p), p]))
  const base = new Map([...paths].reverse().map((p) => [key(p).split('/').at(-1)!, p]))
  const tail = (k: string) => (k.includes('/') ? [...full].find(([p]) => p.endsWith(`/${k}`))?.[1] : undefined)
  return (name) => full.get(key(name)) ?? base.get(key(name)) ?? tail(key(name))
}

/** 配置纳入、又没有排除的文档；给 agent 看的说明文件不算。 */
export const inScope = (config: Config, rel: string) =>
  config.include.some((f) => inFolder(rel, f)) && !config.exclude.some((f) => excluded(rel, f)) && !AGENT_FILES.has(path.basename(rel)) && rel !== config.guide

/** 手写的文档常常不带元数据；文件名是问句的，也当作可以复习的卡片。 */
export const isQuestion = (name: string) =>
  /[?？]$|什么|怎么|怎样|如何|为何|哪些|哪个|哪种|哪里|是否|能否|多少|吗$|^(?:what|why|how|when|which|who|where)\b/i.test(name)

export function scan(vault: string, config: Config): Scan {
  const out: Scan = { files: 0, items: [], missing: [], skipped: 0, stale: [], problems: [], docs: [], entries: new Map() }
  const seen = new Map<string, string>()
  for (const f of [...config.include, ...config.exclude.filter((x) => norm(x).includes('/'))]) {
    if (!fs.existsSync(path.join(vault, f))) out.problems.push({ path: f, message: '配置里的文件夹不存在' })
  }
  const files = listMarkdown(vault)
  const resolve = linkResolver(files.map((f) => f.rel)), exists = new Set(files.map((f) => f.rel))
  const read = files.filter((f) => inScope(config, f.rel)).map(({ rel, abs }) => {
    const doc = parseDoc(fs.readFileSync(abs, 'utf8'))
    return { rel, doc, hash: fingerprint(doc.body) }
  })
  out.docs = read.map((r) => ({ path: r.rel, hash: r.hash }))
  out.entries = load(vault, out.docs)
  for (const { rel, doc, hash } of read) {
    out.files++
    const problem = (message: string) => out.problems.push({ path: rel, message })
    if (doc.error) { problem(`元数据有语法错误：${doc.error}`); continue }
    const entry = out.entries.get(rel)
    let prereqs: string[] = []
    try {
      const names = prereqNames(doc.meta)
      const lost = names.filter((n) => !resolve(n))
      if (lost.length) problem(`前置知识的文档不存在：${lost.join('、')}`)
      prereqs = [...new Set(names.flatMap((n) => resolve(n) ?? []))].filter((p) => p !== rel)
    } catch (e) { problem((e as Error).message) }
    // 工具自己记的前置，文档被手动删掉后就不算了
    prereqs = [...new Set([...prereqs, ...(entry?.prereqs ?? []).filter((p) => exists.has(p) && p !== rel)])]
    const add = (item: Omit<Item, 'path' | 'hash' | 'prereqs'>) => {
      const first = seen.get(item.id)
      if (first) return problem(`问题 ID ${item.id} 与 ${first} 重复`)
      seen.set(item.id, rel)
      out.items.push({ ...item, path: rel, hash, prereqs })
    }
    let review: Qa[] | null
    try { review = readReview(doc.meta) } catch (e) { problem((e as Error).message); continue }
    if (review?.length) {
      for (const { id, q, a } of review) add({ id, question: q, answer: a, from: 'metadata' })
      if (doc.meta.review_hash !== undefined && String(doc.meta.review_hash) !== hash) out.stale.push(rel)
    } else if (entry?.qa) {
      for (const { id, q, a } of entry.qa.list) add({ id, question: q, answer: a, from: 'metadata' })
      if (entry.qa.hash !== hash) out.stale.push(rel)
    } else if (config.card && matches(doc.meta, config.card.match)) {
      if (!doc.body.trim()) { problem('卡片没有正文'); continue }
      add({ id: cardId(rel), question: path.basename(rel, '.md'), from: 'card' })
    } else if (config.skip.some((rule) => matches(doc.meta, rule))) out.skipped++
    else if (!doc.body.trim()) problem('空文件')
    // 元数据写明是别的类型（例如 doc: draft）的不算
    else if (isQuestion(path.basename(rel, '.md')) && !Object.keys(config.card?.match ?? {}).some((k) => doc.meta[k] != null)) add({ id: cardId(rel), question: path.basename(rel, '.md'), from: 'card' })
    else out.missing.push(rel)
  }
  return out
}
