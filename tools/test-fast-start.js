// Регрессия быстрого старта движка: однократная распаковка zstd-фреймов и инкрементальность.
//
// Раньше refreshFile на каждый найденный zstd magic вызывал zstdDecompressSync на весь
// оставшийся хвост файла (Node распаковывает все concatenated-фреймы до конца), поэтому
// холодный старт на сотнях/тысячах фреймов был квадратичным. Теперь границы фреймов
// определяются по заголовкам (scanZstdFrame) и каждый полный фрейм распаковывается один раз.
//
// Запуск: node tools/test-fast-start.js
// Опционально:
//   DSH_WIDGET_ENGINE=<path>      — проверяемый движок (по умолчанию ../widget-engine.js)
//   DSH_WIDGET_ENGINE_OLD=<path>  — старый движок для сравнения снимка состояния на одних логах
'use strict'

const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const net = require('node:net')
const zlib = require('node:zlib')
const http = require('node:http')
const crypto = require('node:crypto')
const { spawn } = require('node:child_process')

const here = __dirname
const enginePath = process.env.DSH_WIDGET_ENGINE || path.join(here, '..', 'widget-engine.js')
const oldEnginePath = process.env.DSH_WIDGET_ENGINE_OLD || ''
const ZSTD_MAGIC = Buffer.from([0x28, 0xb5, 0x2f, 0xfd])

const sleep = (ms) => new Promise((r) => setTimeout(r, ms))
let failures = 0
function check(ok, label) {
  console.log(`${ok ? 'OK  ' : 'FAIL'} ${label}`)
  if (!ok) failures++
}

const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-widget-fast-'))
const children = new Set()

function freePort() {
  return new Promise((resolve, reject) => {
    const srv = net.createServer()
    srv.once('error', reject)
    srv.listen(0, '127.0.0.1', () => {
      const p = srv.address().port
      srv.close(() => resolve(p))
    })
  })
}

function request(port, method, urlPath, body, timeoutMs = 8000) {
  return new Promise((resolve, reject) => {
    const payload = body ? JSON.stringify(body) : null
    const r = http.request(
      {
        host: '127.0.0.1', port, path: urlPath, method,
        headers: payload ? { 'content-type': 'application/json', 'content-length': Buffer.byteLength(payload) } : {},
      },
      (res) => {
        let s = ''
        res.on('data', (c) => (s += c))
        res.on('end', () => { try { resolve(JSON.parse(s)) } catch (e) { reject(e) } })
      }
    )
    r.setTimeout(timeoutMs, () => r.destroy(new Error('http timeout')))
    r.on('error', reject)
    if (payload) r.write(payload)
    r.end()
  })
}

function startEngine(home, port, engineFile = enginePath) {
  const proc = spawn(process.execPath, [engineFile, '--port', String(port)], {
    env: { ...process.env, DSH_HOME: home },
    stdio: 'ignore',
    windowsHide: true,
  })
  children.add(proc)
  proc.on('exit', () => children.delete(proc))
  return proc
}

function stopEngine(proc) {
  try { proc.kill() } catch { /* уже мёртв */ }
  children.delete(proc)
}

async function waitHealthy(port, timeoutMs = 8000) {
  const until = Date.now() + timeoutMs
  let lastErr = null
  while (Date.now() < until) {
    try {
      const h = await request(port, 'GET', '/health', null, 1500)
      if (h && h.ok === true) return h
    } catch (e) { lastErr = e }
    await sleep(60)
  }
  throw new Error('движок не ответил /health: ' + (lastErr && lastErr.message))
}

async function waitUntil(fn, timeoutMs, label, intervalMs = 110) {
  const until = Date.now() + timeoutMs
  let lastErr = null
  while (Date.now() < until) {
    try {
      const r = await fn()
      if (r) return r
      lastErr = null
    } catch (e) { lastErr = e }
    await sleep(intervalMs)
  }
  throw new Error('таймаут: ' + label + (lastErr ? ' (' + lastErr.message + ')' : ''))
}

function frame(record) {
  return zlib.zstdCompressSync(Buffer.from(JSON.stringify(record) + '\n', 'utf8'))
}

function sessionFile(home, dirName, fileName = 'session.v4.jsonl.zstd') {
  const dir = path.join(home, 'sessions', '--test--', dirName)
  fs.mkdirSync(dir, { recursive: true })
  return path.join(dir, fileName)
}

function writeFrames(file, records, mode = 'w') {
  const buf = Buffer.concat(records.map(frame))
  if (mode === 'a') fs.appendFileSync(file, buf)
  else fs.writeFileSync(file, buf)
  return buf
}

function findSession(status, id) {
  if (!status) return null
  if (status.primary && status.primary.id === id) return status.primary
  return (status.sessions || []).find((v) => v.id === id) || null
}

function parentRecords(now) {
  return [
    { type: 'session', version: 4, id: 'fast-parent', createdAt: now - 60000, cwd: 'C:\\test', delegationDepth: 0 },
    { type: 'session/title', seq: 1, time: now - 59000, data: { title: 'Быстрый старт' } },
    { type: 'turn/start', seq: 2, time: now - 58000, data: { turn: 1 } },
    { type: 'step/start', seq: 3, time: now - 57000, data: { turn: 1, step: 1 } },
    { type: 'tool/call', seq: 4, time: now - 56000, data: { turn: 1, step: 1, callId: 'c1', name: 'subagent', arguments: '{"description":"Проверка формы"}' } },
    { type: 'tool/result', seq: 5, time: now - 55000, data: { turn: 1, step: 1, message: { role: 'tool', toolCallId: 'c1' }, meta: {} } },
    { type: 'step/start', seq: 6, time: now - 54000, data: { turn: 1, step: 2 } },
    { type: 'assistant/message', seq: 7, time: now - 53000, data: { turn: 1, step: 2, message: { role: 'assistant', content: [{ type: 'text', text: 'Запустил два прохода, жду результаты.' }] } } },
    { type: 'turn/end', seq: 8, time: now - 52000, data: { turn: 1, reason: { kind: 'completed' } } },
  ]
}

function childRecords(now) {
  return [
    { type: 'session', version: 4, id: 'fast-child', createdAt: now - 50000, cwd: 'C:\\test', parentSession: 'fast-parent', origin: 'subagent', delegationDepth: 1 },
    { type: 'turn/start', seq: 1, time: now - 49000, data: { turn: 1 } },
    { type: 'step/start', seq: 2, time: now - 2000, data: { turn: 1, step: 3 } },
    { type: 'tool/call', seq: 3, time: now - 1000, data: { turn: 1, step: 3, callId: 'c9', name: 'pwsh', arguments: '{"description":"Прогоняет сценарии формы"}' } },
  ]
}

function semanticView(s) {
  // Семантическое ядро снимка: без now/pid/port/dshHome/balance и без времязависимых
  // полей (idleMs, elapsedMs). Счётчик steps сюда не входит: старый алгоритм из-за
  // повторной распаковки хвоста применял последующие записи многократно и раздувал
  // счётчики; новый применяет каждую запись ровно один раз (это проверяется отдельно).
  const p = s.primary || {}
  const sub = p.subagents || {}
  return {
    sessionsTracked: s.sessionsTracked,
    workingCount: s.workingCount,
    activeCount: s.activeCount,
    subagentWorkingCount: s.subagentWorkingCount,
    primary: p.id ? {
      id: p.id, title: p.title, status: p.status, turn: p.turn, step: p.step,
      activity: p.activity ? { kind: p.activity.kind, tool: p.activity.tool, detail: p.activity.detail } : null,
      subagents: {
        active: sub.active, total: sub.total, done: sub.done,
        items: (sub.items || []).map((x) => ({ id: x.id, kind: x.kind, tool: x.tool, detail: x.detail, done: x.done })),
      },
    } : null,
    lastCompletion: s.lastCompletion ? { ok: s.lastCompletion.ok, preview: s.lastCompletion.preview } : null,
  }
}

async function perfRun(framesCount, tag) {
  const home = path.join(tmpRoot, 'perf-' + tag)
  const file = sessionFile(home, 'session-perf-' + tag)
  const now = Date.now()
  const records = [
    { type: 'session', version: 4, id: 'perf-' + tag, createdAt: now - 60000, cwd: 'C:\\test', delegationDepth: 0 },
    { type: 'session/title', seq: 1, time: now - 59000, data: { title: 'Perf ' + tag } },
    { type: 'turn/start', seq: 2, time: now - 58000, data: { turn: 1 } },
  ]
  // ~700 несжимаемых символов на запись: старый алгоритм распаковывал бы хвост на каждый фрейм.
  for (let i = 3; i < framesCount; i++) {
    records.push({
      type: 'assistant/message', seq: i, time: now - 50000 + i,
      data: { turn: 1, step: 1, message: { role: 'assistant', content: [{ type: 'text', text: crypto.randomBytes(520).toString('base64') }] } },
    })
  }
  const buf = Buffer.concat(records.map(frame))
  fs.mkdirSync(path.dirname(file), { recursive: true })
  fs.writeFileSync(file, buf)

  const port = await freePort()
  const t0 = Date.now()
  const proc = startEngine(home, port)
  let status = null
  let elapsedMs = null
  const capMs = 7000
  try {
    while (Date.now() - t0 < capMs) {
      try {
        const s = await request(port, 'GET', '/status', null, Math.max(250, capMs - (Date.now() - t0)))
        if (s && s.ok === true) { status = s; elapsedMs = Date.now() - t0; break }
      } catch { /* движок ещё поднимается / не успел за отведённое время */ }
      await sleep(20)
    }
  } finally {
    stopEngine(proc)
  }
  return { elapsedMs, status, frames: framesCount, bytes: buf.length }
}

async function main() {
  console.log('engine: ' + enginePath)
  console.log('tmp: ' + tmpRoot)

  // ============================================================ A. ФУНКЦИОНАЛЬНОСТЬ И ИНКРЕМЕНТАЛЬНОСТЬ
  const homeF = path.join(tmpRoot, 'functional')
  const nowF = Date.now()
  const parentFile = sessionFile(homeF, 'session-fast-parent')
  const childFile = sessionFile(homeF, 'session-fast-child')
  writeFrames(parentFile, parentRecords(nowF))
  writeFrames(childFile, childRecords(nowF))
  const portF = await freePort()
  const engF = startEngine(homeF, portF)
  try {
    await waitHealthy(portF)

    const sSub = await waitUntil(async () => {
      const s = await request(portF, 'GET', '/status')
      return s.primary && s.primary.id === 'fast-parent' && s.primary.status === 'subagents' ? s : null
    }, 8000, 'ожидался статус subagents')
    check(!!sSub && sSub.primary.status === 'subagents', 'A1: много фреймов, родитель + живой субагент -> status=subagents')
    check(sSub.primary.subagents.active === 1, `A1: активных субагентов = 1 (получено ${sSub.primary.subagents.active})`)
    check(sSub.lastCompletion === null, 'A1: завершение не объявлено, пока субагент жив')
    check(sSub.sessionsTracked === 2, `A1: оба журнала учтены (sessionsTracked=${sSub.sessionsTracked})`)
    check(!!sSub.primary.subagents.items && sSub.primary.subagents.items.length === 1, 'A1: субагент виден в графе primary.subagents.items')
    check(sSub.primary.subagents.total === 1, `A1: всего субагентов = 1 (получено ${sSub.primary.subagents.total})`)

    // (c) append нескольких новых фреймов между тиками: субагент завершился.
    const doneT = Date.now()
    const finishChild = [
      { type: 'assistant/message', seq: 4, time: doneT - 500, data: { turn: 1, step: 3, message: { role: 'assistant', content: [{ type: 'text', text: 'Форма проверена, 14 сценариев.' }] } } },
      { type: 'turn/end', seq: 5, time: doneT, data: { turn: 1, reason: { kind: 'completed' } } },
    ]
    writeFrames(childFile, finishChild, 'a')
    const sDone = await waitUntil(async () => {
      const s = await request(portF, 'GET', '/status')
      return s.primary && s.primary.id === 'fast-parent' && s.primary.status === 'done' && s.primary.subagents.active === 0 ? s : null
    }, 8000, 'ожидался статус done после append')
    check(sDone.primary.status === 'done', 'A2: после append двух фреймов субагент завершён -> status=done')
    check(!!sDone.lastCompletion && sDone.lastCompletion.ok === true, 'A2: завершение объявлено')
    check(/Запустил два прохода/.test(String(sDone.lastCompletion && sDone.lastCompletion.preview)), 'A2: превью — ответ родительской сессии')
    check(sDone.primary.title === 'Быстрый старт', 'A2: старые данные (заголовок) не потеряны после append')
    check(sDone.sessionsTracked === 2, 'A2: старые журналы не потеряны')

    // (d) неполный хвостовой фрейм: не двигает offset, не теряется после дописывания.
    const incFile = sessionFile(homeF, 'session-fast-incomplete')
    writeFrames(incFile, [
      { type: 'session', version: 4, id: 'fast-incomplete', createdAt: Date.now() - 30000, cwd: 'C:\\test', delegationDepth: 0 },
      { type: 'session/title', seq: 1, time: Date.now() - 29000, data: { title: 'Недописанный хвост' } },
      { type: 'turn/start', seq: 2, time: Date.now() - 28000, data: { turn: 1 } },
      { type: 'step/start', seq: 3, time: Date.now() - 1200, data: { turn: 1, step: 1 } },
      { type: 'tool/call', seq: 4, time: Date.now() - 900, data: { turn: 1, step: 1, callId: 'd1', name: 'pwsh', arguments: '{"description":"Ждёт хвост"}' } },
    ])
    await waitUntil(async () => {
      const s = await request(portF, 'GET', '/status')
      const v = findSession(s, 'fast-incomplete')
      return v && v.status === 'working' ? s : null
    }, 6000, 'новая сессия fast-incomplete должна быть working')
    const tailNow = Date.now()
    const tailBuf = Buffer.concat([
      frame({ type: 'assistant/message', seq: 5, time: tailNow - 300, data: { turn: 1, step: 1, message: { role: 'assistant', content: [{ type: 'text', text: 'Хвост дошёл.' }] } } }),
      frame({ type: 'turn/end', seq: 6, time: tailNow, data: { turn: 1, reason: { kind: 'completed' } } }),
    ])
    const cut = 7
    fs.appendFileSync(incFile, tailBuf.subarray(0, tailBuf.length - cut))
    let stillWorking = true
    for (let i = 0; i < 4; i++) {
      await sleep(160)
      const s = await request(portF, 'GET', '/status')
      const v = findSession(s, 'fast-incomplete')
      if (!v || v.status !== 'working') { stillWorking = false; break }
    }
    check(stillWorking, 'A3: неполный хвостовой фрейм не применяется (сессия ещё working)')
    fs.appendFileSync(incFile, tailBuf.subarray(tailBuf.length - cut))
    const sTail = await waitUntil(async () => {
      const s = await request(portF, 'GET', '/status')
      const v = findSession(s, 'fast-incomplete')
      return v && v.status === 'done' ? s : null
    }, 6000, 'после дописывания хвоста сессия должна стать done')
    check(!!sTail && findSession(sTail, 'fast-incomplete').status === 'done', 'A3: после дописывания недостающих байт хвостовой фрейм применён (done)')
    check(sTail.sessionsTracked === 3, 'A3: остальные журналы не потеряны')

    // (e) битый фрагмент (magic + Reserved-бит заголовка) перед целыми фреймами — не блокирует их.
    const garbFile = sessionFile(homeF, 'session-fast-garbage')
    const garbRecs = [
      { type: 'session', version: 4, id: 'fast-garbage', createdAt: Date.now() - 20000, cwd: 'C:\\test', delegationDepth: 0 },
      { type: 'session/title', seq: 1, time: Date.now() - 19000, data: { title: 'После мусора' } },
      { type: 'turn/start', seq: 2, time: Date.now() - 18000, data: { turn: 1 } },
      { type: 'step/start', seq: 3, time: Date.now() - 1000, data: { turn: 1, step: 1 } },
      { type: 'tool/call', seq: 4, time: Date.now() - 800, data: { turn: 1, step: 1, callId: 'g1', name: 'pwsh', arguments: '{"description":"После битого заголовка"}' } },
    ]
    fs.writeFileSync(garbFile, Buffer.concat([ZSTD_MAGIC, Buffer.from([0x08]), Buffer.concat(garbRecs.map(frame))]))
    const sGarb = await waitUntil(async () => {
      const s = await request(portF, 'GET', '/status')
      const v = findSession(s, 'fast-garbage')
      return v && v.status === 'working' ? s : null
    }, 6000, 'целые фреймы после битого фрагмента должны примениться')
    check(!!sGarb && findSession(sGarb, 'fast-garbage').status === 'working', 'A4: битый фрагмент заголовка пропущен, следующие целые фреймы применены')
    check(!!findSession(sGarb, 'fast-parent') && !!findSession(sGarb, 'fast-incomplete'), 'A4: ранее прочитанные сессии живы')

    // (e2) оборванный блок в хвосте: движок отвечает, данные не применяются частично; дописывание лечит.
    const garbFinish = Buffer.concat([
      frame({ type: 'assistant/message', seq: 5, time: Date.now() - 200, data: { turn: 1, step: 1, message: { role: 'assistant', content: [{ type: 'text', text: 'Готово после обрыва.' }] } } }),
      frame({ type: 'turn/end', seq: 6, time: Date.now(), data: { turn: 1, reason: { kind: 'completed' } } }),
    ])
    const half = Math.floor(garbFinish.length / 2)
    fs.appendFileSync(garbFile, garbFinish.subarray(0, half))
    const sBroken = await request(portF, 'GET', '/status')
    check(!!sBroken && sBroken.ok === true, 'A5: оборванный блок в хвосте — движок отвечает ok')
    const vBroken = findSession(sBroken, 'fast-garbage')
    check(!!vBroken && vBroken.status === 'working', 'A5: оборванный блок не применён как частичные данные')
    fs.appendFileSync(garbFile, garbFinish.subarray(half))
    const sFixed = await waitUntil(async () => {
      const s = await request(portF, 'GET', '/status')
      const v = findSession(s, 'fast-garbage')
      return v && v.status === 'done' ? s : null
    }, 6000, 'после дописывания оборванного блока сессия должна стать done')
    check(!!sFixed && findSession(sFixed, 'fast-garbage').status === 'done', 'A5: после дописывания оборванный блок применён целиком (done)')

    // (f) компакция/truncate журнала: st.size < offset -> сброс состояния файла.
    writeFrames(incFile, [
      { type: 'session', version: 4, id: 'fast-compacted', createdAt: Date.now() - 15000, cwd: 'C:\\test', delegationDepth: 0 },
      { type: 'session/title', seq: 1, time: Date.now() - 14000, data: { title: 'После компакции' } },
      { type: 'turn/start', seq: 2, time: Date.now() - 13000, data: { turn: 1 } },
      { type: 'step/start', seq: 3, time: Date.now() - 700, data: { turn: 1, step: 1 } },
      { type: 'tool/call', seq: 4, time: Date.now() - 500, data: { turn: 1, step: 1, callId: 'k1', name: 'pwsh', arguments: '{"description":"После компакции"}' } },
    ])
    const sComp = await waitUntil(async () => {
      const s = await request(portF, 'GET', '/status')
      const v = findSession(s, 'fast-compacted')
      return v && v.status === 'working' ? s : null
    }, 6000, 'после компакции должна появиться новая сессия')
    check(!!sComp && findSession(sComp, 'fast-compacted').status === 'working', 'A6: компакция (файл стал меньше offset) — состояние файла сброшено, новый контент применён')
    check(!findSession(sComp, 'fast-incomplete'), 'A6: старые данные усечённого журнала не остались в снимке')
    check(!!findSession(sComp, 'fast-parent') && !!findSession(sComp, 'fast-garbage'), 'A6: другие журналы не задеты компакцией')

    // (g) shrink между offset и старым size при недописанном хвосте.
    // Файл: [полные фреймы oldBuf][недописанный хвост P]; offset = len(oldBuf) < старый size.
    // Затем файл переписан более коротким валидным содержимым newBuf длины L, где
    // offset < L < старый size. Старое условие st.size < rec.offset ложно (L > offset),
    // поэтому state не сбрасывался; правильное сравнение с rec.size ловит переписывание.
    const truncOldFile = sessionFile(homeF, 'session-fast-trunc-shrink')
    const truncOldRecs = [
      { type: 'session', version: 4, id: 'fast-trunc-old', createdAt: Date.now() - 10000, cwd: 'C:\\test', delegationDepth: 0 },
      { type: 'session/title', seq: 1, time: Date.now() - 9500, data: { title: 'Старое состояние' } },
      { type: 'turn/start', seq: 2, time: Date.now() - 9000, data: { turn: 1 } },
      { type: 'step/start', seq: 3, time: Date.now() - 1200, data: { turn: 1, step: 1 } },
      { type: 'tool/call', seq: 4, time: Date.now() - 900, data: { turn: 1, step: 1, callId: 'tr1', name: 'pwsh', arguments: '{"description":"Старое состояние"}' } },
    ]
    const truncOldBuf = Buffer.concat(truncOldRecs.map(frame))
    const truncNewRecs = [
      { type: 'session', version: 4, id: 'fast-trunc-new', createdAt: Date.now() - 8000, cwd: 'C:\\test', delegationDepth: 0 },
      { type: 'session/title', seq: 1, time: Date.now() - 7500, data: { title: 'Новое состояние' } },
      { type: 'turn/start', seq: 2, time: Date.now() - 7000, data: { turn: 1 } },
      { type: 'step/start', seq: 3, time: Date.now() - 1000, data: { turn: 1, step: 1 } },
      { type: 'tool/call', seq: 4, time: Date.now() - 800, data: { turn: 1, step: 1, callId: 'tr2', name: 'pwsh', arguments: '{"description":"Новое состояние"}' } },
    ]
    let truncNewBuf = Buffer.concat(truncNewRecs.map(frame))
    while (truncNewBuf.length <= truncOldBuf.length) {
      truncNewRecs.push({ type: 'assistant/message', seq: truncNewRecs.length + 1, time: Date.now() - 500, data: { turn: 1, step: 1, message: { role: 'assistant', content: [{ type: 'text', text: crypto.randomBytes(160).toString('base64') }] } } })
      truncNewBuf = Buffer.concat(truncNewRecs.map(frame))
    }
    const truncP = truncNewBuf.length - truncOldBuf.length + 5
    const truncDummy = frame({ type: 'assistant/message', seq: 99, time: Date.now(), data: { turn: 1, step: 1, message: { role: 'assistant', content: [{ type: 'text', text: crypto.randomBytes(Math.max(300, truncP)).toString('base64') }] } } })
    check(truncNewBuf.length > truncOldBuf.length && truncNewBuf.length < truncOldBuf.length + truncP, 'A7 setup: len(new) между offset и старым size')
    fs.writeFileSync(truncOldFile, Buffer.concat([truncOldBuf, truncDummy.subarray(0, truncP)]))
    const sTrunc1 = await waitUntil(async () => {
      const s = await request(portF, 'GET', '/status')
      const v = findSession(s, 'fast-trunc-old')
      return v && v.status === 'working' ? s : null
    }, 6000, 'fast-trunc-old должна быть working (полные фреймы + недописанный хвост)')
    check(!!sTrunc1, 'A7: файл [полные фреймы][недописанный хвост] прочитан, старая сессия working')
    fs.writeFileSync(truncOldFile, truncNewBuf) // truncate + rewrite меньшим размером (между offset и старым size)
    const sTrunc2 = await waitUntil(async () => {
      const s = await request(portF, 'GET', '/status')
      const v = findSession(s, 'fast-trunc-new')
      return v && v.status === 'working' ? s : null
    }, 6000, 'после shrink-переписывания должна появиться fast-trunc-new')
    check(!!sTrunc2 && findSession(sTrunc2, 'fast-trunc-new').status === 'working', 'A7: rewrite в размер между offset и старым size — новый контент прочитан')
    check(!findSession(sTrunc2, 'fast-trunc-old'), 'A7: старое состояние сброшено (fast-trunc-old отсутствует после shrink-переписывания)')
  } finally {
    stopEngine(engF)
    await sleep(200)
  }

  // ============================================================ B. СРАВНЕНИЕ СНИМКА СО СТАРЫМ ДВИЖКОМ (опционально)
  if (oldEnginePath && fs.existsSync(oldEnginePath)) {
    const homeC = path.join(tmpRoot, 'statecmp')
    const nC = Date.now()
    writeFrames(sessionFile(homeC, 'session-fast-parent'), parentRecords(nC))
    writeFrames(sessionFile(homeC, 'session-fast-child'), childRecords(nC))
    const pOld = await freePort()
    const oldProc = startEngine(homeC, pOld, oldEnginePath)
    let sOld = null
    try {
      await waitHealthy(pOld)
      sOld = await waitUntil(async () => {
        const s = await request(pOld, 'GET', '/status')
        return s.primary && s.primary.status === 'subagents' ? s : null
      }, 15000, 'старый движок: subagents')
    } finally { stopEngine(oldProc); await sleep(200) }
    const pNew = await freePort()
    const newProc = startEngine(homeC, pNew)
    let sNew = null
    try {
      await waitHealthy(pNew)
      sNew = await waitUntil(async () => {
        const s = await request(pNew, 'GET', '/status')
        return s.primary && s.primary.status === 'subagents' ? s : null
      }, 8000, 'новый движок: subagents')
    } finally { stopEngine(newProc); await sleep(200) }
    const a = JSON.stringify(semanticView(sOld))
    const b = JSON.stringify(semanticView(sNew))
    check(a === b, 'B: семантический снимок (статус, активность, граф субагентов, завершение) совпадает со старым движком на тех же логах')
    if (a !== b) {
      console.log('  old: ' + a.slice(0, 700))
      console.log('  new: ' + b.slice(0, 700))
    }
    // В родительском журнале ровно два step/start. Старый refreshFile применял хвост
    // повторно на каждый magic и давал раздутое число; новый — ровно по одному разу.
    check(sNew.primary.steps === 2, `B: steps = 2 — каждая запись применена один раз (старый движок на тех же логах: ${sOld.primary.steps})`)
    check(sNew.primary.step === 2 && sNew.primary.turn === 1, 'B: последние turn/step совпадают (turn=1, step=2)')
  } else {
    console.log('NOTE старый движок не задан (DSH_WIDGET_ENGINE_OLD) — сравнение снимка пропущено')
  }

  // ============================================================ C. ПРОИЗВОДИТЕЛЬНОСТЬ / ОТСУТСТВИЕ КВАДРАТИЧНОСТИ
  const perfSmall = await perfRun(3000, '3000')
  const perfBig = await perfRun(6000, '6000')
  console.log(`perf: N=3000 bytes=${perfSmall.bytes} cold=${perfSmall.elapsedMs}ms; N=6000 bytes=${perfBig.bytes} cold=${perfBig.elapsedMs}ms`)
  check(!!perfSmall.status && perfSmall.status.ok === true, 'C: холодный /status на 3000 фреймов ответил')
  check(!!perfSmall.status && perfSmall.status.primary && perfSmall.status.primary.status === 'working' && perfSmall.status.sessionsTracked === 1,
    `C: холодный снимок 3000 фреймов корректен (sessionsTracked=${perfSmall.status && perfSmall.status.sessionsTracked}, primary=${perfSmall.status && perfSmall.status.primary && perfSmall.status.primary.status})`)
  check(!!perfBig.status && perfBig.status.ok === true, 'C: холодный /status на 6000 фреймов ответил')
  check(!!perfBig.status && perfBig.status.primary && perfBig.status.primary.status === 'working' && perfBig.status.sessionsTracked === 1,
    `C: холодный снимок 6000 фреймов корректен (sessionsTracked=${perfBig.status && perfBig.status.sessionsTracked}, primary=${perfBig.status && perfBig.status.primary && perfBig.status.primary.status})`)
  check(perfBig.elapsedMs !== null && perfBig.elapsedMs < 4000, `C: холодный старт 6000 фреймов укладывается в 4000 мс (факт: ${perfBig.elapsedMs} мс)`)
  const ratio = (perfBig.elapsedMs !== null && perfSmall.elapsedMs !== null && perfSmall.elapsedMs > 0)
    ? perfBig.elapsedMs / perfSmall.elapsedMs
    : null
  check(ratio !== null && ratio < 3.0, `C: удвоение числа фреймов даёт ~линейный рост (ratio ${ratio === null ? 'n/a' : ratio.toFixed(2)} < 3.0; квадратичный алгоритм дал бы ~4 и минуты)`)

  console.log(failures === 0 ? '\nВСЕ ПРОВЕРКИ ПРОЙДЕНЫ' : `\nПРОВАЛЕНО: ${failures}`)
  if (failures !== 0) process.exitCode = 1
}

main()
  .catch((err) => {
    console.error('Ошибка теста:', err && err.message)
    process.exitCode = 1
  })
  .finally(async () => {
    for (const p of [...children]) { try { p.kill() } catch { /* ignore */ } }
    await sleep(250)
    try { fs.rmSync(tmpRoot, { recursive: true, force: true }) } catch { /* ignore */ }
  })
