import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { test, type TestContext } from 'node:test'
import { check } from '../src/check.ts'
import { parseConfig } from '../src/config.ts'
import * as learn from '../src/learn.ts'
import { pending } from '../src/questions.ts'

const CONFIG = parseConfig('include: [K]\ncard: {match: {doc: card}, question: filename}')
const DAY = '2027-01-01'
function vault(t: TestContext, files: Record<string, string>) {
  const v = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mindgrain-')))
  t.after(() => fs.rmSync(v, { recursive: true }))
  for (const [f, s] of Object.entries(files)) {
    fs.mkdirSync(path.dirname(path.join(v, f)), { recursive: true })
    fs.writeFileSync(path.join(v, f), s)
  }
  return v
}
const left = (v: string) => fs.readdirSync(path.join(v, '.mindgrain/learning'))

test('读资料：可以接着读，写好才算完成，全部处理完自动删除记录', (t) => {
  const v = vault(t, { '_drafts/稿.md': '资料', 'K/甲.md': '---\ndoc: card\n---\n内容', 'K/普通.md': '没有问答' })
  const src = '_drafts/稿.md'
  learn.start(v, src, ['问一', '问二', '问二', '问三'], DAY)
  assert.throws(() => learn.start(v, src, ['x'], DAY), /已经在读/)
  assert.equal(learn.mark(v, CONFIG, src, 2, 'explained', DAY).next!.q, '问二')
  assert.throws(() => learn.mark(v, CONFIG, src, 2, 'saved', DAY), /--card/)
  assert.throws(() => learn.mark(v, CONFIG, src, 2, 'saved', DAY, 'K/普通.md'), /还不能复习/)
  learn.mark(v, CONFIG, src, 2, 'saved', DAY, 'K/甲.md')
  learn.mark(v, CONFIG, src, 3, 'dropped', DAY)
  assert.equal(learn.add(v, src, '问四', DAY).remaining!.at(-1)!.n, 4)
  assert.deepEqual(learn.list(v, DAY)[0]!.remaining.map((x) => x.q), ['问一', '问四'])
  learn.mark(v, CONFIG, src, 1, 'saved', DAY, 'K/甲.md')
  assert.deepEqual(learn.mark(v, CONFIG, src, 4, 'dropped', DAY), { finished: true, source: src, saved: ['K/甲.md'] })
  assert.deepEqual([left(v), learn.list(v, DAY)], [[], []])
  assert.match(fs.readFileSync(path.join(v, '.mindgrain/.gitignore'), 'utf8'), /learning\//)
})

test('放弃时清理记录，也可以把没学完的转为待解问题；搁置和资料变化会提示', (t) => {
  const v = vault(t, { 'a.md': '资料', 'b.md': '资料' })
  learn.start(v, 'a.md', ['问一'], DAY)
  learn.start(v, './b.md', ['问二'], DAY)
  fs.writeFileSync(path.join(v, 'a.md'), '改了')
  fs.rmSync(path.join(v, 'b.md'))
  const list = learn.list(v, '2027-02-15')
  assert.deepEqual(list.map((s) => s.idle_days), [45, 45])
  assert.ok(list.some((s) => 'source_changed' in s) && list.some((s) => 'source_missing' in s))
  learn.clear(v, 'a.md', DAY, true)
  assert.deepEqual(pending(v), [{ q: '问一', date: DAY, from: 'a.md' }])
  learn.clear(v, 'b.md', DAY)
  assert.deepEqual([left(v), pending(v).length], [[], 1])
  assert.throws(() => learn.start(v, '../../etc/hosts', ['x'], DAY))
})

test('检查：重名、断链、脚注、没有被链接；代码块和图片不误报', (t) => {
  const v = vault(t, {
    'K/好.md': '---\ndoc: card\n---\n见 [[坏#节|别名]] ![[图.png]]，出处[^1]。\n```\n[[假链接]] [^9]\n```\n[^1]: 来源\n',
    'K/坏.md': '---\ndoc: card\n---\n[[没有]] [^2]\n\n[^3]: 多余\n', 'K/子/坏.md': 'x', 'K/图.png': '', 'K/K.md': '[[好]]',
  })
  const [good, bad] = check(v, CONFIG, ['K/好.md', 'K/坏.md'])
  assert.deepEqual([good!.problems, good!.questions, good!.linked_from], [[], 1, ['K/K.md']])
  assert.deepEqual(bad!.problems, ['与其他文档重名：K/子/坏.md', '链接的文档不存在：没有', '脚注没有定义：2', '脚注没有用到：3'])
})
