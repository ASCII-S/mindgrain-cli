#!/usr/bin/env node
import fs from 'node:fs'
import path from 'node:path'
import { parseArgs } from 'node:util'
import { stringify } from 'yaml'
import { CONFIG_PATH, findVault, parseConfig } from './config.ts'
import { check } from './check.ts'
import { insideVault, writeAtomic } from './files.ts'
import { draftConfig } from './init.ts'
import * as learn from './learn.ts'
import { docState, graph, notReady, setPrereqs } from './prereq.ts'
import { enroll, loadProgress, relink, undo, update, type Row } from './progress.ts'
import { setQa } from './qa.ts'
import { capture, pending, saveQuestions } from './questions.ts'
import { count, daysBetween, grade, GRADES, HARD_LAPSES, learnt, localToday, pullForward, queue, resolveFolder, reviewedOn, type Grade } from './review.ts'
import { inFolder, scan } from './scan.ts'
import { search } from './search.ts'

const HELP = `mindgrain：复习 Markdown 知识库

复习（只写 .mindgrain/，不改文档）：
  next                        取下一题：问题和文档路径
  record <ID> <评判>          记录 right、partial 或 wrong，并返回下一题
                              答错是因为前置忘了时，加 --forgot 前置文档，把它提前到明天
  undo                        撤回最近一题的评判
  stats                       查看总进度
  today                       列出今天复习过的题
  search <关键词…>            在库里搜索
  capture <问题> [--from ID]  暂存库里没有答案的新问题
  relink <旧ID> <文件>        文档改名又改内容后，把旧进度接到新文档

  next、record、stats 可加 --folder，只看某个文件夹，写最后一级名字即可
  next、record 可加 --more，做完当天的量后继续

理解与沉淀：
  questions save              把暂存的新问题写进文档的“待解问题”，并清空暂存
  learn start <文件>          开始读一份资料，从标准输入读要学会的问题 ["…"]
  learn list                  列出没读完的资料
  learn add <文件> <问题> [--for 序号]
                              中途加一个问题；--for 表示它是第几个问题的前置
  learn mark <文件> <序号> <状态> [--card 文档]
                              状态为 explained、saved 或 dropped；全部处理完自动删除记录
  learn clear <文件> [--keep] 不读了，删除记录；--keep 把没学完的转为待解问题
  learned <文件…>             刚学会库里已有的卡片，登记后明天开始复习
  prereq list <文件>          查看前置（含更远的）和后置
  prereq add <文件> <前置…>   把独立的知识点记为直接前置；remove 为去掉
  check <文件…>               检查重名、断链、脚注和能否复习
  qa set <文件>               从标准输入读 JSON 问答，写入文档头部

准备：
  init [--write]              生成配置草稿并试读；加 --write 才保存
  scan [--folder F] [--json]  读出全部问答
  scan --missing              列出还没有问答的文档

通用选项：
  --vault DIR    知识库位置，默认从当前目录向上找
  --config FILE  改用另一个配置文件`

function main() {
  const { values: o, positionals: [cmd, ...rest] } = parseArgs({
    allowPositionals: true,
    options: {
      vault: { type: 'string' }, config: { type: 'string' }, folder: { type: 'string' },
      write: { type: 'boolean' }, more: { type: 'boolean' }, from: { type: 'string' },
      card: { type: 'string' }, keep: { type: 'boolean' },
      for: { type: 'string' }, forgot: { type: 'string', multiple: true }, json: { type: 'boolean' }, missing: { type: 'boolean' }, help: { type: 'boolean', short: 'h' },
    },
  })
  if (o.help || !cmd) return console.log(HELP)

  if (cmd === 'init') {
    const vault = path.resolve(o.vault ?? '.')
    const file = path.join(vault, CONFIG_PATH)
    if (fs.existsSync(file)) throw new Error(`已经有配置：${file}`)
    const text = stringify(draftConfig(vault), { lineWidth: 0 })
    console.log(text)
    report(vault, text)
    if (!o.write) return console.log(`\n还没有保存。确认后运行 mindgrain init --write`)
    fs.mkdirSync(path.dirname(file), { recursive: true })
    writeAtomic(file, text)
    return console.log(`\n已保存到 ${file}`)
  }

  const vault = o.vault ? path.resolve(o.vault) : findVault('.')
  if (!vault) throw new Error('这个文件夹还没有初始化，请先在知识库根目录运行 mindgrain init')
  const configText = fs.readFileSync(o.config ?? path.join(vault, CONFIG_PATH), 'utf8')

  if (cmd === 'scan') {
    if (!o.json && !o.missing) return report(vault, configText, o.folder)
    const r = scan(vault, parseConfig(configText))
    const here = (p: string) => inFolder(p, o.folder ?? '.')
    const list = o.missing ? r.missing.filter(here) : r.items.filter((i) => here(i.path))
    return console.log(o.json ? JSON.stringify(list, null, 2) : list.join('\n'))
  }
  const command = REVIEW[cmd] ?? CONTENT[cmd]
  if (command) return console.log(JSON.stringify(command(vault, configText, rest, o), null, 2))
  throw new Error(`不认识的命令。\n\n${HELP}`)
}

type Options = { folder?: string; more?: boolean; from?: string; card?: string; keep?: boolean; for?: string; forgot?: string[] }
type Command = (vault: string, configText: string, args: string[], o: Options) => unknown

function open(vault: string, configText: string) {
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

const REVIEW: Record<string, Command> = {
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

const stdin = (): unknown => JSON.parse(fs.readFileSync(0, 'utf8'))
const CONTENT: Record<string, Command> = {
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

function report(vault: string, configText: string, folder = '.') {
  const r = scan(vault, parseConfig(configText))
  const items = r.items.filter((i) => inFolder(i.path, folder))
  const missing = r.missing.filter((p) => inFolder(p, folder))
  const cards = items.filter((i) => i.from === 'card').length
  console.log(`读到 ${items.length} 个问题：卡片 ${cards}，元数据 ${items.length - cards}`)
  const depth = folder === '.' ? 1 : folder.split('/').filter(Boolean).length + 1
  const counts = new Map<string, number>()
  for (const { path: p } of items) {
    const key = p.split('/').slice(0, -1).slice(0, depth).join('/') || '（根目录）'
    counts.set(key, (counts.get(key) ?? 0) + 1)
  }
  for (const [k, n] of counts) console.log(`  ${String(n).padStart(4)}  ${k}`)
  console.log(`还没有问答的文档 ${missing.length} 篇`)
  if (folder === '.') console.log(`按规则跳过 ${r.skipped} 篇`)
  if (r.stale.length) console.log(`正文改过、问答可能过时：\n${r.stale.map((p) => `  ${p}`).join('\n')}`)
  if (r.problems.length) console.log(`需要处理：\n${r.problems.map((p) => `  ${p.path}：${p.message}`).join('\n')}`)
}

try { main() } catch (e) {
  console.error(`错误：${(e as Error).message}`)
  process.exitCode = 1
}
