import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { test, type TestContext } from 'node:test'
import { parseConfig } from '../src/config.ts'
import { SPEC } from '../src/init.ts'
import { shortAnswer } from '../src/markdown.ts'
import { folders } from '../src/notes.ts'
import { findMap, readTree, showLevel } from '../src/tree.ts'

function vault(t: TestContext, files: Record<string, string> = {}) {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mg-init-'))), v = path.join(root, '我的库')
  fs.mkdirSync(v)
  t.after(() => fs.rmSync(root, { recursive: true, force: true }))
  for (const [f, s] of Object.entries(files)) { fs.mkdirSync(path.dirname(path.join(v, f)), { recursive: true }); fs.writeFileSync(path.join(v, f), s) }
  const run = (args: string[], input?: string) => spawnSync(process.execPath, [path.resolve('src/cli.ts'), ...args], { cwd: v, encoding: 'utf8', input, env: { ...process.env, MINDGRAIN_TODAY: '2027-01-01' } })
  const read = (f: string) => fs.readFileSync(path.join(v, f), 'utf8')
  return { v, run, read, config: () => parseConfig(read('.mindgrain/config.yml')) }
}

test('空文件夹：先预览；保存后有规范和总目录，写进去的卡片马上能复习', (t) => {
  const s = vault(t, { 'CLAUDE.md': '# 我的要求' })
  fs.symlinkSync('CLAUDE.md', path.join(s.v, 'AGENTS.md'))
  assert.match(s.run(['init']).stdout, /标准库[\s\S]*还没有保存/)
  assert.deepEqual(fs.readdirSync(s.v).sort(), ['AGENTS.md', 'CLAUDE.md'])
  assert.equal(s.run(['init', '--write']).status, 0)
  assert.match(s.read('CLAUDE.md'), /^# 我的要求\n\n写知识库文档前[^\n]*\n$/, '指向同一个文件，只加一次')
  const c = s.config()
  assert.deepEqual([c.mode, c.guide, folders(s.v, c)], ['standard', SPEC, ['.', '_inbox']])
  assert.match(showLevel(readTree(s.v, c), findMap(readTree(s.v, c))), /^我的库\n[\s\S]*■ 待归位：还没想好放哪的卡片。\n {3}▸ _inbox（0）/)
  assert.equal(JSON.parse(s.run(['next']).stdout).no_questions, true)
  assert.equal(JSON.parse(s.run(['note', 'write', '_inbox/甲是什么.md'], '---\ndoc: card\n---\n# 简略回答\n甲\n').stdout).first_review.length, 1)
  assert.match(s.run(['init']).stderr, /已经有配置/)
})

test('规范里的例子，脚本都读得出来', (t) => {
  const [, map = '', card = ''] = [...fs.readFileSync('templates/spec.md', 'utf8').matchAll(/```markdown\n([\s\S]*?)```/g)].reduce<string[]>((a, m) => [...a, m[1]!], [''])
  const s = vault(t, { '主题/主题.md': map, '主题/子 map 或 card.md': card })
  const n = findMap(readTree(s.v, parseConfig('skip: [{doc: map}]\ncard: {match: {doc: card}, question: filename}\n')), '主题')
  assert.deepEqual([n.purpose, n.rule, n.unlinked], ['一句话：为什么学，范围到哪里为止。', '一两句：本层按什么维度切，按什么顺序排（时间或流程 / 结构 / 重要性）。', []])
  assert.deepEqual(n.branches, [{ group: '分组', label: '分支', claim: '一句话结论。', children: ['主题/子 map 或 card.md'], refs: [] }])
  assert.equal(shortAnswer(card), '三句以内，单独读也能回答文件名的问题。')
})

test('外部库：只加配置；能复习、能新建和撤回新建，改动原有文档一律拦住', (t) => {
  const files = { 'a/页表是什么.md': '---\nreview: [{id: k1, q: 问, a: 答}]\nprerequisites: ["[[乙]]"]\n---\n正文，见 [[乙]]\n', 'a/b/乙.md': '乙\n', 'CLAUDE.md': '规则\n' }
  const s = vault(t, files), same = () => Object.entries(files).every(([f, x]) => s.read(f) === x)
  assert.match(s.run(['init', '--write']).stdout, /外部库/)
  assert.deepEqual([s.config().mode, fs.readdirSync(s.v).sort()], ['external', ['.mindgrain', 'CLAUDE.md', 'a']])
  assert.equal(s.run(['record', 'k1', 'right']).status, 0)
  assert.equal(s.run(['qa', 'set', 'a/b/乙.md'], '[{"q":"问乙","a":"答乙"}]').status, 0, '记在 .mindgrain 里的不算改文档')
  for (const args of [['note', 'rename', 'a/b/乙.md', '丙', '--write'], ['note', 'delete', 'a/b/乙.md', '--write'], ['prereq', 'remove', 'a/页表是什么.md', '乙']]) assert.match(s.run(args).stderr, /外部库/, args.join(' '))
  assert.match(s.run(['note', 'write', 'a/b/乙.md'], '改').stderr, /外部库/)
  assert.match(s.run(['qa', 'set', 'a/页表是什么.md'], '[{"q":"新","a":"新"}]').stderr, /外部库/)
  s.run(['capture', '新问题'])
  assert.equal(JSON.parse(s.run(['questions', 'save']).stdout).file, '.mindgrain/questions.md')
  assert.equal(s.run(['note', 'write', 'a/新.md'], '新').status, 0)
  assert.equal(s.run(['note', 'undo']).status, 0)
  assert.equal(fs.existsSync(path.join(s.v, 'a/新.md')), false)
  assert.ok(same())
  assert.throws(() => parseConfig('mode: external\nquestions: a/x.md\n'), /不改原有文档/)
})

test('没有 map 的库按文件夹逐层看；普通 Markdown 链接也认', (t) => {
  const s = vault(t, { 'a/b/一.md': '1', 'a/二.md': '2', '三.md': '3', 'c/c.md': '---\ndoc: map\n---\n# 大纲\n分。\n- **支**：结论 [四](x/%E5%9B%9B.md)\n  - [五](<x/五 五.md> "提示")\n', 'c/x/四.md': '4', 'c/x/五 五.md': '5', 'c/x/六.md': '6' })
  const tree = readTree(s.v, parseConfig('skip: [{doc: map}]\n')), top = findMap(tree), c = findMap(tree, 'c')
  assert.deepEqual([top.name, top.cards, top.children], ['我的库', 6, ['a', 'c/c.md', '三.md']])
  assert.deepEqual(findMap(tree, 'a').children, ['a/b', 'a/二.md'])
  assert.deepEqual(c.branches, [{ label: '支', claim: '结论', children: ['c/x/四.md', 'c/x/五 五.md'], refs: [] }])
  assert.deepEqual([c.unlinked, findMap(tree, 'c/x').children], [['c/x'], ['c/x/六.md']])
})
