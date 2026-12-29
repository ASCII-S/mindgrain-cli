import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { test, type TestContext } from 'node:test'
import { parseConfig } from '../src/config.ts'
import { draftConfig } from '../src/init.ts'
import { shortAnswer } from '../src/markdown.ts'
import { sampleFront } from '../src/notes.ts'
import { scan } from '../src/scan.ts'

/** 工具适应文档库：不为自己改文档，手动增删改之后仍然能用。 */
const YML = 'card: {match: {doc: card}, question: filename}\nskip: [{doc: map}]\n'
const card = (body: string) => `---\ndoc: card\n---\n${body}\n`
const OLD = new Date('2020-01-02T03:04:05Z')
function vault(t: TestContext, files: Record<string, string>) {
  const v = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mg-lib-')))
  t.after(() => fs.rmSync(v, { recursive: true, force: true }))
  for (const [f, s] of Object.entries({ '.mindgrain/config.yml': YML, ...files })) {
    fs.mkdirSync(path.dirname(path.join(v, f)), { recursive: true })
    fs.writeFileSync(path.join(v, f), s)
    fs.utimesSync(path.join(v, f), OLD, OLD)
  }
  const run = (args: string[], input?: unknown, day = '2027-01-01') => {
    const r = spawnSync(process.execPath, [path.resolve('src/cli.ts'), ...args], { cwd: v, encoding: 'utf8', input: input === undefined ? undefined : JSON.stringify(input), env: { ...process.env, MINDGRAIN_TODAY: day } })
    assert.equal(r.status, 0, r.stderr)
    return JSON.parse(r.stdout)
  }
  const stat = (f: string) => { const s = fs.statSync(path.join(v, f)); return { time: Math.round(s.mtimeMs), born: Math.round(s.birthtimeMs), ino: s.ino } }
  const mv = (a: string, b: string) => { fs.mkdirSync(path.dirname(path.join(v, b)), { recursive: true }); fs.renameSync(path.join(v, a), path.join(v, b)) }
  return { v, run, stat, mv, read: (f: string) => fs.readFileSync(path.join(v, f), 'utf8') }
}

test('出题、记前置、复习都不动文档；答案能查到', (t) => {
  const s = vault(t, { 'A/杂记.md': '正文\n', 'A/甲.md': card('甲') })
  const files = ['A/杂记.md', 'A/甲.md'], before = files.map((f) => [s.read(f), s.stat(f)])
  const [q] = s.run(['qa', 'set', 'A/杂记.md'], [{ q: '问', a: '答' }]).review
  assert.deepEqual(s.run(['prereq', 'add', 'A/杂记.md', '甲']).prerequisites, ['A/甲.md'])
  assert.equal(s.run(['next']).question, '甲', '前置先出')
  s.run(['record', s.run(['next']).id, 'right'])
  assert.equal(s.run(['next']).has_answer, true)
  assert.equal(s.run(['answer', q.id]).answer, '答')
  s.run(['record', q.id, 'wrong'])
  assert.deepEqual(files.map((f) => [s.read(f), s.stat(f)]), before)
})

test('手动移动、改名、改内容、删除之后，题目、前置和进度都还在', (t) => {
  const s = vault(t, { 'A/杂记.md': '正文\n', 'A/甲.md': card('甲'), 'A/乙.md': card('乙') })
  const [q] = s.run(['qa', 'set', 'A/杂记.md'], [{ q: '问', a: '答' }]).review
  s.run(['prereq', 'add', 'A/杂记.md', '甲', '乙'])
  const id = s.run(['scan', '--json']).find((i: any) => i.path === 'A/甲.md').id
  s.run(['record', id, 'right'])
  s.mv('A/杂记.md', 'A/新名字.md')
  // 移走的同时又改了内容，靠文件名认
  s.mv('A/甲.md', 'B/甲.md')
  fs.writeFileSync(path.join(s.v, 'B/甲.md'), card('全新的甲'))
  assert.deepEqual(s.run(['prereq', 'list', 'A/新名字.md']).prerequisites.map((p: any) => [p.path, p.state]), [['B/甲.md', '学习中'], ['A/乙.md', '未开始']])
  assert.equal(s.run(['answer', q.id]).path, 'A/新名字.md')
  fs.rmSync(path.join(s.v, 'A/乙.md'))
  const r = scan(s.v, parseConfig(YML))
  assert.deepEqual([r.items.find((i) => i.id === q.id)!.prereqs, r.problems, r.stale], [['B/甲.md'], [], []])
  s.run(['record', q.id, 'right'])
  fs.appendFileSync(path.join(s.v, 'A/新名字.md'), '补充\n')
  assert.deepEqual(scan(s.v, parseConfig(YML)).stale, ['A/新名字.md'])
})

test('同名的旧文档还在原处时，进度不会跑到另一篇去', (t) => {
  const s = vault(t, { 'A/甲.md': card('甲') })
  s.run(['record', s.run(['next']).id, 'right'])
  fs.writeFileSync(path.join(s.v, 'A/甲.md'), '改成了普通笔记\n')
  fs.mkdirSync(path.join(s.v, 'B'))
  fs.writeFileSync(path.join(s.v, 'B/甲.md'), card('另一个甲'))
  assert.equal(s.run(['stats']).total.unstarted, 1)
})

test('改名、删除时，只跟着更新链接的文档保留修改时间，撤回后全部还原', (t) => {
  const s = vault(t, { 'A/甲是什么.md': card('甲'), 'A/乙.md': card('见 [[甲是什么]]'), 'A/Topic.md': '---\ndoc: map\n---\n- [[甲是什么]]\n' })
  s.run(['prereq', 'add', 'A/乙.md', '甲是什么'])
  const files = ['A/甲是什么.md', 'A/乙.md', 'A/Topic.md'], before = files.map((f) => [s.read(f), s.stat(f)])
  s.run(['note', 'rename', 'A/甲是什么.md', '新甲', '--write'])
  assert.match(s.read('A/乙.md'), /新甲/)
  assert.deepEqual(['A/新甲.md', 'A/乙.md', 'A/Topic.md'].map((f) => s.stat(f)), before.map((b) => b[1]))
  assert.deepEqual(s.run(['prereq', 'list', 'A/乙.md']).prerequisites.map((p: any) => p.path), ['A/新甲.md'])
  s.run(['note', 'undo'])
  assert.deepEqual(files.map((f) => [s.read(f), s.stat(f)]), before)
  assert.deepEqual(s.run(['prereq', 'list', 'A/乙.md']).prerequisites.map((p: any) => p.path), ['A/甲是什么.md'])
  s.run(['note', 'delete', 'A/甲是什么.md', '--write'])
  assert.deepEqual(s.stat('A/乙.md'), before[1]![1])
  assert.deepEqual(s.run(['prereq', 'list', 'A/乙.md']).prerequisites, [])
  s.run(['note', 'undo'])
  assert.deepEqual(s.run(['prereq', 'list', 'A/乙.md']).prerequisites.map((p: any) => p.path), ['A/甲是什么.md'])
})

test('手写的文档没有元数据，文件名是问句也能复习；写明是别的类型的不算', (t) => {
  const s = vault(t, { 'A/页表是什么.md': '# 页表是什么\n\n一张表。\n\n## 细节\n很长\n', 'A/为什么慢.md': '---\ndoc: draft\n---\n稿\n', 'A/随想.md': '想法\n', 'A/怎么学.md': '---\ndoc: map\n---\n目录\n' })
  const r = scan(s.v, parseConfig(YML))
  assert.deepEqual(r.items.map((i) => i.path), ['A/页表是什么.md'])
  assert.deepEqual([r.missing.sort(), r.skipped], [['A/为什么慢.md', 'A/随想.md'].sort(), 1])
})

test('开头的答案：不挑小节名，但不会把背景、目录或长篇正文当成答案', () => {
  const rest = '\n\n## 细节\n很长\n'
  for (const text of [`# 一句话\n答${rest}`, `# 题目\n\n答${rest}`, `答${rest}`, `# 题目\n\n## 简略回答\n答${rest}`, `# 核心\n答\n# 展开\n很长\n`]) assert.equal(shortAnswer(text), '答', text)
  for (const text of [`# 背景\n以前${rest}`, `# 题目\n${'长'.repeat(500)}${rest}`, '# 题目\n只有正文\n', '只有正文\n', `# 题目\n\`\`\`\n代码\n\`\`\`${rest}`, `# 题目\n## 背景\n以前\n## 细节\n长\n`]) assert.equal(shortAnswer(text), undefined, text)
})

test('起草照着库里最常见的元数据字段写；init 也认得答案小节叫别的名字的卡片', (t) => {
  const files: Record<string, string> = { 'K/特例是什么.md': '---\ndoc: card\nodd: 1\n---\n甲\n' }
  for (let i = 0; i < 4; i++) files[`K/第${i}个是什么.md`] = `---\ndoc: card\ncreator: ai\n---\n# 一句话\n答\n`
  const s = vault(t, files)
  assert.equal(sampleFront(s.v, parseConfig(YML)), 'doc: card\ncreator: ai')
  assert.deepEqual(draftConfig(s.v).card, { match: { doc: 'card' }, question: 'filename' })
})
