import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { createInterface } from 'node:readline'
import { test, type TestContext } from 'node:test'
import { stringify } from 'yaml'
import { gradingRules } from '../src/serve.ts'

const cli = path.resolve('src/cli.ts')
function start(t: TestContext, command = [process.execPath, path.resolve('test/fake-agent.ts')]) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'mg-serve-'))
  const vault = path.join(root, 'kb'), home = path.join(root, 'home'), log = path.join(root, 'log')
  fs.mkdirSync(path.join(vault, '.mindgrain'), { recursive: true })
  fs.mkdirSync(home)
  fs.writeFileSync(log, '')
  fs.writeFileSync(path.join(vault, '.mindgrain/config.yml'), 'card: {match: {doc: card}, question: filename}\n')
  for (const q of ['甲是什么', '乙是什么', '丙是什么']) fs.writeFileSync(path.join(vault, `${q}.md`), `---\ndoc: card\n---\n${q}的答案\n`)
  fs.writeFileSync(path.join(home, 'app.yml'), stringify({ vault, agents: [{ id: 'fake', name: '假', command }], use: Object.fromEntries(['review', 'ask', 'write'].map((r) => [r, { agent: 'fake', model: 'fast' }])) }))
  const child = spawn(process.execPath, [cli, 'serve'], { env: { ...process.env, MINDGRAIN_HOME: home, FAKE_LOG: log, MINDGRAIN_TODAY: '2027-01-01' }, stdio: ['pipe', 'pipe', 'inherit'] })
  t.after(() => { child.kill(); fs.rmSync(root, { recursive: true, force: true }) })
  const events: any[] = [], waiting = new Map<number, (m: any) => void>()
  let n = 0, onEvent = (_: any) => {}
  createInterface({ input: child.stdout }).on('line', (l) => {
    const m = JSON.parse(l)
    if (m.event) { events.push(m); onEvent(m) } else waiting.get(m.id)?.(m)
  })
  const call = (method: string, params = {}) => new Promise<any>((r) => { waiting.set(++n, r); child.stdin.write(`${JSON.stringify({ id: n, method, params })}\n`) })
  return { call, events, vault, home, root, child, log: () => fs.readFileSync(log, 'utf8'), on: (f: typeof onEvent) => { onEvent = f }, send: (m: object) => child.stdin.write(`${JSON.stringify(m)}\n`) }
}

test('评判标准与复习 skill 是同一份', () => {
  assert.match(gradingRules(), /^- `right`[\s\S]*- `partial`[\s\S]*- `wrong`.*$/)
})

test('常驻服务：出题、评判先到、反馈流式返回、改判，文档不变', async (t) => {
  const s = start(t)
  const q = (await s.call('next')).result
  assert.equal(q.position, '1/3')
  const file = path.join(s.vault, q.path), before = fs.statSync(file).mtimeMs
  const r = (await s.call('answer', { id: q.id, text: '大概是' })).result
  assert.equal(r.recorded, 'partial')
  assert.deepEqual(s.events.map((e) => e.event), ['graded', 'delta', 'delta'])
  assert.equal(s.events.filter((e) => e.event === 'delta').map((e) => e.text).join(''), '漏了第二点')
  assert.equal((await s.call('regrade', { id: q.id, grade: 'right' })).result.recorded, 'right')
  assert.match((await s.call('regrade', { id: 'c-other', grade: 'right' })).error, /只能改判/)
  assert.equal((await s.call('today')).result.reviewed[0].grade, 'right')
  assert.equal(fs.statSync(file).mtimeMs, before)
  assert.match(s.log(), /^new\nmodel fast\n/)
  assert.match(s.log(), /perm .*"n"/, '权限请求一律拒绝')
})

test('常驻服务：答不上来先记下再讲解；追问可以打断；新问题先暂存', async (t) => {
  const s = start(t)
  const q = (await s.call('next')).result
  assert.equal((await s.call('explain', { id: q.id })).result.recorded, 'wrong')
  assert.deepEqual(s.events.map((e) => e.event), ['graded', 'delta'])
  await s.call('ask', { text: '就是甲', retell: true })
  assert.equal(s.events.at(-1).text, '说通了')
  assert.equal((await s.call('today')).result.reviewed[0].grade, 'wrong', '复述不改评判')
  s.on((e) => { if (e.text === '先说一半') s.send({ method: 'stop' }) })
  assert.deepEqual((await s.call('ask', { text: '为什么' })).result, {})
  assert.match(s.log(), /cancel/)
  assert.equal((await s.call('capture', { id: q.id, text: '丁是什么' })).result.captured, true)
  assert.deepEqual((await s.call('save_questions')).result.saved, ['丁是什么'])
})

test('答不上来：有现成的答案就直接给，不经过 agent；要听讲解或追问时才交给它，而且只交一次', async (t) => {
  const s = start(t, ['/没有这个程序'])
  for (const q of ['甲是什么', '乙是什么', '丙是什么']) fs.writeFileSync(path.join(s.vault, `${q}.md`), `---\ndoc: card\n---\n# 结论\n\n${q}：见 [[丁#节|丁]] 和 [[戊]]\n\n## 要点\n一\n\n# 详细回答\n很长\n`)
  const q = (await s.call('next')).result
  assert.equal((await s.call('explain', { id: q.id })).result.recorded, 'wrong', 'agent 启动不了也能看答案')
  assert.equal(s.events[0].brief, true)
  assert.equal(s.events[1].text, `${q.question}：见 丁 和 戊\n\n## 要点\n一`)

  const w = start(t)
  for (const n of ['甲是什么', '乙是什么', '丙是什么']) fs.writeFileSync(path.join(w.vault, `${n}.md`), `---\ndoc: card\n---\n# 简略回答\n${n}的答案\n`)
  const p = (await w.call('next')).result
  await w.call('explain', { id: p.id })
  assert.doesNotMatch(w.log(), /读笔记/)
  await w.call('ask', { id: p.id, text: '就是它', retell: true })
  await w.call('ask', { id: p.id, text: '还是它', retell: true })
  assert.equal(w.log().match(/读笔记/g)!.length, 1)
  await w.call('explain', { id: p.id, more: true })
  assert.equal(w.events.at(-1).text, '讲解')
  assert.equal((await w.call('today')).result.count, 1, '讲解不再记一次')
})

test('常驻服务：agent 评不出、退出或启动不了时不记录，可以自己评，之后能恢复', async (t) => {
  const s = start(t)
  const q = (await s.call('next')).result
  assert.match((await s.call('answer', { id: q.id, text: '乱答' })).error, /没读懂/)
  assert.match((await s.call('answer', { id: q.id, text: '崩溃' })).error, /退出/)
  assert.equal((await s.call('today')).result.count, 0)
  assert.equal((await s.call('answer', { id: q.id, text: '好了' })).result.recorded, 'partial')
  const none = start(t, ['/不存在的程序'])
  const p = (await none.call('next')).result
  assert.match((await none.call('answer', { id: p.id, text: 'x' })).error, /启动不了/)
  assert.equal((await none.call('grade', { id: p.id, grade: 'right' })).result.recorded, 'right')
})

test('收集：立刻保存在本机；追问沿用会话；起草、修改、确认后才写入，并能撤回', async (t) => {
  const s = start(t)
  fs.mkdirSync(path.join(s.vault, 'A'))
  fs.writeFileSync(path.join(s.vault, 'A/戊是什么.md'), '---\ndoc: card\n---\n戊\n')
  fs.writeFileSync(path.join(s.vault, 'RULES.md'), '规则')
  const map = path.join(s.vault, 'A/Topic.md'), outline = '---\ndoc: map\n---\n范围。\n- **一**\n  - [[戊是什么]]\n'
  fs.writeFileSync(map, outline)
  fs.appendFileSync(path.join(s.vault, '.mindgrain/config.yml'), 'guide: RULES.md\nskip: [{doc: map}]\n')
  const png = path.join(s.root, 'x.png')
  fs.writeFileSync(png, 'png')
  const c = (await s.call('capture_new', { text: ' 丁 ', image: png, source: { app: 'Safari', url: 'https://x' } })).result
  assert.equal(c.text, '丁')
  assert.ok(fs.existsSync(path.join(s.home, 'inbox', `${c.id}.json`)) && fs.existsSync(c.image))
  assert.match((await s.call('capture_new', { text: ' ' })).error, /没有可以收下/)
  assert.equal((await s.call('capture_ask', { id: c.id, text: '这是什么' })).result.talk.at(-1).text, '这是丁')
  assert.equal((await s.call('capture_ask', { id: c.id, text: '再问' })).result.talk.at(-1).text, '同一会话')
  assert.equal(s.log().match(/image image\/png/g)!.length, 1, '图片只在新会话里发一次')

  const d = (await s.call('draft', { id: c.id })).result
  assert.deepEqual([d.title, d.folder], ['丁 是什么', 'A'])
  assert.match(d.text, /doc: card/)
  assert.match(d.text, /prerequisites: null/, 'agent 不能自己填前置')
  assert.match(d.text, /按规则/)
  assert.equal((await s.call('draft', { id: c.id, draft: d, text: '短一点' })).result.folder, 'A', '文件夹不存在时沿用上一稿')
  const target = path.join(s.vault, 'A/丁 是什么.md')
  assert.equal(fs.existsSync(target), false)
  assert.match((await s.call('write', { draft: { ...d, title: '戊是什么' } })).error, /同名/)
  assert.match((await s.call('write', { plan: { changes: [{ path: '../x.md', before: null, after: 'x' }] } })).error, /不能写到/)
  assert.equal(d.map, 'A/Topic.md')
  const at = (await s.call('attach', { path: d.map, draft: d })).result
  assert.deepEqual(at.files[0].diff.filter((l: any) => l.kind === 'add').map((l: any) => l.text), ['  - [[丁 是什么]]'])
  assert.match((await s.call('attach', { path: d.map, draft: { ...d, text: '乱挂' } })).error, /动了目录里原有的内容/)
  assert.equal(fs.readFileSync(map, 'utf8'), outline)
  // 挂好之后又改了标题，链接跟着变；撤回时两篇一起恢复
  const renamed = (await s.call('write', { draft: { ...d, title: '丁到底是什么' }, attach: at.attach })).result
  assert.equal(renamed.path, 'A/丁到底是什么.md')
  assert.match(fs.readFileSync(map, 'utf8'), /\[\[丁到底是什么\]\]/)
  await s.call('undo_write')
  assert.equal(fs.readFileSync(map, 'utf8'), outline)
  const w = (await s.call('write', { draft: d, id: c.id })).result
  assert.deepEqual(w.first_review, [{ path: 'A/丁 是什么.md', due: '2027-01-02' }])
  assert.equal((await s.call('capture_list')).result.items.length, 0)
  assert.equal(fs.existsSync(c.image), false)
  assert.equal((await s.call('undo_write')).result.removed, true)
  const back = (await s.call('capture_list')).result.items
  assert.deepEqual([back.length, back[0].talk.length, fs.existsSync(back[0].image)], [1, 4, true], '撤回后收集和对话都在')
  assert.equal(fs.existsSync(target), false)
  assert.doesNotMatch(fs.readFileSync(path.join(s.vault, '.mindgrain/progress.jsonl'), 'utf8'), /丁/)

  const e = (await s.call('edit', { path: '甲是什么.md', text: '改好点' })).result
  assert.deepEqual(e.files[0].diff.filter((l: any) => l.kind === 'add' || l.kind === 'del').map((l: any) => [l.kind, l.text]), [['del', '甲是什么的答案'], ['add', '更好的答案']])
  const file = path.join(s.vault, '甲是什么.md'), old = fs.readFileSync(file, 'utf8')
  assert.equal(old, e.plan.changes[0].before)
  await s.call('write', { plan: e.plan })
  assert.match(fs.readFileSync(file, 'utf8'), /更好的答案/)
  await s.call('undo_write')
  assert.equal(fs.readFileSync(file, 'utf8'), old)
  assert.match((await s.call('edit', { path: '甲是什么.md', text: '对不上' })).error, /对不上原文/)
  fs.appendFileSync(file, '别处改的\n')
  assert.match((await s.call('write', { plan: e.plan })).error, /又变过/)
})

test('设置：agent 可以替换和试连；没有的模型会报错；正在评判时不影响收集', async (t) => {
  const s = start(t)
  const old = (await s.call('settings')).result
  const tried = (await s.call('try_agent', { agent: 'fake' })).result
  assert.deepEqual(tried, { models: [{ id: 'fast', name: '快' }, { id: 'good', name: '好' }], images: true })
  assert.match((await s.call('save_settings', { settings: { ...old, use: { ...old.use, ask: { agent: '没有' } } } })).error, /不存在/)
  await s.call('save_settings', { settings: { ...old, use: { ...old.use, review: { agent: 'fake', model: '没有' }, ask: { agent: 'fake', model: 'good' } } } })
  const q = (await s.call('next')).result
  assert.match((await s.call('answer', { id: q.id, text: 'x' })).error, /没有模型/)
  const c = (await s.call('capture_new', { text: '丁' })).result
  await s.call('capture_ask', { id: c.id, text: '这是什么' })
  assert.match(s.log(), /model good/)
  assert.equal((await s.call('settings')).result.vault, s.vault)
})

test('题目不好：给出新题目，改名后进度和评判跟着走，这次可以不算', async (t) => {
  const s = start(t)
  const q = (await s.call('next')).result
  await s.call('explain', { id: q.id })
  const c = (await s.call('capture_new', { text: '丁' })).result
  await s.call('capture_ask', { id: c.id, text: '这是什么' })
  assert.deepEqual((await s.call('suggest_titles', { path: q.path })).result.titles, ['新题目一', '新题目二'])
  const sessions = s.log().match(/^new$/gm)!.length
  await s.call('capture_ask', { id: c.id, text: '这是什么' })
  assert.equal(s.log().match(/^new$/gm)!.length, sessions + 1, '起名用过的会话不拿来接着聊')
  const p = (await s.call('plan_rename', { path: q.path, title: '新题目一' })).result
  assert.ok(fs.existsSync(path.join(s.vault, q.path)), '预览时不动文件')
  const w = (await s.call('write', { plan: p.plan })).result
  assert.deepEqual([w.path, w.from], ['新题目一.md', q.path])
  assert.notEqual(w.id, q.id)
  assert.equal((await s.call('today')).result.reviewed[0].question, '新题目一')
  assert.equal((await s.call('regrade', { id: w.id, grade: 'partial' })).result.recorded, 'partial')
  assert.equal((await s.call('ungrade', { id: w.id })).result.undone, w.id)
  assert.equal((await s.call('today')).result.count, 0)
})

test('问知识库：AI 挑笔记、检索补充，回答带出处；接着问沿用编号；只留最近一次，沉淀时编号变成链接', async (t) => {
  const s = start(t)
  fs.mkdirSync(path.join(s.vault, '_drafts'))
  fs.writeFileSync(path.join(s.vault, '_drafts/草稿.md'), '光合作用的草稿')
  fs.appendFileSync(path.join(s.vault, '.mindgrain/config.yml'), 'exclude: [_drafts]\n')
  fs.writeFileSync(path.join(s.vault, '杂记.md'), '# 植物\n光合作用发生在叶绿体\n')
  const a = (await s.call('vault_ask', { text: '光合作用在哪里发生' })).result
  assert.deepEqual(a.notes, ['乙是什么.md', '杂记.md'], '题目看不出来的靠全文检索补上，排除的文件夹不给 AI 看')
  assert.deepEqual(a.talk.map((x: any) => x.cited), [undefined, [1, 2]], '对不上的编号不算出处')
  assert.deepEqual(s.events.map((e) => e.event), ['notes', 'delta', 'delta'])
  assert.match(s.log(), /pick 清单\n[\s\S]*notes 1乙是什么,2杂记/)

  const b = (await s.call('vault_ask', { id: a.id, text: '甲呢' })).result
  assert.equal(b.talk.length, 4)
  assert.deepEqual(b.notes.slice(0, 2), a.notes, '之前的编号不变')
  assert.match(s.log(), /pick 追问/)
  assert.equal(s.log().match(/^new$/gm)!.length, 1, '接着问沿用会话')

  // 换别的聊过再回来，带上之前的对话
  const other = (await s.call('capture_new', { text: '丁' })).result
  await s.call('capture_ask', { id: other.id, text: '这是什么' })
  await s.call('vault_ask', { id: a.id, text: '甲呢' })
  assert.match(s.log(), /带对话/)
  assert.match((await s.call('vault_ask', { id: other.id, text: 'x' })).error, /不是在问知识库/)

  // 停在还没有内容的时候：不留空记录，也不清掉上一次
  s.on((e) => { if (e.text === ' ') s.send({ method: 'stop', params: { role: 'ask' } }) })
  assert.match((await s.call('vault_ask', { text: '空着' })).error, /已停止/)
  const ids = async () => (await s.call('capture_list')).result.items.map((i: any) => i.id).sort()
  assert.deepEqual(await ids(), [a.id, other.id].sort())
  const c = (await s.call('vault_ask', { text: '挑不出，光合作用' })).result
  assert.deepEqual(c.notes, ['杂记.md'])
  assert.deepEqual(await ids(), [c.id, other.id].sort(), '新的一次提问替换上一次')
  await s.call('capture_keep', { id: c.id })
  const d = (await s.call('vault_ask', { text: '乙' })).result
  assert.deepEqual(await ids(), [c.id, d.id, other.id].sort(), '说了要留的不清掉')
  const draft = (await s.call('draft', { id: d.id })).result
  assert.match(draft.text, /乙是这样 \[\[乙是什么\]\]/)
  assert.equal((await s.call('capture_list')).result.items.find((i: any) => i.id === d.id).temp, undefined, '开始沉淀就算要留')
})

test('选词时带上前后的内容；可以去掉，改动后重新开始会话', async (t) => {
  const s = start(t)
  const c = (await s.call('capture_new', { text: '丁', source: { url: 'https://x' } })).result
  assert.match((await s.call('capture_context', { id: c.id, off: true })).error, /没有前后的内容/)
  await s.call('capture_context', { id: c.id, text: '前文【选中：丁】后文' })
  await s.call('capture_ask', { id: c.id, text: '这是什么' })
  assert.match(s.log(), /context 前文【选中：丁】后文/)
  const off = (await s.call('capture_context', { id: c.id, off: true })).result
  assert.deepEqual([off.context, off.talk.length], [{ text: '前文【选中：丁】后文', off: true }, 2])
  await s.call('capture_ask', { id: c.id, text: '这是什么' })
  assert.match(s.log(), /context 无/)
  assert.deepEqual((await s.call('capture_context', { id: c.id })).result.context, { text: '前文【选中：丁】后文' })
})

test('手动加材料：文字和图片都能加；接着问只补发新的，去掉后重新开始；删除时图片一起清掉', async (t) => {
  const s = start(t), shot = path.join(s.vault, 'x.png')
  fs.writeFileSync(shot, 'png')
  const seen = () => s.log().split('\n').filter((l) => l.startsWith('材料')), news = () => s.log().match(/^new$/gm)!.length
  const id = (await s.call('capture_new', { image: shot })).result.id
  await s.call('capture_add', { id, text: '子', source: { app: '甲应用', title: '窗口' } })
  await s.call('capture_add', { id, image: shot })
  assert.match((await s.call('capture_add', { id, text: ' 子 ' })).error, /已经加过/)
  assert.match((await s.call('capture_add', { id })).error, /没有可以加入/)
  await s.call('capture_ask', { id, text: '这是什么' })
  assert.equal(seen().at(-1), '材料 来源：甲应用，窗口 子 | （见附图第 2 张） 图2')
  const c = (await s.call('capture_add', { id, text: '丑' })).result
  await s.call('capture_ask', { id, text: '再问' })
  assert.deepEqual([seen().at(-1), news()], ['材料 丑 图0', 1], '沿用会话，只发新加的')
  await s.call('capture_ask', { id, text: '再问' })
  assert.equal(seen().length, 2, '发过的不再重复')
  const files = () => fs.readdirSync(path.dirname(c.image)).filter((f) => f.startsWith(id))
  assert.equal(files().length, 3)
  await s.call('capture_drop', { id, key: c.extras[1].id })
  assert.equal(files().length, 2)
  await s.call('capture_ask', { id, text: '再问' })
  assert.deepEqual([seen().at(-1), news()], ['材料 来源：甲应用，窗口 子 | 丑 图1', 2], '去掉过发出的，重新开始会话')
  await s.call('draft', { id })
  assert.equal(seen().at(-1), '材料 来源：甲应用，窗口 子 | 丑 图1', '起草也带上')
  await s.call('capture_remove', { id })
  assert.deepEqual(files(), [])

  const v = (await s.call('vault_ask', { text: '光合作用' })).result
  await s.call('capture_add', { id: v.id, text: '寅' })
  await s.call('vault_ask', { id: v.id, text: '甲呢' })
  assert.equal(seen().at(-1), '材料 寅 图0', '问知识库也能加')
})

test('旁路：回答途中就能记前置；已有的直接关联，没有的独立去学；先写哪张都会连上，撤回能还原', async (t) => {
  const s = start(t)
  const read = (f: string) => fs.readFileSync(path.join(s.vault, f), 'utf8')
  const c = (await s.call('capture_new', { text: '主题' })).result, owner = { id: c.id, title: '主题' }
  // agent 正在回答时也立刻记下，回答保存时不丢
  let marked: any
  s.on((e) => { if (e.text === '慢慢说') void s.call('side_add', { owner, term: '甲', quote: '这里用到甲。' }).then((r) => { marked = r.result; s.send({ method: 'stop', params: { role: 'ask' } }) }) })
  await s.call('capture_ask', { id: c.id, text: '等一下' })
  s.on(() => {})
  assert.deepEqual(marked.side.map((n: any) => [n.term, n.path, n.item]), [['甲', '甲是什么.md', undefined]], '库里已有，直接关联')
  assert.equal((await s.call('side_add', { owner, term: '甲是什么' })).result.side.length, 1, '同一个不重复记')

  const two = (await s.call('side_add', { owner, term: 'broadcast（广播）', quote: '不支持 broadcast（广播）。' })).result
  const n = two.side[1], item = two.items.find((i: any) => i.id === n.item)
  assert.deepEqual(item.concept, { from: '主题', quote: '不支持 broadcast（广播）。' })
  await s.call('capture_ask', { id: n.item, text: '是什么' })
  assert.match(s.log(), /独立讲/)

  // 起草时，有卡片的术语给链接，没有的不给
  await s.call('draft', { id: c.id })
  assert.match(s.log(), /^已有 \[\[甲是什么\|甲\]\]$/m)

  // 先写主卡：已有的前置写进去，没学的继续留着
  const text = '---\ndoc: card\nprerequisites:\n---\n正文\n'
  await s.call('write', { draft: { title: '主题怎么用', folder: '.', text }, id: c.id })
  assert.match(read('主题怎么用.md'), /prerequisites:\n {2}- "\[\[甲是什么\]\]"/)
  assert.deepEqual((await s.call('capture_list')).result.side.map((x: any) => [x.term, x.owner.path]), [['broadcast（广播）', '主题怎么用.md']])
  // 主卡改名，关系跟着走；再写前置，主卡补上
  await s.call('write', { plan: (await s.call('plan_rename', { path: '主题怎么用.md', title: '主题' })).result.plan })
  const d = (await s.call('draft', { id: n.item })).result, main = read('主题.md')
  assert.match(s.log(), /独立写/)
  await s.call('write', { draft: { ...d, title: '广播是什么', folder: '.' }, id: n.item })
  const links = () => { const f = path.join(s.vault, '.mindgrain/docs.jsonl'); return fs.existsSync(f) ? fs.readFileSync(f, 'utf8') : '' }
  assert.equal(read('主题.md'), main, '已有的文档一字不动')
  assert.match(links(), /"path":"主题.md".*"prereqs":\["广播是什么.md"\]/)
  assert.equal((await s.call('capture_list')).result.side.length, 0)
  await s.call('undo_write')
  assert.doesNotMatch(links(), /广播/)
  const back = (await s.call('capture_list')).result
  assert.deepEqual([back.side.length, back.items.length], [1, 1])
})

test('旁路：主人是已有文档也能用；相近的由用户认；去掉时没聊过的一并清掉', async (t) => {
  const s = start(t), a = { path: '甲是什么.md', title: '甲是什么' }, b = { path: '乙是什么.md', title: '乙是什么' }
  assert.match((await s.call('side_add', { owner: a, term: '甲' })).error, /就是正在学的/)
  fs.writeFileSync(path.join(s.vault, '页表如何工作.md'), '---\ndoc: card\n---\n页表\n')
  const one = (await s.call('side_add', { owner: a, term: '页表', quote: 'x' })).result
  assert.deepEqual(one.side[0].maybe, ['页表如何工作.md'])
  const both = (await s.call('side_add', { owner: b, term: '页表', quote: 'y' })).result
  assert.equal(both.items.length, 1, '别处记过的共用一条')
  await s.call('side_remove', { key: both.side[1].key })
  assert.equal((await s.call('capture_list')).result.items.length, 1)
  const linked = (await s.call('side_link', { key: one.side[0].key, path: '页表如何工作.md' })).result
  assert.deepEqual([linked.side[0].path, linked.items.length], ['页表如何工作.md', 0])
  const z = (await s.call('side_add', { owner: a, term: '戊', quote: '' })).result.side[1]
  assert.equal((await s.call('side_remove', { key: z.key })).result.items.length, 0)
})

test('旁路：聊过的前置提前起草，只存不写；目录变过就不用旧的挂载；又聊过就作废', async (t) => {
  const s = start(t)
  fs.mkdirSync(path.join(s.vault, 'A'))
  fs.writeFileSync(path.join(s.vault, 'A/戊是什么.md'), '---\ndoc: card\n---\n戊\n')
  const map = path.join(s.vault, 'A/Topic.md'), outline = '---\ndoc: map\n---\n范围。\n- **一**\n  - [[戊是什么]]\n'
  fs.writeFileSync(map, outline)
  fs.appendFileSync(path.join(s.vault, '.mindgrain/config.yml'), 'skip: [{doc: map}]\n')
  const { side } = (await s.call('side_add', { owner: { path: '甲是什么.md', title: '甲是什么' }, term: '丁', quote: '' })).result, id = side[0].item
  assert.match((await s.call('side_draft', { id })).error, /还没有起草好/)
  await s.call('capture_ask', { id, text: '是什么' })
  const r = (await s.call('draft_ahead', { id })).result.items[0]
  assert.equal(r.ahead.talk, r.talk.length)
  assert.equal(fs.readFileSync(map, 'utf8'), outline)
  assert.equal(fs.existsSync(path.join(s.vault, 'A/丁 是什么.md')), false, '确认前不写')
  const d = (await s.call('side_draft', { id })).result
  assert.deepEqual([d.title, d.map, d.files.length], ['丁 是什么', 'A/Topic.md', 1])
  fs.appendFileSync(map, '别处改的\n')
  const again = (await s.call('side_draft', { id })).result
  assert.deepEqual([again.title, again.attach, again.files], ['丁 是什么', undefined, undefined])
  const after = (await s.call('capture_ask', { id, text: '再问' })).result
  assert.notEqual(after.ahead.talk, after.talk.length)
})

test('新主题：文件夹、map、上级里的一行和卡片一起写入，一起撤回；切换知识库时不串内容', async (t) => {
  const s = start(t), at = (f: string) => path.join(s.vault, f)
  fs.appendFileSync(at('.mindgrain/config.yml'), 'skip: [{doc: map}]\n')
  const top = '---\ndoc: map\n---\n# 目的\n总\n# 大纲\n分。\n- **旧**：x\n  - [[甲是什么]]\n\n# 待解问题\n- 无\n'
  fs.writeFileSync(at('总.md'), top)
  const c = (await s.call('capture_new', { text: '要新主题' })).result
  const d = (await s.call('draft', { id: c.id })).result
  assert.deepEqual([d.topic, d.map, d.folder], [{ name: '合同法', parent: '总.md', purpose: '弄懂合同。' }, '', '合同法'], '上级写错时放在总目录下')
  for (const [topic, e] of [[{ ...d.topic, name: ' ' }, /起个名字/], [{ ...d.topic, parent: '没有.md' }, /没有这个上级/], [{ ...d.topic, name: '丁 是什么' }, /不能同名/], [{ ...d.topic, name: '乙是什么' }, /同名文档/]] as const) {
    assert.match((await s.call('write', { draft: d, topic, id: c.id })).error, e)
  }
  assert.deepEqual([fs.readFileSync(at('总.md'), 'utf8'), fs.existsSync(at('乙是什么'))], [top, false], '失败时什么都不留')
  const w = (await s.call('write', { draft: d, topic: d.topic, id: c.id })).result
  assert.deepEqual([w.path, w.first_review.length], ['合同法/丁 是什么.md', 1])
  assert.equal(fs.readFileSync(at('总.md'), 'utf8'), top.replace('  - [[甲是什么]]\n', '  - [[甲是什么]]\n- **合同法**：弄懂合同。\n  - [[合同法]]\n'))
  assert.match(fs.readFileSync(at('合同法/合同法.md'), 'utf8'), /doc: map[\s\S]*# 目的\n弄懂合同。[\s\S]*- \[\[丁 是什么\]\]/)
  const tree = (await s.call('map_tree')).result.maps.find((n: any) => n.name === '合同法')
  assert.deepEqual([tree.parent, tree.children, tree.signals], ['总.md', ['合同法/丁 是什么.md'], ['只有 1 个子项']])
  await s.call('undo_write')
  assert.deepEqual([fs.readFileSync(at('总.md'), 'utf8'), fs.existsSync(at('合同法'))], [top, false])
  // 已经有这个主题时直接用
  fs.mkdirSync(at('合同法')); fs.writeFileSync(at('合同法/合同法.md'), '---\ndoc: map\n---\n# 大纲\n')
  const again = (await s.call('draft', { id: c.id })).result
  assert.deepEqual([again.topic, again.map], [undefined, '合同法/合同法.md'])

  const asked = (await s.call('vault_ask', { text: '乙' })).result
  const other = path.join(s.root, '新库')
  fs.mkdirSync(other)
  assert.equal((await s.call('init_plan', { path: other })).result.mode, 'standard')
  assert.match((await s.call('set_vault', { path: other })).error, /还没有初始化/)
  await s.call('init_vault', { path: other })
  await s.call('set_vault', { path: other })
  assert.deepEqual((await s.call('settings')).result.vaults, [s.vault, other])
  const ids = async () => (await s.call('capture_list')).result.items.map((i: any) => i.id)
  assert.deepEqual(await ids(), [c.id], '自己收下的都能用，问别的库的不显示')
  await s.call('save_settings', { settings: (await s.call('settings')).result })
  await s.call('set_vault', { path: s.vault })
  assert.ok((await ids()).includes(asked.id))
})
