import fs from 'node:fs'
import path from 'node:path'
import { relocate } from './docs.ts'
import { localFile, writeAtomic } from './files.ts'
import { cardId, type Item } from './scan.ts'

/** 一个问题当前的复习进度。日期都是本地日期 YYYY-MM-DD。 */
export type Row = {
  id: string
  path: string
  hash: string
  due: string
  last: string
  s: number
  d: number
  reps: number
  lapses: number
  mastered: boolean
  /** 最近一次提前复习且没答错的日期，当天不再重复出题 */
  early?: string
  /** 最近一次的评判 */
  grade?: 'right' | 'partial' | 'wrong'
}
export type Progress = { rows: Map<string, Row>; lost: { row: Row; candidates: string[] }[] }

const file = (vault: string) => path.join(vault, '.mindgrain', 'progress.jsonl')
const undoFile = (vault: string) => localFile(vault, 'undo.json')
const DATE = /^\d{4}-\d{2}-\d{2}$/

function readRows(vault: string): Map<string, Row> {
  const rows = new Map<string, Row>()
  if (!fs.existsSync(file(vault))) return rows
  fs.readFileSync(file(vault), 'utf8').split('\n').forEach((line, i) => {
    if (!line.trim()) return
    let row: Row
    try {
      row = JSON.parse(line) as Row
      if (!row.id || !DATE.test(row.due) || !DATE.test(row.last) || !(row.s > 0) || !(row.d > 0)) throw new Error()
    } catch { throw new Error(`进度文件第 ${i + 1} 行读不出来，可能有 Git 冲突没有解决：${file(vault)}`) }
    const same = rows.get(row.id)
    if (!same || row.last > same.last) rows.set(row.id, row)
  })
  return rows
}

/** 读进度，并把改名或移动过的卡片接回来。只在内存里改，下次保存时才写入。 */
export function loadProgress(vault: string, items: Item[]): Progress {
  const rows = readRows(vault)
  const byId = new Map(items.map((i) => [i.id, i]))
  const free = items.filter((i) => i.from === 'card' && !rows.has(i.id))
  const lost: Progress['lost'] = []
  const orphans = [...rows.values()].filter((r) => !byId.has(r.id) && r.id.startsWith('c-'))
  const moved = relocate(orphans, free, (p) => !fs.existsSync(path.join(vault, p)))
  for (const row of orphans) {
    const to = free.find((i) => i.path === moved.get(row.path))
    if (to) {
      rows.delete(row.id)
      rows.set(to.id, { ...row, id: to.id })
    } else if (!fs.existsSync(path.join(vault, row.path))) lost.push({ row, candidates: free.filter((i) => i.hash === row.hash).map((i) => i.path) })
  }
  for (const [id, row] of rows) {
    const item = byId.get(id)
    if (item) rows.set(id, { ...row, path: item.path, hash: item.hash })
  }
  return { rows, lost }
}

function save(vault: string, rows: Map<string, Row>) {
  fs.mkdirSync(path.dirname(file(vault)), { recursive: true })
  const sorted = [...rows.values()].sort((a, b) => (a.id < b.id ? -1 : 1))
  writeAtomic(file(vault), sorted.map((r) => `${JSON.stringify(r)}\n`).join(''))
}

/** 保存这一题的新进度；others 是一起被提前的前置知识。撤回时一并恢复。 */
export function update(vault: string, rows: Map<string, Row>, row: Row, others: Row[] = []) {
  const before = rows.get(row.id) ?? null
  const moved = others.map((o) => rows.get(o.id)!)
  for (const r of [...others, row]) rows.set(r.id, r)
  save(vault, rows)
  writeAtomic(undoFile(vault), JSON.stringify({ id: row.id, before, after: row, moved }))
}

/** 登记刚学会的问题；已经有进度的不动。返回新登记的。 */
export function enroll(vault: string, rows: Map<string, Row>, learnt: Row[]): Row[] {
  const added = learnt.filter((r) => !rows.has(r.id))
  for (const r of added) rows.set(r.id, r)
  if (added.length) save(vault, rows)
  return added
}

/** 去掉一篇文档的进度，返回去掉的，供撤回时放回。 */
export function forget(vault: string, doc: string): Row[] {
  const rows = readRows(vault), gone = [...rows.values()].filter((r) => r.path === doc)
  for (const r of gone) rows.delete(r.id)
  if (gone.length) save(vault, rows)
  return gone
}
export function putBack(vault: string, old: Row[]) {
  const rows = readRows(vault), lost = old.filter((r) => !rows.has(r.id))
  for (const r of lost) rows.set(r.id, r)
  if (lost.length) save(vault, rows)
}

/** 文档改名后，进度和“撤回评判”的记录都跟过去。卡片的 ID 由路径算出，所以会变。 */
export function follow(vault: string, from: string, to: string, items: Item[]) {
  const oldId = cardId(from), now = new Map(items.filter((i) => i.path === to).map((i) => [i.id, i]))
  const fix = <T extends Row | null>(r: T): T => {
    if (!r || r.path !== from) return r
    const id = r.id === oldId ? cardId(to) : r.id
    return { ...r, id, path: to, hash: now.get(id)?.hash ?? r.hash }
  }
  const rows = new Map([...readRows(vault).values()].map(fix).map((r) => [r.id, r]))
  save(vault, rows)
  if (fs.existsSync(undoFile(vault))) {
    const u = JSON.parse(fs.readFileSync(undoFile(vault), 'utf8')) as { id: string; before: Row | null; after: Row; moved?: Row[] }
    if (u.after.path === from) writeAtomic(undoFile(vault), JSON.stringify({ ...u, id: fix(u.after).id, before: fix(u.before), after: fix(u.after), moved: u.moved?.map(fix) }))
  }
}

/** 撤回最近一题。 */
export function undo(vault: string, rows: Map<string, Row>): string {
  if (!fs.existsSync(undoFile(vault))) throw new Error('没有可以撤回的评判')
  const { id, before, after, moved = [] } = JSON.parse(fs.readFileSync(undoFile(vault), 'utf8')) as { id: string; before: Row | null; after: Row; moved?: Row[] }
  const now = rows.get(id)
  if (!now || now.last !== after.last || now.reps !== after.reps) throw new Error('这一题的进度之后又变过，不能撤回')
  if (before) rows.set(id, before)
  else rows.delete(id)
  // 之后又答过的前置不动
  for (const m of moved) if (rows.get(m.id)?.reps === m.reps) rows.set(m.id, { ...rows.get(m.id)!, due: m.due })
  save(vault, rows)
  fs.rmSync(undoFile(vault))
  return id
}

/** 改名又改了内容时，由用户指定旧进度属于哪张卡片。 */
export function relink(vault: string, rows: Map<string, Row>, from: string, item: Item) {
  const row = rows.get(from)
  if (!row) throw new Error(`没有这条进度：${from}`)
  if (rows.has(item.id)) throw new Error(`这个问题已经有自己的进度：${item.path}`)
  rows.delete(from)
  rows.set(item.id, { ...row, id: item.id, path: item.path, hash: item.hash })
  save(vault, rows)
}
