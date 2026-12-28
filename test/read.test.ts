import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { test, type TestContext } from 'node:test'
import { parseConfig } from '../src/config.ts'
import { draftConfig } from '../src/init.ts'
import { headings, parseDoc, withReview } from '../src/markdown.ts'
import { setQa } from '../src/qa.ts'
import { scan } from '../src/scan.ts'

const CARD = (a: string) => `---\ndoc: card\ncreator: ai\n---\n# 简略回答\n${a}\n# 详细回答\n细节\n## 参考\n[^1]: 出处\n`
function vault(t: TestContext, files: Record<string, string>) {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mindgrain-')))
  t.after(() => fs.rmSync(dir, { recursive: true }))
  for (const [f, s] of Object.entries(files)) {
    fs.mkdirSync(path.dirname(path.join(dir, f)), { recursive: true })
    fs.writeFileSync(path.join(dir, f), s)
  }
  return dir
}
const CONFIG = parseConfig('include: [A]\nexclude: [A/_drafts, _稿]\nskip: [{doc: map}]\ncard: {match: {doc: card}, question: filename}')

test('卡片读成问答，并排除目录、草稿、说明文件、隐藏文件夹和链接', (t) => {
  const v = vault(t, {
    'A/为什么.md': CARD('因为[^1]。'), 'A/A.md': '---\ndoc: map\n---\n', 'A/_drafts/x.md': CARD('草稿'), 'A/CLAUDE.md': '规则',
    'A/.hidden/y.md': CARD('隐藏'), 'B/z.md': CARD('范围外'), 'A/子/_稿/w.md': CARD('子文件夹草稿'), 'A/普通.md': '# 标题\n正文',
    'A/说明.md': '# 模板\n```markdown\n---\ndoc: card\n---\n# 简略回答\n假的\n```\n', 'A/空.md': '---\ndoc: card\n---\n', 'A/零.md': '',
  })
  fs.symlinkSync(path.join(v, 'A/为什么.md'), path.join(v, 'A/链接.md'))
  const r = scan(v, CONFIG)
  assert.deepEqual(r.items.map((i) => [i.path, i.question, i.answer, i.from]), [['A/为什么.md', '为什么', undefined, 'card']])
  assert.deepEqual(r.missing.sort(), ['A/普通.md', 'A/说明.md'].sort())
  assert.equal(r.skipped, 1)
  assert.deepEqual(r.problems, [{ path: 'A/空.md', message: '卡片没有正文' }, { path: 'A/零.md', message: '空文件' }])
})

test('元数据问答优先于卡片，一篇可以有多个；重复 ID 和坏格式会报出来', (t) => {
  const v = vault(t, {
    'A/a.md': `---\ndoc: card\nreview:\n  - {id: k1, q: 问1, a: 答1}\n  - {id: k2, q: 问2, a: 答2}\n---\n# 简略回答\n不用\n`,
    'A/b.md': `---\nreview: [{id: k1, q: 问, a: 答}]\n---\n`, 'A/c.md': '---\nreview: [{q: 问}]\n---\n', 'A/d.md': '---\na: [1\n---\n',
  })
  const r = scan(v, CONFIG)
  assert.deepEqual(r.items.map((i) => i.id), ['k1', 'k2'])
  // 配置里写了不存在的文件夹，也要提醒
  assert.deepEqual(r.problems.map((p) => p.path), ['A/_drafts', 'A/b.md', 'A/c.md', 'A/d.md'])
})

test('标题识别忽略代码块', () => {
  const body = '```\n# 答案\n假\n```\n# 答案\n真\n## 子节\n仍算\n# 下一个\n不算'
  assert.deepEqual(headings(body).map((h) => h.title), ['答案', '子节', '下一个'])
})

test('写入问答时，其他元数据、注释和正文逐字不变', () => {
  const qa = [{ id: 'k1', q: '含: 冒号 # 井号', a: '第一行\n第二行' }]
  const body = '\n正文  \n---\n分隔线\n'
  for (const [name, text, keep] of [
    ['已有', `---\ntitle: "引号"   # 注释\ntags: [a,  b]\n---\n${body}`, 'title: "引号"   # 注释\ntags: [a,  b]\n'],
    ['替换', `---\na: 1\nreview:\n  - id: old\n    q: 旧\n    a: 旧\nreview_hash: x\n# 注释\nz: 2\n---\n${body}`, 'a: 1\n# 注释\nz: 2\n'],
    ['没有', body, ''], ['空的', `---\n---\n${body}`, ''],
  ] as const) {
    const out = withReview(text, qa)
    const doc = parseDoc(out)
    assert.equal(doc.body, body, name)
    assert.ok(doc.front!.startsWith(keep), name)
    assert.deepEqual(doc.meta.review, qa, name)
    assert.equal(withReview(out, qa), out, `${name}：重复写入结果不变`)
  }
  const crlf = withReview('---\r\na: 1\r\n---\r\n正文\r\n', qa)
  assert.ok(!/[^\r]\n/.test(crlf))
  assert.equal(parseDoc(withReview('\uFEFF正文', qa)).body, '正文')
  assert.throws(() => withReview('---\na: [1\n---\n正文', qa), /语法错误/)
})

test('qa set 生成并沿用 ID；正文改动后提示过时；拒绝库外文件和过多问题', (t) => {
  const v = vault(t, { 'A/n.md': '正文\n', 'A/m.md': '另一篇\n' })
  const [first] = setQa(v, CONFIG, 'A/n.md', [{ q: '问', a: '答' }])
  const again = setQa(v, CONFIG, 'A/n.md', [{ id: first!.id, q: '改写的问', a: '答' }, { q: '新', a: '答' }])
  assert.equal(again[0]!.id, first!.id)
  assert.notEqual(again[1]!.id, first!.id)
  assert.deepEqual(scan(v, CONFIG).stale, [])
  fs.appendFileSync(path.join(v, 'A/n.md'), '补充\n')
  assert.deepEqual(scan(v, CONFIG).stale, ['A/n.md'])
  const before = fs.readFileSync(path.join(v, 'A/m.md'), 'utf8')
  assert.throws(() => setQa(v, CONFIG, 'A/m.md', Array(8).fill({ q: '问', a: '答' })), /最多 7/)
  assert.throws(() => setQa(v, CONFIG, 'A/m.md', [{ id: first!.id, q: '问', a: '答' }]), /不是这篇/)
  assert.throws(() => setQa(v, CONFIG, '../../etc/hosts', [{ q: '问', a: '答' }]))
  assert.equal(fs.readFileSync(path.join(v, 'A/m.md'), 'utf8'), before)
  assert.deepEqual(fs.readdirSync(path.join(v, 'A')).sort(), ['m.md', 'n.md'])
})

test('init 能认出卡片规则；配置写错会报错', (t) => {
  const files: Record<string, string> = { '_drafts/d.md': '稿', '根.md': '说明', 'K/K.md': '---\ndoc: map\n---\n' }
  for (let i = 0; i < 5; i++) files[`K/问${i}.md`] = CARD('答')
  const c = draftConfig(vault(t, files))
  assert.deepEqual([c.include, c.exclude, c.skip], [['K'], ['_drafts'], [{ doc: 'map' }]])
  assert.deepEqual(c.card, { match: { doc: 'card' }, question: 'filename' })
  assert.throws(() => parseConfig('dialy: 20'), /dialy/)
  assert.throws(() => parseConfig('daily: 0'), /daily/)
})

test('命令行：init 默认不写文件，保存后可在子文件夹里 scan', (t) => {
  const v = vault(t, { 'A/一.md': CARD('答'), 'A/二.md': CARD('答'), 'A/三.md': CARD('答') })
  const cli = path.resolve(import.meta.dirname, '../src/cli.ts')
  const run = (cwd: string, ...a: string[]) => execFileSync(process.execPath, [cli, ...a], { cwd, encoding: 'utf8' })
  assert.match(run(v, 'init'), /还没有保存/)
  assert.ok(!fs.existsSync(path.join(v, '.mindgrain')))
  run(v, 'init', '--write')
  assert.equal(JSON.parse(run(path.join(v, 'A'), 'scan', '--json')).length, 3)
  const bad = spawnSync(process.execPath, [cli, 'nope'], { cwd: v, encoding: 'utf8' })
  assert.equal(bad.status, 1)
})
