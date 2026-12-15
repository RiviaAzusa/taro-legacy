import { expect, test } from '@playwright/test'

for (const zoom of [1, 0.9]) {
  test(`PDF 在 ${zoom} 倍缩放下完整展开，图表与代码适配页宽`, async ({ page }) => {
    await page.setViewportSize({ width: 820, height: 600 })
    await page.goto(process.env.TARO_EDITOR_BASE_URL!)
    const layout = await page.evaluate(async zoom => {
      const api = window.__taroEditor
      const row = Array.from({ length: 17 }, (_, i) => 'Column' + i).join('|')
      const markdown = [
        '# Overview', 'Hidden body', '## Diagram',
        '```mermaid\nflowchart LR\n' + Array.from({ length: 12 }, (_, i) => 'N' + i).join('-->') + '\n```',
        '```mermaid\ngraph LR\nA-->B\n```',
        '|' + row + '|\n|' + '---|'.repeat(17) + '\n|' + row + '|',
        '```ts\n' + 'long'.repeat(2500) + '\n```', '#### Last',
      ].join('\n\n')
      api.loadDocument({ markdown, docVersion: 1, mode: 'readonly', foldedHeadings: ['L1:Overview#0'] })
      if (!document.querySelector('.taro-heading-folded-content')) throw new Error('Fixture did not fold')
      document.documentElement.dataset.export = 'pdf'
      api.setZoom(zoom)
      api.loadDocument({ markdown, docVersion: 2, mode: 'readonly', foldedHeadings: [] })
      const result = await api.preparePDF()
      const rect = (selector: string) => document.querySelector(selector)!.getBoundingClientRect()
      const shapes = Array.from(document.querySelectorAll<SVGSVGElement>('.mermaid-preview svg'), svg => {
        const box = svg.getBoundingClientRect()
        const view = svg.viewBox.baseVal
        return { width: box.width, heightError: Math.abs(box.height - box.width * view.height / view.width) }
      })
      const code = document.querySelector('.tiptap pre:not([hidden]) code')!
      return {
        ...result, column: rect('.tiptap').width, shapes,
        overflowY: getComputedStyle(document.documentElement).overflowY,
        gutter: getComputedStyle(document.documentElement).scrollbarGutter,
        tableRight: rect('table').right, columnRight: rect('.tiptap').right,
        codeOverflow: code.scrollWidth - code.clientWidth,
        bottom: rect('h4').bottom, folded: api.getFoldedHeadings(),
        controls: [...document.querySelectorAll('.block-actions,.fold-chevron,.fold-pill')].some(el => el.getClientRects().length),
      }
    }, zoom)
    expect(layout.folded).toEqual([])
    expect(layout.controls).toBe(false)
    expect(layout.width).toBe(820)
    expect(layout.overflowY).toBe('hidden')
    expect(layout.gutter).toBe('auto')
    expect(layout.headings.map(item => item.text)).toEqual(['Overview', 'Diagram', 'Last'])
    expect(layout.headings[0]!.top).toBeCloseTo(40 * zoom, 0)
    expect(layout.height - layout.bottom).toBeCloseTo(40 * zoom, -1)
    expect(layout.shapes).toHaveLength(2)
    expect(layout.shapes[0]!.width).toBeCloseTo(layout.column, 0)
    expect(layout.shapes[1]!.width).toBeLessThan(layout.column / 2)
    for (const shape of layout.shapes) expect(shape.heightError).toBeLessThan(1)
    expect(layout.tableRight).toBeLessThanOrEqual(layout.columnRight + 1)
    expect(layout.codeOverflow).toBe(0)
  })
}
