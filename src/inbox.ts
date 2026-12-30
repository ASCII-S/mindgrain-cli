import { randomBytes } from 'node:crypto'
import fs from 'node:fs'
import path from 'node:path'
import { home } from './app.ts'
import { writeAtomic } from './files.ts'

export type Extra = { id: string; text?: string; image?: string; source?: { app?: string; title?: string; url?: string } }

/** 随手收下的内容，放在本机，用户确认后才写进知识库。 */
export type Captured = {
  id: string
  created: string
  text?: string
  /** 截图的完整路径 */
  image?: string
  source?: { app?: string; title?: string; url?: string }
  /** 选中位置前后的正文；off 表示用户不让带上 */
  context?: { text: string; off?: boolean }
  /** 用户手动加进来一起看的文字和图片 */
  extras?: Extra[]
  /** 旁路记下的前置知识：text 是这个知识点，这里是在哪里、哪句话里遇到的 */
  concept?: { from: string; quote: string }
  /** 后台提前起草好的一稿，等用户确认；talk 是起草时聊了几句，之后又聊过就作废 */
  ahead?: { talk: number; vault?: string; draft: Record<string, unknown> }
  /** cited：这段回答引用了 notes 里的第几篇，从 1 开始 */
  talk: { from: 'user' | 'agent'; text: string; cited?: number[] }[]
  /** 问知识库时才有：给 AI 看过的笔记，顺序就是编号 */
  notes?: string[]
  /** 内容来自哪个知识库；自己收下的没有，哪个库都能用 */
  vault?: string
  /** 用户还没说要留，下次再问知识库时清掉 */
  temp?: boolean
}

const dir = () => path.join(home(), 'inbox')
const file = (id: string) => {
  if (!/^[\w-]+$/.test(id)) throw new Error(`没有这条收集：${id}`)
  return path.join(dir(), `${id}.json`)
}

export function save(c: Captured): Captured {
  fs.mkdirSync(dir(), { recursive: true, mode: 0o700 })
  writeAtomic(file(c.id), JSON.stringify(c, null, 2))
  return c
}

/** image 是临时截图，移到收集箱里保存。 */
export function add(input: { text?: string; image?: string; source?: Captured['source']; concept?: Captured['concept'] }): Captured {
  const text = input.text?.trim()
  if (!text && !input.image) throw new Error('没有可以收下的内容')
  const now = new Date()
  const id = `${now.toISOString().replace(/\D/g, '').slice(0, 14)}-${randomBytes(2).toString('hex')}`
  const c: Captured = { id, created: now.toISOString(), ...(text && { text }), ...(input.source && { source: input.source }), ...(input.concept && { concept: input.concept }), talk: [] }
  if (input.image) {
    fs.mkdirSync(dir(), { recursive: true, mode: 0o700 })
    c.image = path.join(dir(), `${id}.png`)
    fs.copyFileSync(input.image, c.image)
  }
  return save(c)
}

const MAX_EXTRAS = 12
/** 给一条提问加一份材料。提前备好的草稿没看过它，作废。 */
export function attach(id: string, input: Omit<Extra, 'id'>): Captured {
  const { ahead, ...c } = get(id), text = input.text?.trim(), key = randomBytes(4).toString('hex')
  if (!text && !input.image) throw new Error('没有可以加入的内容')
  if (text && c.extras?.some((e) => e.text === text)) throw new Error('这段内容已经加过了')
  if ((c.extras?.length ?? 0) >= MAX_EXTRAS) throw new Error(`一次提问最多加 ${MAX_EXTRAS} 份材料，请先去掉几份`)
  const e: Extra = { id: key, ...(text && { text }), ...(input.source && { source: input.source }) }
  if (input.image) fs.copyFileSync(input.image, e.image = path.join(dir(), `${id}-${key}.png`))
  return save({ ...c, extras: [...(c.extras ?? []), e] })
}
export function detach(id: string, key: string): Captured {
  const { extras = [], ...c } = get(id), left = extras.filter((e) => e.id !== key)
  if (left.length < extras.length) fs.rmSync(path.join(dir(), `${id}-${key}.png`), { force: true })
  return save({ ...c, ...(left.length && { extras: left }) })
}

/** 问知识库的一次对话。平时查资料很频繁，只留最近一次；要留下的由用户决定。 */
export function addAsked(text: string): Captured {
  for (const c of list()) if (c.temp) remove(c.id)
  return { ...add({ text, source: { app: '知识库' } }), notes: [], temp: true }
}
export function keep(id: string): Captured {
  const { temp, ...c } = get(id)
  return temp ? save(c) : c
}

export const has = (id: string) => fs.existsSync(file(id))
export function get(id: string): Captured {
  if (!fs.existsSync(file(id))) throw new Error(`没有这条收集：${id}`)
  return JSON.parse(fs.readFileSync(file(id), 'utf8')) as Captured
}

/** 新的在前。 */
export function list(): Captured[] {
  if (!fs.existsSync(dir())) return []
  return fs.readdirSync(dir()).filter((f) => f.endsWith('.json') && !f.startsWith('.')).sort().reverse().map((f) => get(f.slice(0, -5)))
}

/** 一条收集的全部文件：记录、截图和加进来的图片。 */
const files = (where: string, id: string) => (fs.existsSync(where) ? fs.readdirSync(where) : []).filter((f) => f === `${id}.json` || f === `${id}.png` || (f.startsWith(`${id}-`) && f.endsWith('.png')))

export function remove(id: string) {
  get(id)
  for (const f of files(dir(), id)) fs.rmSync(path.join(dir(), f), { force: true })
}

/** 写进知识库后先留着最近一条，撤回时能连同对话一起找回。 */
const done = () => path.join(dir(), 'done')
export function archive(id: string) {
  get(id)
  fs.rmSync(done(), { recursive: true, force: true })
  fs.mkdirSync(done())
  for (const f of files(dir(), id)) fs.renameSync(path.join(dir(), f), path.join(done(), f))
}
export function restore(id: string) {
  for (const f of files(done(), id)) fs.renameSync(path.join(done(), f), path.join(dir(), f))
}
