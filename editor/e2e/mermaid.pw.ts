import { expect, test, type Page } from '@playwright/test'
import { mkdir } from 'node:fs/promises'
import { resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import type { NativeEventPayloads } from '../src/bridge/protocol.ts'

const editorRoot = fileURLToPath(new URL('..', import.meta.url))
const snapshots = process.env.TARO_EDITOR_SNAPSHOT_DIR ?? resolve(editorRoot, '../build/editor-snapshots')
const flowchart = [
  'flowchart TD',
  '  S([Start]) --> A[Draft] --> B{Ready?}',
  '  B -->|Yes| C[Publish]',
  '  B -->|Review| D[Revise]',
].join('\n')
const sequence = [
  'sequenceDiagram',
  '  participant W as Writer',
  '  participant R as Reviewer',
  '  W->>R: Request review',
  '  R-->>W: Leave feedback',
].join('\n')
const fence = (source: string) => '```mermaid\n' + source + '\n```'

async function openEditor(page: Page) {
  await page.addInitScript(() => {
    window.webkit = { messageHandlers: { taroEditor: { postMessage() {} } } }
  })
  await page.goto(process.env.TARO_EDITOR_BASE_URL!)
  await page.waitForFunction(() => !!window.__taroEditor)
}

async function loadMarkdown(page: Page, markdown: string, mode: 'wysiwyg' | 'readonly' | 'source' = 'wysiwyg') {
  await page.evaluate(({ markdown, mode }) => window.__taroEditor.loadDocument({
    markdown, mode, docVersion: 1, baseUrl: 'md-asset://document-assets/',
  }), { markdown, mode })
}

async function expectClean(page: Page, markdown: string) {
  expect(await page.evaluate(() => ({
    markdown: window.__taroEditor.getMarkdown(),
    dirty: window.__taroEditor.getState().dirty,
  }))).toEqual({ markdown, dirty: false })
}

test('beautified flowchart and official sequence diagram use live theme colors', async ({ page }) => {
  const requests: string[] = []
  const base = new URL(process.env.TARO_EDITOR_BASE_URL!)
  page.on('request', request => requests.push(request.url()))
  await openEditor(page)
  await loadMarkdown(page, '```math\n2 + 2\n```')
  await expect(page.locator('.raw-source-block')).toBeVisible()
  expect(requests.filter(url => url.endsWith('/mermaid.js'))).toEqual([])

  const markdown = ['# Review workflow', fence(flowchart), fence(sequence)].join('\n\n')
  await loadMarkdown(page, markdown, 'source')
  await expect(page.locator('#source')).toHaveValue(markdown)
  expect(requests.filter(url => url.endsWith('/mermaid.js'))).toEqual([])
  await page.evaluate(() => window.__taroEditor.setMode('wysiwyg'))

  const diagrams = page.locator('.mermaid-preview svg')
  const flow = diagrams.nth(0)
  const seq = diagrams.nth(1)
  await expect(diagrams).toHaveCount(2)
  const decision = flow.locator('.beautified-decision > rect.label-container')
  await expect(decision).toBeVisible()
  await expect(decision).toHaveCSS('stroke-dasharray', '2px, 2px')
  const stadium = flow.locator('.node .label-container > path[fill="none"]').first()
  await expect(stadium).toBeVisible()
  await expect(stadium).toHaveCSS('fill', 'none')
  await expect(flow.locator('.node .label-container > path[stroke="none"]').first()).toHaveCSS('stroke', 'none')
  for (const shape of await flow.locator('.node :is(rect, path, polygon, circle, ellipse, .label-container)').all()) {
    await expect(shape).toHaveCSS('stroke-width', '1px')
  }
  await expect(flow.locator('.edgeLabel rect.background').first()).toHaveCSS('rx', '6px')
  await expect(flow.locator('marker[id$="-pointEnd"] path').first()).toHaveCSS('fill', 'none')
  await expect(seq.locator('.actor').first()).toBeVisible()
  await expect(seq.locator('.beautified-decision')).toHaveCount(0)

  await page.evaluate(() => { document.documentElement.dataset.browserPreview = 'true' })
  await mkdir(snapshots, { recursive: true })
  for (const [theme, fill] of [
    ['light', 'rgb(249, 249, 249)'],
    ['dark', 'rgb(38, 38, 38)'],
  ] as const) {
    await page.evaluate(theme => window.__taroEditor.setTheme(theme), theme)
    await expect(flow.locator('.node:not(.beautified-decision) > rect.label-container').first()).toHaveCSS('fill', fill)
    await expect(seq.locator('rect.actor').first()).toHaveCSS('fill', fill)
    const line = await seq.locator('.messageLine0').first().evaluate(node => getComputedStyle(node).stroke)
    const channel = Number(/^rgb\((\d+), \1, \1\)$/.exec(line)?.[1])
    expect(channel).toBeGreaterThan(theme === 'light' ? 80 : 130)
    expect(channel).toBeLessThan(theme === 'light' ? 110 : 180)
    await expectClean(page, markdown)
    await page.screenshot({ path: resolve(snapshots, `issue-67-mermaid-${theme}.png`), fullPage: true })
  }

  const oldSVG = await flow.elementHandle()
  await page.evaluate(() => {
    document.querySelector('#mdp-theme-overrides')!.textContent =
      ':root[data-mdp-color-scheme="dark"] { --code-bg: #433d31; --text: #f4e7cd; --mdp-page-bg: #302d28; }'
  })
  await expect(flow.locator('.node:not(.beautified-decision) > rect.label-container').first()).toHaveCSS('fill', 'rgb(67, 61, 49)')
  await expect(seq.locator('rect.actor').first()).toHaveCSS('fill', 'rgb(67, 61, 49)')
  expect(await oldSVG?.evaluate(node => node.isConnected)).toBe(false)
  await expectClean(page, markdown)

  await page.evaluate(() => window.__taroEditor.setMode('readonly'))
  await expect(flow).toBeVisible()
  await expect(page.locator('.mermaid-edit').first()).toBeHidden()
  await flow.dblclick()
  await expect(page.getByRole('textbox', { name: 'Mermaid source' })).toHaveCount(0)
  expect(requests.filter(url => url.endsWith('/mermaid.js'))).toHaveLength(1)
  expect(requests.filter(url => new URL(url).origin !== base.origin)).toEqual([])
})

test('diagram editing routes all entries to the bridge, commits once and shows current source when rendering fails', async ({ page }) => {
  await openEditor(page)
  type EditRequest = NativeEventPayloads['mermaidEditClicked']
  const requests: EditRequest[] = []
  await page.exposeFunction('recordMermaidEdit', (event: EditRequest) => requests.push(event))
  await page.evaluate(() => {
    delete window.webkit
    window.addEventListener('mermaidEditClicked', event => {
      void (window as Window & { recordMermaidEdit?: (payload: EditRequest) => Promise<number> })
        .recordMermaidEdit?.((event as CustomEvent<EditRequest>).detail)
    })
  })
  const markdown = 'Before\r\n\r\n' + fence(flowchart).replaceAll('\n', '\r\n') + '\r\n\r\n```js\r\n1\r\n```\r\n'
  await loadMarkdown(page, markdown)

  const block = page.locator('.mermaid-block')
  const svg = block.locator('.mermaid-preview svg')
  const edit = block.getByRole('button', { name: 'Edit' })
  const actions = block.locator('.block-actions')
  const copy = page.locator('.code-copy')
  await expect(svg.getByText('Draft')).toBeVisible()
  await expect(actions).toHaveCSS('opacity', '0')
  await expect(edit).toHaveText('')
  await expect(edit.locator('svg')).toHaveAttribute('aria-hidden', 'true')
  await expect(edit).toHaveAttribute('title', 'Edit')
  const style = (button: typeof edit) => button.evaluate(node => {
    const { width, height, borderRadius, borderColor, backgroundColor, color } = getComputedStyle(node)
    return { width, height, borderRadius, borderColor, backgroundColor, color }
  })
  expect(await style(actions)).toEqual(await style(page.locator('pre .block-actions')))
  await copy.locator('xpath=ancestor::pre').hover()
  await copy.hover()
  const hoveredCopy = await style(copy)
  await block.hover()
  await expect(actions).toHaveCSS('opacity', '1')
  await edit.hover()
  expect(await style(edit)).toEqual(hoveredCopy)
  await page.mouse.move(0, 0)
  await expect(actions).toHaveCSS('opacity', '0')
  await page.evaluate(() => window.__taroEditor.setLanguage('zh-Hans'))
  await expect(block.getByRole('button', { name: '编辑' })).toHaveAttribute('title', '编辑')
  await page.evaluate(() => window.__taroEditor.setLanguage('en'))

  await edit.focus()
  await expect(actions).toHaveCSS('opacity', '1')
  await edit.click()
  await expect.poll(() => requests.length).toBe(1)
  const request = requests[0]!
  expect(request).toEqual({
    docVersion: 1, target: { docVersion: 1, contentRevision: 0, pos: expect.any(Number), kind: 'mermaid' },
    source: flowchart,
  })
  const apply = (source: string, target = request.target) => page.evaluate(({ target, source }) =>
    window.__taroEditor.applyAtNodeTarget(target, { kind: 'mermaid', source }), { target, source })
  expect(await apply(flowchart)).toBe(true)
  await expectClean(page, markdown)
  await expect(block.locator('.mermaid-source, textarea')).toHaveCount(0)
  expect(await apply(flowchart.replace('Draft', 'Prepare'))).toBe(true)
  await expect(svg.getByText('Prepare')).toBeVisible()
  expect(await page.evaluate(() => window.__taroEditor.getMarkdown())).toBe(markdown.replace('Draft', 'Prepare'))
  await page.keyboard.press('Meta+z')
  await expect(svg.getByText('Draft')).toBeVisible()
  await expectClean(page, markdown)

  await svg.dblclick()
  await expect.poll(() => requests.length).toBe(2)
  expect(requests[1]?.source).toBe(flowchart)
  expect(requests[1]?.target.contentRevision).toBe(2)
  const invalid = 'flowchart LR\n  A --> ['
  expect(await apply(invalid, requests[1]!.target)).toBe(true)
  await expect(block.getByRole('status')).toContainText(/line \d+/i)
  await expect(svg).toHaveCount(0)
  await expect(block.locator('.mermaid-copy')).toBeHidden()
  await expect(block.locator('.mermaid-copy')).toBeDisabled()
  await expect(block.locator('pre')).toBeVisible()
  await expect(block.locator('pre')).toContainText(invalid)
  expect(await page.evaluate(() => window.__taroEditor.getState().dirty)).toBe(true)

  await block.locator('pre').click()
  await expect(block).toHaveClass(/ProseMirror-selectednode/)
  await page.mouse.move(0, 0)
  await expect(actions).toHaveCSS('opacity', '1')
  await page.keyboard.press('Meta+Enter')
  await expect.poll(() => requests.length).toBe(3)
  expect(requests[2]?.source).toBe(invalid)
  await page.evaluate(() => window.__taroEditor.setMode('readonly'))
  await expect(edit).toBeHidden()
  await block.locator('pre').dblclick()
  expect(await apply(flowchart, requests[2]!.target)).toBe(false)
  expect(requests).toHaveLength(3)
})

test('file URL renders offline, allows horizontal scrolling and shows initial errors as source', async ({ page }) => {
  const requests: string[] = []
  page.on('request', request => requests.push(request.url()))
  const links: unknown[] = []
  await page.exposeFunction('recordMermaidLink', (event: unknown) => links.push(event))
  await page.addInitScript(() => {
    window.webkit = {
      messageHandlers: {
        taroEditor: {
          postMessage(event) {
            if (event.type === 'linkClicked') void (window as Window & {
              recordMermaidLink?: (value: unknown) => Promise<void>
            }).recordMermaidLink?.(event)
          },
        },
      },
    }
  })
  await page.goto(pathToFileURL(resolve(editorRoot, 'dist/index.html')).href)
  await page.waitForFunction(() => !!window.__taroEditor)
  const wide = 'graph LR\n' + Array.from({ length: 17 }, (_, i) => `N${i}[Document step ${i}]`).join(' --> ')
    + '\nclick N0 href "https://example.invalid/"\nN17@{ img: "https://example.invalid/image.png", label: "Offline asset" }'
  const invalid = fence('flowchart LR\n  A --> [')
  const markdown = [fence(wide), invalid].join('\n\n')
  await loadMarkdown(page, markdown)

  const preview = page.locator('.mermaid-preview').first()
  await expect(preview.locator('svg')).toBeVisible()
  await expect(preview.getByText('Offline asset')).toBeVisible()
  await expect(preview.locator('image')).toHaveCount(0)
  await expect.poll(() => preview.evaluate(element => element.scrollWidth - element.clientWidth)).toBeGreaterThan(300)
  expect(await preview.evaluate(element => {
    element.scrollLeft = 200
    return element.scrollLeft
  })).toBeGreaterThan(0)

  const link = preview.locator('a').first()
  expect(await link.evaluate(anchor => anchor.dispatchEvent(new MouseEvent('click', {
    bubbles: true, cancelable: true,
  })))).toBe(false)
  expect(links).toEqual([])
  const errorBlock = page.locator('.mermaid-block').nth(1)
  await expect(errorBlock.getByRole('status')).toContainText(/line \d+/i)
  await expect(errorBlock.locator('pre')).toHaveText(invalid)
  await expectClean(page, markdown)
  expect(requests.filter(url => !url.startsWith('file:'))).toEqual([])
})

test('class, ER, state, Gantt and pie retain their official renderers', async ({ page }) => {
  await openEditor(page)
  const markdown = [
    '%%{init: {"layout":"beautified-flowchart"}}%%\nclassDiagram\nAnimal <|-- Bird',
    'erDiagram\nWriter ||--o{ Draft : writes\nDraft {\n  string title\n}',
    'stateDiagram-v2\n[*] --> Draft\nDraft --> Published',
    'gantt\n  dateFormat YYYY-MM-DD\n  section Review\n  Draft :2026-12-01, 2d',
    'pie\n  "Drafts": 2\n  "Reviewed": 3\n  "Published": 1',
  ].map(fence).join('\n\n')
  await loadMarkdown(page, markdown, 'readonly')
  await expect(page.locator('.mermaid-preview > svg')).toHaveCount(5)
  await expect(page.locator('.mermaid-preview .beautified-decision')).toHaveCount(0)
  await expect(page.locator('.mermaid-preview svg').first()).toContainText('Bird')
  await expect(page.locator('.mermaid-preview svg').last()).toContainText('Reviewed')
  await expectClean(page, markdown)
})

test('Copy image in file WebKit writes a padded 2x PNG of the displayed dark diagram', async ({ page }) => {
  type CopyRequest = NativeEventPayloads['copyImage']
  const copies: CopyRequest[] = []
  await page.exposeFunction('recordCopy', (image: CopyRequest) => copies.push(image))
  await page.addInitScript(() => {
    window.webkit = { messageHandlers: { taroEditor: { postMessage(event) {
      if (event.type === 'copyImage') void (window as Window & {
        recordCopy?: (image: CopyRequest) => Promise<number>
      }).recordCopy?.(event.payload)
    } } } }
  })
  await page.goto(pathToFileURL(resolve(editorRoot, 'dist/index.html')).href)
  await page.waitForFunction(() => window.__taroEditor)
  await page.evaluate(() => {
    window.__taroEditor.setTheme('dark')
    document.querySelector('#mdp-theme-overrides')!.textContent = ':root { --mdp-page-bg: #302d28; }'
  })
  const markdown = 'Review workflow\n\n' + fence(flowchart)
  await loadMarkdown(page, markdown, 'readonly')
  const block = page.locator('.mermaid-block')
  const diagram = block.locator('svg[id]')
  await expect(diagram).toBeVisible()
  const size = await diagram.evaluate((svg: SVGSVGElement) => {
    const { width, height } = svg.viewBox.baseVal
    return [(Math.ceil(width) + 24) * 2, (Math.ceil(height) + 24) * 2]
  })
  await expect(block.locator('.block-actions')).toHaveCSS('opacity', '0')
  await block.hover()
  await expect(block.getByRole('button', { name: 'Edit' })).toBeHidden()
  const copy = block.getByRole('button', { name: 'Copy image' })
  await copy.click()
  await page.mouse.move(0, 0)
  await expect(block.getByRole('button', { name: 'Copied' })).toBeVisible()
  await expect(block.locator('.block-actions')).toHaveCSS('opacity', '1')
  await expect.poll(() => copies.length).toBe(1)
  expect(copies[0]!.docVersion).toBe(1)
  const png = Buffer.from(copies[0]!.png, 'base64')
  expect(png.subarray(1, 4).toString()).toBe('PNG')
  expect([png.readUInt32BE(16), png.readUInt32BE(20)]).toEqual(size)
  const pixels = await page.evaluate(async base64 => {
    const image = new Image()
    image.src = 'data:image/png;base64,' + base64
    await image.decode()
    const canvas = document.createElement('canvas')
    canvas.width = image.width
    canvas.height = image.height
    const context = canvas.getContext('2d')!
    context.drawImage(image, 0, 0)
    const { data } = context.getImageData(0, 0, image.width, image.height)
    return {
      background: [...data.slice(0, 4)],
      hasDiagram: data.some((channel, index) => channel !== data[index % 4]),
    }
  }, copies[0]!.png)
  expect(pixels).toEqual({ background: [48, 45, 40, 255], hasDiagram: true })
  await expect(copy).toHaveAttribute('title', 'Copy image')
  await page.mouse.click(0, 0)
  await expect(block.locator('.block-actions')).toHaveCSS('opacity', '0')
  await expectClean(page, markdown)
})

test('Copy image uses the browser PNG clipboard item outside the host', async ({ page }) => {
  await openEditor(page)
  await page.evaluate(() => {
    delete window.webkit
    Object.defineProperty(navigator.clipboard, 'write', {
      value: async ([item]: ClipboardItem[]) => {
        const png = await item!.getType('image/png')
        document.body.dataset.clipboardType = png.type
      },
    })
  })
  const block = page.locator('.mermaid-block')
  await loadMarkdown(page, fence(sequence))
  await expect(block.locator('.mermaid-preview svg')).toBeVisible()
  await block.hover()
  await block.getByRole('button', { name: 'Copy image' }).click()
  await expect(page.locator('body')).toHaveAttribute('data-clipboard-type', 'image/png')
  await expect(block.getByRole('button', { name: 'Copied' })).toBeVisible()
})

test('紧凑流程图在阅读时允许选词，在编辑时选块并通过方向键离开', async ({ page }) => {
  await openEditor(page)
  const markdown = '```rust\n\ndef main():\n```\n\nHello\n\nsdfd  \n  \nsdfdsf 就烂了为什么行间距这个。\n\n\n\n&nbsp;\n\n&nbsp;\n\n```mermaid\ngraph LR\n    A[需求提出] --> B[需求评审]\n    B --> C[方案设计]\n    C --> D[开发实现]\n    D --> E[测试验收]\n    E --> F{验收是否通过}\n    F -- 否 --> G[修复问题]\n    G --> E\n    F -- 是 --> H[发布上线]\n    H --> I[复盘总结]\n```'
  await loadMarkdown(page, markdown, 'readonly')
  await page.evaluate(() => {
    document.documentElement.dataset.browserPreview = 'true'
    window.menuSnapshots = []
    window.webkit = { messageHandlers: { taroEditor: { postMessage(event) {
      if (event.type === 'contextMenu') window.menuSnapshots.push(event.payload)
    } } } }
  })
  const svg = page.locator('.mermaid-preview svg')
  const rect = svg.locator('.node > rect.label-container').first()
  const label = svg.locator('.node text').first()
  await expect(rect).toBeVisible()
  const size = (await rect.boundingBox())!
  expect(size.width).toBeLessThan(115)
  expect(size.height).toBeLessThan(48)
  expect(await svg.evaluate(el => el.clientWidth > el.parentElement!.clientWidth)).toBe(true)
  for (const theme of ['light', 'dark'] as const) {
    await page.evaluate(theme => window.__taroEditor.setTheme(theme), theme)
    await expect(rect).toHaveCSS('fill', theme === 'dark' ? 'rgb(38, 38, 38)' : 'rgb(249, 249, 249)')
    await page.screenshot({ path: resolve(snapshots, 'test_mp-' + theme + '.png') })
  }
  const box = (await label.boundingBox())!
  const y = box.y + box.height / 2
  await page.mouse.move(box.x + 1, y)
  await page.mouse.down()
  await page.mouse.move(box.x + box.width / 2, y, { steps: 8 })
  await page.mouse.up()
  await expect(page.locator('.mermaid-block.ProseMirror-selectednode')).toHaveCount(0)
  expect(await page.evaluate(() => window.getSelection()?.toString())).toBe('需求')
  await page.mouse.click(box.x + 8, y, { button: 'right' })
  expect(await page.evaluate(() => window.menuSnapshots.at(-1))).toMatchObject({ hit: 'mermaid', selectionText: '需求' })
  await page.evaluate(() => window.__taroEditor.setMode('wysiwyg'))
  await expect(svg).toHaveCSS('user-select', 'none')
  for (const key of ['ArrowRight', 'ArrowDown']) {
    await label.click()
    await expect(page.locator('.mermaid-block.ProseMirror-selectednode')).toHaveCount(1)
    await page.mouse.move(box.x + 1, y)
    await page.mouse.down()
    await page.mouse.move(box.x + box.width, y, { steps: 6 })
    await page.mouse.up()
    await expect(page.locator('.mermaid-block.ProseMirror-selectednode')).toHaveCount(1)
    expect(await label.evaluate(el => el.dispatchEvent(new DragEvent('dragstart', { bubbles: true, cancelable: true })))).toBe(false)
    await page.keyboard.press(key)
    await expect(page.locator('.taro-end-caret')).toBeVisible()
    await expect(page.locator('.ProseMirror-gapcursor')).toHaveCount(0)
    await expectClean(page, markdown)
  }
})

test('分组流程图按长标签扩展并保留决策回边与标签留白', async ({ page }) => {
  await openEditor(page)
  const markdown = fence([
    'flowchart TD',
    '  subgraph 审核',
    '    A[核对需求变更清单与全部验收记录] --> B{通过}',
    '    B -->|需要修改| A',
    '  end',
    '  B -->|通过| C[发布]',
  ].join('\n'))
  await loadMarkdown(page, markdown, 'readonly')
  const svg = page.locator('.mermaid-preview svg')
  await expect(svg.locator('.cluster')).toBeVisible()
  const long = svg.locator('.node').filter({ hasText: '核对需求' })
  const text = (await long.locator('text').boundingBox())!
  const shape = (await long.locator('rect.label-container').boundingBox())!
  expect(Math.abs(shape.width - text.width - 36)).toBeLessThan(2)
  await expect(svg.locator('.beautified-decision > rect.label-container')).toHaveCSS('stroke-dasharray', '2px, 2px')
  await expect(svg.locator('.edgeLabel rect.background')).toHaveCount(2)
  await expectClean(page, markdown)
})
