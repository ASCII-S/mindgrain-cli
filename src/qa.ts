import { randomInt } from 'node:crypto'
import fs from 'node:fs'
import { editable, type Config } from './config.ts'
import { save } from './docs.ts'
import { insideVault, writeDoc } from './files.ts'
import { fingerprint, parseDoc, withReview, type Qa } from './markdown.ts'
import { readReview, scan } from './scan.ts'

export const MAX_QA = 7

const newId = (taken: Set<string>) => {
  for (;;) {
    const id = `q${randomInt(36 ** 5).toString(36).padStart(5, '0')}`
    if (!taken.has(id)) { taken.add(id); return id }
  }
}

/** 用一组问答整体替换一篇文档的问答，存在 .mindgrain 里，不动文档；问答本来就手写在文档头部的，才改在原处。沿用旧问题要带上它的 id，否则进度会重新开始。 */
export function setQa(vault: string, config: Config, file: string, input: unknown): Qa[] {
  const { root, abs, rel } = insideVault(vault, file)
  if (!Array.isArray(input) || !input.length) throw new Error('需要一个非空的问答列表：[{"q":"…","a":"…"}]')
  if (input.length > MAX_QA) throw new Error(`一篇最多 ${MAX_QA} 个问题，请考虑拆分文档`)
  const text = fs.readFileSync(abs, 'utf8')
  const doc = parseDoc(text), inDoc = readReview(doc.meta), { items, entries } = scan(root, config)
  const old = new Set((inDoc?.length ? inDoc : entries.get(rel)?.qa?.list ?? []).map((r) => r.id))
  const taken = new Set([...old, ...items.map((i) => i.id)])
  const used = new Set<string>()
  const review = input.map((r: unknown, i): Qa => {
    const { id, q, a } = (r ?? {}) as Record<string, unknown>
    if (typeof q !== 'string' || !q.trim() || typeof a !== 'string' || !a.trim()) throw new Error(`第 ${i + 1} 条缺少 q 或 a`)
    if (id !== undefined && (typeof id !== 'string' || !old.has(id) || used.has(id))) throw new Error(`第 ${i + 1} 条的 id 不是这篇文档已有的，或重复了；新问题不要带 id`)
    const final = (id as string | undefined) ?? newId(taken)
    used.add(final)
    return { id: final, q: q.trim(), a: a.trim() }
  })
  if (inDoc?.length) { editable(config); writeDoc(abs, withReview(text, review)) }
  else {
    const hash = fingerprint(doc.body)
    entries.set(rel, { ...entries.get(rel), path: rel, hash, qa: { hash, list: review } })
    save(root, entries)
  }
  return review
}
