import { expect, test, type Page } from '@playwright/test'
import { resolve } from 'node:path'

const snapshots = process.env.TARO_EDITOR_SNAPSHOT_DIR ?? resolve('../build/editor-snapshots')
const markdown = '# 项目计划\n\n引言\n\n## 设计\n\n### 目标\n\n搜索目标内容\n\n## 设计\n\n评审\n\n# 交付\n\n发布'

async function load(page: Page, text = markdown, mode: 'readonly' | 'wysiwyg' = 'wysiwyg') {
  await page.goto(process.env.TARO_EDITOR_BASE_URL!)
  await page.waitForFunction(() => window.__taroEditor)
  await page.evaluate(() => { document.documentElement.dataset.browserPreview = 'true' })
  await page.evaluate(({ text, mode }) => window.__taroEditor.loadDocument({
    markdown: text, docVersion: 113, mode,
  }), { text, mode })
}

async function unchanged(page: Page, text = markdown) {
  expect(await page.evaluate(() => [window.__taroEditor.getMarkdown(), window.__taroEditor.getState().dirty]))
    .toEqual([text, false])
}

test('顶层标题按层级折叠，嵌套记忆、查找和大纲定位共用正文状态', async ({ page }) => {
  await load(page)
  const first = page.locator('h2').first()
  const toggle = first.locator('.fold-chevron')
  const keys = () => page.evaluate(() => window.__taroEditor.getFoldedHeadings())
  await first.hover()
  await expect(toggle).toBeVisible()
  await toggle.click()
  await expect(page.locator('h3')).toBeHidden()
  await expect(page.locator('h2').last()).toBeVisible()
  await page.locator('h1').first().hover()
  await page.locator('h1 .fold-chevron').first().click()
  await expect(first).toBeHidden()
  await expect(page.locator('h1').last()).toBeVisible()
  await page.locator('h1 .fold-pill').click()
  expect(await keys()).toEqual(['L2:设计#0'])
  await page.mouse.move(0, 0)
  for (const theme of ['light', 'dark'] as const) {
    await page.evaluate(theme => window.__taroEditor.setTheme(theme), theme)
    await page.screenshot({ path: resolve(snapshots, 'fold-' + theme + '.png') })
  }
  await page.evaluate(() => window.__taroEditor.setMode('readonly'))
  await first.locator('.fold-pill').click()
  await page.locator('h2').first().hover()
  await toggle.click()
  await page.locator('h1').first().hover()
  await page.locator('h1 .fold-chevron').first().click()
  await page.evaluate(() => window.__taroEditor.find('搜索目标内容'))
  await expect(page.locator('.taro-find-active')).toBeVisible()
  expect(await keys()).toEqual([])
  await page.evaluate(() => {
    const api = window.__taroEditor
    api.clearFind()
    api.setFoldedHeadings(['L1:项目计划#0', 'L2:设计#0', 'L2:设计#1'])
    api.scrollToHeading(2, 'instant')
  })
  await expect(page.locator('h3')).toBeVisible()
  expect(await keys()).toEqual(['L2:设计#1'])
  await unchanged(page)
  await page.evaluate(markdown => window.__taroEditor.applyExternalReload({
    markdown, expectedDocVersion: 113, docVersion: 114,
  }), markdown)
  expect(await keys()).toEqual(['L2:设计#1'])
  await page.setViewportSize({ width: 460, height: 600 })
  await page.evaluate(() => window.__taroEditor.setMode('wysiwyg'))
  await page.locator('h2 .fold-pill').click()
  await unchanged(page)
})

test('折叠时移出隐藏正文，改名保留折叠，回车和退格先展开', async ({ page }) => {
  await load(page)
  const toggle = page.locator('h2 .fold-chevron').first()
  await page.getByText('搜索目标内容').click()
  await page.locator('h2').first().hover()
  await toggle.click()
  const caret = () => page.evaluate(() => window.__taroEditor.captureSelectionBookmark().from)
  const end = await caret()
  await page.keyboard.press('ArrowRight')
  await expect.poll(caret).toBeGreaterThan(end + 5)
  await page.keyboard.press('ArrowLeft')
  await expect.poll(caret).toBe(end)
  await unchanged(page)
  await page.keyboard.insertText('稿')
  expect(await page.evaluate(() => window.__taroEditor.getFoldedHeadings())).toEqual(['L2:设计稿#0'])
  await page.keyboard.press('Enter')
  await expect(page.locator('h3')).toBeVisible()
  await load(page)
  await page.locator('h2').first().hover()
  await toggle.click()
  await page.locator('h2').last().click()
  await page.keyboard.press('Meta+ArrowLeft')
  await page.keyboard.press('Backspace')
  await expect(page.locator('h3')).toBeVisible()
  await unchanged(page)
})

test('代码末行与表格后的原子块仅移动光标', async ({ page }) => {
  const code = '```rust\ndef main():\n```'
  await load(page, code)
  await page.locator('pre code').click()
  await page.keyboard.press('ArrowDown')
  await expect(page.locator('.taro-end-caret')).toBeVisible()
  await unchanged(page, code)
  const table = '| A | B |\n| --- | --- |\n| C | D |\n\n---'
  await load(page, table)
  await page.locator('td').last().click()
  await page.keyboard.press('ArrowDown')
  await expect(page.locator('hr.ProseMirror-selectednode')).toBeVisible()
  await unchanged(page, table)
})

test('文首与分隔线之间只显示竖光标', async ({ page }) => {
  const rules = '***\n\n---\n\nend'
  await load(page, rules)
  await page.locator('hr').first().click()
  const cursor = page.locator('.ProseMirror-gapcursor')
  const top = (await page.locator('hr').first().boundingBox())!.y
  for (const arrow of ['ArrowLeft', 'ArrowRight']) {
    await page.keyboard.press(arrow)
    await expect(cursor).toBeVisible()
    await expect(cursor).toHaveCSS('width', '1px')
    expect(await cursor.evaluate(el => getComputedStyle(el, '::after').borderTopWidth)).toBe('0px')
    const box = (await cursor.boundingBox())!
    const first = (await page.locator('hr').first().boundingBox())!
    expect(first.y).toBeCloseTo(top)
    const center = box.y + box.height / 2
    if (arrow === 'ArrowLeft') expect(center).toBeLessThan(top)
    else {
      expect(center).toBeGreaterThan(top + first.height / 2)
      expect(center).toBeLessThan((await page.locator('hr').last().boundingBox())!.y + first.height / 2)
    }
    expect(box.x).toBeCloseTo((await page.locator('hr').first().boundingBox())!.x)
    if (arrow === 'ArrowLeft') await page.keyboard.press('ArrowRight')
  }
  await page.evaluate(() => window.__taroEditor.setMode('readonly'))
  await expect(cursor).toBeHidden()
  await unchanged(page, rules)
})

test('缩放后标题改级标、折叠箭头与胶囊沿首行居中', async ({ page }) => {
  await page.setViewportSize({ width: 1600, height: 900 })
  const levels = [6, 5, 4, 3, 2, 1]
  await load(page, levels.map(n => '#'.repeat(n) + ' Title\n\nBody').join('\n\n'))
  await page.evaluate(keys => window.__taroEditor.setFoldedHeadings(keys), levels.map(n => 'L' + n + ':Title#0'))
  for (const zoom of [0.85, 1, 1.5]) {
    await page.evaluate(z => window.__taroEditor.setZoom(z), zoom)
    const arrows = page.locator('.fold-chevron')
    await expect(arrows.first()).toBeVisible()
    const errors = await arrows.evaluateAll(items => items.map(item => {
      const heading = item.parentElement!
      const arrow = item.getBoundingClientRect()
      const pill = heading.querySelector('.fold-pill')!.getBoundingClientRect()
      const marker = parseFloat(getComputedStyle(heading, '::before').lineHeight)
      return Math.max(Math.abs(arrow.y + arrow.height / 2 - pill.y - pill.height / 2),
        Math.abs(marker - parseFloat(getComputedStyle(heading).lineHeight)))
    }))
    expect(errors).toHaveLength(6)
    for (const error of errors) expect(error).toBeLessThan(1)
  }
})
