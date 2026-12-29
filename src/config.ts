import fs from 'node:fs'
import path from 'node:path'
import { parse } from 'yaml'
import type { Meta } from './markdown.ts'

export type CardRule = { match: Meta; question: 'filename' }
export type Config = {
  daily: number
  new_per_day: number
  retention: number
  max_interval: number
  include: string[]
  exclude: string[]
  /** 元数据符合任一条就不出题，例如目录 */
  skip: Meta[]
  card?: CardRule
  /** 复习时冒出的新问题记到哪篇文档的“待解问题”一节 */
  questions: string
  /** 读资料时最多往前追几层前置知识；不写就不限 */
  prereq_depth?: number
  /** 写文档的规则在哪篇文档，起草卡片时交给 agent */
  guide?: string
  /** standard（默认）：按规范建设的库。external：别人的库，只新建文档，不改原有的 */
  mode?: 'standard' | 'external'
}

export const CONFIG_PATH = path.join('.mindgrain', 'config.yml')
export const DEFAULTS: Config = {
  daily: 20, new_per_day: 5, retention: 0.9, max_interval: 180, include: ['.'], exclude: [], skip: [],
  questions: '.mindgrain/questions.md',
}

export const frozen = (c: Config) => c.mode === 'external'
/** 外部库里，任何要改动原有文档的操作都先过这里。 */
export function editable(c: Config) {
  if (frozen(c)) throw new Error('这是外部库，Mindgrain 只新建文档，不改原有的。请在你自己的编辑器里改')
}

const isMeta = (v: unknown): v is Meta => typeof v === 'object' && v !== null && !Array.isArray(v) && Object.keys(v).length > 0
const isStrings = (v: unknown): v is string[] => Array.isArray(v) && v.every((x) => typeof x === 'string' && x.trim())
const isCount = (v: unknown) => Number.isInteger(v) && (v as number) >= 0

export function parseConfig(text: string): Config {
  const raw: unknown = parse(text) ?? {}
  if (typeof raw !== 'object' || Array.isArray(raw)) throw new Error('配置应为键值形式')
  const c = { ...DEFAULTS, ...raw } as Config
  const bad = (msg: string): never => { throw new Error(`配置有误：${msg}`) }
  for (const k of Object.keys(raw as object)) if (!(k in DEFAULTS) && k !== 'card' && k !== 'prereq_depth' && k !== 'guide' && k !== 'mode') bad(`不认识的字段 ${k}`)
  if (!isCount(c.daily) || c.daily < 1) bad('daily 应为正整数')
  if (!isCount(c.new_per_day)) bad('new_per_day 应为不小于 0 的整数')
  if (typeof c.retention !== 'number' || c.retention < 0.7 || c.retention > 0.97) bad('retention 应在 0.7 到 0.97 之间')
  if (!isCount(c.max_interval) || c.max_interval < 1) bad('max_interval 应为正整数')
  if (!isStrings(c.include) || !c.include.length) bad('include 应为文件夹列表')
  if (!isStrings(c.exclude)) bad('exclude 应为文件夹列表')
  if (!Array.isArray(c.skip) || !c.skip.every(isMeta)) bad('skip 应为元数据条件列表，例如 [{doc: map}]')
  if (c.prereq_depth !== undefined && (!isCount(c.prereq_depth) || c.prereq_depth < 1)) bad('prereq_depth 应为正整数；不限层数就删掉这一项')
  const isDoc = (v: unknown) => typeof v === 'string' && v.endsWith('.md') && !path.isAbsolute(v) && !v.split(/[\\/]/).includes('..')
  if (c.guide !== undefined && !isDoc(c.guide)) bad('guide 应为库内的 Markdown 文件，例如 BUILDING.md')
  if (c.mode !== undefined && c.mode !== 'standard' && c.mode !== 'external') bad('mode 应为 standard 或 external')
  if (frozen(c) && !String(c.questions).startsWith('.mindgrain/')) bad('外部库不改原有文档，questions 请放在 .mindgrain/ 里，或删掉这一项')
  if (!isDoc(c.questions)) {
    bad('questions 应为库内的 Markdown 文件，例如 _inbox/_inbox.md')
  }
  if (c.card !== undefined) {
    const { match, question, ...rest } = c.card ?? {}
    if (!isMeta(match)) bad('card.match 应为元数据条件，例如 {doc: card}')
    if (question !== 'filename') bad('card.question 目前只支持 filename')
    if (Object.keys(rest).length) bad(`card 里不认识的字段 ${Object.keys(rest).join('、')}`)
  }
  return c
}

/** 从 start 向上找到带配置的知识库根目录。 */
export function findVault(start: string): string | null {
  for (let dir = path.resolve(start); ; dir = path.dirname(dir)) {
    if (fs.existsSync(path.join(dir, CONFIG_PATH))) return dir
    if (dir === path.dirname(dir)) return null
  }
}

export function matches(meta: Meta, rule: Meta): boolean {
  return Object.entries(rule).every(([k, v]) => meta[k] === v)
}
