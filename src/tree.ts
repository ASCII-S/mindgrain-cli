import fs from 'node:fs'
import path from 'node:path'
import { matches, type Config } from './config.ts'
import { parseDoc } from './markdown.ts'
import { inScope, linkResolver, listMarkdown } from './scan.ts'

/**
 * 读出 map 树。全部由脚本完成，只读，不经过 agent：
 * 上下级看文件夹，同级怎么分组、每组的结论看 map 里的大纲。
 * 分得对不对（是否 MECE、结论是否成立）是判断，不在这里做。
 */
export type Branch = { group?: string; label: string; claim: string; children: string[]; /** 引用的别处文档，不算这里的 */ refs: string[] }
export type Node = {
  path: string; name: string; parent?: string
  purpose: string
  /** 大纲开头写的“按什么分、按什么排” */
  rule: string
  branches: Branch[]
  /** 在文件夹里，但大纲没有链接到 */
  unlinked: string[]
  /** 直接子项和全部下级卡片数 */
  children: string[]; cards: number
  /** 独立的 Git 仓库（子模块） */
  repo?: true
  /** 没有 map 的文件夹，path 是文件夹路径（根目录为空）；只为看得到层级 */
  folder?: true
}
export type Tree = { top: string; maps: Map<string, Node> }

const MAX = 7
const dir = (p: string) => { const d = path.posix.dirname(p); return d === '.' ? '' : d }
export const title = (p: string) => path.posix.basename(p, '.md')
const LINK = /!?\[\[([^\]|#^\n]*)(?:[#^][^\]|\n]*)?(?:\\?\|([^\]\n]*))?\]\]/g
/** 普通 Markdown 链接，路径相对于所在文档 */
const MD = /!?\[([^\]]*)\]\((?:<([^>#]+\.md)[^>]*>[^)]*|([^)\s#]+\.md)[^)]*)\)/g
const plain = (s: string) => s.replace(LINK, (_, n: string, alias?: string) => alias ?? title(n)).replace(/\[([^\]]*)\]\([^)]*\)/g, '$1').replace(/\*\*/g, '').trim()

type Line = { text: string; indent: number; item: boolean; section: string; group?: string }
/** 去掉代码块，标出每行在哪个一级标题、哪个小标题下。 */
function outline(body: string): Line[] {
  let fence = '', section = '', group: string | undefined
  return body.split(/\r?\n/).flatMap((raw): Line[] => {
    const f = /^\s*(`{3,}|~{3,})/.exec(raw)?.[1]
    if (fence) { if (f && f[0] === fence[0] && f.length >= fence.length) fence = ''; return [] }
    if (f) { fence = f; return [] }
    const h = /^(#{1,6})\s+(.*?)\s*$/.exec(raw)
    if (h) { if (h[1]!.length === 1) [section, group] = [h[2]!, undefined]; else group = plain(h[2]!); return [] }
    const m = /^([ \t]*)(?:[-*+]|\d+[.)])\s+(.*)$/.exec(raw)
    return [{ text: (m ? m[2]! : raw).trim(), indent: m ? m[1]!.replace(/\t/g, '    ').length : -1, item: !!m, section, ...(group && { group }) }]
  })
}
/** “**名字**：一句话 [[链接]]”拆成名字和那句话。 */
function branchOf(text: string): { label: string; claim: string } {
  const bold = /^\*\*(.+?)\*\*[\s：:，,—-]*(.*)$/.exec(text), rest = (bold ? bold[2]! : '').replace(LINK, '').replace(MD, '').replace(/^[\s：:。；;，,]+/, '').trim()
  return bold ? { label: plain(bold[1]!), claim: plain(rest) } : { label: plain(text), claim: '' }
}

export function readTree(vault: string, config: Config): Tree {
  const files = listMarkdown(vault), resolve = linkResolver(files.map((f) => f.rel))
  const docs = new Map(files.flatMap(({ rel, abs }) => {
    // 根目录的总目录常常不在 include 里，也要认
    const doc = parseDoc(fs.readFileSync(abs, 'utf8')), isMap = config.skip.some((r) => matches(doc.meta, r))
    return inScope(config, rel) || (isMap && !dir(rel)) ? [[rel, { body: doc.body, isMap }] as const] : []
  }))
  // 一个文件夹的 map：和文件夹同名的优先
  const mapOf = new Map<string, string>()
  for (const [p, d] of docs) if (d.isMap && (!mapOf.has(dir(p)) || title(p) === path.posix.basename(dir(p)))) mapOf.set(dir(p), p)
  // 链接写成文件夹路径的，当作指向那个文件夹的 map
  const target = (name: string) => {
    const k = name.replace(/\/+$/, '').toLowerCase()
    return resolve(name) ?? (k.includes('/') ? [...mapOf].find(([d]) => `/${d}`.toLowerCase().endsWith(`/${k}`))?.[1] : undefined)
  }
  const linksIn = (text: string, self: string) => [
    ...[...text.matchAll(LINK)].map((m) => target(m[1]!.trim())),
    ...[...text.matchAll(MD)].map((m) => {
      let href = m[2] ?? m[3]!
      try { href = decodeURIComponent(href) } catch { /* 不是编码过的，照原样 */ }
      return [path.posix.join(dir(self), href), path.posix.normalize(href.replace(/^\//, ''))].map((x) => x.normalize('NFC')).find((x) => docs.has(x))
    }),
  ].filter((x): x is string => !!x && x !== self)
  const linked = new Map([...mapOf.values()].map((m) => [m, new Set(linksIn(docs.get(m)!.body, m))]))
  // 没有 map 的文件夹也显示成一层；上级大纲直接链接到的文档，仍算上级的
  const plainFolders = new Set<string>()
  const up = (p: string): string | undefined => {
    const own = plainFolders.has(p) ? p : mapOf.get(dir(p)) === p ? dir(p) : undefined
    if (own === '') return
    const d = own === undefined ? dir(p) : dir(own)
    let m = d
    while (m && !mapOf.has(m)) m = dir(m)
    const map = mapOf.get(m)
    if (map && (m === d || linked.get(map)!.has(p))) return map
    plainFolders.add(d)
    return d
  }
  const kids = new Map<string, string[]>(), parents = new Map<string, string>()
  const place = (p: string) => { const u = up(p); if (u !== undefined) { parents.set(p, u); kids.set(u, [...(kids.get(u) ?? []), p]) } }
  if (!mapOf.has('')) plainFolders.add('')
  for (const p of docs.keys()) place(p)
  // 遍历时新加进来的上级文件夹也会轮到
  for (const p of plainFolders) place(p)
  const maps = new Map<string, Node>(), isNode = (p: string) => plainFolders.has(p) || !!docs.get(p)?.isMap
  const build = (p: string): number => {
    const children = kids.get(p) ?? [], parent = parents.has(p) ? { parent: parents.get(p)! } : {}
    let cards = 0
    for (const c of children) cards += isNode(c) ? build(c) : 1
    if (plainFolders.has(p)) {
      const subs = children.filter(isNode).sort(), loose = children.filter((c) => !isNode(c))
      maps.set(p, {
        path: p, name: p ? path.posix.basename(p) : path.basename(vault), ...parent, purpose: '', rule: p ? '' : '没有总目录，按文件夹列出。', unlinked: [], folder: true, cards,
        branches: [...subs.map((c) => ({ label: maps.get(c)!.name, claim: maps.get(c)!.purpose, children: [c], refs: [] })), ...(loose.length ? [{ label: '', claim: '', children: loose, refs: [] }] : [])],
        children: [...subs, ...loose],
      })
    } else if (isNode(p)) {
      const r = read(docs.get(p)!.body, p, new Set(children))
      // 顺序照大纲，不按文件名
      maps.set(p, { path: p, name: title(p), ...parent, ...r, children: [...r.branches.flatMap((b) => b.children), ...r.unlinked], cards, ...(dir(p) && mapOf.get(dir(p)) === p && fs.existsSync(path.join(vault, dir(p), '.git')) && { repo: true as const }) })
    }
    return cards
  }
  const read = (body: string, self: string, own: Set<string>) => {
    const lines = outline(body), first = (section: string) => plain(lines.find((l) => l.section === section && !l.item && l.text)?.text ?? '')
    const purpose = first('目的') || plain(lines.find((l) => !l.item && l.text && !/^[|>!<]/.test(l.text))?.text ?? '')
    const branches: Branch[] = [], at = new Map<string, Branch | undefined>(), stack: Line[] = [], loose: string[] = []
    const branch = (b: Omit<Branch, 'children' | 'refs'>) => {
      const old = branches.find((x) => x.label === b.label && x.group === b.group)
      if (old) return old
      const made = { ...b, children: [], refs: [] }
      branches.push(made)
      return made
    }
    for (const l of lines) {
      if (!l.item) { if (l.text) stack.length = 0; continue }
      while (stack.length && stack.at(-1)!.indent >= l.indent) stack.pop()
      const links = linksIn(l.text, self)
      const above = stack.filter((s) => branchOf(s.text).label), named = /^\*\*(?!\d+\*\*)/.test(l.text)
      stack.push(l)
      if (/待解|待确认|参考/.test(l.section)) continue
      // 大纲里先铺好、还没有内容的格子也算一个分支
      const b = above.length ? branch({ ...(above.length > 1 ? { group: branchOf(above.at(-2)!.text).label } : l.group && { group: l.group }), ...branchOf(above.at(-1)!.text) })
        : named ? (links.length ? branch({ ...(l.group && { group: l.group }), ...branchOf(l.text) }) : undefined) : l.group ? branch({ label: l.group, claim: '' }) : undefined
      for (const x of links) {
        if (own.has(x)) {
          // 同一篇在“阅读顺序”和大纲里各出现一次时，以有分组的那处为准
          if (at.get(x)) continue
          at.set(x, b)
          if (b) b.children.push(x)
        } else if (b && docs.has(x) && !b.refs.includes(x)) b.refs.push(x)
      }
    }
    for (const [x, b] of at) if (!b) loose.push(x)
    if (loose.length) branches.push({ label: '', claim: '', children: loose, refs: [] })
    return { purpose, rule: first('大纲'), branches: branches.filter((b) => b.children.length || b.refs.length), unlinked: [...own].filter((c) => !at.has(c)) }
  }
  const top = mapOf.get('') ?? ''
  build(top)
  return { top, maps }
}

/** 用户只说名字也能找到；重名时要写路径。 */
export function findMap(t: Tree, input?: string): Node {
  if (!input) return t.maps.get(t.top)!
  const want = input.normalize('NFC').replace(/\/+$/, '').toLowerCase(), all = [...t.maps.values()]
  const hit = all.filter((n) => (n.folder ? [n.path] : [n.path, dir(n.path)]).some((p) => p.toLowerCase() === want))
  const found = hit.length ? hit : all.filter((n) => n.name.toLowerCase() === want)
  if (found.length === 1) return found[0]!
  throw new Error(found.length ? `有多个同名 map，请写完整路径：\n${found.map((n) => n.path).join('\n')}` : `没有这个 map：${input}`)
}
export const trail = (t: Tree, n: Node): string[] => (n.parent !== undefined ? [...trail(t, t.maps.get(n.parent)!), n.name] : [n.name])

/** 只报数得出来的情况，提醒去看；要不要改由人判断。 */
export function signals(n: Node): string[] {
  const out: string[] = [], groups = new Set(n.branches.map((b) => b.group ?? `=${b.label}`))
  if (n.folder) return []
  if (!n.children.length) return [n.branches.some((b) => b.refs.length) ? '自己没有内容，只引用别处' : '还是空的']
  if (n.children.length === 1) out.push('只有 1 个子项')
  if (groups.size > MAX) out.push(`这一层有 ${groups.size} 个分支，超过 ${MAX} 个`)
  for (const b of n.branches) if (b.children.length > MAX) out.push(`“${b.label || '未分组'}”下有 ${b.children.length} 项，超过 ${MAX} 项`)
  if (n.unlinked.length) out.push(`${n.unlinked.length} 项没有写进大纲：${n.unlinked.map(title).join('、')}`)
  return out
}

const short = (s: string, n = 60) => (s.length > n ? `${s.slice(0, n)}…` : s)
/** 一次只看一层：在哪里、为什么、按什么分、每一支的结论和下级。 */
export function showLevel(t: Tree, n: Node): string {
  const out = [trail(t, n).join(' › '), `目的：${n.purpose || '（没写）'}`, `分法：${n.rule || '（没写）'}`, `共 ${n.cards} 篇，这一层 ${n.children.length} 项${n.repo ? '；独立的 Git 仓库' : ''}`, '']
  let group: string | undefined
  for (const b of n.branches) {
    if (b.group !== group && b.group) out.push(`【${b.group}】`)
    group = b.group
    out.push(`■ ${b.label || '（未分组）'}${b.claim ? `：${b.claim}` : ''}`)
    for (const c of b.children) { const m = t.maps.get(c); out.push(m ? `   ▸ ${m.name}（${m.cards}）` : `   · ${title(c)}`) }
    for (const r of b.refs) out.push(`   ↗ ${title(r)}`)
  }
  const s = signals(n)
  return [...out, ...(s.length ? ['', ...s.map((x) => `! ${x}`)] : []), '', '▸ 子 map（篇数）  · 卡片  ↗ 引用别处'].join('\n')
}
/** 全貌：只列 map，不列卡片；空的合并成一行。 */
export function showAll(t: Tree, from: Node, depth = Infinity): string {
  const out: string[] = []
  const walk = (n: Node, d: number) => {
    out.push(`${'  '.repeat(d)}${n.name}（${n.cards}）${n.purpose ? `  ${short(n.purpose, 40)}` : ''}`)
    const subs = n.children.flatMap((c) => t.maps.get(c) ?? []), empty = subs.filter((s) => !s.children.length)
    if (d >= depth) { if (subs.length) out.push(`${'  '.repeat(d + 1)}… ${subs.length} 个子 map`); return }
    for (const s of subs) if (s.children.length) walk(s, d + 1)
    if (empty.length) out.push(`${'  '.repeat(d + 1)}空的 ${empty.length} 个：${empty.map((e) => e.name).join('、')}`)
  }
  walk(from, 0)
  return out.join('\n')
}
export function under(t: Tree, from: Node): Node[] {
  return [from, ...from.children.flatMap((c) => { const m = t.maps.get(c); return m ? under(t, m) : [] })]
}
/** 同一篇写进了几个 map 的大纲：可能是正常引用，也可能是两边讲的是一回事。 */
export function shared(nodes: Node[]): { path: string; in: string[] }[] {
  const at = new Map<string, Set<string>>()
  for (const n of nodes) if (!n.folder) for (const b of n.branches) for (const c of [...b.children, ...b.refs]) at.set(c, (at.get(c) ?? new Set()).add(n.path))
  return [...at].filter(([, s]) => s.size > 1).map(([p, s]) => ({ path: p, in: [...s] }))
}
export function showCheck(t: Tree, from: Node): string {
  const nodes = under(t, from), hits = nodes.map((n) => ({ n, s: signals(n) })).filter((x) => x.s.length)
  const idle = hits.filter((x) => !x.n.children.length), rest = hits.filter((x) => x.n.children.length), both = shared(nodes)
  return [`${nodes.length} 个 map，${from.cards} 篇`,
    ...(rest.length ? ['', '值得看一眼：', ...rest.flatMap(({ n, s }) => s.map((x) => `  ${n.path}：${x}`))] : []),
    ...(idle.length ? ['', `没有自己内容的 map（${idle.length}）：`, ...idle.map(({ n }) => `  ${n.path}`)] : []),
    ...(both.length ? ['', `写进多个大纲的（${both.length}）：`, ...both.map((b) => `  ${title(b.path)}  ← ${b.in.map(title).join('、')}`)] : []),
  ].join('\n')
}
