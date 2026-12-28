import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { test, type TestContext } from 'node:test'
import { planDelete, planRename } from '../src/notes.ts'

const cli = path.resolve('src/cli.ts')
const card = (body: string, meta = '') => `---\ndoc: card\n${meta}---\n${body}\n`
function vault(t: TestContext, files: Record<string, string>) {
  const v = fs.mkdtempSync(path.join(os.tmpdir(), 'mg-notes-'))
  t.after(() => fs.rmSync(v, { recursive: true, force: true }))
  const all: Record<string, string> = { '.mindgrain/config.yml': 'card: {match: {doc: card}, question: filename}\nskip: [{doc: map}]\n', ...files }
  for (const [f, text] of Object.entries(all)) {
    fs.mkdirSync(path.join(v, path.dirname(f)), { recursive: true })
    fs.writeFileSync(path.join(v, f), text)
  }
  const run = (...args: string[]) => {
    const r = spawnSync(process.execPath, [cli, ...args], { cwd: v, encoding: 'utf8', env: { ...process.env, MINDGRAIN_TODAY: '2027-01-01' } })
    return r.status ? { error: r.stderr } : JSON.parse(r.stdout)
  }
  const read = (f: string) => fs.readFileSync(path.join(v, f), 'utf8')
  const snap = () => Object.fromEntries(Object.keys(files).map((f) => [f, fs.existsSync(path.join(v, f)) ? read(f) : null]))
  return { v, run, read, snap, has: (f: string) => fs.existsSync(path.join(v, f)) }
}
const FILES = {
  'A/甲是什么.md': card('甲，见 [[甲是什么#小节]]'),
  'A/Topic.md': '---\ndoc: map\n---\n- **一**\n  - [[甲是什么]]\n  - [[乙是什么]]\n- 说明 [[甲是什么|甲]] 的用处\n',
  'B/乙是什么.md': card('先懂 [[A/甲是什么#小节|这个]]，再看 ![[甲是什么]]\n\n```md\n[[甲是什么]]\n```\n和 `[[甲是什么]]`', 'prerequisites:\n  - "[[甲是什么]]"\n  - "[[丙是什么]]"\n'),
  'B/丙是什么.md': card('只提到甲是什么，没有链接 [[甲是什么意思]]'),
}

test('改名：各种链接都更新，代码里的不动，进度不丢，能完整撤回', (t) => {
  const s = vault(t, FILES), before = s.snap()
  const id = s.run('next').id
  const first = s.run('scan', '--json').find((i: any) => i.path === 'A/甲是什么.md').id
  s.run('record', first, 'right')
  assert.ok(s.run('note', 'rename', 'A/甲是什么.md', '甲到底是什么').hint)
  assert.deepEqual(s.snap(), before, '不加 --write 只预览')
  const r = s.run('note', 'rename', 'A/甲是什么.md', '甲到底是什么', '--write')
  assert.equal(r.path, 'A/甲到底是什么.md')
  assert.equal(s.read('A/甲到底是什么.md'), card('甲，见 [[甲到底是什么#小节]]'))
  assert.match(s.read('A/Topic.md'), / {2}- \[\[甲到底是什么\]\]\n[\s\S]*说明 \[\[甲到底是什么\|甲\]\]/)
  const b = s.read('B/乙是什么.md')
  assert.match(b, /\[\[A\/甲到底是什么#小节\|这个\]\]，再看 !\[\[甲到底是什么\]\]/)
  assert.match(b, /- "\[\[甲到底是什么\]\]"/)
  assert.match(b, /```md\n\[\[甲是什么\]\]\n```\n和 `\[\[甲是什么\]\]`/)
  assert.equal(s.read('B/丙是什么.md'), before['B/丙是什么.md'])
  const today = s.run('today').reviewed
  assert.deepEqual([today.length, today[0].question, today[0].grade], [1, '甲到底是什么', 'right'])
  s.run('note', 'undo')
  assert.deepEqual(s.snap(), before)
  assert.equal(s.run('today').reviewed[0].question, '甲是什么')
  assert.equal(s.run('undo').undone, first)
  assert.ok(id)
})

test('改名：重名、空题目、期间改过都会拒绝，而且一个文件都不动', (t) => {
  const s = vault(t, FILES)
  assert.throws(() => planRename(s.v, 'A/甲是什么.md', '乙是什么'), /同名/)
  assert.throws(() => planRename(s.v, 'A/甲是什么.md', ' / '), /不能为空/)
  assert.equal(planRename(s.v, 'B/丙是什么.md', '丙').changes.length, 1)
  s.run('note', 'rename', 'A/甲是什么.md', '新', '--write')
  fs.appendFileSync(path.join(s.v, 'A/Topic.md'), '又改了\n')
  const now = fs.readFileSync(path.join(s.v, 'A/新.md'), 'utf8')
  assert.match(s.run('note', 'undo').error, /又改过/)
  assert.equal(s.read('A/新.md'), now)
})

test('删除：列表项去掉，句子里的变成文字，前置去掉，进度一起删，能撤回', (t) => {
  const s = vault(t, FILES), before = s.snap()
  const id = s.run('scan', '--json').find((i: any) => i.path === 'A/甲是什么.md').id
  s.run('record', id, 'wrong')
  assert.deepEqual(planDelete(s.v, 'A/甲是什么.md').changes.map((c) => c.path), ['A/Topic.md', 'B/乙是什么.md', 'A/甲是什么.md'])
  s.run('note', 'delete', 'A/甲是什么.md', '--write')
  assert.equal(s.has('A/甲是什么.md'), false)
  assert.equal(s.read('A/Topic.md'), '---\ndoc: map\n---\n- **一**\n  - [[乙是什么]]\n- 说明 甲 的用处\n')
  const b = s.read('B/乙是什么.md')
  assert.match(b, /先懂 这个，再看 \n/)
  assert.match(b, /prerequisites:\n {2}- "\[\[丙是什么\]\]"/)
  assert.match(b, /```md\n\[\[甲是什么\]\]\n```/)
  assert.equal(s.run('today').count, 0)
  assert.equal(s.run('stats').lost, undefined)
  s.run('note', 'undo')
  assert.deepEqual(s.snap(), before)
  assert.equal(s.run('today').reviewed[0].grade, 'wrong')
})
