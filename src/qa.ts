import { randomInt } from 'node:crypto'
import fs from 'node:fs'
import path from 'node:path'
import type { Config } from './config.ts'
import { parseDoc, withReview, type Qa } from './markdown.ts'
import { readReview, scan } from './scan.ts'

export const MAX_QA = 7

const newId = (taken: Set<string>) => {
  for (;;) {
    const id = `q${randomInt(36 ** 5).toString(36).padStart(5, '0')}`
    if (!taken.has(id)) { taken.add(id); return id }
  }
}

export function writeAtomic(file: string, text: string) {
  const tmp = path.join(path.dirname(file), `.${path.basename(file)}.${process.pid}.tmp`)
  try {
    fs.writeFileSync(tmp, text, { mode: fs.existsSync(file) ? fs.statSync(file).mode : 0o644 })
    fs.renameSync(tmp, file)
  } finally { fs.rmSync(tmp, { force: true }) }
}

/** 用一组问答整体替换文档里的问答。沿用旧问题要带上它的 id，否则进度会重新开始。 */
export function setQa(vault: string, config: Config, file: string, input: unknown): Qa[] {
  const root = fs.realpathSync(vault)
  const abs = fs.realpathSync(path.resolve(root, file))
  if (!abs.startsWith(root + path.sep) || !abs.endsWith('.md')) throw new Error('只能写入当前知识库里的 Markdown 文件')
  if (!Array.isArray(input) || !input.length) throw new Error('需要一个非空的问答列表：[{"q":"…","a":"…"}]')
  if (input.length > MAX_QA) throw new Error(`一篇最多 ${MAX_QA} 个问题，请考虑拆分文档`)
  const text = fs.readFileSync(abs, 'utf8')
  const old = new Set((readReview(parseDoc(text).meta) ?? []).map((r) => r.id))
  const taken = new Set([...old, ...scan(root, config).items.map((i) => i.id)])
  const used = new Set<string>()
  const review = input.map((r: unknown, i): Qa => {
    const { id, q, a } = (r ?? {}) as Record<string, unknown>
    if (typeof q !== 'string' || !q.trim() || typeof a !== 'string' || !a.trim()) throw new Error(`第 ${i + 1} 条缺少 q 或 a`)
    if (id !== undefined && (typeof id !== 'string' || !old.has(id) || used.has(id))) throw new Error(`第 ${i + 1} 条的 id 不是这篇文档已有的，或重复了；新问题不要带 id`)
    const final = (id as string | undefined) ?? newId(taken)
    used.add(final)
    return { id: final, q: q.trim(), a: a.trim() }
  })
  writeAtomic(abs, withReview(text, review))
  return review
}
