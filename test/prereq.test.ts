import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { test, type TestContext } from 'node:test'
import { check } from '../src/check.ts'
import { parseConfig } from '../src/config.ts'
import * as learn from '../src/learn.ts'
import { setPrereqs } from '../src/prereq.ts'
import type { Row } from '../src/progress.ts'
import { grade, queue } from '../src/review.ts'
import { scan } from '../src/scan.ts'

const YML = 'include: [K, L]\ncard: {match: {doc: card}, question: filename}\nnew_per_day: 20\n'
const CONFIG = parseConfig(YML)
const DAY = '2027-01-01'
const card = (...pre: string[]) => `---\ndoc: card\n${pre.length ? `prerequisites:\n${pre.map((p) => `  - "[[${p}]]"\n`).join('')}` : ''}---\n正文\n`
function vault(t: TestContext, files: Record<string, string>) {
  const v = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mindgrain-')))
  t.after(() => fs.rmSync(v, { recursive: true }))
  for (const [f, s] of Object.entries({ 'L/.keep': '', '.mindgrain/config.yml': YML, ...files })) {
    fs.mkdirSync(path.dirname(path.join(v, f)), { recursive: true })
    fs.writeFileSync(path.join(v, f), s)
  }
  const cli = path.resolve(import.meta.dirname, '../src/cli.ts')
  const raw = (args: string[], today = DAY) => spawnSync(process.execPath, [cli, ...args], { cwd: v, encoding: 'utf8', env: { ...process.env, MINDGRAIN_TODAY: today } })
  const run = (args: string[], today = DAY) => { const r = raw(args, today); assert.equal(r.status, 0, r.stderr); return JSON.parse(r.stdout) }
  return { v, raw, run }
}

test('新问题要等前置学会才出；答不上来的前置不算学会', (t) => {
  // 丙 依赖 乙 依赖 甲
  const { v } = vault(t, { 'K/甲.md': card(), 'K/乙.md': card('甲'), 'K/丙.md': card('乙', '甲') })
  const { items } = scan(v, CONFIG)
  const rows = new Map<string, Row>()
  const names = () => queue(CONFIG, items, rows, DAY).list.map((p) => p.item.question)
  const answer = (q: string, g: 'right' | 'wrong') => { const i = items.find((x) => x.question === q)!; rows.set(i.id, grade(CONFIG, i, undefined, g, DAY)) }
  assert.deepEqual(names(), ['甲'])
  answer('甲', 'wrong')
  assert.deepEqual(names(), [])
  answer('甲', 'right')
  assert.deepEqual(names(), ['乙'])
  answer('乙', 'right')
  assert.deepEqual(names(), ['丙'])
})

test('只复习一个文件夹时，会带上外面没学过的前置；循环、断链和不能复习的前置不会卡住', (t) => {
  const { v } = vault(t, {
    'K/题.md': card('外'), 'L/外.md': card(), 'L/无关.md': card(),
    'K/环一.md': card('环二'), 'K/环二.md': card('环一'), 'K/断.md': card('不存在'), 'K/弱.md': card('普通'), 'K/普通.md': '没有问答',
  })
  const r = scan(v, CONFIG)
  const names = queue(CONFIG, r.items, new Map(), DAY, { folder: 'K' }).list.map((p) => p.item.question).sort()
  assert.deepEqual(names, ['外', '断', '弱', '环一', '环二'].sort())
  assert.deepEqual(r.problems, [{ path: 'K/断.md', message: '前置知识的文档不存在：不存在' }])
  const msg = (f: string) => check(v, CONFIG, [f])[0]!.problems.join()
  assert.match(msg('K/环一.md'), /循环/)
  assert.match(msg('K/断.md'), /不存在：不存在/)
  assert.match(msg('K/弱.md'), /还不是独立的知识点：K\/普通.md/)
})

test('记录前置：不限数量，只收独立知识点，拒绝循环，正文不变，后置由反查得出', (t) => {
  const many = Array.from({ length: 12 }, (_, i) => `前${i}`)
  const { v, run } = vault(t, { 'K/题.md': card(), 'K/后.md': card('题'), 'K/普通.md': 'x', ...Object.fromEntries(many.map((n) => [`L/${n}.md`, card()])) })
  assert.equal(setPrereqs(v, CONFIG, 'K/题.md', many).length, 12)
  assert.equal(setPrereqs(v, CONFIG, 'K/题.md', ['[[前0]]', 'L/前1.md']).length, 12)
  assert.throws(() => setPrereqs(v, CONFIG, 'K/题.md', ['普通']), /独立的知识点/)
  assert.throws(() => setPrereqs(v, CONFIG, 'K/题.md', ['后']), /循环/)
  assert.throws(() => setPrereqs(v, CONFIG, 'K/题.md', ['没有']), /没有这个文档/)
  assert.ok(fs.readFileSync(path.join(v, 'K/题.md'), 'utf8').endsWith('---\n正文\n'))
  const far = run(['prereq', 'list', 'K/后.md']).prerequisites
  assert.deepEqual([far.length, far[0].depth, far[1].depth], [13, 1, 2])
  assert.deepEqual(run(['prereq', 'list', 'L/前0.md']).dependents.map((d: { path: string }) => d.path), ['K/题.md'])
  setPrereqs(v, CONFIG, 'K/题.md', many, true)
  assert.equal(fs.readFileSync(path.join(v, 'K/题.md'), 'utf8'), card())
})

test('答错是因为前置忘了：把前置提前到明天，撤回时一起恢复', (t) => {
  const { v, raw, run } = vault(t, { 'K/甲.md': card(), 'K/乙.md': card('甲'), 'K/丁.md': card() })
  const id = Object.fromEntries(scan(v, CONFIG).items.map((i) => [i.question, i.id])) as Record<string, string>
  run(['record', id.甲!, 'right']); run(['record', id.乙!, 'right'])
  run(['record', id.甲!, 'right'], '2027-01-04')
  const due = () => Object.fromEntries(fs.readFileSync(path.join(v, '.mindgrain/progress.jsonl'), 'utf8').trim().split('\n').map((l) => JSON.parse(l)).map((r) => [r.path, r.due]))
  assert.equal(due()['K/甲.md'], '2027-01-18')
  assert.match(raw(['record', id.乙!, 'wrong', '--forgot', 'K/丁.md'], '2027-01-05').stderr, /不是这一题的前置/)
  assert.match(raw(['record', id.乙!, 'right', '--forgot', 'K/甲.md'], '2027-01-05').stderr, /只在答错时/)
  const r = run(['record', id.乙!, 'wrong', '--forgot', 'K/甲.md'], '2027-01-05')
  assert.deepEqual(r.pulled_forward, [{ path: 'K/甲.md', next_due: '2027-01-06' }])
  assert.equal(due()['K/甲.md'], '2027-01-06')
  run(['undo'], '2027-01-05')
  assert.equal(due()['K/甲.md'], '2027-01-18')
})

test('刚学会的卡片第二天就考，不占当天的量，也不覆盖已有进度', (t) => {
  const { v, run } = vault(t, { 'K/甲.md': card(), 'K/乙.md': card('甲'), '稿.md': '资料' })
  learn.start(v, '稿.md', ['甲'], DAY)
  const r = run(['learn', 'mark', '稿.md', '1', 'saved', '--card', 'K/甲.md'])
  assert.deepEqual([r.finished, r.first_review], [true, [{ path: 'K/甲.md', due: '2027-01-02' }]])
  assert.deepEqual([run(['today']).count, run(['stats']).total.learning], [0, 1])
  assert.equal(run(['next']).question, '乙', '前置刚学会，后置可以出')
  const next = run(['next'], '2027-01-02')
  assert.deepEqual([next.question, next.kind], ['甲', 'due'])
  assert.equal(run(['record', next.id, 'right'], '2027-01-02').interval_days.before, 1)
  assert.deepEqual(run(['learned', 'K/甲.md'], '2027-01-02').first_review, [])
})

test('读资料时可以一直往前追，弄懂后回到原来的问题，并提示该记哪些前置', (t) => {
  const { v } = vault(t, { '稿.md': '资料', 'K/一.md': card(), 'K/二.md': card(), 'K/底.md': card(), 'K/中.md': card() })
  const mark = (n: number, file: string) => learn.mark(v, CONFIG, '稿.md', n, 'saved', DAY, file) as { next?: { q: string }; suggest_prerequisites?: unknown }
  learn.start(v, '稿.md', ['一', '二'], DAY)
  learn.add(v, '稿.md', '中', DAY, 2)
  assert.equal(learn.add(v, '稿.md', '底', DAY, 3).next!.q, '底')
  assert.throws(() => learn.add(v, '稿.md', '更底', DAY, 4, 2), /2 层/)
  assert.equal(mark(4, 'K/底.md').next!.q, '中')
  const mid = mark(3, 'K/中.md')
  assert.deepEqual([mid.next!.q, mid.suggest_prerequisites], ['二', { file: 'K/中.md', prerequisites: ['K/底.md'] }])
  const two = mark(2, 'K/二.md')
  assert.deepEqual([two.next!.q, two.suggest_prerequisites], ['一', { file: 'K/二.md', prerequisites: ['K/中.md'] }])
})

test('前置的各种手写格式都能读，写入时统一', async () => {
  const { prereqNames } = await import('../src/scan.ts')
  const { parseDoc, withMeta } = await import('../src/markdown.ts')
  const read = (yaml: string) => prereqNames(parseDoc(`---\ndoc: card\n${yaml}\n---\n正文\n`).meta)
  for (const y of ['prerequisites:', 'prerequisites: # 说明', 'prerequisites: []']) assert.deepEqual(read(y), [])
  for (const y of ['prerequisites: [[甲]]', 'prerequisites: "[[甲]]"', 'prerequisites: 甲', 'prerequisites:\n  - [[甲]]', 'prerequisites:\n  - "[[甲|别名]]"', 'prerequisites: ["[[甲#小节]]"]']) assert.deepEqual(read(y), ['甲'], y)
  assert.deepEqual(read('prerequisites: "[[甲]], [[乙]]"'), ['甲', '乙'])
  assert.throws(() => read('prerequisites: [[甲, 乙]]'), /链接列表/)
  assert.throws(() => read('prerequisites: 3'), /链接列表/)
  for (const y of ['prerequisites:', 'prerequisites:   # 说明', 'prerequisites: [[甲]]']) {
    assert.equal(withMeta(`---\ndoc: card\n${y}\nmastery:\n---\n正文\n`, { prerequisites: ['[[甲]]'] }),
      '---\ndoc: card\nmastery:\nprerequisites:\n  - "[[甲]]"\n---\n正文\n')
  }
})
