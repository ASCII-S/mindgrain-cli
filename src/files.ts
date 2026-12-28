import fs from 'node:fs'
import path from 'node:path'

export function writeAtomic(file: string, text: string) {
  const tmp = path.join(path.dirname(file), `.${path.basename(file)}.${process.pid}.tmp`)
  try {
    fs.writeFileSync(tmp, text, { mode: fs.existsSync(file) ? fs.statSync(file).mode : 0o644 })
    fs.renameSync(tmp, file)
  } finally { fs.rmSync(tmp, { force: true }) }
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
