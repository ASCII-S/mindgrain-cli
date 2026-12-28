import { createHash } from 'node:crypto'
import fs from 'node:fs'
import path from 'node:path'
import type { Config } from './config.ts'
import { insideVault, localFile, writeAtomic } from './files.ts'
import { fingerprint, parseDoc } from './markdown.ts'
import { capture } from './questions.ts'
import { daysBetween } from './review.ts'
import { scan } from './scan.ts'

/** todo 还没讲通；explained 讲通了还没写成文档。写好或放弃的直接删掉。for 是为了弄懂第几个问题而追出来的前置。 */
type Topic = { n: number; q: string; status: 'todo' | 'explained'; for?: number; prereqs?: string[] }
/** 读一份资料的过渡记录：只记选了哪些问题、学到哪一步。全部处理完就删除。 */
type Session = { source: string; hash: string; started: string; updated: string; saved: string[]; last: number; focus?: number; topics: Topic[] }

const STALE_DAYS = 30
const fileOf = (vault: string, source: string) =>
  localFile(vault, 'learning', `${createHash('sha256').update(source).digest('hex').slice(0, 12)}.json`)
const hashOf = (abs: string) => fingerprint(parseDoc(fs.readFileSync(abs, 'utf8')).body)
const clean = (q: unknown) => {
  const text = typeof q === 'string' ? q.replace(/\s+/g, ' ').trim() : ''
  if (!text) throw new Error('问题不能为空')
  return text
}
const norm = (file: string) => path.posix.normalize(file.normalize('NFC'))

function load(vault: string, source: string): Session {
  const file = fileOf(vault, norm(source))
  if (!fs.existsSync(file)) throw new Error(`没有正在读的记录：${source}`)
  return JSON.parse(fs.readFileSync(file, 'utf8')) as Session
}

/** 保存；没有剩余问题时删除记录。 */
function store(vault: string, s: Session, today: string) {
  const file = fileOf(vault, s.source)
  if (!s.topics.length) {
    fs.rmSync(file, { force: true })
    return { finished: true, source: s.source, saved: s.saved }
  }
  writeAtomic(file, JSON.stringify({ ...s, updated: today }, null, 2))
  return { source: s.source, saved: s.saved, remaining: s.topics, next: nextTopic(s) }
}

/** 先写讲通的；再处理最深的前置；前置弄懂后回到它服务的那个问题。 */
function nextTopic(s: Session): Topic | undefined {
  const ready = s.topics.filter((t) => !s.topics.some((c) => c.for === t.n))
  return ready.find((t) => t.status === 'explained') ?? ready.find((t) => t.n === s.focus)
    ?? ready.filter((t) => t.for !== undefined).at(-1) ?? ready[0]
}

function depthOf(s: Session, n: number | undefined): number {
  let depth = 0
  for (let t = s.topics.find((x) => x.n === n); t; t = s.topics.find((x) => x.n === t!.for)) depth++
  return depth
}

export function start(vault: string, source: string, input: unknown, today: string) {
  const { abs, rel } = insideVault(vault, source)
  if (fs.existsSync(fileOf(vault, rel))) throw new Error('这份资料已经在读，请继续，或先用 learn clear 清理')
  if (!Array.isArray(input) || !input.length) throw new Error('需要要学会的问题列表：["问题一","问题二"]')
  const qs = [...new Set(input.map(clean))]
  const topics = qs.map((q, i): Topic => ({ n: i + 1, q, status: 'todo' }))
  return store(vault, { source: rel, hash: hashOf(abs), started: today, updated: today, saved: [], last: qs.length, topics }, today)
}

export function add(vault: string, source: string, question: string, today: string, parent?: number, limit?: number) {
  const s = load(vault, source)
  const q = clean(question)
  if (s.topics.some((t) => t.q === q)) throw new Error('这个问题已经在列表里')
  if (parent !== undefined && !s.topics.some((t) => t.n === parent)) throw new Error(`没有第 ${parent} 个问题`)
  if (limit && depthOf(s, parent) > limit) throw new Error(`已经往前追了 ${limit} 层，到了配置的上限；可以先用 capture 记下`)
  const n = s.last + 1
  const topic: Topic = { n, q, status: 'todo', ...(parent !== undefined && { for: parent }) }
  return store(vault, { ...s, last: n, focus: n, topics: [...s.topics, topic] }, today)
}

export function mark(vault: string, config: Config, source: string, n: number, status: string, today: string, card?: string) {
  const s = load(vault, source)
  const topic = s.topics.find((t) => t.n === n)
  if (!topic) throw new Error(`没有第 ${n} 个问题`)
  // 它追出来的前置还没处理完时，改为服务上一级问题
  const rest = s.topics.filter((t) => t !== topic).map((t) => {
    if (t.for !== n) return t
    const { for: _, ...own } = t
    return topic.for === undefined ? own : { ...own, for: topic.for }
  })
  if (status === 'explained') return store(vault, { ...s, topics: s.topics.map((t) => (t === topic ? { ...t, status } : t)) }, today)
  if (status === 'dropped') return store(vault, { ...s, focus: topic.for, topics: rest }, today)
  if (status !== 'saved') throw new Error('状态应为 explained、saved 或 dropped')
  if (!card) throw new Error('标为 saved 时要用 --card 写明存到哪篇文档')
  const { rel } = insideVault(vault, card)
  if (!scan(vault, config).items.some((i) => i.path === rel)) {
    throw new Error(`${rel} 还不能复习：它不是卡片，也没有问答，或不在配置的范围内`)
  }
  const topics = rest.map((t) => (t.n === topic.for ? { ...t, prereqs: [...new Set([...(t.prereqs ?? []), rel])] } : t))
  const result = store(vault, { ...s, saved: [...new Set([...s.saved, rel])], focus: topic.for, topics }, today)
  return { ...result, ...(topic.prereqs && { suggest_prerequisites: { file: rel, prerequisites: topic.prereqs } }) }
}

export function list(vault: string, today: string) {
  const dir = path.join(vault, '.mindgrain', 'learning')
  if (!fs.existsSync(dir)) return []
  return fs.readdirSync(dir).filter((f) => f.endsWith('.json') && !f.startsWith('.')).map((f) => {
    const s = JSON.parse(fs.readFileSync(path.join(dir, f), 'utf8')) as Session
    const abs = path.join(vault, s.source)
    const idle = daysBetween(s.updated, today)
    return {
      source: s.source, started: s.started, updated: s.updated, saved: s.saved, remaining: s.topics,
      ...(!fs.existsSync(abs) ? { source_missing: true } : hashOf(abs) !== s.hash && { source_changed: true }),
      ...(idle >= STALE_DAYS && { idle_days: idle }),
    }
  }).sort((a, b) => (a.updated < b.updated ? 1 : -1))
}

/** 不再读了：删除过渡记录；keep 时把没学完的问题转为待解问题。 */
export function clear(vault: string, source: string, today: string, keep = false) {
  const s = load(vault, source)
  if (keep) for (const t of s.topics) capture(vault, t.q, today, s.source)
  fs.rmSync(fileOf(vault, s.source))
  return { cleared: s.source, [keep ? 'kept' : 'discarded']: s.topics.map((t) => t.q) }
}
