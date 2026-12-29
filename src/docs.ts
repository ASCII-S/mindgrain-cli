import fs from 'node:fs'
import path from 'node:path'
import { isDeepStrictEqual } from 'node:util'
import { writeAtomic } from './files.ts'
import type { Qa } from './markdown.ts'

/**
 * 工具给文档记的东西：出的题、前置关系。放在知识库的 .mindgrain/docs.jsonl，不写进文档，免得动它的修改时间。
 * 文档头部手写的 review 和 prerequisites 照样读。
 */
export type Entry = {
  path: string
  /** 正文指纹，用来认出手动改名或移动过的文档 */
  hash: string
  /** hash 是出题时的正文，和现在不同就说明问答可能过时 */
  qa?: { hash: string; list: Qa[] }
  /** 直接前置的路径 */
  prereqs?: string[]
}
export type Entries = Map<string, Entry>
export type Known = { path: string; hash: string }

const file = (vault: string) => path.join(vault, '.mindgrain', 'docs.jsonl')
const base = (p: string) => path.posix.basename(p).toLowerCase()

/**
 * 手动改名、移动后，旧路径对应到哪篇：先看正文没变的，再看文件名没变的。两边都唯一才算。
 * 旧文档还在原处的（gone 为假），同名的只是另一篇。
 */
export function relocate(old: Known[], free: Known[], gone: (p: string) => boolean = () => true): Map<string, string> {
  const moved = new Map<string, string>(), taken = new Set<string>()
  const byHash = (k: Known) => k.hash, byName = (k: Known) => base(k.path)
  for (const key of [byHash, byName]) {
    for (const o of old.filter((x) => !moved.has(x.path) && (key === byHash || gone(x.path)))) {
      const hits = free.filter((f) => !taken.has(f.path) && key(f) === key(o))
      const rivals = old.filter((x) => !moved.has(x.path) && key(x) === key(o))
      if (hits.length === 1 && rivals.length === 1) { moved.set(o.path, hits[0]!.path); taken.add(hits[0]!.path) }
    }
  }
  return moved
}

function read(vault: string): Entries {
  const all: Entries = new Map()
  if (!fs.existsSync(file(vault))) return all
  fs.readFileSync(file(vault), 'utf8').split('\n').forEach((line, i) => {
    if (!line.trim()) return
    try {
      const e = JSON.parse(line) as Entry
      if (!e.path || !e.hash) throw new Error()
      all.set(e.path, e)
    } catch { throw new Error(`第 ${i + 1} 行读不出来，可能有 Git 冲突没有解决：${file(vault)}`) }
  })
  return all
}

/** 路径换了，或文档没了（to 为 undefined），条目和指向它的前置一起跟着变。 */
export function rename(all: Entries, moved: Map<string, string | undefined>): Entries {
  const now = (p: string) => (moved.has(p) ? moved.get(p) : p)
  return new Map([...all.values()].flatMap((e): [string, Entry][] => {
    const at = now(e.path)
    return at ? [[at, { ...e, path: at, ...(e.prereqs && { prereqs: e.prereqs.flatMap((p) => now(p) ?? []) }) }]] : []
  }))
}

/** 读出来并对上文档现在的位置。只在内存里改；找不到的先留着，文档可能还会回来。 */
export function load(vault: string, known: Known[]): Entries {
  const all = read(vault), here = new Map(known.map((k) => [k.path, k.hash]))
  const gone = [...all.values()].filter((e) => !here.has(e.path) && !fs.existsSync(path.join(vault, e.path)))
  const next = gone.length ? rename(all, relocate(gone, known.filter((k) => !all.has(k.path)))) : all
  for (const [p, e] of next) next.set(p, { ...e, hash: here.get(p) ?? e.hash })
  return next
}

export function save(vault: string, all: Entries) {
  // 既没有题和前置，也不是别人的前置，就不用留
  const used = new Set([...all.values()].flatMap((e) => e.prereqs ?? []))
  const rows = [...all.values()].filter((e) => e.qa || e.prereqs?.length || used.has(e.path)).sort((a, b) => (a.path < b.path ? -1 : 1))
  if (!rows.length && !fs.existsSync(file(vault))) return
  const text = rows.map(({ prereqs, ...e }) => `${JSON.stringify({ ...e, ...(prereqs?.length && { prereqs }) })}\n`).join('')
  if (fs.existsSync(file(vault)) && fs.readFileSync(file(vault), 'utf8') === text) return
  fs.mkdirSync(path.dirname(file(vault)), { recursive: true })
  writeAtomic(file(vault), text)
}

export function addPrereq(all: Entries, doc: Known, pre: Known) {
  for (const k of [doc, pre]) if (!all.has(k.path)) all.set(k.path, { path: k.path, hash: k.hash })
  const e = all.get(doc.path)!
  all.set(doc.path, { ...e, prereqs: [...new Set([...(e.prereqs ?? []), pre.path])] })
}

export type Undo = { path: string; before?: Entry; after?: Entry }[]
/** 记下一次写入动了哪些条目，供撤回。 */
export const changed = (before: Entries, after: Entries): Undo => [...new Set([...before.keys(), ...after.keys()])]
  .filter((p) => !isDeepStrictEqual(before.get(p), after.get(p))).map((p) => ({ path: p, before: before.get(p), after: after.get(p) }))
/** 之后又变过的条目不动。 */
export function restore(all: Entries, undo: Undo) {
  const same = (a?: Entry, b?: Entry) => isDeepStrictEqual([a?.qa, a?.prereqs ?? []], [b?.qa, b?.prereqs ?? []])
  for (const { path: p, before, after } of undo) if (same(all.get(p), after)) { if (before) all.set(p, before); else all.delete(p) }
}
