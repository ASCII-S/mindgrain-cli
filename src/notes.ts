import fs from 'node:fs'
import path from 'node:path'
import type { Config } from './config.ts'
import { insideVault, localFile, writeAtomic } from './files.ts'
import { parseDoc, withMeta } from './markdown.ts'
import { listMarkdown } from './scan.ts'

/** 一次待确认的改动。before 为 null 表示新建。 */
export type Change = { path: string; before: string | null; after: string }
export type DiffLine = { kind: 'same' | 'add' | 'del' | 'gap'; text: string }

const UNDO = 'note-undo.json'

/** 新文档的文件名：去掉文件系统和 Obsidian 链接不支持的字符。 */
export const safeName = (title: string) => title.normalize('NFC').replace(/[\\/:*"<>|#^[\]]/g, ' ').replace(/\s+/g, ' ').trim().replace(/^\.+/, '').slice(0, 80)

/** 列出能放文档的文件夹。 */
export const folders = (vault: string, config: Config) =>
  [...new Set(listMarkdown(vault).map((f) => path.posix.dirname(f.rel)))]
    .filter((d) => config.include.some((i) => i === '.' || d === i || d.startsWith(`${i}/`)) && !d.split('/').some((p) => config.exclude.includes(p)) && !config.exclude.includes(d)).sort()

/** 按卡片规则补齐元数据；前置只由用户触发，新建时一律留空。 */
export function finishCard(config: Config, text: string, today: string): string {
  const { meta } = parseDoc(text)
  const set: Record<string, unknown> = { ...(config.card?.match ?? {}), created: today }
  if (meta.prerequisites) set.prerequisites = null
  return withMeta(text.trimStart(), set)
}

/**
 * 把 agent 给的“查找 / 替换”应用到原文。每段原文必须恰好出现一次，否则整体放弃。
 */
export function applyEdits(text: string, answer: string): string {
  const blocks = [...answer.matchAll(/^<{5,} *原文[^\n]*\n([\s\S]*?)^={5,}[ \t]*\n([\s\S]*?)^>{5,}[^\n]*$/gm)]
  if (!blocks.length) throw new Error('agent 没有给出可以应用的修改')
  let out = text
  for (const [, from = '', to = ''] of blocks) {
    const old = from.replace(/\n$/, '')
    if (!old.trim()) throw new Error('有一处修改没有写明原文')
    const at = out.indexOf(old)
    if (at < 0 || out.indexOf(old, at + 1) >= 0) throw new Error(`有一处修改对不上原文：${old.slice(0, 40)}`)
    out = out.slice(0, at) + to.replace(/\n$/, '') + out.slice(at + old.length)
  }
  if (out === text) throw new Error('改完和原来一样')
  return out
}

/** 按行比较，只保留改动附近的几行。 */
export function diff(before: string, after: string, around = 2): DiffLine[] {
  const a = before.split('\n'), b = after.split('\n')
  let s = 0
  while (s < a.length && s < b.length && a[s] === b[s]) s++
  let e = 0
  while (e < a.length - s && e < b.length - s && a.at(-1 - e) === b.at(-1 - e)) e++
  const x = a.slice(s, a.length - e), y = b.slice(s, b.length - e)
  const all: DiffLine[] = a.slice(0, s).map((text) => ({ kind: 'same', text }))
  if (x.length * y.length > 4e6) {
    all.push(...x.map((text) => ({ kind: 'del' as const, text })), ...y.map((text) => ({ kind: 'add' as const, text })))
  } else {
    const n = Array.from({ length: x.length + 1 }, () => new Uint32Array(y.length + 1))
    for (let i = x.length - 1; i >= 0; i--) for (let j = y.length - 1; j >= 0; j--) n[i]![j] = x[i] === y[j] ? n[i + 1]![j + 1]! + 1 : Math.max(n[i + 1]![j]!, n[i]![j + 1]!)
    let i = 0, j = 0
    while (i < x.length || j < y.length) {
      if (i < x.length && j < y.length && x[i] === y[j]) { all.push({ kind: 'same', text: x[i]! }); i++; j++ }
      else if (i < x.length && (j === y.length || n[i + 1]![j]! >= n[i]![j + 1]!)) all.push({ kind: 'del', text: x[i++]! })
      else all.push({ kind: 'add', text: y[j++]! })
    }
  }
  all.push(...a.slice(a.length - e).map((text) => ({ kind: 'same' as const, text })))
  const near = all.map((_, i) => all.slice(Math.max(0, i - around), i + around + 1).some((l) => l.kind !== 'same'))
  return all.flatMap((l, i) => (near[i] ? [l] : near[i - 1] || i === 0 ? [{ kind: 'gap' as const, text: '' }] : []))
}

/** 用户确认后写入。原文在这期间变过就拒绝，避免盖掉别处的修改。 */
export function writeNote(vault: string, { path: rel, before, after }: Change): { path: string } {
  if (!after.trim()) throw new Error('内容是空的')
  const doc = parseDoc(after)
  if (doc.error) throw new Error(`元数据有语法错误，未写入：${doc.error}`)
  if (before === null) {
    const root = fs.realpathSync(vault)
    const clean = path.posix.normalize(rel.normalize('NFC'))
    if (path.isAbsolute(clean) || clean.split('/').some((p) => p === '..' || p.startsWith('.')) || !clean.endsWith('.md')) throw new Error(`不能写到这里：${rel}`)
    const folder = path.join(root, path.dirname(clean))
    if (!fs.existsSync(folder)) throw new Error(`没有这个文件夹：${path.dirname(clean)}`)
    if (!(fs.realpathSync(folder) + path.sep).startsWith(root + path.sep)) throw new Error(`不能写到这里：${rel}`)
    const name = path.basename(clean).toLowerCase()
    const twin = listMarkdown(root).find((f) => path.basename(f.rel).toLowerCase() === name)
    if (twin) throw new Error(`已经有同名文档：${twin.rel}`)
    fs.writeFileSync(path.join(root, clean), after, { flag: 'wx' })
    rel = clean
  } else {
    const found = insideVault(vault, rel)
    if (fs.readFileSync(found.abs, 'utf8') !== before) throw new Error('这篇文档刚才又变过，请重新生成修改')
    writeAtomic(found.abs, after)
    rel = found.rel
  }
  writeAtomic(localFile(vault, UNDO), JSON.stringify({ path: rel, before, after } satisfies Change))
  return { path: rel }
}

/** 撤回最近一次写入；写入后又改过的不动。 */
export function undoNote(vault: string): { path: string; removed: boolean } {
  const file = localFile(vault, UNDO)
  if (!fs.existsSync(file)) throw new Error('没有可以撤回的写入')
  const { path: rel, before, after } = JSON.parse(fs.readFileSync(file, 'utf8')) as Change
  const { abs } = insideVault(vault, rel)
  if (fs.readFileSync(abs, 'utf8') !== after) throw new Error('写入后又改过，不能自动撤回')
  if (before === null) fs.rmSync(abs)
  else writeAtomic(abs, before)
  fs.rmSync(file)
  return { path: rel, removed: before === null }
}
