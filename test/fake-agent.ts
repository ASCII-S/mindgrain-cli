// 测试用的假 agent：按 ACP 收发，回答由提示词里的内容决定
import fs from 'node:fs'
import { createInterface } from 'node:readline'

const send = (m: object) => process.stdout.write(`${JSON.stringify({ jsonrpc: '2.0', ...m })}\n`)
const log = (s: string) => fs.appendFileSync(process.env.FAKE_LOG!, `${s}\n`)
let sessions = 0, held: number | undefined
createInterface({ input: process.stdin }).on('line', (line) => {
  const { id, method, params, result } = JSON.parse(line)
  const say = (text: string) => send({ method: 'session/update', params: { update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text } } } })
  if (method === 'initialize') return send({ id, result: { protocolVersion: 1 } })
  if (method === 'session/new') { log('new'); return send({ id, result: { sessionId: `s${++sessions}` } }) }
  if (method === 'session/set_model') { log(`model ${params.modelId}`); return send({ id, result: {} }) }
  if (method === 'session/cancel') { log('cancel'); return send({ id: held, result: { stopReason: 'cancelled' } }) }
  if (id === 'perm') return log(`perm ${JSON.stringify(result.outcome)}`)
  const text: string = params.prompt[0].text
  if (text.includes('崩溃')) process.exit(3)
  send({ id: 'perm', method: 'session/request_permission', params: { options: [{ optionId: 'y', kind: 'allow_once' }, { optionId: 'n', kind: 'reject_once' }] } })
  if (text.includes('乱答')) say('我觉得还行')
  else if (text.includes('<用户的回答>')) { say('par'); say('tial\n漏了'); say('第二点') }
  else if (text.includes('再说一遍')) say('说通了')
  else if (text.includes('追问')) { say('先说一半'); held = id; return }
  else say('讲解')
  send({ id, result: { stopReason: 'end_turn' } })
})
