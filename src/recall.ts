import fs from 'node:fs'
import path from 'node:path'
import type { Config } from './config.ts'
import { headings, parseDoc } from './markdown.ts'
import { inScope, listMarkdown } from './scan.ts'

export type Found = { path: string; text: string }

const CHUNK = 1500
/** 英文按词，中文按相邻两字；all-reduce 这样的词，连写的 allreduce 也算。 */
const tokens = (s: string): string[] => s.normalize('NFKC').toLowerCase().match(/[a-z0-9]+(?:[-_][a-z0-9]+)*|\p{Script=Han}+/gu)?.flatMap((w) => {
  if (!/^[a-z0-9]/.test(w)) return w.length < 2 ? w : Array.from({ length: w.length - 1 }, (_, i) => w.slice(i, i + 2))
  const parts = w.split(/[-_]/)
  return parts.length > 1 ? [...parts, parts.join('')] : w
}) ?? []
/** 提问的套话，不代表想找什么。 */
const FILLER = /请问|什么是|是什么|为什么|怎么样|怎么|如何|哪些|哪个|哪种|哪几|什么|多少|有没有|是不是|能不能|可以|区别|我的|笔记|知识库|一下|之间|分别|的|了|吗|呢|和|与|在|是|有/g

/** 按标题切开，太长的再按空行切。每段带上它的各级标题。 */
function chunks(body: string): { head: string; text: string }[] {
  const hs = headings(body), out: { head: string; text: string }[] = []
  const trail: { level: number; title: string }[] = []
  const add = (text: string) => {
    let part = ''
    const push = () => { if (part.trim()) out.push({ head: trail.map((t) => t.title).join(' > '), text: part.trim() }); part = '' }
    for (const p of text.split(/\n(?=\s*\n)/)) {
      if (part && part.length + p.length > CHUNK) push()
      part += `${p}\n`
    }
    push()
  }
  add(body.slice(0, hs[0]?.start ?? body.length))
  hs.forEach((h, i) => {
    while (trail.length && trail.at(-1)!.level >= h.level) trail.pop()
    trail.push(h)
    add(body.slice(h.end, hs[i + 1]?.start ?? body.length))
  })
  return out
}

/**
 * 为一个问题找出最相关的笔记和其中的段落（BM25），总长不超过 budget。
 * first 是已经挑好的笔记，一定会用上，并带上开头；其余按全文检索补 more 篇。
 * before 是同一次对话里之前的问题，追问里的“它”靠这些才找得到。
 */
export function recall(vault: string, config: Config, question: string, o: { before?: string[]; first?: string[]; budget?: number; more?: number } = {}): Found[] {
  const { before = [], first = [], budget = 24_000, more = 8 } = o
  const want = new Map<string, number>()
  const need = (s: string, w: number) => {
    const core = tokens(s.replace(FILLER, ' '))
    for (const t of core.length ? core : tokens(s)) want.set(t, Math.max(want.get(t) ?? 0, w))
  }
  before.slice(-2).forEach((q) => need(q, 0.4))
  need(question, 1)
  if (!want.size && !first.length) return []

  const all = listMarkdown(vault).filter((f) => inScope(config, f.rel)).flatMap(({ rel, abs }) => {
    const name = tokens(path.basename(rel, '.md'))
    return chunks(parseDoc(fs.readFileSync(abs, 'utf8')).body).map((c, at) => {
      const tf = new Map<string, number>()
      const count = (list: string[], w: number) => { for (const t of list) if (want.has(t)) tf.set(t, (tf.get(t) ?? 0) + w) }
      const body = tokens(c.text)
      count(name, 3); count(tokens(c.head), 2); count(body, 1)
      return { rel, at, ...c, tf, size: body.length + name.length }
    })
  })
  const average = all.reduce((n, c) => n + c.size, 0) / (all.length || 1)
  const idf = new Map([...want.keys()].map((t) => {
    const n = all.filter((c) => c.tf.has(t)).length
    return [t, Math.log(1 + (all.length - n + 0.5) / (n + 0.5))]
  }))
  const scored = all.map((c) => ({ ...c, score: [...c.tf].reduce((s, [t, f]) => s + want.get(t)! * idf.get(t)! * f * 2.2 / (f + 1.2 * (0.25 + 0.75 * c.size / average)), 0) }))
    .sort((a, b) => b.score - a.score)

  const picked = new Map<string, typeof scored>()
  let used = 0
  const take = (c: (typeof scored)[number]) => {
    const mine = picked.get(c.rel) ?? []
    if (mine.includes(c) || mine.length >= 4 || used + c.text.length > budget) return
    used += c.text.length
    picked.set(c.rel, [...mine, c])
  }
  for (const rel of first) scored.filter((c) => c.rel === rel && c.at === 0).forEach(take)
  const chosen = new Set(first), floor = (scored[0]?.score ?? 0) * 0.3
  for (const c of scored) {
    if (!c.score || (!chosen.has(c.rel) && (c.score < floor || (!picked.has(c.rel) && [...picked.keys()].filter((p) => !chosen.has(p)).length >= more)))) continue
    take(c)
  }
  return [...picked].map(([rel, list]) => ({
    path: rel, text: list.sort((a, b) => a.at - b.at).map((c) => (c.head ? `【${c.head}】\n${c.text}` : c.text)).join('\n……\n'),
  }))
}
