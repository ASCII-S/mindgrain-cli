import fs from 'node:fs'
import path from 'node:path'

export function writeAtomic(file: string, text: string) {
  const tmp = path.join(path.dirname(file), `.${path.basename(file)}.${process.pid}.tmp`)
  try {
    fs.writeFileSync(tmp, text, { mode: fs.existsSync(file) ? fs.statSync(file).mode : 0o644 })
    fs.renameSync(tmp, file)
  } finally { fs.rmSync(tmp, { force: true }) }
}

/**
 * 改一篇已有的文档。在原文件上写，创建时间、标签等都留着（先写临时文件再替换会丢掉）。
 * mtime 给出时，写完把修改时间设回去：只是跟着更新链接，或撤回，不算用户改过。
 */
export function writeDoc(file: string, text: string, mtime?: number) {
  if (!fs.existsSync(file)) writeAtomic(file, text)
  else fs.writeFileSync(file, text)
  if (mtime !== undefined) fs.utimesSync(file, new Date(), mtime / 1000)
}

/** 只在本机有用的过渡文件，不进 Git。 */
const LOCAL = ['undo.json', 'note-undo.json', 'new-questions.json', 'learning/', 'trash/', '*.tmp']

export function localFile(vault: string, ...name: string[]): string {
  const dir = path.join(vault, '.mindgrain')
  const file = path.join(dir, ...name)
  fs.mkdirSync(path.dirname(file), { recursive: true })
  const ignore = path.join(dir, '.gitignore')
  const old = fs.existsSync(ignore) ? fs.readFileSync(ignore, 'utf8') : ''
  const missing = LOCAL.filter((l) => !old.split(/\r?\n/).includes(l))
  if (missing.length) writeAtomic(ignore, `${old}${old && !old.endsWith('\n') ? '\n' : ''}${missing.join('\n')}\n`)
  return file
}

/** 确认是库内已有的 Markdown 文件，返回绝对路径和相对路径。 */
export function insideVault(vault: string, file: string): { root: string; abs: string; rel: string } {
  const root = fs.realpathSync(vault)
  const wanted = path.resolve(root, file)
  if (!fs.existsSync(wanted)) throw new Error(`没有这个文件：${file}`)
  const abs = fs.realpathSync(wanted)
  if (!abs.startsWith(root + path.sep) || !abs.endsWith('.md')) throw new Error('只能使用当前知识库里的 Markdown 文件')
  return { root, abs, rel: path.relative(root, abs).split(path.sep).join('/').normalize('NFC') }
}
