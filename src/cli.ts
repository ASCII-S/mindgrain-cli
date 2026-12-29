#!/usr/bin/env node
import fs from 'node:fs'
import path from 'node:path'
import { parseArgs } from 'node:util'
import { stringify } from 'yaml'
import { CONTENT, REVIEW } from './commands.ts'
import { CONFIG_PATH, findVault, parseConfig } from './config.ts'
import { init, planInit } from './init.ts'
import { inFolder, scan } from './scan.ts'
import { serve } from './serve.ts'
import { findMap, readTree, shared, showAll, showCheck, showLevel, signals, trail, under } from './tree.ts'

const HELP = `mindgrain：复习 Markdown 知识库

复习（只写 .mindgrain/，不改文档）：
  next                        取下一题：问题和文档路径
  record <ID> <评判>          记录 right、partial 或 wrong，并返回下一题
                              答错是因为前置忘了时，加 --forgot 前置文档，把它提前到明天
  answer <ID>                 出题时定下的参考答案；next 返回 has_answer 时才有
  undo                        撤回最近一题的评判
  stats                       查看总进度
  today                       列出今天复习过的题
  search <关键词…>            在库里搜索
  recall <问题>               找出能回答这个问题的笔记和段落
  capture <问题> [--from ID]  暂存库里没有答案的新问题
  relink <旧ID> <文件>        文档改名又改内容后，把旧进度接到新文档

  next、record、stats 可加 --folder，只看某个文件夹，写最后一级名字即可
  next、record 可加 --more，做完当天的量后继续

理解与沉淀：
  questions save              把暂存的新问题写进文档的“待解问题”，并清空暂存
  learn start <文件>          开始读一份资料，从标准输入读要学会的问题 ["…"]
  learn list                  列出没读完的资料
  learn add <文件> <问题> [--for 序号]
                              中途加一个问题；--for 表示它是第几个问题的前置
  learn mark <文件> <序号> <状态> [--card 文档]
                              状态为 explained、saved 或 dropped；全部处理完自动删除记录
  learn clear <文件> [--keep] 不读了，删除记录；--keep 把没学完的转为待解问题
  learned <文件…>             刚学会库里已有的卡片，登记后明天开始复习
  prereq list <文件>          查看前置（含更远的）和后置
  prereq add <文件> <前置…>   把独立的知识点记为直接前置，不改文档；remove 为去掉
  note write <文件>           从标准输入读全文，新建或替换一篇文档
  note rename <文件> <新题目> [--write]
                              改名，并更新所有指向它的链接，进度不丢；不加 --write 只预览
  note delete <文件> [--write]
                              移到废纸篓，并清理指向它的链接；不加 --write 只预览
  note undo                   撤回最近一次写入、改名或删除
  inbox [list|show|add|remove]
                              待整理：在桌面应用里收集、还没写进知识库的内容
  check <文件…>               检查重名、断链、脚注和能否复习
  qa set <文件>               从标准输入读 JSON 问答，存进 .mindgrain/，不改文档

整理（只读，由脚本完成）：
  map [名字]                  看一个 map 的这一层：目的、分法、每一支的结论和下级；不写就看最顶层
  map [名字] --all            看它下面的整棵树，只列 map 和卡片数
  map [名字] --check          列出太挤、空着、没写进大纲、写进多处的地方
                              都可加 --json

准备：
  init [--write]              空文件夹建成标准库，放好规范和总目录；已有文档的只加配置
                              加 --write 才保存；--mode standard|external 可以自己指定
  scan [--folder F] [--json]  读出全部问答
  scan --missing              列出还没有问答的文档

桌面应用：
  serve                       常驻服务，供应用调用；每行一条 JSON

通用选项：
  --vault DIR    知识库位置，默认从当前目录向上找
  --config FILE  改用另一个配置文件`

function main() {
  const { values: o, positionals: [cmd, ...rest] } = parseArgs({
    allowPositionals: true,
    options: {
      vault: { type: 'string' }, config: { type: 'string' }, folder: { type: 'string' },
      write: { type: 'boolean' }, more: { type: 'boolean' }, from: { type: 'string' },
      card: { type: 'string' }, keep: { type: 'boolean' },
      for: { type: 'string' }, forgot: { type: 'string', multiple: true }, json: { type: 'boolean' }, missing: { type: 'boolean' }, all: { type: 'boolean' }, check: { type: 'boolean' }, mode: { type: 'string' }, help: { type: 'boolean', short: 'h' },
    },
  })
  if (o.help || !cmd) return console.log(HELP)

  if (cmd === 'serve') return serve()

  if (cmd === 'init') {
    const vault = path.resolve(o.vault ?? '.'), plan = planInit(vault, o.mode as 'standard' | 'external' | undefined)
    const text = stringify(plan.config, { lineWidth: 0 })
    parseConfig(text)
    console.log(text)
    console.log(plan.summary.empty ? '空文件夹：建成标准库。' : plan.summary.mode === 'standard' ? '已经是 card-map 格式：按标准库使用，原有文档不动。' : '已有自己的结构：按外部库使用，只新建文档，不改原有的。')
    console.log(`会写入：\n${plan.summary.files.map((f) => `  ${f}`).join('\n')}\n`)
    if (!plan.summary.empty) report(vault, text)
    if (!o.write) return console.log(`\n还没有保存。确认后运行 mindgrain init --write`)
    init(vault, plan)
    return console.log(`\n已保存到 ${path.join(vault, CONFIG_PATH)}`)
  }

  const vault = o.vault ? path.resolve(o.vault) : findVault('.')
  if (!vault) throw new Error('这个文件夹还没有初始化，请先在知识库根目录运行 mindgrain init')
  const configText = fs.readFileSync(o.config ?? path.join(vault, CONFIG_PATH), 'utf8')

  if (cmd === 'scan') {
    if (!o.json && !o.missing) return report(vault, configText, o.folder)
    const r = scan(vault, parseConfig(configText))
    const here = (p: string) => inFolder(p, o.folder ?? '.')
    const list = o.missing ? r.missing.filter(here) : r.items.filter((i) => here(i.path))
    return console.log(o.json ? JSON.stringify(list, null, 2) : list.join('\n'))
  }
  if (cmd === 'map') {
    const t = readTree(vault, parseConfig(configText)), n = findMap(t, rest.join(' ') || undefined)
    if (!o.json) return console.log(o.check ? showCheck(t, n) : o.all ? showAll(t, n) : showLevel(t, n))
    const full = (x: typeof n) => ({ ...x, trail: trail(t, x), signals: signals(x) }), nodes = o.all || o.check ? under(t, n) : [n]
    return console.log(JSON.stringify(o.check ? { maps: nodes.map((x) => ({ path: x.path, signals: signals(x) })).filter((x) => x.signals.length), shared: shared(nodes) } : o.all ? nodes.map(full) : full(n), null, 2))
  }
  const command = REVIEW[cmd] ?? CONTENT[cmd]
  if (command) return console.log(JSON.stringify(command(vault, configText, rest, o), null, 2))
  throw new Error(`不认识的命令。\n\n${HELP}`)
}

function report(vault: string, configText: string, folder = '.') {
  const r = scan(vault, parseConfig(configText))
  const items = r.items.filter((i) => inFolder(i.path, folder))
  const missing = r.missing.filter((p) => inFolder(p, folder))
  const cards = items.filter((i) => i.from === 'card').length
  console.log(`读到 ${items.length} 个问题：卡片 ${cards}，出过的题 ${items.length - cards}`)
  const depth = folder === '.' ? 1 : folder.split('/').filter(Boolean).length + 1
  const counts = new Map<string, number>()
  for (const { path: p } of items) {
    const key = p.split('/').slice(0, -1).slice(0, depth).join('/') || '（根目录）'
    counts.set(key, (counts.get(key) ?? 0) + 1)
  }
  for (const [k, n] of counts) console.log(`  ${String(n).padStart(4)}  ${k}`)
  console.log(`还没有问答的文档 ${missing.length} 篇`)
  if (folder === '.') console.log(`按规则跳过 ${r.skipped} 篇`)
  if (r.stale.length) console.log(`正文改过、问答可能过时：\n${r.stale.map((p) => `  ${p}`).join('\n')}`)
  if (r.problems.length) console.log(`需要处理：\n${r.problems.map((p) => `  ${p.path}：${p.message}`).join('\n')}`)
}

try { main() } catch (e) {
  console.error(`错误：${(e as Error).message}`)
  process.exitCode = 1
}
