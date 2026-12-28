import { spawn, type ChildProcess } from 'node:child_process'
import fs from 'node:fs'
import { createInterface } from 'node:readline'

type Message = { id?: number | string; method?: string; params?: any; result?: any; error?: { message?: string } }
type Waiting = { resolve: (v: any) => void; reject: (e: Error) => void }

/**
 * 通过 ACP（Agent Client Protocol）使用一个常驻的 agent。
 * 只让它读我们给的文字并回答：不提供文件和终端能力，权限请求一律拒绝。
 */
export class Agent {
  #command: string[]
  #cwd: string
  #model: string | undefined
  #timeout: number
  #child: ChildProcess | undefined
  #session: Promise<string> | undefined
  #waiting = new Map<number, Waiting>()
  #id = 0
  #onText: ((text: string) => void) | undefined
  #stopped = false

  constructor(o: { command: string[]; cwd: string; model?: string; timeout?: number }) {
    this.#command = o.command
    this.#cwd = o.cwd
    this.#model = o.model
    this.#timeout = o.timeout ?? 90_000
  }

  /** 提前启动并建好会话，之后提问就不用等。 */
  warm(): Promise<string> {
    this.#session ??= this.#open().catch((e: Error) => { this.close(); throw e })
    return this.#session
  }

  /** 换一个新会话，旧对话不再带入。 */
  renew(): Promise<string> {
    this.#session = undefined
    return this.warm()
  }

  async prompt(text: string, onText: (text: string) => void = () => {}): Promise<string> {
    const sessionId = await this.warm()
    let all = ''
    this.#stopped = false
    this.#onText = (t) => { all += t; onText(t) }
    try {
      const { stopReason } = await this.#call('session/prompt', { sessionId, prompt: [{ type: 'text', text }] })
      if (stopReason !== 'end_turn' && !(stopReason === 'cancelled' && this.#stopped)) throw new Error(`agent 没有答完：${stopReason}`)
      return all
    } finally { this.#onText = undefined }
  }

  /** 用户不想听完了：让 agent 停下，已收到的文字照常返回。 */
  async stop() {
    if (!this.#onText || !this.#session) return
    this.#stopped = true
    this.#send({ method: 'session/cancel', params: { sessionId: await this.#session } })
  }

  close() {
    const child = this.#child
    this.#child = this.#session = undefined
    child?.kill()
    this.#fail(new Error('agent 已关闭'))
  }

  async #open(): Promise<string> {
    if (!this.#child) {
      this.#start()
      await this.#call('initialize', { protocolVersion: 1, clientCapabilities: {}, clientInfo: { name: 'mindgrain', version: '0.1.0' } })
    }
    const { sessionId } = await this.#call('session/new', { cwd: this.#cwd, mcpServers: [] })
    if (this.#model) await this.#call('session/set_model', { sessionId, modelId: this.#model })
    return sessionId
  }

  #start() {
    fs.mkdirSync(this.#cwd, { recursive: true })
    const [bin = '', ...args] = this.#command
    const child = spawn(bin, args, { cwd: this.#cwd, stdio: ['pipe', 'pipe', 'ignore'] })
    this.#child = child
    const gone = (e: Error) => {
      if (this.#child !== child) return
      this.#child = this.#session = undefined
      this.#fail(e)
    }
    child.on('error', (e) => gone(new Error(`启动不了 agent（${bin}）：${e.message}`)))
    child.on('exit', (code) => gone(new Error(`agent 退出了（${code}）`)))
    child.stdin!.on('error', () => {})
    createInterface({ input: child.stdout! }).on('line', (line) => {
      try { this.#receive(JSON.parse(line) as Message) } catch { /* 不是协议消息 */ }
    })
  }

  #receive(m: Message) {
    if (m.method === 'session/update') {
      const u = m.params?.update
      if (u?.sessionUpdate === 'agent_message_chunk' && u.content?.type === 'text') this.#onText?.(u.content.text)
    } else if (m.method && m.id !== undefined) {
      if (m.method !== 'session/request_permission') return this.#send({ id: m.id, error: { code: -32601, message: 'not supported' } })
      const no = m.params?.options?.find((o: any) => o.kind === 'reject_once' || o.kind === 'reject_always')
      this.#send({ id: m.id, result: { outcome: no ? { outcome: 'selected', optionId: no.optionId } : { outcome: 'cancelled' } } })
    } else if (typeof m.id === 'number') {
      const w = this.#waiting.get(m.id)
      this.#waiting.delete(m.id)
      if (m.error) w?.reject(new Error(`agent 报错：${m.error.message ?? '未知原因'}`))
      else w?.resolve(m.result ?? {})
    }
  }

  #call(method: string, params: unknown): Promise<any> {
    const id = ++this.#id
    return new Promise((resolve, reject) => {
      // 超时后这个进程的状态不可信，关掉，下次提问重新启动
      const timer = setTimeout(() => { this.close(); reject(new Error('agent 太久没有回应')) }, this.#timeout)
      const done = <T>(f: (v: T) => void) => (v: T) => { clearTimeout(timer); f(v) }
      this.#waiting.set(id, { resolve: done(resolve), reject: done(reject) })
      this.#send({ id, method, params })
    })
  }

  #send(m: object) { this.#child?.stdin?.write(`${JSON.stringify({ jsonrpc: '2.0', ...m })}\n`) }

  #fail(e: Error) {
    const all = [...this.#waiting.values()]
    this.#waiting.clear()
    for (const w of all) w.reject(e)
  }
}
