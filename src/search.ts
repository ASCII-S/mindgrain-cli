import fs from 'node:fs'
import path from 'node:path'
import { headings, parseDoc } from './markdown.ts'
import { listMarkdown } from './scan.ts'
import { writeAtomic } from './qa.ts'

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

/** 登记库里没有答案的新问题。已登记过的不重复写。 */
export function capture(vault: string, question: string, today: string, from?: string): boolean {
  const q = question.replace(/\s+/g, ' ').trim()
  if (!q) throw new Error('问题不能为空')
  const file = path.join(vault, '.mindgrain', 'questions.md')
  const old = fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : '# 待解问题\n\n复习时冒出、库里还没有答案的问题。\n\n'
  if (old.split('\n').some((l) => l.replace(/^- \[.\] /, '').split('（记于')[0] === q)) return false
  const source = from ? `，来自 [[${path.basename(from, '.md')}]]` : ''
  fs.mkdirSync(path.dirname(file), { recursive: true })
  writeAtomic(file, `${old}${old.endsWith('\n') ? '' : '\n'}- [ ] ${q}（记于 ${today}${source}）\n`)
  return true
}
