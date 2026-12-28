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

const SECTION = '待解问题'

/** 把库里没有答案的新问题加到“待解问题”一节末尾，其他内容不动。已登记过的不重复写。 */
export function capture(vault: string, target: string, question: string, today: string, from?: string): boolean {
  const q = question.replace(/\s+/g, ' ').trim()
  if (!q) throw new Error('问题不能为空')
  const file = path.join(vault, target)
  let text = fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : ''
  const eol = text.includes('\r\n') ? '\r\n' : '\n'
  const locate = () => {
    const { body } = parseDoc(text)
    const all = headings(body)
    const i = all.findIndex((h) => h.title === SECTION)
    if (i < 0) return null
    const offset = text.length - body.length
    const next = all.slice(i + 1).find((h) => h.level <= all[i]!.level)
    return { start: offset + all[i]!.end, end: next ? offset + next.start : text.length }
  }
  if (!locate()) text = `${text.trimEnd()}${text.trim() ? eol + eol : ''}# ${SECTION}${eol}`
  const { start, end } = locate()!
  const old = text.slice(start, end)
  const plain = (l: string) => l.trim().replace(/^[-*] (\[.\] )?/, '').replace(/（\d{4}-\d{2}-\d{2}.*）$/, '')
  if (old.split(/\r?\n/).some((l) => plain(l) === q)) return false
  const source = from ? `，来自 [[${path.basename(from, '.md')}]]` : ''
  const kept = old.trimEnd()
  const after = text.slice(end)
  text = text.slice(0, start).trimEnd() + eol + (kept || eol.repeat(1)) + (kept ? eol : '') + `- ${q}（${today}${source}）${eol}` + (after && eol + after)
  fs.mkdirSync(path.dirname(file), { recursive: true })
  writeAtomic(file, text)
  return true
}
