import { createHash } from 'node:crypto'
import { isDeepStrictEqual } from 'node:util'
import { isMap, isNode, isScalar, parseDocument, stringify } from 'yaml'

export type Meta = Record<string, unknown>
export type Qa = { id: string; q: string; a: string }

export type Doc = {
  /** frontmatter 的正文，不含两侧的 ---；没有 frontmatter 时为 null */
  front: string | null
  /** front 之前、之后的原文；body 不含 frontmatter */
  open: string
  close: string
  body: string
  meta: Meta
  error?: string
}

/** 只认文件第一行开始的 frontmatter，正文代码块里的模板不算。 */
export function parseDoc(text: string): Doc {
  const none: Doc = { front: null, open: '', close: '', body: text, meta: {} }
  const open = /^\uFEFF?---[ \t]*\r?\n/.exec(text)?.[0]
  if (!open) return none
  const rest = text.slice(open.length)
  const end = /^---[ \t]*(?:\r?\n|$)/m.exec(rest)
  if (!end) return none
  const front = rest.slice(0, end.index)
  const doc: Doc = { front, open, close: end[0], body: rest.slice(end.index + end[0].length), meta: {} }
  const yaml = parseDocument(front)
  if (yaml.errors[0]) return { ...doc, error: yaml.errors[0].message.split('\n')[0] }
  if (yaml.contents === null) return doc
  if (!isMap(yaml.contents)) return { ...doc, error: '元数据不是键值形式' }
  return { ...doc, meta: yaml.toJS() as Meta }
}

export function fingerprint(body: string): string {
  return createHash('sha256').update(body.replace(/\r\n/g, '\n').trim()).digest('hex').slice(0, 12)
}

type Heading = { level: number; title: string; start: number; end: number }

export function headings(body: string): Heading[] {
  const found: Heading[] = []
  let fence: string | null = null
  let pos = 0
  for (const line of body.split(/(?<=\n)/)) {
    const mark = /^ {0,3}(`{3,}|~{3,})(.*)/.exec(line)
    if (mark) {
      const [, ticks = '', tail = ''] = mark
      if (!fence) fence = ticks
      else if (ticks[0] === fence[0] && ticks.length >= fence.length && !tail.trim()) fence = null
    } else if (!fence) {
      const h = /^ {0,3}(#{1,6})[ \t]+(.*?)(?:[ \t]+#+)?[ \t]*\r?\n?$/.exec(line)
      if (h) found.push({ level: h[1]!.length, title: h[2]!, start: pos, end: pos + line.length })
    }
    pos += line.length
  }
  return found
}

/** 常见的答案小节名 */
export const ANSWER = ['简略回答', '简要回答', '简答', '答案', '回答', 'Answer', 'Short answer', 'TL;DR']
const OPENING = new Set([...ANSWER, '结论', '摘要', 'Conclusion', 'Summary'])

const NOT_ANSWER = /^(?:背景|问题|目录|前言|引言|前提|准备|参考|资料|来源|目的|待|我的|background|context|contents|introduction|prerequisites|references)/i

/**
 * 笔记开头现成的答案。先认常见的小节名；叫别的名字，或直接写在标题下面的，只要是一小段、后面还有详细内容，也算。
 * 认不出就返回 undefined，由 agent 讲。
 */
export function shortAnswer(text: string): string | undefined {
  const { body } = parseDoc(text), all = headings(body), before = body.slice(0, all[0]?.start).trim()
  if (!all.length) return
  // 最上面只是一行大标题时，从它下面一节看起
  const hs = !before && all[1] && !body.slice(all[0]!.end, all[1].start).trim() ? all.slice(1) : all, first = hs[0]!
  const named = !before && OPENING.has(first.title)
  const lead = before || (hs[1] && !NOT_ANSWER.test(first.title) ? body.slice(first.end, hs[1].start).trim() : '')
  if (!named && (!lead || lead.length > 400 || /^(?:```|~~~|\||!\[|<)/.test(lead))) return
  const answer = (named ? body.slice(first.end, hs.slice(1).find((h) => h.level <= first.level)?.start).trim() : lead)
    .replace(/!?\[\[([^\]|#^\n]+)[^\]|\n]*(?:\|([^\]\n]*))?\]\]/g, (_, name: string, alias?: string) => alias ?? name.trim())
  return answer && answer.length <= 1500 ? answer : undefined
}

/** 写入若干元数据字段，值为 undefined 时删除；其他元数据和正文保持原样。 */
export function withMeta(text: string, set: Meta): string {
  const doc = parseDoc(text)
  if (doc.error) throw new Error(`元数据有语法错误，未写入：${doc.error}`)
  const eol = /\r\n/.test(text) ? '\r\n' : '\n'
  let front = doc.front ?? ''
  const root = parseDocument(front).contents
  if (isMap(root)) {
    if (root.flow) throw new Error('元数据写成了 {…} 的单行形式，未写入')
    for (const pair of [...root.items].reverse()) {
      if (!isScalar(pair.key) || !(String(pair.key.value) in set)) continue
      const start = pair.key.range![0]
      const stop = isNode(pair.value) && pair.value.range ? pair.value.range[1] : pair.key.range![1]
      const newline = front[stop - 1] === '\n' ? stop - 1 : front.indexOf('\n', stop)
      front = front.slice(0, start) + (newline < 0 ? '' : front.slice(newline + 1))
    }
  }
  const values = Object.fromEntries(Object.entries(set).filter(([, v]) => v !== undefined))
  if (front && !front.endsWith('\n')) front += eol
  if (Object.keys(values).length) front += stringify(values, { lineWidth: 0 }).replace(/\n/g, eol)

  const bom = doc.front === null && text.startsWith('\uFEFF') ? '\uFEFF' : ''
  const body = bom ? doc.body.slice(1) : doc.body
  const result = (doc.front === null ? `${bom}---${eol}` : doc.open) + front + (doc.front === null ? `---${eol}` : doc.close) + body

  const after = parseDoc(result)
  const others = (m: Meta) => Object.fromEntries(Object.entries(m).filter(([k]) => !(k in set)))
  const written = Object.fromEntries(Object.entries(after.meta).filter(([k]) => k in set))
  if (after.error || after.body !== body || !isDeepStrictEqual(others(after.meta), others(doc.meta)) || !isDeepStrictEqual(written, values)) {
    throw new Error('写入后核对不一致，已放弃，文件没有改动')
  }
  return result
}

export function withReview(text: string, review: Qa[]): string {
  return withMeta(text, { review, review_hash: fingerprint(parseDoc(text).body) })
}
