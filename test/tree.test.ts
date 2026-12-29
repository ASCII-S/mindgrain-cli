import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { test, type TestContext } from 'node:test'
import { parseConfig } from '../src/config.ts'
import { planRename } from '../src/notes.ts'
import { findMap, readTree, shared, showAll, showLevel, signals, trail, under } from '../src/tree.ts'

const CONFIG = parseConfig('include: [A, B]\nskip: [{doc: map}]\ncard: {match: {doc: card}, question: filename}\n')
const map = (body: string) => `---\ndoc: map\n---\n${body}`
function vault(t: TestContext, files: Record<string, string>) {
  const v = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mg-tree-')))
  t.after(() => fs.rmSync(v, { recursive: true, force: true }))
  for (const [f, s] of Object.entries({ 'B/.keep': '', ...files })) {
    fs.mkdirSync(path.dirname(path.join(v, f)), { recursive: true })
    fs.writeFileSync(path.join(v, f), s)
  }
  return v
}
const card = '---\ndoc: card\n---\n答\n'

test('map 树：上下级看文件夹，分组和结论看大纲；引用别处的不算自己的', (t) => {
  const v = vault(t, {
    '库.md': map('# 目的\n总目录\n# 大纲\n按主题分。\n- **甲**：A 的结论。\n  - [[A]]\n'),
    'A/A.md': map('# 目的\n讲 A，见 [[甲一|第一篇]]。\n# 大纲\n按过程分。\n```\n- [[假的]]\n```\n- **大组**：总的。\n  - **小组**：结论。\n    - [[甲一]]\n    - [[乙]]\n1. **直接**：[[子]]\n# 待解问题\n- **小组**\n  - [[甲二]]\n'),
    'A/甲一.md': card, 'A/甲二.md': card, 'A/子/子.md': map('# 目的\n空\n'), 'B/乙.md': card,
  })
  const tree = readTree(v, CONFIG), a = findMap(tree, 'a')
  assert.deepEqual(trail(tree, a), ['库', 'A'])
  assert.deepEqual([a.purpose, a.rule, a.cards], ['讲 A，见 第一篇。', '按过程分。', 2])
  assert.deepEqual(a.branches, [
    { group: '大组', label: '小组', claim: '结论。', children: ['A/甲一.md'], refs: ['B/乙.md'] },
    { label: '直接', claim: '', children: ['A/子/子.md'], refs: [] },
  ])
  assert.deepEqual(signals(a), ['1 项没有写进大纲：甲二'])
  assert.deepEqual(signals(findMap(tree, 'A/子')), ['还是空的'])
  assert.equal(findMap(tree).path, '库.md')
  assert.match(showLevel(tree, a), /【大组】\n■ 小组：结论。\n {3}· 甲一\n {3}↗ 乙\n■ 直接\n {3}▸ 子（0）/)
  assert.match(showAll(tree, findMap(tree)), /^库（3）.*\n {2}A（2）.*\n {4}空的 1 个：子\n {2}B（1）$/)
  assert.throws(() => findMap(tree, '没有'), /没有这个 map/)
})

test('map 树：小标题分组、阅读顺序里重复出现、分支太多、写进多处', (t) => {
  const many = Array.from({ length: 8 }, (_, i) => `- **支${i}**：x\n  - [[卡${i}]]\n`).join('')
  const v = vault(t, {
    'A/A.md': map('# 阅读顺序\n- [[卡1]]\n# 大纲\n分。\n## 上篇\n- **01**　[[卡1|一]]　说明\n## 下篇\n- [[卡2]]\n- [[A/深/深]]\n'), 'A/卡1.md': card, 'A/卡2.md': card, 'A/深/深.md': map('空'),
    'B/B.md': map(`# 大纲\n分。\n${many}  - [[A/深]]\n`.replace('- [[卡1]]', '- [[A/卡1]]')), ...Object.fromEntries([0, 3, 4, 5, 6, 7].map((i) => [`B/卡${i}.md`, card])),
  })
  const tree = readTree(v, CONFIG), a = findMap(tree, 'A'), b = findMap(tree, 'B')
  assert.deepEqual(a.branches.map((x) => [x.label, x.children]), [['上篇', ['A/卡1.md']], ['下篇', ['A/卡2.md', 'A/深/深.md']]])
  assert.match(signals(b).join(), /8 个分支/)
  assert.deepEqual(a.children, ['A/卡1.md', 'A/卡2.md', 'A/深/深.md'], '顺序照大纲')
  assert.deepEqual(shared([...under(tree, a), ...under(tree, b)]).map((s) => s.path).sort(), ['A/卡1.md', 'A/卡2.md', 'A/深/深.md'])
  // 没有总目录时按顶层文件夹列
  const top = findMap(tree)
  assert.deepEqual([top.path, top.branches.map((x) => [x.label, x.children]), top.cards], ['', [['A', ['A/A.md']], ['B', ['B/B.md']]], 8])
  assert.deepEqual(trail(tree, a).length, 2)
})

test('只写了后半截路径的链接也认得，改名时一起更新', (t) => {
  const v = vault(t, { 'A/x/旧.md': card, 'A/y/旧二.md': '见 [[x/旧|它]]\n' })
  assert.equal(planRename(v, 'A/x/旧.md', '新').changes[0]!.after, '见 [[x/新|它]]\n')
})
