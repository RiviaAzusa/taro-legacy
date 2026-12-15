// Adapted from https://github.com/RiviaAzusa/mermaid-beautified (d728215).
// Copyright (c) 2026 RiviaAzusa. MIT license, see editor/public/mermaid-LICENSE.txt.
import elkLayouts from '@mermaid-js/layout-elk'
import mermaid, { type MermaidConfig } from 'mermaid'
import type { MermaidRenderer } from './bundle.ts'
import { beautifiedLayout } from './layout.ts'
import { flowchartCSS, themeVariables } from './style.ts'
import { readDiagramPalette } from './theme.ts'

const elk = elkLayouts.find(layout => layout.name === 'elk')!
const flowchart = beautifiedLayout(elk)
mermaid.startOnLoad = false
mermaid.initialize({ startOnLoad: false })
mermaid.registerLayoutLoaders([...elkLayouts, flowchart])

export function usesBeautifiedLayout(source: string): boolean {
  const type = mermaid.detectType(source)
  return type === 'flowchart' || type === 'flowchart-v2' || type === 'flowchart-elk'
}

const secure = [
  ...(mermaid.mermaidAPI.defaultConfig.secure ?? []),
  'layout', 'look', 'theme', 'themeCSS', 'themeVariables', 'fontFamily', 'htmlLabels',
  'flowchart', 'elk', 'suppressErrorRendering',
]
let renderId = 0
let queue = Promise.resolve()

const render: MermaidRenderer['render'] = (source, origin, signal) => {
  const task = queue.then(async () => {
    signal.throwIfAborted()
    const colors = readDiagramPalette(origin)
    const config: MermaidConfig = {
      startOnLoad: false,
      securityLevel: 'strict',
      suppressErrorRendering: true,
      secure,
      look: 'classic',
      theme: 'base',
      themeVariables: {
        ...themeVariables(colors),
        darkMode: document.documentElement.dataset.mdpColorScheme === 'dark',
      },
      htmlLabels: false,
      fontFamily: 'system-ui, "PingFang SC", sans-serif',
      flowchart: { useMaxWidth: false, wrappingWidth: 320, minNodeWidth: 56 },
      elk: { lineHops: false },
    }
    if (usesBeautifiedLayout(source)) {
      config.layout = flowchart.name
      config.themeCSS = flowchartCSS(colors)
    }
    mermaid.initialize(config)

    // Keep Mermaid's temporary measurement SVG outside the document canvas.
    const scratch = document.createElement('div')
    scratch.className = 'mermaid-measure'
    document.body.append(scratch)
    try {
      return (await mermaid.render(`taro-mermaid-${++renderId}`, source, scratch)).svg
    } finally {
      scratch.remove()
    }
  })
  // initialize() changes global configuration. A rejected render releases the queue.
  queue = task.then(() => undefined, () => undefined)
  return task
}

window.__taroMermaid = { render }
