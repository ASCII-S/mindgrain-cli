// 测试用的假 agent：按 ACP 收发，回答由提示词里的内容决定
import fs from 'node:fs'
import { createInterface } from 'node:readline'

const send = (m: object) => process.stdout.write(`${JSON.stringify({ jsonrpc: '2.0', ...m })}\n`)
const log = (s: string) => fs.appendFileSync(process.env.FAKE_LOG!, `${s}\n`)
let sessions = 0, held: number | undefined
createInterface({ input: process.stdin }).on('line', (line) => {
  const { id, method, params, result } = JSON.parse(line)
  const say = (text: string) => send({ method: 'session/update', params: { update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text } } } })
  if (method === 'initialize') return send({ id, result: { protocolVersion: 1, agentCapabilities: { promptCapabilities: { image: true } } } })
  if (method === 'session/new') { log('new'); return send({ id, result: { sessionId: `s${++sessions}`, models: { availableModels: [{ modelId: 'fast', name: '快' }, { modelId: 'good', name: '好' }] } } }) }
  if (method === 'session/set_model') { log(`model ${params.modelId}`); return send({ id, result: {} }) }
  if (method === 'session/cancel') { log('cancel'); return send({ id: held, result: { stopReason: 'cancelled' } }) }
  if (id === 'perm') return log(`perm ${JSON.stringify(result.outcome)}`)
  const text: string = params.prompt[0].text
  if (text.includes('崩溃')) process.exit(3)
  send({ id: 'perm', method: 'session/request_permission', params: { options: [{ optionId: 'y', kind: 'allow_once' }, { optionId: 'n', kind: 'reject_once' }] } })
  if (text.includes('在帮用户复习') && text.includes('<笔记>')) log('读笔记')
  if (params.prompt[1]) log(`image ${params.prompt[1].mimeType}`)
  if (text.includes('<加入的材料')) log(`材料 ${[...text.matchAll(/<加入的材料 \d+>\n([\s\S]*?)\n<\/加入/g)].map((m) => m[1]!.replace(/\n/g, ' ')).join(' | ')} 图${params.prompt.length - 1}`)
  if (text.includes('在电脑上看到')) log(`context ${/<选中位置前后的内容>\n(.*)/.exec(text)?.[1] ?? '无'}`)
  if (text.includes('已经有自己的卡片')) log(`已有 ${[...text.matchAll(/^- .+?：(\[\[.+\]\])$/gm)].map((m) => m[1]).join(' ')}`)
  if (text.includes('整理成知识库里的一张卡片') && text.includes('独立的知识点')) log('独立写')
  if (text.includes('只输出编号')) { log(`pick ${text.includes('<题目>') ? '清单' : '追问'}`); say(text.includes('挑不出') ? '无' : `${/^(\d+) 乙是什么$/m.exec(text)?.[1] ?? 3} 99`) }
  else if (text.includes('现在回答用户的问题')) {
    log(`notes ${[...text.matchAll(/<笔记 编号="(\d+)" 题目="(.+?)">/g)].map((m) => `${m[1]}${m[2]}`).join(',')}${text.includes('<之前的对话>') ? ' 带对话' : ''}`)
    if (text.includes('空着')) { held = id; return void say(' ') }
    say('乙是这样 [1]，'); say('另见 [1, 2] 和 [77]')
  }
  else if (text.includes('整理成知识库里的一张卡片')) say(`标题：丁/是什么\n${text.includes('要新主题') ? '目录：新主题\n新主题：**合同法**\n新主题上级：写错了.md\n新主题目的：弄懂合同。\n' : text.includes('<目录>') ? '目录：A/Topic.md\n' : ''}文件夹：${text.includes('用户对上一稿') ? '不存在' : 'A'}\n=====全文=====\n---\nprerequisites: ["[[甲是什么]]"]\n---\n# 简略回答\n${text.includes('写作规则') ? '按规则' : ''}${/乙是这样 .*/.exec(text)?.[0] ?? ''}丁的答案`)
  else if (text.includes('改个更好的题目')) say('1. 新题目一\n- 新题目二\n')
  else if (text.includes('挂到目录文档里')) say(`<<<<<<< 原文\n  - [[戊是什么]]\n=======\n${text.includes('乱挂') ? '' : '  - [[戊是什么]]\n'}  - [[丁 是什么]]\n>>>>>>> 改为`)
  else if (text.includes('修改一篇笔记')) say(`<<<<<<< 原文\n${text.includes('对不上') ? '没有这句' : '甲是什么的答案'}\n=======\n更好的答案\n>>>>>>> 改为`)
  else if (text.includes('等一下')) { held = id; return void say('慢慢说') }
  else if (text.includes('独立的知识点')) { log('独立讲'); say('它本身是……') }
  else if (text.includes('在电脑上看到')) say('这是丁')
  else if (text.includes('再问')) say(text.includes('在电脑上') ? '新会话' : '同一会话')
  else if (text.includes('乱答')) say('我觉得还行')
  else if (text.includes('<用户的回答>')) { say('par'); say('tial\n漏了'); say('第二点') }
  else if (text.includes('再说一遍')) say('说通了')
  else if (text.includes('追问')) { say('先说一半'); held = id; return }
  else say('讲解')
  send({ id, result: { stopReason: 'end_turn' } })
})
