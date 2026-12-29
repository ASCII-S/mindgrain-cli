import { randomBytes } from 'node:crypto'
import fs from 'node:fs'
import path from 'node:path'
import { home } from './app.ts'
import { writeAtomic } from './files.ts'
import * as inbox from './inbox.ts'

/**
 * 旁路：学一样东西时，把冒出来的前置知识先记在旁边，回头各自弄懂、各自成文。
 * 不管是在哪里记的：owner 可以是一次提问（id），也可以是一篇已有的文档（path）。
 */
export type Owner = { id?: string; path?: string; title: string }
export type Note = {
  key: string
  owner: Owner
  term: string
  /** 遇到它的那句话 */
  quote: string
  /** 还没学：待整理里的哪一条 */
  item?: string
  /** 库里已有的文档 */
  path?: string
  /** 名字相近、可能就是它的文档，由用户判断 */
  maybe?: string[]
}

const file = () => path.join(home(), 'side.json')
export const list = (): Note[] => (fs.existsSync(file()) ? (JSON.parse(fs.readFileSync(file(), 'utf8')) as Note[]) : [])
export function save(notes: Note[]): Note[] {
  fs.mkdirSync(home(), { recursive: true })
  writeAtomic(file(), JSON.stringify(notes, null, 2))
  return notes
}

/** 同一个知识点的几种写法：“broadcast（广播）”“什么是广播，……”“广播是什么”都算“广播”。 */
function forms(name: string): string[] {
  const s = name.normalize('NFKC').toLowerCase().trim()
  const m = /^(.+?)\s*\(([^)]+)\)$/.exec(s)
  return [...new Set([s, ...(m ? [m[1]!, m[2]!] : [])].map((x) => x.replace(/^什么是\s*/, '').replace(/[,，:：].*$/, '').replace(/\s*是什么.*$/, '').replace(/[?？\s]+$/, '')))].filter(Boolean)
}
const title = (p: string) => path.posix.basename(p, '.md')
const same = (a: string, b: string) => { const x = forms(b); return forms(a).some((f) => x.includes(f)) }
const owns = (a: Owner, b: Owner) => (a.id !== undefined && a.id === b.id) || (a.path !== undefined && a.path === b.path)

/** 记下一个前置。docs 是库里能作为前置的文档；题目就是它的直接关联，不重复建。 */
export function add(owner: Owner, term: string, quote: string, docs: string[]): Note[] {
  const t = term.replace(/\s+/g, ' ').trim(), all = list()
  if (!t || t.length > 60) throw new Error('请选一个词或短语')
  if (owner.path && same(title(owner.path), t)) throw new Error('这就是正在学的这一篇')
  if (all.some((n) => owns(n.owner, owner) && same(n.term, t))) return all
  const base = { key: randomBytes(4).toString('hex'), owner, term: t, quote: quote.trim().slice(0, 300) }
  const found = docs.find((d) => d !== owner.path && same(title(d), t))
  if (found) return save([...all, { ...base, path: found }])
  // 别处已经记过同一个，就共用一条，不学两遍
  const twin = all.find((n) => n.item && same(n.term, t))
  const maybe = docs.filter((d) => d !== owner.path && forms(t).some((f) => f.length > 1 && title(d).normalize('NFKC').toLowerCase().includes(f))).sort((a, b) => title(a).length - title(b).length).slice(0, 4)
  const item = twin?.item ?? inbox.add({ text: t, source: { app: '前置', title: owner.title }, concept: { from: owner.title, quote: base.quote } }).id
  return save([...all, { ...base, item, ...(maybe.length && { maybe }) }])
}

/** 没人要、也还没聊过的待学条目一并去掉；聊过的留在待整理。 */
function release(item: string | undefined, rest: Note[]) {
  if (item && !rest.some((n) => n.item === item) && inbox.has(item) && !inbox.get(item).talk.length) inbox.remove(item)
}
export function remove(key: string): Note[] {
  const all = list(), gone = all.find((n) => n.key === key), rest = all.filter((n) => n.key !== key)
  release(gone?.item, rest)
  return save(rest)
}
/** 用户认出库里已有的那篇就是它。 */
export function link(key: string, doc: string): Note[] {
  const all = list(), hit = all.find((n) => n.key === key)
  if (!hit) throw new Error('没有这个前置')
  const next = all.map((n): Note => (n === hit || (hit.item && n.item === hit.item) ? { key: n.key, owner: n.owner, term: n.term, quote: n.quote, path: doc } : n))
  release(hit.item, next)
  return save(next)
}

/** 一条收集写成了文档：它作为主人或作为前置，都改指那篇文档。两头都成文的已经写进元数据，不用再记。 */
export function settle(id: string, doc: string) {
  save(list().flatMap((n): Note[] => {
    if (n.owner.id !== id && n.item !== id) return [n]
    const next = { ...n, ...(n.owner.id === id && { owner: { path: doc, title: title(doc) } }), ...(n.item === id && { item: undefined, maybe: undefined, path: doc }) }
    return next.owner.path && next.path ? [] : [next]
  }))
}
export const forgetItem = (id: string) => save(list().filter((n) => n.owner.id !== id && n.item !== id))
export const forgetDoc = (doc: string) => save(list().filter((n) => n.owner.path !== doc && n.path !== doc))
export const move = (from: string, to: string) => save(list().map((n) => ({
  ...n, ...(n.owner.path === from && { owner: { path: to, title: title(to) } }), ...(n.path === from && { path: to }), ...(n.maybe && { maybe: n.maybe.map((m) => (m === from ? to : m)) }),
})))
