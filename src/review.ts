import { createEmptyCard, fsrs, Rating, State, type Card, type Grade as FsrsGrade } from 'ts-fsrs'
import type { Config } from './config.ts'
import { graph, waitsFor } from './prereq.ts'
import type { Row } from './progress.ts'
import { inFolder, type Item } from './scan.ts'

export const GRADES = ['right', 'partial', 'wrong'] as const
export type Grade = (typeof GRADES)[number]
const RATING: Record<Grade, FsrsGrade> = { right: Rating.Good, partial: Rating.Hard, wrong: Rating.Again }
const MASTERED_DAYS = 30
const EXTRA_NEW = 10
export const HARD_LAPSES = 4

const at = (day: string) => new Date(`${day}T00:00:00Z`)
const dayOf = (d: Date) => d.toISOString().slice(0, 10)
export const daysBetween = (a: string, b: string) => Math.round((+at(b) - +at(a)) / 864e5)
export function localToday(now = new Date()): string {
  return [now.getFullYear(), now.getMonth() + 1, now.getDate()].map((n) => String(n).padStart(2, '0')).join('-')
}

const scheduler = (c: Config) => fsrs({
  request_retention: c.retention, maximum_interval: c.max_interval, enable_fuzz: false, enable_short_term: false,
})
const toCard = (r: Row): Card => ({
  ...createEmptyCard(at(r.last)), due: at(r.due), stability: r.s, difficulty: r.d, reps: r.reps, lapses: r.lapses,
  scheduled_days: daysBetween(r.last, r.due), state: State.Review, last_review: at(r.last),
})

/** 算出答完这一题后的进度。提前复习只要没答错，就不改下次日期。 */
export function grade(config: Config, item: Item, row: Row | undefined, g: Grade, today: string): Row {
  if (row && (row.last >= today || row.early === today)) throw new Error('这一题今天已经记过了；要改判请先运行 undo')
  if (row && today < row.due && g !== 'wrong') return { ...row, reps: row.reps + 1, early: today, grade: g }
  const { card } = scheduler(config).next(row ? toCard(row) : createEmptyCard(at(today)), at(today), RATING[g])
  const kept = g === 'partial' && !!row?.mastered
  return {
    id: item.id, path: item.path, hash: item.hash, due: dayOf(card.due), last: today,
    s: Number(card.stability.toFixed(4)), d: Number(card.difficulty.toFixed(4)),
    reps: (row?.reps ?? 0) + 1, grade: g,
    // 新问题第一次答不出不算答错
    lapses: (row?.lapses ?? 0) + (row && g === 'wrong' ? 1 : 0),
    mastered: kept || (g === 'right' && !!row && (row.mastered || daysBetween(row.last, today) >= MASTERED_DAYS)),
  }
}

/** 读资料时刚讲通：不算复习过，明天开始考。 */
export function learnt(config: Config, item: Item, today: string): Row {
  const row = pullForward(grade(config, item, undefined, 'right', today), today)
  return { ...row, reps: 0 }
}

/** 前置忘了：提前到明天再考，其他不变。 */
export const pullForward = (row: Row, today: string): Row => {
  const tomorrow = dayOf(new Date(+at(today) + 864e5))
  return row.due > tomorrow ? { ...row, due: tomorrow } : row
}

export type Pick = { item: Item; kind: 'due' | 'weak' | 'new' }
export type Queue = { list: Pick[]; done: number }

/**
 * 当天的队列完全由进度推算，不另存文件，所以漏几天会自动重排。
 * more 为无尽模式：其余到期的 → 薄弱的 → 新的。
 */
export function queue(config: Config, items: Item[], rows: Map<string, Row>, today: string, opts: { folder?: string; more?: boolean } = {}): Queue {
  const f = scheduler(config)
  const forget = new Map<string, number>()
  const g = graph(items)
  const inScope = (p: string) => inFolder(p, opts.folder ?? '.')
  // 只复习某个文件夹时，文件夹外没学过的前置也要先学
  const needed = new Set([...g.docs.keys()].filter(inScope).flatMap((d) => [...g.upstream(d).keys()]))
  const due: Pick[] = [], weak: Pick[] = [], fresh: Pick[] = []
  for (const item of items) {
    const row = rows.get(item.id)
    if (!inScope(item.path) && (row || !needed.has(item.path))) continue
    if (!row) { if (!waitsFor(g, rows, item.path).length) fresh.push({ item, kind: 'new' }) }
    else if (row.last >= today || row.early === today) continue
    else {
      forget.set(item.id, 1 - f.retrievability(toCard(row), at(today)))
      if (row.due <= today) due.push({ item, kind: 'due' })
      else if (!row.mastered) weak.push({ item, kind: 'weak' })
    }
  }
  const byForget = (a: Pick, b: Pick) => forget.get(b.item.id)! - forget.get(a.item.id)! || (a.item.id < b.item.id ? -1 : 1)
  due.sort(byForget)
  weak.sort(byForget)
  // ID 本身是散列或随机值，按它排就是固定的混排
  fresh.sort((a, b) => (a.item.id < b.item.id ? -1 : 1))

  const ids = new Set(items.map((i) => i.id))
  const todays = [...rows.values()].filter((r) => r.last === today && r.reps > 0 && ids.has(r.id))
  const introduced = todays.filter((r) => r.reps === 1).length
  const room = (limit: number) => fresh.slice(0, Math.max(0, limit - introduced))
  if (opts.more) return { list: [...due, ...weak, ...room(config.new_per_day + EXTRA_NEW)], done: todays.length }
  return { list: [...due, ...room(config.new_per_day)].slice(0, Math.max(0, config.daily - todays.length)), done: todays.length }
}

/** 今天答过的题，包括无尽模式里提前复习的。 */
export function reviewedOn(items: Item[], rows: Map<string, Row>, today: string): { item: Item; row: Row }[] {
  return items.flatMap((item) => {
    const row = rows.get(item.id)
    return row && row.reps > 0 && (row.last === today || row.early === today) ? [{ item, row }] : []
  })
}

export type Count = { mastered: number; learning: number; unstarted: number }
export function count(items: Item[], rows: Map<string, Row>): Count {
  const c = { mastered: 0, learning: 0, unstarted: 0 }
  for (const i of items) {
    const r = rows.get(i.id)
    c[!r ? 'unstarted' : r.mastered ? 'mastered' : 'learning']++
  }
  return c
}

/** 用户只说最后一级名字时，找到对应的文件夹。 */
export function resolveFolder(items: Item[], input: string): string {
  const want = input.normalize('NFC').replace(/^\.?\/+|\/+$/g, '').toLowerCase()
  if (!want || want === '.') return '.'
  const all = new Set<string>()
  for (const { path: p } of items) {
    const parts = p.split('/').slice(0, -1)
    parts.forEach((_, i) => all.add(parts.slice(0, i + 1).join('/')))
  }
  const list = [...all]
  const exact = list.find((f) => f.toLowerCase() === want)
  if (exact) return exact
  const named = list.filter((f) => f.toLowerCase().endsWith(`/${want}`))
  const found = named.length ? named : list.filter((f) => f.split('/').at(-1)!.toLowerCase().includes(want))
  if (found.length === 1) return found[0]!
  throw new Error(found.length ? `有多个文件夹符合“${input}”，请写完整路径：\n${found.slice(0, 20).join('\n')}` : `没有找到有问题可复习的文件夹：${input}`)
}
