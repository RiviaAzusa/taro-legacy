import { expect, test } from '@playwright/test'
import type { EditorMenuContext } from '../src/bridge/protocol.ts'

declare global {
  interface Window { menuSnapshots: EditorMenuContext[] }
}

test('right click captures the target before WebKit changes selection', async ({ page }) => {
  await page.goto(process.env.TARO_EDITOR_BASE_URL!)
  await page.waitForFunction(() => window.__taroEditor)
  await page.evaluate(() => {
    window.menuSnapshots = []
    window.webkit = { messageHandlers: { taroEditor: { postMessage(event) {
      if (event.type === 'contextMenu') window.menuSnapshots.push(event.payload)
    } } } }
    window.__taroEditor.loadDocument({
      markdown: '**selected**\n\n[notes](notes.md)\n\n| A | B |\n| --- | --- |\n| one | two |',
      mode: 'wysiwyg', docVersion: 98,
    })
  })
  const text = page.locator('.tiptap strong')
  await text.selectText()
  await text.click({ button: 'right' })
  expect(await page.evaluate(() => window.menuSnapshots)).toMatchObject([
    { selectionText: 'selected', markdown: '**selected**', mode: 'wysiwyg', docVersion: 98 },
  ])
  const linkSelection = () => page.evaluate(() =>
    window.__taroEditor.captureLinkSelection(window.menuSnapshots.at(-1)!.bookmark))
  expect(await linkSelection()).toMatchObject({ text: 'selected', rect: { width: expect.any(Number) } })
  await page.locator('.tiptap a').click({ button: 'right' })
  expect(await page.evaluate(() => window.menuSnapshots.at(-1))).toMatchObject({ hit: 'link', href: 'notes.md' })
  expect(await linkSelection()).toMatchObject({ text: 'notes', href: 'notes.md', rect: { width: expect.any(Number) } })
  await page.locator('.tiptap td').last().click({ button: 'right' })
  const result = await page.evaluate(() => {
    const menu = window.menuSnapshots.at(-1)!
    const applied = window.__taroEditor.applyAtBookmark(menu.bookmark, { type: 'command', command: 'deleteColumn' })
    return { hit: menu.hit, applied, count: window.menuSnapshots.length }
  })
  expect(result).toEqual({ hit: 'table', applied: true, count: 3 })
  await expect(page.locator('.tiptap td')).toHaveText('one')
})

test('code selection survives right click inside its range only', async ({ page }) => {
  await page.goto(process.env.TARO_EDITOR_BASE_URL!)
  await page.waitForFunction(() => window.__taroEditor)
  await page.evaluate(() => {
    window.menuSnapshots = []
    window.webkit = { messageHandlers: { taroEditor: { postMessage(event) {
      if (event.type === 'contextMenu') window.menuSnapshots.push(event.payload)
    } } } }
    window.__taroEditor.loadDocument({ markdown: '```\nfirst\nabc\nlast\n```', mode: 'wysiwyg', docVersion: 99 })
  })
  const point = await page.locator('pre code').evaluate(code => {
    const range = document.createRange()
    const walker = document.createTreeWalker(code, NodeFilter.SHOW_TEXT)
    while (walker.nextNode()) {
      const start = walker.currentNode.textContent!.indexOf('abc')
      if (start < 0) continue
      range.setStart(walker.currentNode, start)
      range.setEnd(walker.currentNode, start + 3)
      break
    }
    ;(code.closest('.tiptap') as HTMLElement).focus()
    getSelection()!.removeAllRanges()
    getSelection()!.addRange(range)
    const rect = range.getBoundingClientRect()
    return { x: rect.left + 5, y: rect.top + rect.height / 2, height: rect.height }
  })
  await expect.poll(() => page.evaluate(() => window.__taroEditor.getState().selectionText)).toBe('abc')
  await page.mouse.click(point.x, point.y, { button: 'right' })
  expect(await page.evaluate(() => window.menuSnapshots.at(-1))).toMatchObject({
    hit: 'codeBlock', selectionText: 'abc', text: 'first\nabc\nlast',
  })
  await page.mouse.click(point.x, point.y - point.height, { button: 'right' })
  expect(await page.evaluate(() => window.menuSnapshots.at(-1)?.selectionText)).toBe('')
})
