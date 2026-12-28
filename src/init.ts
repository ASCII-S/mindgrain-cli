import fs from 'node:fs'
import { DEFAULTS, type CardRule, type Config } from './config.ts'
import { headings, parseDoc, type Meta } from './markdown.ts'
import { listMarkdown } from './scan.ts'

// 只用来猜哪些文档是卡片
const ANSWER = ['简略回答', '简要回答', '简答', '答案', '回答', 'Answer', 'Short answer', 'TL;DR']
const NOT_NOTES = /draft|template|archive|草稿|模板|归档/i
const INDEX = ['map', 'moc', 'index']

/** 看文件夹、元数据和标题，生成配置草稿。只是猜测，由用户确认。 */
export function draftConfig(vault: string): Config {
  const files = listMarkdown(vault)
  const tops = [...new Set(files.filter((f) => f.rel.includes('/')).map((f) => f.rel.split('/')[0]!))]
  const exclude = tops.filter((t) => NOT_NOTES.test(t))
  const folders = tops.filter((t) => !exclude.includes(t))
  const include = folders.length ? folders : ['.']

  const groups = new Map<string, { match: Meta; docs: Set<string>[] }>()
  for (const { rel, abs } of files) {
    if (exclude.includes(rel.split('/')[0]!)) continue
    const doc = parseDoc(fs.readFileSync(abs, 'utf8'))
    const titles = new Set(headings(doc.body).map((h) => h.title))
    for (const [k, v] of Object.entries(doc.meta)) {
      if (typeof v !== 'string') continue
      const key = JSON.stringify([k, v])
      const g = groups.get(key) ?? { match: { [k]: v }, docs: [] }
      g.docs.push(titles)
      groups.set(key, g)
    }
  }
  const share = (docs: Set<string>[], title: string) => docs.filter((d) => d.has(title)).length / docs.length
  let card: CardRule | undefined
  let size = 2
  for (const { match, docs } of groups.values()) {
    if (docs.length <= size || !ANSWER.some((t) => share(docs, t) >= 0.9)) continue
    card = { match, question: 'filename' }
    size = docs.length
  }
  const key = card && Object.keys(card.match)[0]!
  const skip = key ? INDEX.filter((v) => groups.has(JSON.stringify([key, v]))).map((v) => ({ [key]: v })) : []
  return { ...DEFAULTS, include, exclude, skip, ...(card && { card }) }
}
