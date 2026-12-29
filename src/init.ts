import fs from 'node:fs'
import path from 'node:path'
import { stringify } from 'yaml'
import { CONFIG_PATH, DEFAULTS, type CardRule, type Config } from './config.ts'
import { writeAtomic, writeDoc } from './files.ts'
import { ANSWER, headings, parseDoc, type Meta } from './markdown.ts'
import { safeName } from './notes.ts'
import { AGENT_FILES, isQuestion, listMarkdown, scan } from './scan.ts'

const NOT_NOTES = /draft|template|archive|草稿|模板|归档/i
const INDEX = ['map', 'moc', 'index']

/** 看文件夹、元数据和标题，生成配置草稿。只是猜测，由用户确认。 */
export function draftConfig(vault: string): Config {
  const files = listMarkdown(vault)
  const tops = [...new Set(files.filter((f) => f.rel.includes('/')).map((f) => f.rel.split('/')[0]!))]
  const exclude = tops.filter((t) => NOT_NOTES.test(t))
  const folders = tops.filter((t) => !exclude.includes(t))
  const include = folders.length ? folders : ['.']

  const groups = new Map<string, { match: Meta; docs: Set<string>[]; asks: number }>()
  for (const { rel, abs } of files) {
    if (exclude.includes(rel.split('/')[0]!)) continue
    const doc = parseDoc(fs.readFileSync(abs, 'utf8'))
    const titles = new Set(headings(doc.body).map((h) => h.title))
    for (const [k, v] of Object.entries(doc.meta)) {
      if (typeof v !== 'string') continue
      const key = JSON.stringify([k, v])
      const g = groups.get(key) ?? { match: { [k]: v }, docs: [], asks: 0 }
      g.docs.push(titles)
      if (isQuestion(path.basename(rel, '.md'))) g.asks++
      groups.set(key, g)
    }
  }
  const share = (docs: Set<string>[], title: string) => docs.filter((d) => d.has(title)).length / docs.length
  let card: CardRule | undefined
  let size = 2
  for (const { match, docs, asks } of groups.values()) {
    if (docs.length <= size || (asks / docs.length < 0.9 && !ANSWER.some((t) => share(docs, t) >= 0.9))) continue
    card = { match, question: 'filename' }
    size = docs.length
  }
  const key = card && Object.keys(card.match)[0]!
  const skip = key ? INDEX.filter((v) => groups.has(JSON.stringify([key, v]))).map((v) => ({ [key]: v })) : []
  return { ...DEFAULTS, include, exclude, skip, ...(card && { card }) }
}

export const SPEC = '知识库规范.md'
export const spec = () => fs.readFileSync(new URL('../templates/spec.md', import.meta.url), 'utf8')
const POINTER = `写知识库文档前，先读根目录的《${SPEC}》，按它的布局和格式写。`
type File = { path: string; text: string; append?: true }
export type InitPlan = { config: Config; files: File[]; summary: { mode: NonNullable<Config['mode']>; empty: boolean; files: string[]; questions: number; without: number } }

/**
 * 空文件夹：放好规范和总目录，建成标准库。
 * 已有文档的：只加配置，原文不动。本来就是 card-map 格式的算标准库，其他算外部库。
 */
export function planInit(vault: string, mode?: Config['mode']): InitPlan {
  if (!fs.existsSync(vault) || !fs.statSync(vault).isDirectory()) throw new Error(`没有这个文件夹：${vault}`)
  if (fs.existsSync(path.join(vault, CONFIG_PATH))) throw new Error(`已经有配置：${path.join(vault, CONFIG_PATH)}`)
  const empty = !listMarkdown(vault).some((f) => !AGENT_FILES.has(path.basename(f.rel)))
  const plan = (config: Config, files: File[] = []): InitPlan => {
    const r = scan(vault, config)
    return { config, files, summary: { mode: config.mode!, empty, files: [...files.map((f) => (f.append ? `${f.path}（末尾加一句引用）` : f.path)), CONFIG_PATH], questions: r.items.length, without: r.missing.length } }
  }
  if (!empty || mode === 'external') {
    const c = draftConfig(vault)
    return plan({ ...c, mode: mode ?? (c.card && c.skip.length ? 'standard' : 'external') })
  }
  const today = process.env.MINDGRAIN_TODAY ?? new Date().toLocaleDateString('sv')
  const map = (purpose: string, rule: string) => `---\ndoc: map\ncreated: ${today}\n---\n# 目的\n${purpose}\n# 核心结论\n待定。\n# 大纲\n${rule}\n# 待解问题\n`
  const files: File[] = [
    { path: SPEC, text: spec() },
    { path: `${safeName(path.basename(path.resolve(vault))) || '知识库'}.md`, text: map('这个知识库的总目录。', '按主题分，一个主题一个文件夹。\n- **待归位**：还没想好放哪的卡片。\n  - [[_inbox]]') },
    { path: '_inbox/_inbox.md', text: map('暂存还没想好放哪的卡片，同一主题攒多了再单独建文件夹。', '不分组。') },
  ]
  const seen = new Set<string>()
  for (const name of ['CLAUDE.md', 'AGENTS.md']) {
    const abs = path.join(vault, name), old = fs.existsSync(abs) ? fs.readFileSync(abs, 'utf8') : undefined
    // 两个名字常常指向同一个文件，只加一次
    const real = old === undefined ? abs : fs.realpathSync(abs)
    if (old?.includes(SPEC) || seen.has(real)) continue
    seen.add(real)
    files.push(old === undefined ? { path: name, text: `${POINTER}\n` } : { path: name, text: `${old && !old.endsWith('\n') ? '\n' : ''}${old.trim() ? '\n' : ''}${POINTER}\n`, append: true })
  }
  return plan({ ...DEFAULTS, exclude: ['_sources'], skip: [{ doc: 'map' }], card: { match: { doc: 'card' }, question: 'filename' }, questions: '_inbox/_inbox.md', guide: SPEC, mode: 'standard' }, files)
}

/** 配置最后写：中途出错时，这个文件夹仍算没有初始化，可以重来。 */
export function init(vault: string, plan: InitPlan) {
  for (const f of plan.files) {
    const abs = path.join(vault, f.path)
    fs.mkdirSync(path.dirname(abs), { recursive: true })
    if (f.append) writeDoc(abs, fs.readFileSync(abs, 'utf8') + f.text)
    else if (!fs.existsSync(abs)) fs.writeFileSync(abs, f.text, { flag: 'wx' })
  }
  fs.mkdirSync(path.join(vault, '.mindgrain'), { recursive: true })
  writeAtomic(path.join(vault, CONFIG_PATH), stringify(plan.config, { lineWidth: 0 }))
}
