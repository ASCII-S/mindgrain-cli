import fs from 'node:fs'
import path from 'node:path'
import { check } from './check.ts'
import { parseConfig } from './config.ts'
import { insideVault } from './files.ts'
import * as inbox from './inbox.ts'
import * as learn from './learn.ts'
import { undoNote, writeNote, type Change } from './notes.ts'
import { docState, graph, notReady, setPrereqs } from './prereq.ts'
import { enroll, forget, loadProgress, relink, undo, update, type Row } from './progress.ts'
import { setQa } from './qa.ts'
import { capture, pending, saveQuestions } from './questions.ts'
import { count, daysBetween, grade, GRADES, HARD_LAPSES, learnt, localToday, pullForward, queue, resolveFolder, reviewedOn, type Grade } from './review.ts'
import { inFolder, scan } from './scan.ts'
import { search } from './search.ts'

/** 全部命令的实现。命令行和常驻服务都调用这里，规则只有一份。 */
export type Options = { folder?: string; more?: boolean; from?: string; card?: string; keep?: boolean; for?: string; forgot?: string[] }
export type Command = (vault: string, configText: string, args: string[], o: Options) => unknown

export function open(vault: string, configText: string) {
  const config = parseConfig(configText)
  const { items, stale, missing } = scan(vault, config)
  const { rows, lost } = loadProgress(vault, items)
  // MINDGRAIN_TODAY 只供测试
  const today = process.env.MINDGRAIN_TODAY ?? localToday()
  const g = graph(items)
  const states = (docs: Iterable<string>) => [...docs].map((d) => ({ path: d, state: docState(g, rows, d), ...(notReady(g, rows, d) && { needs_study: true }) }))
  const find = (id = '') => items.find((i) => i.id === id) ?? fail(`没有这个问题：${id}`)
  const next = (o: Options) => {
    if (!items.length) return { no_questions: true, documents_without_questions: missing.length }
    const folder = o.folder ? resolveFolder(items, o.folder) : '.'
    const { list, done } = queue(config, items, rows, today, { folder, more: o.more })
    const first = list[0]
    if (!first) {
      const more = !o.more && queue(config, items, rows, today, { folder, more: true }).list.length > 0
      return { finished: true, reviewed_today: reviewedOn(items, rows, today).length, can_continue: more, total: count(items, rows), new_questions: pending(vault).length }
    }
    const { id, question, path: p } = first.item
    return {
      id, question, path: p, kind: first.kind,
      ...(!o.more && { position: `${done + 1}/${done + list.length}` }),
      ...(first.item.prereqs.length && { prerequisites: states(first.item.prereqs) }),
      ...(stale.includes(p) && { note: '原文改过，问答可能过时' }),
    }
  }
  return { config, items, rows, lost, today, g, states, find, next }
}
const fail = (msg: string): never => { throw new Error(msg) }
const gap = (r?: Row) => (r ? daysBetween(r.last, r.due) : null)

export const REVIEW: Record<string, Command> = {
  next: (vault, text, _, o) => open(vault, text).next(o),
  record(vault, text, [id, g], o) {
    const s = open(vault, text)
    if (!GRADES.includes(g as Grade)) fail(`评判应为 ${GRADES.join('、')}`)
    if (o.folder) resolveFolder(s.items, o.folder)
    const item = s.find(id)
    const before = s.rows.get(item.id)
    const row = grade(s.config, item, before, g as Grade, s.today)
    const forgot = (o.forgot ?? []).flatMap((f) => {
      const doc = f.normalize('NFC').replace(/^\.\//, '')
      if (!s.g.upstream(item.path).has(doc)) fail(`${f} 不是这一题的前置；确认是的话先用 prereq add 记下`)
      return s.g.docs.get(doc) ?? []
    })
    if (forgot.length && g !== 'wrong') fail('--forgot 只在答错时使用')
    const moved = forgot.flatMap((i) => s.rows.get(i.id) ?? []).map((r) => pullForward(r, s.today))
    update(vault, s.rows, row, moved)
    return {
      recorded: g, next_due: row.due, interval_days: { before: gap(before), after: gap(row) },
      ...(row.mastered && !before?.mastered && { newly_mastered: true }),
      ...(g === 'wrong' && row.lapses >= HARD_LAPSES && { hint: `已经答错 ${row.lapses} 次，建议重讲，或拆成更小的问题` }),
      ...(moved.length && { pulled_forward: moved.map((r) => ({ path: r.path, next_due: r.due })) }),
      next: s.next(o),
    }
  },
  undo(vault, text) {
    const s = open(vault, text)
    const id = undo(vault, s.rows)
    return { undone: id, question: s.items.find((i) => i.id === id)?.question }
  },
  stats(vault, text, _, o) {
    const s = open(vault, text)
    const folder = o.folder ? resolveFolder(s.items, o.folder) : '.'
    const items = s.items.filter((i) => inFolder(i.path, folder))
    const depth = folder === '.' ? 1 : folder.split('/').length + 1
    const groups = Object.groupBy(items, (i) => i.path.split('/').slice(0, -1).slice(0, depth).join('/') || '（根目录）')
    return {
      folder, total: count(items, s.rows), reviewed_today: reviewedOn(s.items, s.rows, s.today).length,
      folders: Object.fromEntries(Object.entries(groups).map(([k, v]) => [k, count(v!, s.rows)])),
      ...(s.lost.length && { lost: s.lost.map(({ row, candidates }) => ({ id: row.id, path: row.path, candidates })) }),
    }
  },
  today(vault, text) {
    const s = open(vault, text)
    const list = reviewedOn(s.items, s.rows, s.today)
    return {
      date: s.today, count: list.length,
      reviewed: list.map(({ item, row }) => ({
        question: item.question, path: item.path, grade: row.grade ?? null, next_due: row.due, times: row.reps, mastered: row.mastered,
      })),
    }
  },
  search: (vault, _, words) => search(vault, words),
  capture(vault, text, words, o) {
    const s = open(vault, text)
    return { captured: capture(vault, words.join(' '), s.today, o.from && s.find(o.from).path) }
  },
  relink(vault, text, [id = '', file = '']) {
    const s = open(vault, text)
    const found = s.items.filter((i) => i.path === file.normalize('NFC'))
    if (found.length !== 1) fail(`需要一个只含一个问题的文档：${file}`)
    relink(vault, s.rows, id, found[0]!)
    return { relinked: found[0]!.path }
  },
}

/** 刚讲通的文档从明天开始复习，不和其他新题一起排队。 */
function enrollDocs(vault: string, text: string, files: string[]) {
  if (!files.length) fail('请写明学会了哪篇文档')
  const s = open(vault, text)
  const rows = files.flatMap((f) => {
    const { rel } = insideVault(vault, f)
    return (s.g.docs.get(rel) ?? fail(`${rel} 还不能复习`)).map((i) => learnt(s.config, i, s.today))
  })
  return { first_review: enroll(vault, s.rows, rows).map((r) => ({ path: r.path, due: r.due })) }
}

export function writeAndEnroll(vault: string, text: string, change: Change) {
  const { path: rel } = writeNote(vault, change)
  const reviewable = change.before === null && open(vault, text).g.docs.has(rel)
  return { path: rel, ...(reviewable && enrollDocs(vault, text, [rel])) }
}
function undoWrite(vault: string, text: string) {
  const r = undoNote(vault)
  if (r.removed) forget(vault, loadProgress(vault, scan(vault, parseConfig(text)).items).rows, r.path)
  return r
}

const stdin = (): unknown => JSON.parse(fs.readFileSync(0, 'utf8'))
export const CONTENT: Record<string, Command> = {
  questions(vault, text, [action]) {
    if (action !== 'save') fail('用法：questions save')
    const file = parseConfig(text).questions
    return { saved: saveQuestions(vault, file), file }
  },
  qa(vault, text, [action, file = '']) {
    if (action !== 'set' || !file) fail('用法：qa set <文件>')
    return { ok: true, review: setQa(vault, parseConfig(text), file, stdin()) }
  },
  learned: (vault, text, files) => enrollDocs(vault, text, files),
  prereq(vault, text, [action, file = '', ...others]) {
    if (action === 'add' || action === 'remove') return { file, prerequisites: setPrereqs(vault, parseConfig(text), file, others, action === 'remove') }
    if (action !== 'list' || !file) fail('用法：prereq list <文件>，或 prereq add|remove <文件> <前置…>')
    const s = open(vault, text)
    const { rel } = insideVault(vault, file)
    const up = s.g.upstream(rel)
    return {
      file: rel, state: docState(s.g, s.rows, rel),
      prerequisites: s.states(up.keys()).map((p) => ({ ...p, depth: up.get(p.path) })),
      dependents: s.states(s.g.dependents(rel)),
    }
  },
  /** 新建或整篇替换一篇文档；新文档能复习的话，明天开始考。 */
  note(vault, text, [action, file = '']) {
    if (action === 'undo') return undoWrite(vault, text)
    if (action !== 'write' || !file) fail('用法：note write <文件>，或 note undo')
    const abs = path.join(vault, file)
    return writeAndEnroll(vault, text, { path: file, before: fs.existsSync(abs) ? fs.readFileSync(abs, 'utf8') : null, after: fs.readFileSync(0, 'utf8') })
  },
  inbox(_, __, [action = 'list', ...args]) {
    if (action === 'list') return inbox.list()
    if (action === 'add') return inbox.add({ text: args.join(' ') })
    if (action === 'show') return inbox.get(args[0] ?? '')
    if (action === 'remove') { inbox.remove(args[0] ?? ''); return { removed: args[0] } }
    return fail('inbox 后面应为 list、add、show 或 remove')
  },
  check: (vault, text, files) => check(vault, parseConfig(text), files),
  learn(vault, text, [action, file = '', ...args], o) {
    const today = process.env.MINDGRAIN_TODAY ?? localToday()
    if (action === 'list') return learn.list(vault, today)
    if (!file) fail('请写明是哪份资料')
    if (action === 'start') return learn.start(vault, file, stdin(), today)
    if (action === 'add') return learn.add(vault, file, args.join(' '), today, o.for === undefined ? undefined : Number(o.for), parseConfig(text).prereq_depth)
    if (action === 'mark') {
      const result = learn.mark(vault, parseConfig(text), file, Number(args[0]), args[1] ?? '', today, o.card)
      return args[1] === 'saved' ? { ...result, ...enrollDocs(vault, text, [o.card!]) } : result
    }
    if (action === 'clear') return learn.clear(vault, file, today, o.keep)
    return fail('learn 后面应为 start、list、add、mark 或 clear')
  },
}
