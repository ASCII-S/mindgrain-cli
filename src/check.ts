import fs from 'node:fs'
import path from 'node:path'
import type { Config } from './config.ts'
import { insideVault } from './files.ts'
import { parseDoc } from './markdown.ts'
import { graph } from './prereq.ts'
import { listMarkdown, scan } from './scan.ts'

const noCode = (s: string) => s.replace(/^ {0,3}(`{3,}|~{3,})[\s\S]*?^ {0,3}\1[`~]*[ \t]*$/gm, '').replace(/`[^`\n]*`/g, '')
const links = (s: string) => [...noCode(s).matchAll(/\[\[([^\]|#^]*)[^\]]*\]\]/g)].map((m) => m[1]!.replace(/\\$/, '').trim()).filter(Boolean)
const key = (p: string) => p.normalize('NFC').replace(/\.md$/, '').toLowerCase()

function allFiles(dir: string): string[] {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((e) =>
    e.name.startsWith('.') ? [] : e.isDirectory() ? allFiles(path.join(dir, e.name)) : [path.join(dir, e.name)])
}

/** 写完文档后的机械检查：重名、断链、脚注、能否复习、有没有被链接。内容对不对由人和 agent 判断。 */
export function check(vault: string, config: Config, files: string[]) {
  if (!files.length) throw new Error('请给出要检查的文件')
  const { root } = insideVault(vault, files[0]!)
  const paths = allFiles(root).map((f) => key(path.relative(root, f).split(path.sep).join('/')))
  const known = new Set(paths.flatMap((p) => [p, p.split('/').at(-1)!]))
  const md = listMarkdown(root)
  const linked = new Map<string, string[]>()
  for (const { rel, abs } of md) for (const l of links(parseDoc(fs.readFileSync(abs, 'utf8')).body)) {
    const k = key(l).split('/').at(-1)!
    linked.set(k, [...(linked.get(k) ?? []), rel])
  }
  const { items, problems: found } = scan(root, config)
  const g = graph(items)
  return files.map((file) => {
    const { abs, rel } = insideVault(root, file)
    const doc = parseDoc(fs.readFileSync(abs, 'utf8'))
    const problems: string[] = []
    if (doc.error) problems.push(`元数据有语法错误：${doc.error}`)
    problems.push(...found.filter((p) => p.path === rel && p.message.includes('前置') || p.path === rel && p.message.startsWith('prerequisites')).map((p) => p.message))
    const weak = g.direct(rel).filter((p) => !g.docs.has(p))
    if (weak.length) problems.push(`前置还不是独立的知识点：${weak.join('、')}`)
    if (g.reaches(rel, rel)) problems.push('前置关系形成了循环，可能需要拆出一张更基础的卡片')
    const name = key(path.basename(rel))
    const twins = md.filter((m) => m.rel !== rel && key(path.basename(m.rel)) === name).map((m) => m.rel)
    if (twins.length) problems.push(`与其他文档重名：${twins.join('、')}`)
    const broken = [...new Set(links(doc.body).filter((l) => !known.has(key(l))))]
    if (broken.length) problems.push(`链接的文档不存在：${broken.join('、')}`)
    const text = noCode(doc.body)
    const defined = new Set([...text.matchAll(/^\[\^([^\]]+)\]:/gm)].map((m) => m[1]!))
    const used = new Set([...text.matchAll(/\[\^([^\]]+)\](?!:)/g)].map((m) => m[1]!))
    const undefinedNotes = [...used].filter((n) => !defined.has(n)), unused = [...defined].filter((n) => !used.has(n))
    if (undefinedNotes.length) problems.push(`脚注没有定义：${undefinedNotes.join('、')}`)
    if (unused.length) problems.push(`脚注没有用到：${unused.join('、')}`)
    const from = [...new Set(linked.get(name) ?? [])].filter((r) => r !== rel)
    if (!from.length) problems.push('还没有被任何文档链接')
    return { path: rel, questions: items.filter((i) => i.path === rel).length, linked_from: from.slice(0, 10), problems }
  })
}
