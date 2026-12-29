import fs from 'node:fs'
import path from 'node:path'
import { editable, type Config } from './config.ts'
import { addPrereq, save } from './docs.ts'
import { insideVault, writeDoc } from './files.ts'
import { parseDoc, withMeta } from './markdown.ts'
import type { Row } from './progress.ts'
import { linkResolver, listMarkdown, prereqNames, scan, type Item } from './scan.ts'

/** 文档之间的前置关系。只存直接前置，更远的前置和后置都由这里推出来。 */
export function graph(items: Item[]) {
  const docs = new Map<string, Item[]>()
  for (const i of items) docs.set(i.path, [...(docs.get(i.path) ?? []), i])
  const direct = (doc: string) => docs.get(doc)?.[0]?.prereqs ?? []
  /** 全部前置，由近到远，带层数。 */
  const upstream = (doc: string) => {
    const depth = new Map<string, number>()
    for (let level = [doc], n = 1; level.length; n++) {
      level = [...new Set(level.flatMap(direct))].filter((p) => p !== doc && !depth.has(p))
      for (const p of level) depth.set(p, n)
    }
    return depth
  }
  const dependents = (doc: string) => [...docs.keys()].filter((d) => direct(d).includes(doc))
  /** from 是否（间接）依赖 to */
  const reaches = (from: string, to: string) => {
    const seen = new Set<string>()
    const stack = [...direct(from)]
    while (stack.length) {
      const d = stack.pop()!
      if (d === to) return true
      if (!seen.has(d)) { seen.add(d); stack.push(...direct(d)) }
    }
    return false
  }
  return { docs, direct, upstream, dependents, reaches }
}
export type Graph = ReturnType<typeof graph>

/** 前置还没学会：没学过，或最近一次没答上来。不能复习的文档不算，否则会一直卡住。 */
export const notReady = (g: Graph, rows: Map<string, Row>, doc: string) =>
  (g.docs.get(doc) ?? []).some((i) => { const r = rows.get(i.id); return !r || r.grade === 'wrong' })

/** 新问题要等前置学会才出。互相依赖的不互相等。 */
export const waitsFor = (g: Graph, rows: Map<string, Row>, doc: string) =>
  g.direct(doc).filter((p) => notReady(g, rows, p) && !g.reaches(p, doc))

export function docState(g: Graph, rows: Map<string, Row>, doc: string): string {
  const items = g.docs.get(doc)
  if (!items) return '不能复习'
  const list = items.map((i) => rows.get(i.id))
  if (list.every((r) => r?.mastered)) return '已掌握'
  return list.some(Boolean) ? '学习中' : '未开始'
}

/** 在一篇文档的全文里加上直接前置，已有的不重复。names 是文档名。 */
export function withPrereqs(text: string, names: string[]): string {
  const now = prereqNames(parseDoc(text).meta), more = names.filter((n) => !now.includes(n))
  return more.length ? withMeta(text, { prerequisites: [...now, ...more].map((n) => `[[${n}]]`) }) : text
}

/** 记下或去掉直接前置。记在 .mindgrain 里，不动文档；只有去掉手写在文档头部的，才改文档。 */
export function setPrereqs(vault: string, config: Config, file: string, others: string[], remove = false): string[] {
  if (!others.length) throw new Error('请写明前置知识的文档')
  const { root, abs, rel } = insideVault(vault, file)
  const paths = listMarkdown(root).map((f) => f.rel)
  const resolve = linkResolver(paths)
  const targets = others.map((o) => {
    const p = resolve(o.replace(/^\[\[|\]\]$/g, '').replace(/^\.\//, ''))
    if (!p && !remove) throw new Error(`没有这个文档：${o}`)
    return p ?? o
  })
  const { items, docs, entries } = scan(root, config), g = graph(items)
  if (remove) {
    const text = fs.readFileSync(abs, 'utf8'), names = prereqNames(parseDoc(text).meta)
    const kept = names.filter((n) => !targets.includes(resolve(n) ?? n))
    if (kept.length < names.length) editable(config)
    if (kept.length < names.length) writeDoc(abs, withMeta(text, { prerequisites: kept.length ? kept.map((n) => `[[${n}]]`) : undefined }))
    const e = entries.get(rel)
    if (e?.prereqs) entries.set(rel, { ...e, prereqs: e.prereqs.filter((p) => !targets.includes(p)) })
  } else {
    const known = (p: string) => docs.find((d) => d.path === p)!
    if (!g.docs.has(rel)) throw new Error(`${rel} 还不能复习，先把它写成卡片或给它出题`)
    for (const p of targets) {
      if (p === rel) throw new Error('不能把自己设为前置')
      if (!g.docs.has(p)) throw new Error(`${p} 还不是独立的知识点，先把它写成卡片或给它出题`)
      if (g.reaches(p, rel)) throw new Error(`会形成循环：${p} 本身就依赖 ${rel}。可能需要拆出一张更基础的卡片`)
      if (!g.direct(rel).includes(p)) addPrereq(entries, known(rel), known(p))
    }
  }
  save(root, entries)
  return graph(scan(root, config).items).direct(rel)
}
