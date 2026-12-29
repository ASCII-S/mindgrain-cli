import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { parse, stringify } from 'yaml'
import { writeAtomic } from './files.ts'

/** 应用自己的设置，与知识库的配置分开。agent 可以随意增减，每类任务各选一个。 */
export type AgentSpec = { id: string; name: string; command: string[] }
export const ROLES = ['review', 'ask', 'write'] as const
export type Role = (typeof ROLES)[number]
export type Choice = { agent: string; model?: string }
export type AppConfig = { vault?: string; /** 用过的知识库，方便切换 */ vaults?: string[]; agents: AgentSpec[]; use: Record<Role, Choice> }

const PRESETS: AgentSpec[] = [
  { id: 'agy', name: 'Antigravity', command: ['agy', 'acp'] },
  { id: 'claude', name: 'Claude', command: ['npx', '-y', '@agentclientprotocol/claude-agent-acp'] },
  { id: 'codex', name: 'Codex', command: ['npx', '-y', '@agentclientprotocol/codex-acp'] },
]
const DEFAULT_USE: AppConfig['use'] = {
  review: { agent: 'agy', model: 'gemini-helium-low' }, ask: { agent: 'agy', model: 'gemini-helium-low' }, write: { agent: 'agy', model: 'gemini-helium-medium' },
}

export const home = () => process.env.MINDGRAIN_HOME ?? path.join(os.homedir(), '.config', 'mindgrain')
const file = () => path.join(home(), 'app.yml')

export function validateApp(raw: Partial<AppConfig>): AppConfig {
  const c = { ...raw, agents: raw.agents ?? PRESETS, use: { ...DEFAULT_USE, ...raw.use } }
  const bad = (m: string): never => { throw new Error(`设置有误：${m}`) }
  if (c.vault !== undefined && typeof c.vault !== 'string') bad('vault 应为文件夹路径')
  if (c.vaults !== undefined && (!Array.isArray(c.vaults) || !c.vaults.every((v) => typeof v === 'string'))) bad('vaults 应为文件夹路径的列表')
  if (!Array.isArray(c.agents) || !c.agents.length) bad('至少要有一个 agent')
  for (const a of c.agents) {
    if (typeof a?.id !== 'string' || !a.id || typeof a.name !== 'string' || !a.name.trim()) bad('agent 要有 id 和名称')
    if (!Array.isArray(a.command) || !a.command.length || !a.command.every((x) => typeof x === 'string' && x)) bad(`${a.name} 的启动命令应为列表，例如 [agy, acp]`)
  }
  if (new Set(c.agents.map((a) => a.id)).size !== c.agents.length) bad('agent 的 id 重复')
  for (const r of ROLES) if (!c.agents.some((a) => a.id === c.use[r]?.agent)) bad(`${r} 选的 agent 不存在：${c.use[r]?.agent}`)
  return c
}
export const loadApp = (): AppConfig => validateApp((fs.existsSync(file()) ? parse(fs.readFileSync(file(), 'utf8')) : null) ?? {})
export function saveApp(raw: Partial<AppConfig>): AppConfig {
  const c = validateApp(raw)
  fs.mkdirSync(home(), { recursive: true })
  writeAtomic(file(), stringify(c))
  return c
}
