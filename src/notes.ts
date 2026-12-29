import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import { matches, type Config } from './config.ts'
import { insideVault, localFile, writeDoc } from './files.ts'
import { headings, parseDoc, withMeta } from './markdown.ts'
import { inScope, linkResolver, listMarkdown, prereqNames } from './scan.ts'

/** 一个文件的改动。before 为 null 表示新建，after 为 null 表示删除。 */
export type Change = {
  path: string; before: string | null; after: string | null
  /** 只是跟着更新链接，不算改过这篇：修改时间保持原样 */
  quiet?: boolean
  /** 写入前的修改时间，撤回时还原 */
  mtime?: number
}
/** 一次待确认的操作，要么全部生效，要么都不动。改动里的路径都是改名前的。 */
export type Plan = { changes: Change[]; move?: { from: string; to: string }; /** 写好后把 pre 记为 doc 的前置，不改 doc */ links?: { doc: string; pre: string }[]; /** 一起新建的文件夹 */ folder?: string }
export type DiffLine = { kind: 'same' | 'add' | 'del' | 'gap'; text: string }

/** 新文档的文件名：去掉文件系统和 Obsidian 链接不支持的字符。 */
export const safeName = (title: string) => title.normalize('NFC').replace(/[\\/:*"<>|#^[\]]/g, ' ').replace(/\s+/g, ' ').trim().replace(/^\.+/, '').slice(0, 80)

/** 列出能放文档的文件夹。 */
export const folders = (vault: string, config: Config) =>
  [...new Set(listMarkdown(vault).map((f) => path.posix.dirname(f.rel)))]
    .filter((d) => config.include.some((i) => i === '.' || d === i || d.startsWith(`${i}/`)) && !d.split('/').some((p) => config.exclude.includes(p)) && !config.exclude.includes(d)).sort()

/** 库里最常见的那种卡片元数据，起草时照着它的字段写：让工具跟着文档走。 */
export function sampleFront(vault: string, config: Config): string | undefined {
  if (!config.card) return
  const kinds = new Map<string, { front: string; n: number }>()
  for (const { rel, abs } of listMarkdown(vault)) {
    if (!inScope(config, rel)) continue
    const { front, meta, error } = parseDoc(fs.readFileSync(abs, 'utf8'))
    if (error || !front || front.length > 1000 || !matches(meta, config.card.match)) continue
    const key = Object.keys(meta).join(), k = kinds.get(key) ?? { front, n: 0 }
    kinds.set(key, { ...k, n: k.n + 1 })
  }
  return [...kinds.values()].sort((a, b) => b.n - a.n)[0]?.front.trim()
}

/** 按卡片规则补齐元数据；前置只由用户触发，新建时一律留空。 */
export function finishCard(config: Config, text: string, today: string): string {
  const { meta } = parseDoc(text)
  const set: Record<string, unknown> = { ...(config.card?.match ?? {}), created: today }
  if (meta.prerequisites) set.prerequisites = null
  return withMeta(text.trimStart(), set)
}

/**
 * 把 agent 给的“查找 / 替换”应用到原文。每段原文必须恰好出现一次，否则整体放弃。
 */
export function applyEdits(text: string, answer: string): string {
  const blocks = [...answer.matchAll(/^<{5,} *原文[^\n]*\n([\s\S]*?)^={5,}[ \t]*\n([\s\S]*?)^>{5,}[^\n]*$/gm)]
  if (!blocks.length) throw new Error('agent 没有给出可以应用的修改')
  let out = text
  for (const [, from = '', to = ''] of blocks) {
    const old = from.replace(/\n$/, '')
    if (!old.trim()) throw new Error('有一处修改没有写明原文')
    const at = out.indexOf(old)
    if (at < 0 || out.indexOf(old, at + 1) >= 0) throw new Error(`有一处修改对不上原文：${old.slice(0, 40)}`)
    out = out.slice(0, at) + to.replace(/\n$/, '') + out.slice(at + old.length)
  }
  if (out === text) throw new Error('改完和原来一样')
  return out
}

/** 按行比较，只保留改动附近的几行。 */
export function diff(before: string, after: string, around = 2): DiffLine[] {
  const a = before.split('\n'), b = after.split('\n')
  let s = 0
  while (s < a.length && s < b.length && a[s] === b[s]) s++
  let e = 0
  while (e < a.length - s && e < b.length - s && a.at(-1 - e) === b.at(-1 - e)) e++
  const x = a.slice(s, a.length - e), y = b.slice(s, b.length - e)
  const all: DiffLine[] = a.slice(0, s).map((text) => ({ kind: 'same', text }))
  if (x.length * y.length > 4e6) {
    all.push(...x.map((text) => ({ kind: 'del' as const, text })), ...y.map((text) => ({ kind: 'add' as const, text })))
  } else {
    const n = Array.from({ length: x.length + 1 }, () => new Uint32Array(y.length + 1))
    for (let i = x.length - 1; i >= 0; i--) for (let j = y.length - 1; j >= 0; j--) n[i]![j] = x[i] === y[j] ? n[i + 1]![j + 1]! + 1 : Math.max(n[i + 1]![j]!, n[i]![j + 1]!)
    let i = 0, j = 0
    while (i < x.length || j < y.length) {
      if (i < x.length && j < y.length && x[i] === y[j]) { all.push({ kind: 'same', text: x[i]! }); i++; j++ }
      else if (i < x.length && (j === y.length || n[i + 1]![j]! >= n[i]![j + 1]!)) all.push({ kind: 'del', text: x[i++]! })
      else all.push({ kind: 'add', text: y[j++]! })
    }
  }
  all.push(...a.slice(a.length - e).map((text) => ({ kind: 'same' as const, text })))
  const near = all.map((_, i) => all.slice(Math.max(0, i - around), i + around + 1).some((l) => l.kind !== 'same'))
  return all.flatMap((l, i) => (near[i] ? [l] : near[i - 1] || i === 0 ? [{ kind: 'gap' as const, text: '' }] : []))
}

/** 写入前逐个核对：原文在这期间变过、路径不对或重名，就整组放弃。返回每个文件的绝对路径。 */
function verify(vault: string, plan: Plan): Map<Change, string> {
  const root = fs.realpathSync(vault), abs = new Map<Change, string>()
  if (!plan.changes.length && !plan.move) throw new Error('没有要写入的内容')
  for (const c of plan.changes) {
    if (c.before === null) { abs.set(c, newFile(root, c.path, undefined, plan.folder)); continue }
    const found = insideVault(vault, c.path)
    if (fs.readFileSync(found.abs, 'utf8') !== c.before) throw new Error(`${found.rel} 刚才又变过，请重新生成修改`)
    abs.set(c, found.abs)
  }
  for (const { path: rel, before, after } of plan.changes) {
    if (after === null) continue
    if (!after.trim()) throw new Error('内容是空的')
    const { error } = parseDoc(after)
    // 原来就有的语法错误不拦，例如只是改了别处的链接
    if (error && !(before !== null && parseDoc(before).error)) throw new Error(`${rel} 的元数据有语法错误，未写入：${error}`)
  }
  return abs
}

function newFile(root: string, rel: string, except?: string, fresh?: string): string {
  const clean = path.posix.normalize(rel.normalize('NFC'))
  if (path.isAbsolute(clean) || clean.split('/').some((p) => p === '..' || p.startsWith('.')) || !clean.endsWith('.md')) throw new Error(`不能写到这里：${rel}`)
  // 要一起新建的文件夹还不存在，检查它的上级
  const folder = path.join(root, fresh !== undefined && path.dirname(clean) === fresh ? path.dirname(fresh) : path.dirname(clean))
  if (!fs.existsSync(folder)) throw new Error(`没有这个文件夹：${path.dirname(clean)}`)
  if (!(fs.realpathSync(folder) + path.sep).startsWith(root + path.sep)) throw new Error(`不能写到这里：${rel}`)
  const name = path.basename(clean).toLowerCase()
  const twin = listMarkdown(root).find((f) => path.basename(f.rel).toLowerCase() === name && f.rel !== except)
  if (twin) throw new Error(`已经有同名文档：${twin.rel}`)
  return path.join(root, clean)
}

/** 用户确认后整组写入；中途失败就全部还原。 */
export function apply(vault: string, plan: Plan) {
  const abs = verify(vault, plan), root = fs.realpathSync(vault)
  const target = plan.move && newFile(root, plan.move.to, plan.move.from)
  const source = plan.move && insideVault(vault, plan.move.from).abs
  const done: Change[] = [], made = plan.folder && path.join(root, plan.folder)
  if (made) fs.mkdirSync(made)
  try {
    for (const c of plan.changes) {
      const file = abs.get(c)!
      if (c.before !== null) c.mtime = fs.statSync(file).mtimeMs
      done.push(c)
      if (c.after === null) trash(vault, file)
      else if (c.before === null) fs.writeFileSync(file, c.after, { flag: 'wx' })
      else writeDoc(file, c.after, c.quiet ? c.mtime : undefined)
    }
    if (source && target) fs.renameSync(source, target)
  } catch (e) {
    for (const c of done.reverse()) {
      const file = abs.get(c)!
      if (c.before !== null) writeDoc(file, c.before, c.mtime)
      else if (fs.existsSync(file) && fs.readFileSync(file, 'utf8') === c.after) fs.rmSync(file)
    }
    if (made) dropEmpty(made)
    throw e
  }
}

/** 移到系统废纸篓；老系统没有这个命令时，移到知识库的 .mindgrain/trash。 */
function trash(vault: string, file: string) {
  if (process.platform === 'darwin' && fs.existsSync('/usr/bin/trash') && !process.env.MINDGRAIN_TODAY) {
    execFileSync('/usr/bin/trash', [file], { stdio: 'ignore' })
    if (!fs.existsSync(file)) return
  }
  fs.renameSync(file, localFile(vault, 'trash', `${Date.now()}-${path.basename(file)}`))
}

/** 撤回：每个文件都还是写入后的样子才动手。 */
export function revert(vault: string, plan: Plan) {
  const { move } = plan
  const now = (rel: string) => (move && rel === move.from ? move.to : rel)
  const root = fs.realpathSync(vault)
  const files = plan.changes.map((c) => {
    if (c.after === null) return newFile(root, c.path)
    const { abs } = insideVault(vault, now(c.path))
    if (fs.readFileSync(abs, 'utf8') !== c.after) throw new Error(`${now(c.path)} 写入后又改过，不能自动撤回`)
    return abs
  })
  if (move && !plan.changes.some((c) => c.path === move.from)) insideVault(vault, move.to)
  plan.changes.forEach((c, i) => (c.before === null ? fs.rmSync(files[i]!) : writeDoc(files[i]!, c.before, c.mtime)))
  if (move) fs.renameSync(path.join(root, move.to), path.join(root, move.from))
  if (plan.folder) dropEmpty(path.join(root, plan.folder))
}

/** 撤回时去掉自己建的文件夹；里面又放了别的就留着。 */
function dropEmpty(dir: string) {
  if (fs.readdirSync(dir).every((f) => f === '.DS_Store')) fs.rmSync(dir, { recursive: true })
}

/** 新主题：一个文件夹、它的 map，以及上级 map 里的一行。 */
export type Topic = { name: string; parent: string; purpose: string }
export const topicFolder = (t: Topic) => path.posix.join(path.posix.dirname(t.parent), safeName(t.name))
export function planTopic(vault: string, config: Config, t: Topic, card: string, today: string): { folder: string; changes: Change[] } {
  const name = safeName(t.name), purpose = t.purpose.replace(/\s+/g, ' ').trim(), folder = topicFolder(t)
  if (!name) throw new Error('请给新主题起个名字')
  if (name.toLowerCase() === card.toLowerCase()) throw new Error('主题和卡片不能同名')
  if (!maps(vault, config).some((m) => m.path === t.parent)) throw new Error(`没有这个上级 map：${t.parent}`)
  if (fs.existsSync(path.join(vault, folder))) throw new Error(`已经有这个文件夹：${folder}`)
  const before = fs.readFileSync(insideVault(vault, t.parent).abs, 'utf8')
  const text = `# 目的\n${purpose || '待定。'}\n# 核心结论\n待定。\n# 大纲\n还没有分组，先按问题列出。\n- [[${card}]]\n# 待解问题\n`
  return { folder, changes: [
    { path: `${folder}/${name}.md`, before: null, after: withMeta(text, { ...config.skip[0], created: today }) },
    { path: t.parent, before, after: addBranch(before, name, purpose) },
  ] }
}
/** 在“大纲”一节末尾加一支；没有这一节就加在文末。只加行。 */
function addBranch(text: string, name: string, purpose: string): string {
  const { body } = parseDoc(text), all = headings(body), offset = text.length - body.length, eol = text.includes('\r\n') ? '\r\n' : '\n'
  const i = all.findIndex((h) => h.title === '大纲'), next = i < 0 ? undefined : all.slice(i + 1).find((h) => h.level <= all[i]!.level)
  const at = next ? offset + next.start : text.length, head = text.slice(0, at), kept = head.trimEnd()
  return `${kept}${eol}- **${name}**${purpose ? `：${purpose}` : ''}${eol}  - [[${name}]]${head.slice(kept.length) || eol}${text.slice(at)}`
}

/** 逐个处理正文和元数据里的 [[链接]]；代码里的不算链接。f 返回 null 表示不改。 */
function mapLinks(text: string, f: (l: { embed: string; name: string; tail: string; alias?: string }) => string | null): string {
  const code = /^ {0,3}(`{3,}|~{3,})[\s\S]*?(?:^ {0,3}\1[`~]*[ \t]*$|(?![\s\S]))|`[^`\n]*`|(!?)\[\[([^\]|#^\n]*?)(\\?(?:[#^|][^\]\n]*)?)\]\]/gm
  return text.replace(code, (all, _fence, embed, name, tail) => {
    if (name === undefined || !name.trim()) return all
    return f({ embed, name: name.trim(), tail, alias: /\|(.*)$/.exec(tail)?.[1] }) ?? all
  })
}

type Vault = { files: { rel: string; text: string }[]; points: (name: string, to: string) => boolean }
function readAll(vault: string): Vault {
  const files = listMarkdown(vault).map(({ rel, abs }) => ({ rel, text: fs.readFileSync(abs, 'utf8') }))
  const resolve = linkResolver(files.map((f) => f.rel))
  return { files, points: (name, to) => resolve(name) === to }
}

/** 改名：同一文件夹里换个文件名，并更新所有指向它的链接。 */
export function planRename(vault: string, file: string, title: string): Plan {
  const { rel } = insideVault(vault, file)
  const name = safeName(title)
  if (!name) throw new Error('新题目不能为空')
  const to = path.posix.join(path.posix.dirname(rel), `${name}.md`)
  if (to === rel) throw new Error('和原来的题目一样')
  newFile(fs.realpathSync(vault), to, rel)
  const { files, points } = readAll(vault)
  const changes = files.flatMap(({ rel: at, text }): Change[] => {
    const after = mapLinks(text, ({ embed, name: old, tail }) => {
      if (!points(old, rel)) return null
      const dir = old.includes('/') ? old.slice(0, old.lastIndexOf('/') + 1) : ''
      return `${embed}[[${dir}${name}${tail}]]`
    })
    return after === text ? [] : [{ path: at, before: text, after, quiet: true }]
  })
  return { changes, move: { from: rel, to } }
}

/** 删除：移到废纸篓。只放了这个链接的列表项一并去掉，句子里的链接变成普通文字，前置里的也去掉。 */
export function planDelete(vault: string, file: string): Plan {
  const { rel, abs } = insideVault(vault, file)
  const { files, points } = readAll(vault)
  const changes = files.flatMap(({ rel: at, text }): Change[] => {
    if (at === rel) return []
    let next = text
    const { meta, error } = parseDoc(text)
    if (!error && meta.prerequisites) {
      const names = prereqNames(meta), kept = names.filter((n) => !points(n, rel))
      if (kept.length < names.length) next = withMeta(next, { prerequisites: kept.length ? kept.map((n) => `[[${n}]]`) : null })
    }
    const doc = parseDoc(next), head = next.slice(0, next.length - doc.body.length)
    // 用两个不会出现在笔记里的字符标出换掉的位置
    const body = mapLinks(doc.body, ({ embed, name, alias }) => (points(name, rel) ? `\u0001${embed ? '' : alias ?? name}\u0002` : null))
      .split('\n').filter((l) => !/^\s*(?:[-*+]|\d+\.)\s+\u0001[^\u0002]*\u0002\s*$/.test(l)).join('\n').replace(/[\u0001\u0002]/g, '')
    next = head + body
    return next === text ? [] : [{ path: at, before: text, after: next, quiet: true }]
  })
  return { changes: [...changes, { path: rel, before: fs.readFileSync(abs, 'utf8'), after: null }] }
}
export type MapInfo = { path: string; purpose: string }
/** 目录文档：配置里 skip 规则认出来的那些。 */
export function maps(vault: string, config: Config): MapInfo[] {
  if (!config.skip.length) return []
  const open = new Set(folders(vault, config))
  return listMarkdown(vault).filter((f) => open.has(path.posix.dirname(f.rel))).flatMap(({ rel, abs }) => {
    const doc = parseDoc(fs.readFileSync(abs, 'utf8'))
    if (!config.skip.some((r) => matches(doc.meta, r))) return []
    return [{ path: rel, purpose: doc.body.split('\n').find((l) => l.trim() && !/^\s*(#|```|>|-)/.test(l))?.trim().slice(0, 80) ?? '' }]
  })
}

/** 往目录里挂链接只能加行：原有的每一行都必须还在，而且确实加上了这张卡。 */
export function checkAttach(before: string, after: string, title: string) {
  if (diff(before, after, 0).some((l) => l.kind === 'del')) throw new Error('AI 动了目录里原有的内容，已放弃')
  if (!after.includes(`[[${title}]]`)) throw new Error('AI 没有把卡片挂上去')
}
