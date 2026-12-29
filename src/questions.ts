import fs from 'node:fs'
import path from 'node:path'
import { localFile, writeAtomic, writeDoc } from './files.ts'
import { headings, parseDoc } from './markdown.ts'

/** 复习时冒出的新问题。先暂存，复习结束后再写进文档，写完即清空。 */
export type Pending = { q: string; date: string; from?: string }

const FILE = 'new-questions.json'

export function pending(vault: string): Pending[] {
  const file = path.join(vault, '.mindgrain', FILE)
  return fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, 'utf8')) as Pending[] : []
}

export function capture(vault: string, question: string, date: string, from?: string): boolean {
  const q = question.replace(/\s+/g, ' ').trim()
  if (!q) throw new Error('问题不能为空')
  const list = pending(vault)
  if (list.some((p) => p.q === q)) return false
  writeAtomic(localFile(vault, FILE), JSON.stringify([...list, { q, date, ...(from && { from }) }], null, 2))
  return true
}

/** 把暂存的新问题写进文档，返回新写入的问题。 */
export function saveQuestions(vault: string, target: string): string[] {
  const list = pending(vault)
  const added = list.filter((p) => addQuestion(vault, target, p)).map((p) => p.q)
  fs.rmSync(path.join(vault, '.mindgrain', FILE), { force: true })
  return added
}

const SECTION = '待解问题'

/** 把库里没有答案的新问题加到“待解问题”一节末尾，其他内容不动。已登记过的不重复写。 */
export function addQuestion(vault: string, target: string, { q, date, from }: Pending): boolean {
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
  text = text.slice(0, start).trimEnd() + eol + (kept || eol.repeat(1)) + (kept ? eol : '') + `- ${q}（${date}${source}）${eol}` + (after && eol + after)
  fs.mkdirSync(path.dirname(file), { recursive: true })
  writeDoc(file, text)
  return true
}
