import { createHash } from 'node:crypto'
import fs from 'node:fs'
import path from 'node:path'
import { matches, type Config } from './config.ts'
import { fingerprint, parseDoc, type Meta, type Qa } from './markdown.ts'

export type Item = {
  id: string
  path: string
  question: string
  /** 只有元数据问答才有；卡片的答案在正文里，由 agent 自己读 */
  answer?: string
  from: 'metadata' | 'card'
  hash: string
}
export type Problem = { path: string; message: string }
export type Scan = { files: number; items: Item[]; missing: string[]; skipped: number; stale: string[]; problems: Problem[] }

const AGENT_FILES = new Set(['CLAUDE.md', 'AGENTS.md', 'GEMINI.md', 'README.md'])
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

export function scan(vault: string, config: Config): Scan {
  const out: Scan = { files: 0, items: [], missing: [], skipped: 0, stale: [], problems: [] }
  const seen = new Map<string, string>()
  for (const f of [...config.include, ...config.exclude.filter((x) => norm(x).includes('/'))]) {
    if (!fs.existsSync(path.join(vault, f))) out.problems.push({ path: f, message: '配置里的文件夹不存在' })
  }
  for (const { rel, abs } of listMarkdown(vault)) {
    if (!config.include.some((f) => inFolder(rel, f)) || config.exclude.some((f) => excluded(rel, f))) continue
    if (AGENT_FILES.has(path.basename(rel))) continue
    out.files++
    const problem = (message: string) => out.problems.push({ path: rel, message })
    const doc = parseDoc(fs.readFileSync(abs, 'utf8'))
    if (doc.error) { problem(`元数据有语法错误：${doc.error}`); continue }
    const hash = fingerprint(doc.body)
    const add = (item: Omit<Item, 'path' | 'hash'>) => {
      const first = seen.get(item.id)
      if (first) return problem(`问题 ID ${item.id} 与 ${first} 重复`)
      seen.set(item.id, rel)
      out.items.push({ ...item, path: rel, hash })
    }
    let review: Qa[] | null
    try { review = readReview(doc.meta) } catch (e) { problem((e as Error).message); continue }
    if (review?.length) {
      for (const { id, q, a } of review) add({ id, question: q, answer: a, from: 'metadata' })
      if (doc.meta.review_hash !== undefined && String(doc.meta.review_hash) !== hash) out.stale.push(rel)
    } else if (config.card && matches(doc.meta, config.card.match)) {
      if (!doc.body.trim()) { problem('卡片没有正文'); continue }
      add({ id: cardId(rel), question: path.basename(rel, '.md'), from: 'card' })
    } else if (config.skip.some((rule) => matches(doc.meta, rule))) out.skipped++
    else if (!doc.body.trim()) problem('空文件')
    else out.missing.push(rel)
  }
  return out
}
