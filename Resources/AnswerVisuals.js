// Answer figures are data. Only these local renderers can create controls or SVG.
const AnswerVisuals = (() => {
  function el(tag, cls, text) {
    const node = document.createElement(tag)
    if (cls) node.className = cls
    if (text != null) node.textContent = text
    return node
  }

  function choices(labels, initial, select) {
    const group = el('div', 'choices')
    function activate(index) {
      Array.from(group.children).forEach((button, i) => button.setAttribute('aria-pressed', i === index))
      select(index)
    }
    labels.forEach((label, i) => {
      const button = el('button', '', label)
      button.onclick = () => activate(i)
      group.append(button)
    })
    activate(initial)
    return group
  }

  function tone(value) {
    return ['good', 'bad', 'muted'].includes(value) ? ' ' + value : ''
  }

  function node(item) {
    if (typeof item === 'string') item = {title: item}
    if (!item.title) throw Error('Missing node title')
    const box = el('div', 'node' + tone(item.tone))
    box.append(el('strong', '', item.title))
    if (item.tone === 'good' || item.tone === 'bad') {
      box.append(el('span', 'verdict', item.tone === 'good' ? '✓' : '×'))
    }
    if (item.detail) box.append(el('div', 'detail', item.detail))
    if (item.value != null) box.append(el('strong', 'metric', item.value))
    if (item.trace) {
      const strip = el('div', 'trace-row')
      for (const hit of item.trace) {
        const mark = el('span', hit ? 'good' : 'bad', hit ? '✓' : '×')
        mark.setAttribute('aria-label', hit ? '成功' : '失败')
        strip.append(mark)
      }
      box.append(strip)
    }
    if (item.note) box.append(el('div', 'muted-text', item.note))
    for (const line of item.lines ?? []) {
      box.append(el('div', 'point' + tone(line.tone), line.text ?? line))
    }
    return box
  }

  function row(items) {
    const group = el('div', 'parallel')
    for (const item of items) group.append(node(item))
    return group
  }

  function scenarios(figure, {views}) {
    const pane = el('div')
    const tabs = choices(views.map(v => v.label), 0, index => {
      const view = views[index]
      pane.replaceChildren(row(view.items))
      for (const [rule, outcome] of view.results ?? []) {
        const line = el('div', 'ends outcome')
        line.append(el('span', '', rule), el('strong', '', outcome))
        pane.append(line)
      }
      if (view.note) pane.append(el('div', 'muted-text', view.note))
    })
    pane.setAttribute('aria-live', 'polite')
    figure.append(tabs, pane)
  }

  function quiz(figure, {items}) {
    items.forEach(([question, solution], i) => {
      const prompt = el('div', 'prompt', 'Q' + (i + 1) + '　' + question)
      const details = el('details')
      const label = el('summary', '', '查看参考答案')
      const response = el('div', 'solution')
      response.innerHTML = md.renderInline(solution)
      details.append(label, response)
      details.ontoggle = () => { label.textContent = details.open ? '收起参考答案' : '查看参考答案' }
      figure.append(prompt, details)
    })
  }

  // The active condition supplies both the drawing and its accessible table.
  const data = new WeakMap()
  function distribution(figure, {items, unit = ''}) {
    const total = items.reduce((sum, [,n]) => sum + n, 0)
    if (!(total > 0) || !items.every(([,n]) => Number.isFinite(n) && n >= 0)) throw Error('Invalid counts')
    const strip = el('div', 'proportions')
    const rows = [['分类', '数量' + (unit ? '（' + unit + '）' : ''), '占比']]
    figure.append(el('strong', 'metric', total + ' ' + unit), strip)
    items.forEach(([label, n, detail], i) => {
      const pct = 100 * n / total
      const ratio = Number(pct.toFixed(2)) + '%'
      const segment = el('span', '', pct >= 15 ? ratio : '')
      const marker = el('span', 'swatch')
      segment.style.backgroundColor = marker.style.backgroundColor = palette[i % palette.length]
      segment.style.width = pct + '%'
      segment.title = label + ' · ' + ratio
      strip.append(segment)
      const entry = el('div', 'dist-line')
      const name = el('div', '', label)
      if (detail) name.append(el('div', 'muted-text', detail))
      entry.append(marker, name, el('span', 'muted-text', ratio), el('strong', '', n))
      figure.append(entry)
      rows.push([label, n, ratio])
    })
    data.set(figure, rows)
  }

  const palette = ['#3478db', '#138169', '#a364cb', '#b35b16', '#48618e', '#b94e67']
  function paired(figure, {groups, labels, unit = ''}) {
    const nums = groups.flatMap(g => g.items.flatMap(([,a,b]) => [+a,+b]))
    if (!nums.length || !nums.every(Number.isFinite)) throw Error('Invalid pairs')
    const min = Math.min(0, ...nums), max = Math.max(unit === '%' ? 100 : 0, ...nums)
    const width = 100 / (max - min || 1)
    const legend = el('div', 'legend')
    for (const label of labels) legend.append(el('span', '', label))
    const pane = el('div', 'pairs')
    pane.setAttribute('aria-live', 'polite')
    function display(index) {
      const {items, note} = groups[index]
      const rows = [[groups[index].label || '项目', ...labels, '差值']]
      pane.replaceChildren()
      for (const [label,a,b] of items) {
        const diff = Number((b - a).toFixed(6))
        const delta = (diff > 0 ? '+' : '') + diff + (unit === '%' ? ' 个百分点' : unit)
        const line = el('div', 'ends')
        line.append(el('strong', '', label), el('span', 'delta', delta))
        pane.append(line)
        for (const value of [a,b]) {
          const item = el('div', 'pair')
          const track = el('div', 'track')
          const part = el('div', 'fill')
          part.style.width = Math.abs(value) * width + '%'
          part.style.marginLeft = (Math.min(0, value) - min) * width + '%'
          track.append(part)
          item.append(track, el('span', '', value + unit))
          pane.append(item)
        }
        rows.push([label,a + unit,b + unit,delta])
      }
      if (note) pane.append(el('div', 'muted-text', note))
      data.set(figure, rows)
    }
    if (groups.length > 1) figure.append(choices(groups.map(g => g.label), 0, display))
    else display(0)
    figure.append(legend, pane)
  }

  function atLeastOne(figure, {p = 20, n = 10}) {
    const chance = el('input'), trials = el('input')
    const summary = el('div', 'stats')
    summary.setAttribute('aria-live', 'polite')
    const values = ['单次成功率','至少一次成功'].map(label => {
      const cell = el('div')
      const number = el('strong')
      cell.append(el('div', 'muted-text', label), number)
      summary.append(cell)
      return number
    })
    const bars = el('div', 'probability')
    function update() {
      const v = chance.valueAsNumber, k = trials.valueAsNumber
      const success = 100 * (1 - (1-v/100) ** k)
      values[0].textContent = v + '%'
      values[1].textContent = success.toFixed(2) + '%'
      bars.style.setProperty('--once', v + '%')
      bars.style.setProperty('--many', success + '%')
    }
    for (const [input, title, value, low, high] of [[chance, '单次成功率 p', p, 0, 100], [trials, '独立采样次数 N', n, 1, Math.max(50,n)]]) {
      const line = el('div', 'ends muted-text'), number = el('strong')
      line.append(el('span', '', title), number)
      input.type = 'range'
      input.setAttribute('aria-label', title)
      input.min = low
      input.max = high
      input.value = value
      input.oninput = () => {
        number.textContent = input.value + (input === chance ? '%' : '')
        update()
      }
      figure.append(line, input)
    }
    figure.append(summary, bars, el('div','muted-text','独立采样的理论示意，按 1 − (1 − p)ᴺ 计算。候选中有正确答案，并不保证最终能选中它。'))
    chance.oninput()
    trials.oninput()
  }

  function flow(figure, spec) {
    let connect = false
    for (const item of spec.rows) {
      if (item.phase) {
        figure.append(el('div', 'phase muted-text', item.phase))
        connect = false
        continue
      }
      if (connect) figure.append(el('div', 'connector', '↓'))
      figure.append(row(Array.isArray(item) ? item : [item]))
      connect = true
    }
  }

  function steps(figure, spec) {
    spec.items.forEach((item, i) => {
      const step = el('div', 'step')
      step.append(el('span', 'ordinal', i + 1), node(item))
      figure.append(step)
      if (i + 1 < spec.items.length) {
        const bridge = el('div', 'bridge muted-text')
        bridge.append(el('span', '', '↓'), document.createTextNode(item.next ?? ''))
        figure.append(bridge)
      }
    })
  }

  function bars(figure, {items, unit = '', baseline}) {
    const values = items.map(([, value]) => typeof value === 'string' && value.trim() ? Number(value) : value)
    if (!values.length || !values.every(Number.isFinite)) throw Error('Invalid series')
    data.set(figure, [['项目', '数值'], ...items.map(([label,n]) => [label,n + unit])])
    const max = Math.max(unit === '%' ? 100 : 0, ...values)
    const min = Math.min(0, ...values)
    const scale = 100 / (max - min || 1)
    items.forEach(([label, value], i) => {
      const line = el('div', 'bar')
      const top = el('div', 'ends')
      top.append(el('span', '', label), el('strong', '', value + unit))
      const track = el('div', 'track')
      const color = values[i] === baseline ? ' base' : values[i] < baseline ? ' below' : ''
      const fill = el('div', 'fill' + color)
      fill.style.width = Math.abs(values[i]) * scale + '%'
      fill.style.marginLeft = (Math.min(0, values[i]) - min) * scale + '%'
      track.append(fill)
      if (min < 0 && max > 0) {
        const zero = el('span', 'zero')
        zero.style.left = -min * scale + '%'
        track.append(zero)
      }
      line.append(top, track)
      figure.append(line)
    })
  }

  function graphic(tag, attrs) {
    const part = document.createElementNS('http://www.w3.org/2000/svg', tag)
    for (const key in attrs) part.setAttribute(key, attrs[key])
    return part
  }

  // Series share a numeric X axis. Scrubbing snaps to a supplied observation.
  function curve(figure, spec) {
    const sampling = spec.type === 'sampling'
    const x = sampling ? Array.from({length: 101}, (_, i) => i) : spec.x
    const series = sampling ? [2, 5, 10].map(k => [k + ' 次', x.map(n => {
      const p = n / 100
      return 100 * (1 - p ** k - (1 - p) ** k)
    })]) : Object.entries(spec.series)
    if (x.length < 2 || !x.every((n, i) => Number.isFinite(n) && (!i || n > x[i-1])) ||
        !series.length || !series.every(([, ys]) => ys.length === x.length && ys.every(Number.isFinite))) {
      throw Error('Invalid axes')
    }
    const all = series.flatMap(([, ys]) => ys)
    const min = sampling ? 0 : Math.min(...all)
    const max = sampling ? 100 : Math.max(...all)
    const yRange = max - min || 1
    const px = n => 100 * (n - x[0]) / (x.at(-1) - x[0])
    const py = value => 100 - 100 * (value - min) / yRange
    const unit = sampling ? '%' : spec.unit ?? ''
    const xLabel = sampling ? '单次回答正确率 p' : spec.xLabel
    const yLabel = sampling ? '问题保留概率' : spec.yLabel
    data.set(figure, [[xLabel,...series.map(([label]) => label)], ...x.map((v,i) =>
      [v + (sampling ? '%' : ''), ...series.map(([,ys]) => (sampling ? Number(ys[i].toFixed(3)) : ys[i]) + unit)])])
    const plot = el('div', 'plot')
    const svg = graphic('svg', {viewBox:'0 0 100 100', preserveAspectRatio:'none', 'aria-hidden':'true'})
    const area = graphic('path', {class:'area'})
    const line = graphic('path', {class:'trace'})
    svg.append(area, line)
    const pointer = el('div', 'guide')
    const dot = el('div', 'dot')
    const precision = v => Number(v.toPrecision(5))
    for (let i = 0; i <= 4; i++) {
      const tick = el('span', 'ytick')
      tick.append(el('span', '', precision(min + yRange * i / 4) + unit))
      tick.style.bottom = i * 25 + '%'
      const label = el('span', 'xtick', precision(x[0] + (x.at(-1) - x[0]) * i / 4) + (sampling ? '%' : ''))
      label.style.left = i * 25 + '%'
      plot.append(tick, label)
    }
    plot.append(svg, pointer, dot)
    const value = el('strong')
    const caption = el('div', 'ends muted-text')
    caption.append(el('span', '', xLabel), value)
    const slider = el('input')
    slider.type = 'range'
    slider.min = 0
    slider.max = x.length - 1
    slider.value = Math.floor(x.length / 2)
    slider.setAttribute('aria-label', xLabel)
    const stats = el('div', 'stats')
    stats.setAttribute('aria-live', 'polite')
    function show(index) {
      const [label, ys] = series[index]
      const path = ys.map((y, i) => (i ? 'L' : 'M') + px(x[i]) + ' ' + py(y)).join(' ')
      line.setAttribute('d', path)
      area.setAttribute('d', path + ' L100 100 L0 100 Z')
      function update() {
        const i = slider.valueAsNumber
        const left = px(x[i]) + '%', top = py(ys[i]) + '%'
        pointer.style.left = dot.style.left = left
        pointer.style.top = dot.style.top = top
        value.textContent = x[i] + (sampling ? '%' : '')
        slider.setAttribute('aria-valuetext', value.textContent)
        stats.replaceChildren()
        function stat(name, number, cls) {
          const cell = el('div', cls)
          cell.append(el('div', 'muted-text', name), el('strong', '', number))
          stats.append(cell)
        }
        if (sampling) {
          const p = x[i] / 100, k = parseInt(label, 10)
          stat('全部答对', (100 * p ** k).toFixed(1) + '%', 'correct')
          stat('全部答错', (100 * (1 - p) ** k).toFixed(1) + '%', 'wrong')
          stat('问题被保留', ys[i].toFixed(1) + '%', 'retained')
        } else {
          for (const [key, values] of series) stat(key, values[i] + unit, key === label ? 'retained' : '')
        }
      }
      slider.oninput = slider.onchange = update
      update()
    }
    plot.onpointerdown = event => {
      plot.setPointerCapture(event.pointerId)
      const box = plot.getBoundingClientRect()
      function move(e) {
        const t = 100 * (e.clientX - box.left) / box.width
        slider.value = x.reduce((best, n, i) => Math.abs(px(n) - t) < Math.abs(px(x[best]) - t) ? i : best, 0)
        slider.oninput()
      }
      move(event)
      plot.onpointermove = move
    }
    plot.onlostpointercapture = () => { plot.onpointermove = null }
    if (sampling) {
      figure.append(el('div', 'muted-text', '假设每次回答相互独立，只有同时出现正确和错误回答才保留该题。'),
                    el('div', 'muted-text', '每道题采样次数 k'))
    }
    if (series.length > 1) figure.append(choices(series.map(([label]) => label), sampling ? 1 : 0, show))
    else show(0)
    figure.append(el('div', 'yname', yLabel), plot, el('div', 'xname', xLabel), caption, slider, stats)
    if (sampling) figure.append(el('div', 'muted-text', '理论示意，按 1 − pᵏ − (1 − p)ᵏ 计算。'))
  }

  document.addEventListener('pointerdown', event => {
    for (const menu of document.querySelectorAll('.figure-actions[open]')) {
      if (!menu.contains(event.target)) menu.open = false
    }
  })

  function actions(figure) {
    const menu = el('details','figure-actions')
    const icon = el('summary','','•••')
    icon.setAttribute('aria-label','图表选项')
    icon.title = '图表选项'
    const items = el('div')
    menu.append(icon, items)
    menu.onkeydown = e => {
      if (e.key === 'Escape') { menu.open = false; icon.focus() }
    }
    items.onclick = () => { menu.open = false }
    if (data.has(figure)) {
      const toggle = el('button', '', '查看表格')
      toggle.onclick = () => {
        const open = figure.classList.toggle('show-data')
        toggle.textContent = open ? '返回图表' : '查看表格'
        if (!open) {
          figure.querySelector('.figure-data').remove()
          return
        }
        const wrap = el('div', 'table figure-data')
        const table = el('table')
        data.get(figure).forEach((cells, i) => {
          const line = el('tr')
          for (const text of cells) line.append(el(i === 0 ? 'th' : 'td', '', text))
          table.append(line)
        })
        wrap.append(table)
        figure.append(wrap)
      }
      items.append(toggle)
    }
    if (window.webkit?.messageHandlers?.answer && !window.offlineDemo) {
      const save = el('button','','下载为图片')
      save.onclick = () => {
        if (document.querySelector('.figure-actions.saving')) return
        const {x,y,width,height} = figure.getBoundingClientRect()
        menu.classList.add('saving')
        window.webkit.messageHandlers.answer.postMessage({image:[x,y,width,height]})
      }
      items.append(save)
    }
    if (items.childElementCount) figure.append(menu)
  }

  function finishExport(saved) {
    const menu = document.querySelector('.figure-actions.saving')
    if (!menu) return
    menu.classList.remove('saving')
    if (!saved) return
    const message = el('span', 'downloaded', '已存到「下载」')
    message.setAttribute('role', 'status')
    menu.after(message)
    setTimeout(() => message.remove(), 2200)
  }

  function chart(spec) {
    const figure = el('figure', 'visual')
    const title = spec.title ?? (spec.type === 'sampling' ? '采样次数与问题保留概率' : '')
    if (title) figure.append(el('strong', 'headline', title))
    if (spec.subtitle) figure.append(el('div', 'muted-text', spec.subtitle))
    switch (spec.type) {
      case 'flow': flow(figure, spec); break
      case 'steps': steps(figure, spec); break
      case 'compare': figure.append(row(spec.items)); break
      case 'scenarios': scenarios(figure, spec); break
      case 'distribution': distribution(figure, spec); break
      case 'paired': paired(figure, spec); break
      case 'atLeastOne': atLeastOne(figure, spec); break
      case 'quiz': quiz(figure, spec); break
      case 'bars': bars(figure, spec); break
      case 'curve':
      case 'sampling': curve(figure, spec); break
      default: throw Error('Unknown visual type')
    }
    figure.classList.add(spec.type)
    if (spec.note) figure.append(el('figcaption', 'muted-text', spec.note))
    if (spec.type !== 'quiz') actions(figure)
    return figure
  }

  // Older Markdown answers keep their original table. Only offer numeric
  // columns with consistent units, preserving the precision of the source.
  function tableCharts(table) {
    const [headers, ...rows] = Array.from(table.rows, r => Array.from(r.cells, c => c.textContent.trim()))
    if (rows.length < 2) return
    const columns = []
    headers.slice(1).forEach((label, j) => {
      const numbers = rows.map(row => row[j+1]?.match(/^([+-]?\d+(?:\.\d+)?)\s*(%?)$/))
      if (!numbers.every(v => v && v[2] === numbers[0][2] && Number.isFinite(+v[1]))) return
      const unit = numbers[0][2] || (label.includes('%') ? '%' : '')
      columns.push({label, unit, items: rows.map((row, i) => [row[0], numbers[i][1]])})
    })
    if (!columns.length) return
    const wrap = el('div', 'table-options')
    table.replaceWith(wrap)
    const holder = el('div', 'table')
    holder.append(table)
    const pane = el('div')
    const options = ['表格', ...columns.map(c => c.label + '图')]
    if (columns.length === 2 && columns[0].unit === columns[1].unit) options.push('并排对比')
    const controls = choices(options, 0, index => {
      holder.hidden = index !== 0
      pane.replaceChildren()
      if (index > columns.length) {
        const [a,b] = columns
        pane.append(chart({type:'paired', labels:[a.label,b.label], unit:a.unit,
          groups:[{items:a.items.map(([key,n], i) => [key,n,b.items[i][1]])}]}))
      } else if (index) {
        const column = columns[index-1]
        pane.append(chart({type:'bars', title:column.label, ...column}))
      }
    })
    wrap.append(controls, holder, pane)
  }

  function arrowFlow(block) {
    if (block.querySelector(':scope > :not(strong):not(em)')) return
    const text = block.textContent.trim()
    if (!text.includes('→') || /^\[[ xX]\]\s/.test(text)) return
    const parts = text.split(/\s*→\s*/)
    if (parts.length < 3 || parts.length > 8 || parts.some(v => !v || v.length > 48 || !/\p{L}/u.test(v))) return
    const prefix = parts[0].match(/^(.{1,24})[：:]\s*(.+)$/)
    if (prefix) parts[0] = prefix[2]
    const figure = chart({type:'flow', title:prefix?.[1], rows:parts})
    figure.classList.add('compact')
    if (block.tagName === 'LI') block.replaceChildren(figure)
    else block.replaceWith(figure)
  }

  function decorate(fragment, streaming) {
    for (const code of fragment.querySelectorAll('pre > code.language-visual')) {
      try {
        code.parentElement.replaceWith(chart(JSON.parse(code.textContent)))
      } catch {
        // A streamed fence can end halfway through a field. A malformed final
        // block remains visible as ordinary, copyable code.
        if (streaming && code.parentElement === fragment.lastElementChild) {
          code.parentElement.replaceWith(el('div', 'visual pending muted-text', '正在绘制图表…'))
        }
      }
    }
    fragment.querySelectorAll('table').forEach(tableCharts)
    fragment.querySelectorAll('p, li').forEach(arrowFlow)
  }
  return {decorate, finishExport}
})()
