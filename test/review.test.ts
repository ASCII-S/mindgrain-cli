import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { test, type TestContext } from 'node:test'
import { DEFAULTS, parseConfig } from '../src/config.ts'
import type { Row } from '../src/progress.ts'
import { daysBetween, grade, queue, resolveFolder, type Grade } from '../src/review.ts'
import type { Item } from '../src/scan.ts'
import { addQuestion } from '../src/questions.ts'

const item = (id: string, p = `A/${id}.md`): Item => ({ id, path: p, question: id, from: 'card', hash: id, prereqs: [] })
const plus = (day: string, n: number) => new Date(Date.parse(`${day}T00:00:00Z`) + n * 864e5).toISOString().slice(0, 10)
const START = '2027-01-01'

function run(grades: Grade[], late: Record<number, number> = {}) {
  let row: Row | undefined
  const gaps: number[] = []
  grades.forEach((g, i) => {
    row = grade(DEFAULTS, item('x'), row, g, row ? plus(row.due, late[i] ?? 0) : START)
    gaps.push(daysBetween(row.last, row.due))
  })
  return { gaps, row: row! }
}

test('排期与规则里的例子一致', () => {
  assert.deepEqual(run(['right', 'right', 'right', 'right']).gaps, [3, 14, 57, 180])
  assert.deepEqual(run(['right', 'right', 'wrong', 'right', 'right', 'right']).gaps, [3, 14, 2, 5, 13, 29])
  assert.deepEqual(run(['partial', 'partial', 'partial', 'right', 'right']).gaps, [2, 4, 9, 20, 40])
  assert.deepEqual(run(['wrong', 'right', 'right', 'right']).gaps, [1, 3, 8, 22])
  assert.deepEqual(run(['right', 'right', 'right', 'right'], { 2: 10 }).gaps, [3, 14, 76, 180])
})

test('隔 30 天以上答对才算已掌握，答错退回；新问题第一次答不出不算答错', () => {
  assert.equal(run(['right', 'right', 'right']).row.mastered, false)
  const { row } = run(['right', 'right', 'right', 'right'])
  assert.equal(row.mastered, true)
  assert.equal(grade(DEFAULTS, item('x'), row, 'partial', row.due).mastered, true)
  const wrong = grade(DEFAULTS, item('x'), row, 'wrong', row.due)
  assert.deepEqual([wrong.mastered, wrong.lapses], [false, 1])
  assert.equal(run(['wrong']).row.lapses, 0)
})

test('提前复习：没答错不改日期，答错就重排；同一天不能记两次', () => {
  const { row } = run(['right', 'right'])
  const day = plus(row.last, 5)
  const ok = grade(DEFAULTS, item('x'), row, 'right', day)
  assert.deepEqual([ok.due, ok.last, ok.early], [row.due, row.last, day])
  assert.throws(() => grade(DEFAULTS, item('x'), ok, 'wrong', day), /今天已经记过/)
  const bad = grade(DEFAULTS, item('x'), row, 'wrong', day)
  assert.ok(bad.due < row.due && bad.due > day)
  assert.throws(() => grade(DEFAULTS, item('x'), bad, 'right', day), /今天已经记过/)
})

test('队列：到期优先，新题和总数有上限；漏几天自动重排；无尽模式继续', () => {
  const items = Array.from({ length: 60 }, (_, i) => item(`k${String(i).padStart(2, '0')}`))
  const config = { ...DEFAULTS, daily: 8, new_per_day: 3 }
  const rows = new Map<string, Row>()
  const day = (today: string, more = false) => {
    let n = 0
    for (;;) {
      const p = queue(config, items, rows, today, { more }).list[0]
      if (!p) return n
      rows.set(p.item.id, grade(config, p.item, rows.get(p.item.id), 'right', today))
      n++
    }
  }
  assert.equal(day(START), 3)
  assert.equal(day(START), 0)
  assert.equal(day(START, true), 10)
  assert.equal(day(START, true), 0)
  const later = plus(START, 40)
  const kinds = queue(config, items, rows, later).list.map((p) => p.kind)
  assert.deepEqual(kinds, Array(8).fill('due'))
  assert.equal(day(later), 8)
  assert.equal(day(later), 0)
  // 其余到期 5 题，新题最多 3+10；当天刚答过的不会再出现
  assert.equal(day(later, true), 5 + 13)
})

test('文件夹可以只写最后一级；不唯一时要求写全', () => {
  const items = [item('a', 'P/NCCL/a.md'), item('b', 'P/NCCL/子/b.md'), item('c', 'D/X/c.md'), item('d', 'P/X/d.md')]
  assert.equal(resolveFolder(items, 'nccl'), 'P/NCCL')
  assert.equal(resolveFolder(items, 'P/X/'), 'P/X')
  assert.throws(() => resolveFolder(items, 'X'), /多个/)
  assert.throws(() => resolveFolder(items, '没有'), /没有找到/)
  assert.deepEqual(queue(DEFAULTS, items, new Map(), START, { folder: 'P/NCCL' }).list.map((p) => p.item.id), ['a', 'b'])
})

function vault(t: TestContext) {
  const v = fs.mkdtempSync(path.join(os.tmpdir(), 'mindgrain-'))
  t.after(() => fs.rmSync(v, { recursive: true }))
  fs.mkdirSync(path.join(v, 'A'))
  for (const n of ['一', '二', '三']) fs.writeFileSync(path.join(v, `A/${n}.md`), `---\ndoc: card\n---\n# 简略回答\n秘密${n}\n`)
  const cli = path.resolve(import.meta.dirname, '../src/cli.ts')
  const raw = (args: string[], today = START) => spawnSync(process.execPath, [cli, ...args], { cwd: v, encoding: 'utf8', env: { ...process.env, MINDGRAIN_TODAY: today } })
  const run = (...args: string[]) => {
    const r = raw(args)
    assert.equal(r.status, 0, r.stderr)
    return JSON.parse(r.stdout)
  }
  assert.equal(raw(['init', '--write']).status, 0)
  return { v, raw, run, progress: path.join(v, '.mindgrain/progress.jsonl') }
}

test('命令行走一遍：出题不泄露答案，记录后返回下一题，可以撤回', (t) => {
  const { v, raw, run, progress } = vault(t)
  const notes = () => fs.readdirSync(path.join(v, 'A')).map((f) => fs.readFileSync(path.join(v, 'A', f), 'utf8')).join()
  const before = notes()
  const times = () => fs.readdirSync(path.join(v, 'A')).map((f) => fs.statSync(path.join(v, 'A', f)).mtimeMs)
  const mtimes = times()
  const q = run('next')
  assert.equal(q.position, '1/3')
  assert.ok(!JSON.stringify(q).includes('秘密'))
  assert.equal(q.path, `A/${q.question}.md`)
  const r = run('record', q.id, 'right')
  assert.deepEqual([r.interval_days, r.next.position], [{ before: null, after: 3 }, '2/3'])
  assert.ok(!JSON.stringify(r).includes('秘密'))
  assert.match(raw(['record', q.id, 'wrong']).stderr, /今天已经记过/)
  assert.equal(run('undo').undone, q.id)
  assert.equal(run('next').id, q.id)
  assert.match(raw(['undo']).stderr, /没有可以撤回/)
  let next = run('record', q.id, 'wrong').next
  while (!next.finished) next = run('record', next.id, 'right').next
  assert.deepEqual([next.reviewed_today, next.total], [3, { mastered: 0, learning: 3, unstarted: 0 }])
  const today = run('today')
  assert.deepEqual([today.count, today.reviewed.find((r: { path: string }) => r.path === q.path).grade], [3, 'wrong'])
  assert.equal(JSON.parse(raw(['today'], plus(START, 1)).stdout).count, 0)
  const ids = fs.readFileSync(progress, 'utf8').trim().split('\n').map((l) => JSON.parse(l).id)
  assert.deepEqual(ids, [...ids].sort())
  assert.equal(notes(), before, '复习不改笔记')
  assert.deepEqual(times(), mtimes, '也不改文档的修改时间')
})

test('没初始化会提示；全是普通笔记时提示先出题', (t) => {
  const { v, raw, run } = vault(t)
  for (const n of ['一', '二', '三']) fs.writeFileSync(path.join(v, `A/${n}.md`), '普通笔记\n')
  assert.deepEqual(run('next'), { no_questions: true, documents_without_questions: 3 })
  fs.rmSync(path.join(v, '.mindgrain'), { recursive: true })
  assert.match(raw(['next']).stderr, /还没有初始化/)
})

test('改名后进度不丢；改名又改内容时可以手动接回；进度文件损坏时不覆盖', (t) => {
  const { v, raw, run, progress } = vault(t)
  const ids = JSON.parse(raw(['scan', '--json']).stdout) as Item[]
  const one = ids.find((i) => i.question === '一')!, two = ids.find((i) => i.question === '二')!
  run('record', one.id, 'right'); run('record', two.id, 'right')
  fs.mkdirSync(path.join(v, 'B'))
  fs.renameSync(path.join(v, 'A/一.md'), path.join(v, 'A/新名.md'))
  assert.equal(run('stats').total.learning, 2)
  assert.equal(run('stats').lost, undefined)
  fs.rmSync(path.join(v, 'A/二.md'))
  fs.writeFileSync(path.join(v, 'A/二改.md'), '---\ndoc: card\n---\n# 简略回答\n全新\n')
  const { lost, total } = run('stats')
  assert.deepEqual([lost, total.learning], [[{ id: two.id, path: 'A/二.md', candidates: [] }], 1])
  run('relink', two.id, 'A/二改.md')
  assert.equal(run('stats').total.learning, 2)
  const text = `<<<<<<< HEAD\n${fs.readFileSync(progress, 'utf8')}`
  fs.writeFileSync(progress, text)
  assert.match(raw(['record', ids[2]!.id, 'right']).stderr, /Git 冲突/)
  assert.equal(fs.readFileSync(progress, 'utf8'), text)
})

test('搜索按命中排序；新问题先暂存，复习后再写进文档并清空', (t) => {
  const { v, run } = vault(t)
  fs.writeFileSync(path.join(v, 'A/代理.md'), '# Proxy 线程\n负责网络收发\n')
  fs.writeFileSync(path.join(v, 'A/别的.md'), '提到 proxy\n')
  assert.deepEqual(run('search', 'proxy', '网络').map((h: { path: string }) => h.path), ['A/代理.md', 'A/别的.md'])
  assert.deepEqual(run('search', '不存在的词'), [])
  assert.equal(run('capture', '为什么要代理？').captured, true)
  assert.equal(run('capture', '为什么要代理？').captured, false)
  assert.ok(!fs.existsSync(path.join(v, '.mindgrain/questions.md')))
  assert.deepEqual(run('questions', 'save').saved, ['为什么要代理？'])
  assert.ok(!fs.existsSync(path.join(v, '.mindgrain/new-questions.json')))
  assert.deepEqual(run('questions', 'save').saved, [])
  assert.equal(fs.readFileSync(path.join(v, '.mindgrain/questions.md'), 'utf8'), '# 待解问题\n\n- 为什么要代理？（2027-01-01）\n')
})

test('新问题可以记到已有笔记的“待解问题”一节，其他内容不变', (t) => {
  const { v } = vault(t)
  const head = '---\ndoc: map\n---\n\n# 大纲\n\n- [[一]]\n\n# 待解问题\n\n- 旧问题。\n'
  const file = path.join(v, 'box.md')
  for (const tail of ['', '\n# 其他\n\n正文\n']) {
    fs.writeFileSync(file, head + tail)
    assert.equal(addQuestion(v, 'box.md', { q: '新问题？', date: START, from: 'A/一.md' }), true)
    assert.equal(fs.readFileSync(file, 'utf8'), `${head}- 新问题？（${START}，来自 [[一]]）\n${tail}`)
    assert.equal(addQuestion(v, 'box.md', { q: '旧问题。', date: START }), false)
    assert.equal(addQuestion(v, 'box.md', { q: '新问题？', date: START }), false)
  }
  assert.throws(() => parseConfig('questions: ../x.md'), /questions/)
})
