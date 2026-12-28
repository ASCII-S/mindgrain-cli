import fs from 'node:fs'
import path from 'node:path'
import { headings, parseDoc } from './markdown.ts'
import { listMarkdown } from './scan.ts'

export type Hit = { path: string; matched: number; line: string }

/** 全库关键词搜索：先比命中几个词，再比命中位置（文件名 > 标题 > 正文）。 */
export function search(vault: string, words: string[], limit = 8): Hit[] {
  const terms = [...new Set(words.flatMap((w) => w.normalize('NFC').toLowerCase().split(/\s+/)).filter(Boolean))]
  if (!terms.length) throw new Error('请给出要搜索的关键词')
  return listMarkdown(vault).flatMap(({ rel, abs }) => {
    const { body } = parseDoc(fs.readFileSync(abs, 'utf8').normalize('NFC'))
    const name = path.basename(rel, '.md').toLowerCase()
    const titles = headings(body).map((h) => h.title.toLowerCase()).join('\n')
    const text = body.toLowerCase()
    const scores = terms.map((t) => (name.includes(t) ? 5 : 0) + (titles.includes(t) ? 3 : 0) + (text.includes(t) ? 1 : 0))
    const matched = scores.filter(Boolean).length
    if (!matched) return []
    const best = body.split('\n').map((line) => ({ line, n: terms.filter((t) => line.toLowerCase().includes(t)).length }))
      .reduce((a, b) => (b.n > a.n ? b : a), { line: '', n: 0 })
    return [{ path: rel, matched, score: scores.reduce((a, b) => a + b, 0), line: best.line.trim().slice(0, 200) }]
  }).sort((a, b) => b.matched - a.matched || b.score - a.score || (a.path < b.path ? -1 : 1))
    .slice(0, limit).map(({ score: _, ...hit }) => hit)
}
