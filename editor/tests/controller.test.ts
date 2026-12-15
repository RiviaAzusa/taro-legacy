import { DecorationSet } from '@tiptap/pm/view'
import { afterEach, beforeEach, describe, expect, it, onTestFinished, vi } from 'vitest'
import type { NativeEvent } from '../src/bridge/protocol.ts'
import * as frontmatterEnvelope from '../src/frontmatter.ts'
import { MarkdownSource } from '../src/markdown-source.ts'
import { appendToFirstTextblock, appendToLastTextblock, controllerFixture } from './helpers.ts'

describe('三态切换与源码提交', () => {
  it('浏览器规范化软换行后仍保持零编辑 clean', () => {
    const markdown = '> 第一行\n> 第二行'
    const { controller } = controllerFixture(markdown)
    let softBreaks = 0
    controller.editor.state.doc.descendants(node => {
      if (node.type.name === 'softBreak') softBreaks += 1
    })
    expect(softBreaks).toBe(1)
    expect(controller.getState().dirty).toBe(false)
    expect(controller.getMarkdown()).toBe(markdown)
  })

  it('未修改的源码切换不重建模型、不标脏', () => {
    const markdown = '# 标题\n\n正文'
    const { controller, editor, source } = controllerFixture(markdown)
    const initialEditor = controller.editor

    controller.setMode('source')
    expect(controller.getState()).toMatchObject({ mode: 'source', dirty: false })
    expect(editor.hidden).toBe(true)
    expect(source.hidden).toBe(false)
    expect(source.value).toBe(markdown)

    controller.setMode('wysiwyg')
    expect(controller.editor).toBe(initialEditor)
    expect(controller.getState()).toMatchObject({ mode: 'wysiwyg', dirty: false })
    expect(controller.getMarkdown()).toBe(markdown)
  })

  it('仅修改前言或 Markdown 标记也可撤销，保存后按字节判断脏状态', () => {
    const original = '---\r\ntitle: old\r\n---\r\n\r\n**bold**'
    const { controller, source } = controllerFixture(original)
    const changed = original.replace('**bold**', '__bold__')
    for (const markdown of [changed, changed.replace('old', 'new')]) {
      controller.setMode('source')
      source.value = markdown
      source.dispatchEvent(new Event('input'))
      controller.setMode('wysiwyg')
    }
    controller.markSaved(controller.getMarkdown(), controller.getState().docVersion)
    expect(controller.execCommand('undo')).toBe(true)
    expect(controller.getMarkdown()).toBe(changed)
    expect(controller.getState().dirty).toBe(true)
    expect(controller.execCommand('undo')).toBe(true)
    expect(controller.getMarkdown()).toBe(original)
    expect(controller.execCommand('redo')).toBe(true)
    expect(controller.execCommand('redo')).toBe(true)
    expect(controller.getState().dirty).toBe(false)
  })

  it('源码修改在退出时显式提交并重新校验，只读态不可编辑', () => {
    const { controller, source, editor } = controllerFixture('# 标题\n\n正文')
    controller.setMode('source')
    source.value += '\n\n新增段落'
    source.dispatchEvent(new Event('input', { bubbles: true }))
    expect(controller.getState().dirty).toBe(true)

    controller.setMode('readonly')
    expect(controller.getState()).toMatchObject({ mode: 'readonly', dirty: true })
    expect(controller.editor.isEditable).toBe(false)
    expect(controller.getMarkdown()).toContain('新增段落')
    expect(editor.textContent).toContain('新增段落')
    expect(controller.execCommand('bold')).toBe(false)
  })

  it('源码修改回原磁盘文本后恢复 clean', () => {
    const markdown = '# 标题\r\n\r\n正文\r\n'
    const { controller, source } = controllerFixture(markdown)
    controller.setMode('source')
    source.value += '临时'
    source.dispatchEvent(new Event('input'))
    expect(controller.getState().dirty).toBe(true)
    source.value = '# 标题\n\n正文\n'
    source.dispatchEvent(new Event('input'))
    expect(controller.getState().dirty).toBe(false)
    expect(controller.getMarkdown()).toBe(markdown)
  })
})

describe('大纲与 Decoration 查找', () => {
  it('提取带版本和稳定目标 ID 的大纲，并可滚动到目标', () => {
    const { controller, editor } = controllerFixture('# One\n\n## Two\n\n# One\n\n## ', { docVersion: 42 })
    expect(controller.getOutline()).toEqual({
      docVersion: 42,
      items: [
        { id: 'heading-one', anchor: 'one', level: 1, text: 'One', index: 0 },
        { id: 'heading-two', anchor: 'two', level: 2, text: 'Two', index: 1 },
        { id: 'heading-one-2', anchor: 'one-1', level: 1, text: 'One', index: 2 },
        { id: 'heading-section', anchor: '', level: 2, text: '', index: 3 },
      ],
    })
    const target = editor.querySelector('h2')!
    const scrollIntoView = vi.fn()
    Object.defineProperty(target, 'scrollIntoView', { value: scrollIntoView })
    expect(controller.scrollToHeading(1)).toBe(true)
    expect(scrollIntoView).toHaveBeenCalledExactlyOnceWith({ block: 'start', behavior: 'smooth' })
    expect(controller.scrollToHeading(9)).toBe(false)
  })

  it('读取和跳转大纲后保留原始标题节点、Markdown 与零编辑状态', async () => {
    const markdown = '# One\n\n**a `code` b**\n\n## Two\n'
    const { controller, editor, events } = controllerFixture(null)
    const firstEvent = events.length
    controller.loadDocument({ markdown, docVersion: 42 })
    const headings = [...editor.querySelectorAll('h1, h2')]
    expect(headings).toHaveLength(2)
    expect(controller.getOutline().items).toHaveLength(2)
    expect(controller.scrollToHeading(1)).toBe(true)
    await new Promise(resolve => setTimeout(resolve, 0))

    const currentHeadings = [...editor.querySelectorAll('h1, h2')]
    expect(currentHeadings).toHaveLength(headings.length)
    currentHeadings.forEach((heading, index) => expect(heading).toBe(headings[index]))
    expect(controller.getState().dirty).toBe(false)
    expect(controller.getMarkdown()).toBe(markdown)
    expect(events.slice(firstEvent).filter(event => event.type === 'dirtyChanged' || event.type === 'contentChanged'))
      .toEqual([])
  })

  it('find 支持跨 Mark 匹配、计数、前后跳转和清除高亮', () => {
    const { controller, editor } = controllerFixture('Finding **find** across marks.\n\nFIND again')
    expect(controller.find('find')).toEqual({ activeIndex: 0, total: 3 })
    expect(editor.querySelectorAll('.taro-find-match')).toHaveLength(3)
    expect(controller.findNext()).toEqual({ activeIndex: 1, total: 3 })
    expect(controller.findPrev()).toEqual({ activeIndex: 0, total: 3 })
    expect(controller.clearFind()).toEqual({ activeIndex: -1, total: 0 })
    expect(editor.querySelectorAll('.taro-find-match')).toHaveLength(0)
  })

  it('find 在文档事务后按新位置重建 Decoration', () => {
    const { controller, editor } = controllerFixture('# target\n\n正文')
    expect(controller.find('target').total).toBe(1)
    appendToFirstTextblock(controller, ' target')
    expect(editor.querySelectorAll('.taro-find-match')).toHaveLength(2)
    expect(controller.getState().dirty).toBe(true)
  })

  it.each(['view', 'transaction'])('find 在 %s 组字期间映射高亮，结束后重新匹配', async composition => {
    const { controller, editor, events } = controllerFixture('target')
    const { view } = controller.editor
    expect(controller.find('target', {}, 7).total).toBe(1)
    if (composition === 'view') {
      view.dom.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }))
      expect(view.composing).toBe(true)
    }
    const transaction = view.state.tr.insertText('target ', 1)
    if (composition === 'transaction') transaction.setMeta('composition', 1)
    view.dispatch(transaction)

    expect(editor.querySelectorAll('.taro-find-match')).toHaveLength(1)
    const mappedMatch = editor.querySelector('.taro-find-active')
    expect(mappedMatch?.textContent).toBe('target')
    expect(mappedMatch?.previousSibling?.textContent).toBe('target ')

    if (composition === 'view') {
      await new Promise(resolve => setTimeout(resolve, 0))
      expect(editor.querySelectorAll('.taro-find-match')).toHaveLength(1)
      view.dom.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true }))
    }
    await vi.waitFor(() => expect(editor.querySelectorAll('.taro-find-match')).toHaveLength(2))
    expect(events.filter(event => event.type === 'findResultChanged').map(event => event.payload)).toEqual([
      { docVersion: 1, queryId: 7, total: 1, activeIndex: 0 },
      { docVersion: 1, queryId: 7, total: 2, activeIndex: 0 },
    ])
    expect(controller.findNext()).toEqual({ activeIndex: 1, total: 2 })
  })

  it.each(['refresh', 'move'])('find 在组字时推迟查找命令，结束后通过 %s 恢复', async resume => {
    const { controller, editor } = controllerFixture('before target target')
    const { view } = controller.editor
    expect(controller.find('before').total).toBe(1)
    const originalMatch = editor.querySelector('.taro-find-active')
    view.dom.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }))
    expect(view.composing).toBe(true)

    const createDecorations = vi.spyOn(DecorationSet, 'create')
    const scrollIntoView = vi.fn()
    const originalScrollIntoView = HTMLElement.prototype.scrollIntoView
    HTMLElement.prototype.scrollIntoView = scrollIntoView
    onTestFinished(() => {
      createDecorations.mockRestore()
      HTMLElement.prototype.scrollIntoView = originalScrollIntoView
    })

    expect(controller.findNext()).toEqual({ activeIndex: 0, total: 1 })
    expect(controller.find('target')).toEqual({ activeIndex: -1, total: 0 })
    expect(controller.findNext()).toEqual({ activeIndex: -1, total: 0 })
    expect(editor.querySelector('.taro-find-active')).toBe(originalMatch)
    expect(createDecorations).not.toHaveBeenCalled()
    expect(scrollIntoView).not.toHaveBeenCalled()

    view.dom.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true }))
    if (resume === 'refresh') {
      await vi.waitFor(() => expect(editor.querySelectorAll('.taro-find-match')).toHaveLength(2))
      expect(editor.querySelector('.taro-find-active')?.getAttribute('data-find-index')).toBe('0')
      expect(scrollIntoView).not.toHaveBeenCalled()
    }
    expect(controller.findNext()).toEqual({ activeIndex: 1, total: 2 })
    expect(editor.querySelector('.taro-find-active')?.getAttribute('data-find-index')).toBe('1')
    expect(scrollIntoView).toHaveBeenCalledExactlyOnceWith({ block: 'center', behavior: 'smooth' })
  })
})

describe('外部重载与宿主安全契约', () => {
  it('宿主尚未载入文档时返回 not-ready', () => {
    const { controller } = controllerFixture(null)
    expect(controller.applyExternalReload({ markdown: 'external', expectedDocVersion: 0, docVersion: 1 }))
      .toEqual({ applied: false, reason: 'not-ready' })
  })

  it('缺失 compositionend 时，下一次普通输入恢复组字状态', async () => {
    const { controller, events } = controllerFixture('# 原文', { docVersion: 7 })
    const { view } = controller.editor
    view.dom.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }))
    view.dom.dispatchEvent(new InputEvent('input', { bubbles: true, isComposing: true }))
    expect(controller.getState().isComposing).toBe(true)

    view.dom.dispatchEvent(new InputEvent('beforeinput', { bubbles: true, inputType: 'insertText' }))
    expect(view.composing).toBe(false)
    await vi.waitFor(() => expect(controller.getState().isComposing).toBe(false))
    expect(events.filter(event => event.type === 'compositionChanged')).toEqual([
      { type: 'compositionChanged', payload: { docVersion: 7, isComposing: true } },
      { type: 'compositionChanged', payload: { docVersion: 7, isComposing: false } },
    ])
  })

  it('IME 组合态与版本不匹配时拒绝覆盖', async () => {
    const { controller, editor, events } = controllerFixture('# 原文', { docVersion: 7 })
    editor.dispatchEvent(new Event('compositionstart', { bubbles: true }))
    expect(controller.getState().isComposing).toBe(true)
    expect(controller.applyExternalReload({
      markdown: '# 磁盘新文',
      docVersion: 8,
      expectedDocVersion: 7,
    })).toEqual({ applied: false, reason: 'composing' })
    expect(controller.getMarkdown()).toBe('# 原文')
    editor.dispatchEvent(new Event('compositionend', { bubbles: true }))
    await vi.waitFor(() => expect(controller.getState().isComposing).toBe(false))
    expect(events.filter(event => event.type === 'compositionChanged')).toEqual([
      { type: 'compositionChanged', payload: { docVersion: 7, isComposing: true } },
      { type: 'compositionChanged', payload: { docVersion: 7, isComposing: false } },
    ])

    expect(controller.applyExternalReload({
      markdown: '# 磁盘新文',
      docVersion: 8,
      expectedDocVersion: 6,
    })).toEqual({ applied: false, reason: 'version-mismatch' })
    expect(controller.getState().docVersion).toBe(7)

    expect(controller.applyExternalReload({
      markdown: '# 磁盘新文',
      docVersion: 8,
      expectedDocVersion: 7,
    })).toEqual({ applied: true })
    expect(controller.getMarkdown()).toBe('# 磁盘新文')
    expect(controller.getState()).toMatchObject({ docVersion: 8, dirty: false })
    expect(events.filter(event => event.type === 'dirtyChanged')).toHaveLength(0)
  })

  it('源码模式先上报 IME 提交的草稿，再结束组合态', async () => {
    const { controller, source, events } = controllerFixture('# 原文', { docVersion: 17, mode: 'source' })
    const beforeComposition = events.length
    source.dispatchEvent(new CompositionEvent('compositionstart'))
    source.dispatchEvent(new CompositionEvent('compositionend'))
    source.value += '输入法提交'
    source.dispatchEvent(new InputEvent('input'))
    await vi.waitFor(() => expect(controller.getState().isComposing).toBe(false))
    expect(events.slice(beforeComposition).filter(event => event.type === 'compositionChanged' || event.type === 'contentChanged')).toEqual([
      { type: 'compositionChanged', payload: { docVersion: 17, isComposing: true } },
      { type: 'contentChanged', payload: { docVersion: 17, dirty: true, markdown: '# 原文输入法提交', details: { contentRevision: 1, frontmatter: null } } },
      { type: 'compositionChanged', payload: { docVersion: 17, isComposing: false } },
    ])
    expect(controller.applyExternalReload({ markdown: 'external', expectedDocVersion: 17, docVersion: 18 }))
      .toEqual({ applied: false, reason: 'dirty' })
  })

  it('改名更新相对图片的地址，保留当前编辑器和版本', () => {
    const { controller, editor } = controllerFixture('![图片](picture.png)', {
      baseUrl: 'md-asset:///project/original/', docVersion: 16,
    })
    const instance = controller.editor
    expect(document.baseURI).toBe('md-asset:///project/original/')
    controller.setAssetBaseUrl('md-asset:///project/moved/')
    expect(document.baseURI).toBe('md-asset:///project/moved/')
    const image = editor.querySelector<HTMLImageElement>('img[alt="图片"]')
    expect(image?.getAttribute('src')).toBe('picture.png')
    expect(image?.srcset).toBe('md-asset:///project/moved/picture.png')
    expect(controller.getMarkdown()).toBe('![图片](picture.png)')
    expect(controller.editor).toBe(instance)
    expect(controller.getState().docVersion).toBe(16)
  })

  it('进程恢复保留草稿和磁盘原文基线，继续拒绝外部覆盖', () => {
    const baseline = '\uFEFF# 原文\r\n'
    const draft = '\uFEFF# 草稿\r\n'
    const { controller, source, events } = controllerFixture(null)
    expect(controller.loadDocument({ markdown: baseline, draftMarkdown: draft, docVersion: 22 }))
      .toMatchObject({ dirty: true, docVersion: 22 })
    expect(events.filter(event => event.type === 'dirtyChanged')).toEqual([
      { type: 'dirtyChanged', payload: { docVersion: 22, dirty: true } },
    ])
    expect(controller.getMarkdown()).toBe(draft)
    expect(controller.applyExternalReload({ markdown: 'external', expectedDocVersion: 22, docVersion: 23 }))
      .toEqual({ applied: false, reason: 'dirty' })
    controller.setMode('source')
    source.value = baseline
    source.dispatchEvent(new InputEvent('input'))
    expect(controller.getMarkdown()).toBe(baseline)
    expect(controller.getState().dirty).toBe(false)
  })

  it('脏文档始终拒绝外部重载，磁盘新文不覆盖本地修改', () => {
    const { controller } = controllerFixture('# 原文', { docVersion: 7 })
    appendToFirstTextblock(controller, '本地修改')
    expect(controller.getState().dirty).toBe(true)
    expect(controller.applyExternalReload({
      markdown: '# 磁盘新文',
      docVersion: 8,
      expectedDocVersion: 7,
    })).toEqual({ applied: false, reason: 'dirty' })
    expect(controller.getState().docVersion).toBe(7)
    expect(controller.getMarkdown()).toContain('本地修改')
  })

  it('非常规嵌套链接安全降级到 source 并通知宿主', () => {
    const markdown = '[[a](b)](c)'
    const { controller, editor, source, events } = controllerFixture('# 正常文档')
    const state = controller.loadDocument({ markdown, docVersion: 2 })
    expect(state).toMatchObject({ mode: 'source', dirty: false })
    expect(controller.getMarkdown()).toBe(markdown)
    expect(editor.hidden).toBe(true)
    expect(source.hidden).toBe(false)
    expect(source.value).toBe(markdown)
    expect(events.filter(event => event.type === 'contentError')).toHaveLength(1)
  })

  it('source 中删除 BOM 和末尾换行可保存', () => {
    const markdown = '\uFEFF# 标题\n'
    const { controller, source } = controllerFixture(markdown)
    controller.setMode('source')
    source.value = '# 标题'
    source.dispatchEvent(new Event('input'))
    expect(controller.getState().dirty).toBe(true)
    expect(controller.getMarkdown()).toBe('# 标题')
    expect(controller.markSaved('# 标题', 1)).toBe(true)
    expect(controller.getState().dirty).toBe(false)
  })

  it('选区书签绑定版本，可在原位置插入链接与相对图片', () => {
    const { controller } = controllerFixture('# 标题\n\nhello')
    let position = -1
    controller.editor.state.doc.descendants((node, pos) => {
      if (node.isText && node.text === 'hello') position = pos
    })
    expect(position).toBeGreaterThan(0)
    controller.editor.commands.setTextSelection({ from: position, to: position + 5 })
    const bookmark = controller.captureSelectionBookmark()
    expect(controller.applyAtBookmark(bookmark, { type: 'insertLink', href: 'https://example.com' })).toBe(true)
    expect(controller.getMarkdown()).toContain('[hello](https://example.com)')

    controller.editor.commands.setTextSelection(controller.editor.state.doc.content.size - 1)
    const imageBookmark = controller.captureSelectionBookmark()
    expect(controller.applyAtBookmark(imageBookmark, {
      type: 'insertImage',
      src: './pasted (image).png',
      alt: '截图',
      title: '粘贴',
    })).toBe(true)
    expect(controller.getMarkdown()).toContain('![截图](<./pasted (image).png> "粘贴")')
    expect(controller.applyAtBookmark({ ...bookmark, docVersion: 999 }, {
      type: 'insertText',
      text: '不应写入',
    })).toBe(false)
  })

  it('格式化命令支持 Undo/Redo', () => {
    const { controller } = controllerFixture('hello')
    controller.editor.commands.setTextSelection({ from: 1, to: 6 })
    expect(controller.execCommand('bold')).toBe(true)
    expect(controller.getMarkdown()).toBe('**hello**')
    expect(controller.execCommand('undo')).toBe(true)
    expect(controller.getMarkdown()).toBe('hello')
    expect(controller.execCommand('redo')).toBe(true)
    expect(controller.getMarkdown()).toBe('**hello**')
    expect(controller.execCommand('heading', { level: 0 })).toBe(false)
  })

  it('任务复选框有焦点时拒绝正文命令', () => {
    const markdown = '- [ ] Task'
    const { controller, editor } = controllerFixture(markdown)
    const checkbox = editor.querySelector<HTMLInputElement>('input[type="checkbox"]')!
    checkbox.focus()

    expect(controller.execCommand('horizontalRule')).toBe(false)
    expect(controller.getMarkdown()).toBe(markdown)
    expect(document.activeElement).toBe(checkbox)
  })

  it('确认保存保留撤销历史，后续输入和撤销按保存版本标脏', () => {
    const { controller, events } = controllerFixture('hello')
    const eventsBeforeEditing = events.length
    controller.editor.commands.setTextSelection({ from: 1, to: 6 })
    controller.execCommand('bold')
    const saved = controller.getMarkdown()
    expect(controller.markSaved(saved, controller.getState().docVersion)).toBe(true)
    expect(controller.getState().dirty).toBe(false)
    controller.execCommand('undo')
    expect(controller.getMarkdown()).toBe('hello')
    expect(controller.getState().dirty).toBe(true)
    controller.execCommand('redo')
    expect(controller.getMarkdown()).toBe(saved)
    expect(controller.getState().dirty).toBe(false)
    expect(events.slice(eventsBeforeEditing).filter(event => event.type === 'contentChanged').map(event => event.payload.dirty))
      .toEqual([true, true, false])
  })

  it('保存确认保留选区书签，真实编辑使书签失效', () => {
    const { controller, events } = controllerFixture('hello')
    appendToFirstTextblock(controller, '!')
    controller.editor.commands.setTextSelection({ from: 1, to: 6 })
    const bookmark = controller.captureSelectionBookmark()
    const count = events.filter(event => event.type === 'contentChanged').length
    expect(controller.markSaved(controller.getMarkdown(), 1)).toBe(true)
    expect(controller.captureSelectionBookmark()).toEqual(bookmark)
    expect(events.filter(event => event.type === 'contentChanged')).toHaveLength(count)
    expect(controller.applyAtBookmark(bookmark, { type: 'insertText', text: 'Hi' })).toBe(true)
    expect(controller.getMarkdown()).toBe('Hi!')
    expect(controller.applyAtBookmark(bookmark, { type: 'insertText', text: 'Ignored' })).toBe(false)
  })

  it('确认较早的保存时发布当前草稿，保留正文修订号', () => {
    const { controller, events } = controllerFixture('original')
    appendToFirstTextblock(controller, ' edited')
    const saved = controller.getMarkdown()
    controller.execCommand('undo')
    const { contentRevision } = controller.captureSelectionBookmark()
    expect(controller.markSaved(saved, 1)).toBe(true)
    expect(controller.getState().dirty).toBe(true)
    expect(controller.captureSelectionBookmark().contentRevision).toBe(contentRevision)
    expect(events.at(-1)).toEqual({
      type: 'saveConfirmed', payload: { docVersion: 1, dirty: true, markdown: 'original' },
    })
  })

  it('文档切换后拒绝旧版本的保存回执', () => {
    const { controller, events } = controllerFixture('first', { docVersion: 11 })
    appendToFirstTextblock(controller, ' changed')
    const previousSave = controller.getMarkdown()
    controller.loadDocument({ markdown: 'second', docVersion: 12 })
    appendToFirstTextblock(controller, ' unsaved')
    const eventCount = events.length
    expect(controller.markSaved(previousSave, 11)).toBe(false)
    expect(controller.getState()).toMatchObject({ docVersion: 12, dirty: true })
    expect(controller.getMarkdown()).toBe('second unsaved')
    expect(events).toHaveLength(eventCount)
  })

  it('列表命令切换三种列表', () => {
    const { controller } = controllerFixture('body')
    for (const target of ['bulletList', 'orderedList', 'taskList'] as const) {
      expect(controller.execCommand(target)).toBe(true)
      expect(controller.editor.state.doc.firstChild?.type.name).toBe(target)
    }
  })

  it('退出源码模式保留只改过的 frontmatter 和原始正文', () => {
    const { controller, source } = controllerFixture('---\ntitle: Before\n---\n\n# A\n\n* item\n')
    controller.setMode('source')
    source.value = source.value.replace('Before', 'After')
    source.dispatchEvent(new Event('input'))
    const edited = controller.getMarkdown()
    controller.setMode('readonly')
    expect(controller.getState().dirty).toBe(true)
    expect(controller.getMarkdown()).toBe(edited)
    expect(edited).toContain('* item')
  })

  it('源码模式查找和大纲跟随同一份文本', () => {
    const { controller, source } = controllerFixture('# One\n\nOne two\n')
    controller.setMode('source')
    source.value += '\n## Two\n'
    source.dispatchEvent(new Event('input'))
    expect(controller.getOutline().items.map(item => item.text)).toEqual(['One', 'Two'])
    expect(controller.scrollToHeading(1)).toBe(true)
    expect(source.selectionStart).toBe(source.value.indexOf('## Two'))
    expect(controller.find('one', { beginsWith: true })).toEqual({ activeIndex: 0, total: 2 })
    expect(controller.findPrev()).toEqual({ activeIndex: 1, total: 2 })
    expect(controller.clearFind()).toEqual({ activeIndex: -1, total: 0 })
  })
})

describe('滚动激活章节', () => {
  let nextFrame = 0
  let frames = new Map<number, FrameRequestCallback>()

  beforeEach(() => {
    vi.useFakeTimers()
    frames = new Map()
    vi.spyOn(globalThis, 'requestAnimationFrame').mockImplementation(callback => {
      nextFrame += 1
      frames.set(nextFrame, callback)
      return nextFrame
    })
    vi.spyOn(globalThis, 'cancelAnimationFrame').mockImplementation(handle => {
      frames.delete(handle)
    })
  })

  afterEach(() => {
    vi.useRealTimers()
  })

  function flushFrames(): void {
    const pending = Array.from(frames.values())
    frames.clear()
    for (const callback of pending) callback(performance.now())
  }

  function activePayloads(events: NativeEvent[]) {
    return events.flatMap(event => event.type === 'activeHeadingChanged' ? [event.payload] : [])
  }

  function setHeadingTops(editor: HTMLElement, tops: number[]): void {
    const rows = editor.querySelectorAll<HTMLElement>('.tiptap :is(h1, h2, h3, h4, h5, h6)')
    expect(rows).toHaveLength(tops.length)
    rows.forEach((row, index) => {
      Object.defineProperty(row, 'getBoundingClientRect', {
        configurable: true,
        value: () => new DOMRect(0, tops[index], 0, 40),
      })
    })
  }

  function scrollAndFlush(target: Window | HTMLElement = window): void {
    target.dispatchEvent(new Event('scroll'))
    flushFrames()
  }

  it.each(['wysiwyg', 'readonly'] as const)('%s 上一项和下一项按标题位置导航', mode => {
    const { controller, editor } = controllerFixture('# One\n\n## Two\n\n# One', { mode })
    setHeadingTops(editor, [-100, 32, 200])
    const rows = editor.querySelectorAll('h1, h2')
    const scrolls = Array.from(rows, row => {
      const scroll = vi.fn()
      Object.defineProperty(row, 'scrollIntoView', { value: scroll })
      return scroll
    })
    expect(controller.moveHeading(false)).toBe(true)
    expect(controller.getActiveHeading()).toBe(2)
    expect(scrolls[2]).toHaveBeenCalledOnce()
    expect(controller.moveHeading(true)).toBe(true)
    expect(controller.getActiveHeading()).toBe(0)
    expect(scrolls[0]).toHaveBeenCalledOnce()
    expect(scrolls[1]).not.toHaveBeenCalled()

    setHeadingTops(editor, [-200, -100, 32])
    expect(controller.moveHeading(false)).toBe(false)
    setHeadingTops(editor, [32, 100, 200])
    expect(controller.moveHeading(true)).toBe(false)
  })

  it('源码模式从可见行导航并定位到标题开头', () => {
    const markdown = '# One\n\n## Two\n\n# One'
    const { controller, source } = controllerFixture(markdown, { mode: 'source' })
    source.style.lineHeight = '24px'
    expect(controller.moveHeading(true)).toBe(false)
    expect(controller.moveHeading(false)).toBe(true)
    expect(source.selectionStart).toBe(markdown.indexOf('## Two'))
    expect(source.scrollTop).toBe(48)
    expect(controller.getActiveHeading()).toBe(1)
    expect(controller.moveHeading(true)).toBe(true)
    expect(source.selectionStart).toBe(0)
    expect(source.scrollTop).toBe(0)
    expect(controller.getActiveHeading()).toBe(0)
  })

  it('按视口锚点切换并合并高频滚动，只在索引变化时上报', () => {
    const { controller, editor, events } = controllerFixture(
      '前言\n\n# One\n\n## Two\n\n### Three', { docVersion: 42 },
    )
    flushFrames()

    setHeadingTops(editor, [100, 200, 300])
    scrollAndFlush()
    expect(activePayloads(events).at(-1)).toEqual({ docVersion: 42, index: -1 })

    setHeadingTops(editor, [-100, 50, 200])
    scrollAndFlush()
    expect(activePayloads(events).at(-1)).toEqual({ docVersion: 42, index: 0 })

    setHeadingTops(editor, [-300, -140, -20])
    window.dispatchEvent(new Event('scroll'))
    window.dispatchEvent(new Event('scroll'))
    window.dispatchEvent(new Event('scroll'))
    flushFrames()
    expect(activePayloads(events).at(-1)).toEqual({ docVersion: 42, index: 2 })
    const count = activePayloads(events).length
    scrollAndFlush()
    scrollAndFlush()
    expect(activePayloads(events)).toHaveLength(count)
    expect(controller.getActiveHeading()).toBe(2)
  })

  it('综合 zoom 锚点，并能处理非单调标题位置', () => {
    const { controller, editor, events } = controllerFixture('# One\n\n## Two\n\n### Three')
    flushFrames()
    setHeadingTops(editor, [-100, 50, 200])
    scrollAndFlush()
    expect(controller.getActiveHeading()).toBe(0)

    controller.setZoom(2)
    flushFrames()
    expect(controller.getActiveHeading()).toBe(1)
    expect(activePayloads(events).at(-1)?.index).toBe(1)

    controller.setZoom(1)
    setHeadingTops(editor, [20, -50, 100])
    scrollAndFlush()
    expect(controller.getActiveHeading()).toBe(1)
  })

  it('点击跳转立即高亮，守卫期间不回跳，结束后按真实位置同步', () => {
    const { controller, editor, events } = controllerFixture('# One\n\n## Two\n\n### Three')
    flushFrames()
    setHeadingTops(editor, [0, 200, 400])
    scrollAndFlush()
    expect(controller.getActiveHeading()).toBe(0)

    expect(controller.scrollToHeading(1)).toBe(true)
    expect(controller.getActiveHeading()).toBe(1)
    expect(activePayloads(events).at(-1)?.index).toBe(1)
    const count = activePayloads(events).length
    expect(controller.scrollToHeading(1)).toBe(true)
    expect(activePayloads(events)).toHaveLength(count)

    window.dispatchEvent(new Event('scroll'))
    flushFrames()
    expect(activePayloads(events)).toHaveLength(count)
    expect(controller.getActiveHeading()).toBe(1)
    vi.advanceTimersByTime(1199)
    flushFrames()
    expect(activePayloads(events)).toHaveLength(count)
    vi.advanceTimersByTime(1)
    flushFrames()
    expect(activePayloads(events).at(-1)?.index).toBe(0)
  })

  it('用户滚轮与键盘可提前解除跳转守卫', () => {
    const { controller, editor, events } = controllerFixture('# One\n\n## Two')
    flushFrames()
    setHeadingTops(editor, [0, 200])
    scrollAndFlush()
    controller.scrollToHeading(1)
    let count = activePayloads(events).length
    window.dispatchEvent(new WheelEvent('wheel'))
    flushFrames()
    expect(activePayloads(events)).toHaveLength(count + 1)
    expect(activePayloads(events).at(-1)?.index).toBe(0)

    controller.scrollToHeading(1)
    count = activePayloads(events).length
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'PageDown' }))
    flushFrames()
    expect(activePayloads(events)).toHaveLength(count + 1)
    expect(activePayloads(events).at(-1)?.index).toBe(0)
  })

  it('文档重载复位去重状态，迟到帧只携带新版本', () => {
    const { controller, editor, events } = controllerFixture('# Old\n\n## Older', { docVersion: 7 })
    flushFrames()
    setHeadingTops(editor, [0, 200])
    scrollAndFlush()
    expect(activePayloads(events).at(-1)).toEqual({ docVersion: 7, index: 0 })

    setHeadingTops(editor, [100, 200])
    window.dispatchEvent(new Event('scroll'))
    controller.loadDocument({ markdown: '# New\n\n## Next', docVersion: 8 })
    setHeadingTops(editor, [0, 200])
    flushFrames()
    expect(activePayloads(events).at(-1)).toEqual({ docVersion: 8, index: 0 })
    expect(activePayloads(events).filter(payload => payload.docVersion === 7 && payload.index === -1)).toHaveLength(0)
  })

  it('源码模式按标题行同步，无标题时安全清空', () => {
    const { controller, source, events } = controllerFixture(
      '# One\n\ntext\n\n## Two\n\ntext', { docVersion: 17, mode: 'source' },
    )
    flushFrames()
    expect(controller.getActiveHeading()).toBe(0)

    source.scrollTop = 4 * 24
    scrollAndFlush(source)
    expect(controller.getActiveHeading()).toBe(1)
    expect(activePayloads(events).at(-1)).toEqual({ docVersion: 17, index: 1 })

    source.value = 'plain\ntext'
    source.dispatchEvent(new Event('input'))
    source.scrollTop = 0
    flushFrames()
    expect(controller.getActiveHeading()).toBe(-1)
    expect(activePayloads(events).at(-1)).toEqual({ docVersion: 17, index: -1 })
  })

  it.each(['wysiwyg', 'readonly', 'source'] as const)('%s 仅在可滚动且到达底部时提前高亮末标题', mode => {
    const { controller, editor, source, events } = controllerFixture('# One\n\n## Two\n\nText', { mode })
    const scroller = mode === 'source' ? source : document.scrollingElement ?? document.documentElement
    const target = mode === 'source' ? source : window
    const originalScrollY = Object.getOwnPropertyDescriptor(window, 'scrollY')!
    onTestFinished(() => { Object.defineProperty(window, 'scrollY', originalScrollY) })
    const setTop = (top: number) => {
      if (mode === 'source') source.scrollTop = top
      else Object.defineProperty(window, 'scrollY', { value: top })
      scrollAndFlush(target)
    }
    source.style.lineHeight = '24px'
    setHeadingTops(editor, [-20, 80])
    vi.spyOn(scroller, 'clientHeight', 'get').mockReturnValue(600)
    const scrollHeight = vi.spyOn(scroller, 'scrollHeight', 'get').mockReturnValue(600)

    setTop(0)
    expect(controller.getActiveHeading()).toBe(0)
    scrollHeight.mockReturnValue(620)
    setTop(18)
    expect(controller.getActiveHeading()).toBe(0)
    setTop(19.5)
    expect(controller.getActiveHeading()).toBe(1)
    expect(activePayloads(events).at(-1)).toEqual({ docVersion: 1, index: 1 })
  })

  it('源码标题与行号按文本快照缓存，滚动不重复词法解析', () => {
    const { controller, source } = controllerFixture(
      '# One\n\ntext\n\n## Two\n\ntext', { docVersion: 17, mode: 'source' },
    )
    const marked = controller.editor.markdown?.instance
    if (!marked) throw new Error('Markdown lexer is unavailable')
    const lexer = vi.spyOn(marked, 'lexer')
    const walkTokens = vi.spyOn(marked, 'walkTokens')

    controller.getOutline()
    controller.getActiveHeading()
    controller.scrollToHeading(1)
    source.scrollTop = 4 * 24
    scrollAndFlush(source)
    source.scrollTop = 0
    scrollAndFlush(source)
    expect(lexer).not.toHaveBeenCalled()
    expect(walkTokens).not.toHaveBeenCalled()

    source.value += '\n\n## Three\n\ntext'
    source.dispatchEvent(new Event('input'))
    expect(lexer).toHaveBeenCalledTimes(1)
    expect(walkTokens).toHaveBeenCalled()
    expect(controller.getOutline().items.map(item => item.text)).toEqual(['One', 'Two', 'Three'])
    window.dispatchEvent(new WheelEvent('wheel'))
    source.scrollTop = 8 * 24
    scrollAndFlush(source)
    expect(controller.getActiveHeading()).toBe(2)
    expect(lexer).toHaveBeenCalledTimes(1)

    walkTokens.mockClear()
    controller.loadDocument({ markdown: source.value, docVersion: 18, mode: 'source' })
    expect(walkTokens).toHaveBeenCalled()
    const reloadWalks = walkTokens.mock.calls.length
    controller.getOutline()
    controller.getActiveHeading()
    source.dispatchEvent(new Event('scroll'))
    flushFrames()
    expect(walkTokens).toHaveBeenCalledTimes(reloadWalks)
  })

  it('空文档与无标题文档都返回 -1', () => {
    const { controller, events } = controllerFixture(null)
    expect(controller.getActiveHeading()).toBe(-1)
    controller.loadDocument({ markdown: '只有正文', docVersion: 3 })
    flushFrames()
    expect(controller.getActiveHeading()).toBe(-1)
    expect(activePayloads(events).at(-1)).toEqual({ docVersion: 3, index: -1 })
  })
})

describe('源码字节保真', () => {
  it.each([
    ['abc', 'abc\n', 'abc\n'],
    ['abc\n', 'abc', 'abc'],
    ['a\r\nb\nc', 'a\nb\nC', 'a\r\nb\nC'],
  ])('保留源码输入的末尾换行和未编辑的原始换行 %j', (markdown, value, expected) => {
    const { controller, source } = controllerFixture(markdown, { mode: 'source' })
    source.value = value
    source.dispatchEvent(new Event('input'))
    expect(controller.getState().dirty).toBe(true)
    expect(controller.getMarkdown()).toBe(expected)
    controller.setMode('wysiwyg')
    expect(controller.getMarkdown()).toBe(expected)
  })
})

it('源码退格删除相邻换行中的第一个时保留第二个原始换行', () => {
  const { controller, source } = controllerFixture('a\r\n\nb', { mode: 'source' })
  source.setSelectionRange(2, 2)
  source.dispatchEvent(new InputEvent('beforeinput', { inputType: 'deleteContentBackward' }))
  source.value = 'a\nb'
  source.dispatchEvent(new InputEvent('input', { inputType: 'deleteContentBackward' }))
  expect(controller.getMarkdown()).toBe('a\nb')
})

describe('正文快照', () => {
  it('每个富文本修订只导出一次 Markdown，保存回执沿用该快照', () => {
    const { controller, events } = controllerFixture('A paragraph')
    const serialize = vi.spyOn(MarkdownSource.prototype, 'serialize')
    const parse = vi.spyOn(frontmatterEnvelope, 'parseMarkdownEnvelope')
    onTestFinished(() => {
      serialize.mockRestore()
      parse.mockRestore()
    })

    appendToFirstTextblock(controller, '!')
    const markdown = controller.getMarkdown()
    expect(controller.getMarkdown()).toBe(markdown)
    expect(controller.markSaved(markdown, 1)).toBe(true)
    expect(controller.getMarkdown()).toBe(markdown)
    for (let i = 0; i < 2; i += 1) {
      controller.setMode('source')
      expect(controller.getMarkdown()).toBe(markdown)
      controller.setMode('wysiwyg')
      expect(controller.getMarkdown()).toBe(markdown)
    }
    expect(serialize).toHaveBeenCalledTimes(1)
    expect(parse).toHaveBeenCalledTimes(1)
    expect(events.filter(event => event.type === 'contentChanged').map(event => event.payload.markdown)).toEqual([markdown])
    appendToFirstTextblock(controller, '?')
    expect(controller.getMarkdown()).toBe('A paragraph!?')
    expect(serialize).toHaveBeenCalledTimes(2)
  })

  it('源码输入、读取目录和退出源码复用同一份 envelope', () => {
    const { controller, source } = controllerFixture('---\ntitle: Before\n---\n# Heading', { mode: 'source' })
    const parse = vi.spyOn(frontmatterEnvelope, 'parseMarkdownEnvelope')
    onTestFinished(() => parse.mockRestore())

    source.value = source.value.replace('Before', 'After')
    source.dispatchEvent(new InputEvent('input'))
    expect(controller.getOutline().items[0]?.text).toBe('Heading')
    expect(controller.getMarkdown()).toBe(source.value)
    controller.setMode('wysiwyg')
    expect(controller.getDocumentDetails().frontmatter?.entries).toEqual([{ key: 'title', value: 'After' }])
    expect(parse).toHaveBeenCalledTimes(1)
  })

  it.each(['wysiwyg', 'source'] as const)('仅在目录条目变化时通知原生（%s）', mode => {
    const { controller, source, events } = controllerFixture('# Heading\n\nParagraph', { mode })
    const outlines = () => events.filter(event => event.type === 'outlineChanged')
    const input = (value: string) => {
      source.value = value
      source.dispatchEvent(new InputEvent('input'))
    }
    expect(outlines()).toHaveLength(1)
    if (mode === 'source') input('# Heading\n\nParagraph!')
    else appendToLastTextblock(controller, '!')
    expect(outlines()).toHaveLength(1)
    if (mode === 'source') input('# Heading?\n\nParagraph!')
    else appendToFirstTextblock(controller, '?')
    expect(outlines()).toHaveLength(2)
    expect(outlines().at(-1)?.payload.items[0]?.text).toBe('Heading?')
  })
})

describe('查找结果同步', () => {
  it.each(['wysiwyg', 'source'] as const)('正文编辑后发布带版本和查询 ID 的结果（%s）', mode => {
    const { controller, source, events } = controllerFixture('needle', { mode, docVersion: 28 })
    const results = () => events.filter(event => event.type === 'findResultChanged').map(event => event.payload)
    const edit = (value: string) => {
      if (mode === 'wysiwyg') controller.editor.commands.setContent(value)
      else {
        source.value = value
        source.dispatchEvent(new InputEvent('input'))
      }
    }
    controller.find('needle', {}, 3)
    edit('needle remains')
    expect(results()).toEqual([{ docVersion: 28, queryId: 3, total: 1, activeIndex: 0 }])
    edit('replaced')
    expect(results().at(-1)).toEqual({ docVersion: 28, queryId: 3, total: 0, activeIndex: -1 })
    edit('needle and needle')
    controller.findNext()
    expect(results().slice(-2)).toEqual([
      { docVersion: 28, queryId: 3, total: 2, activeIndex: 0 },
      { docVersion: 28, queryId: 3, total: 2, activeIndex: 1 },
    ])
  })
})

it('光标在链接内部时原位修改整条链接，捕获不改变选区', () => {
  const { controller } = controllerFixture('[详情](note.md)')
  controller.editor.commands.setTextSelection(2)
  const selection = controller.captureLinkSelection()!
  expect(selection).toMatchObject({ href: 'note.md', text: '详情', bookmark: { from: 1, to: 3 } })
  expect(controller.editor.state.selection.from).toBe(2)
  expect(controller.applyAtBookmark(selection.bookmark, { type: 'insertLink', href: 'new.md' })).toBe(true)
  expect(controller.getMarkdown()).toBe('[详情](new.md)')
})

it.each(['', '<a href="https://example.org">https://example.org</a>'])('选文粘贴 URL 保留文字 %s', html => {
  const { controller } = controllerFixture('查看规范')
  controller.editor.commands.setTextSelection({ from: 1, to: 5 })
  controller.applyAtBookmark(controller.captureSelectionBookmark(), { type: 'paste', literal: false, text: 'https://example.org', html })
  expect(controller.getMarkdown()).toBe('[查看规范](https://example.org)')
})

it('resolves GitHub and legacy anchors across repeated sections and numeric suffixes', () => {
  const markdown = '# Parent\n\n## Release\n\n## Release\n\n# Parent\n\n## Release-1\n\n## 标题！\n\n## 标题？\n\n## A_B  C'
  const { controller } = controllerFixture(markdown)
  for (const mode of ['readonly', 'source', 'wysiwyg'] as const) {
    controller.setMode(mode)
    expect(controller.getOutline().items.map(item => item.anchor)).toEqual([
      'parent', 'release', 'release-1', 'parent-1', 'release-1-1', '标题', '标题-1', 'a_b--c',
    ])
    expect(controller.headingIndex('release-1')).toBe(2)
    expect(controller.headingIndex('heading-release-2')).toBe(2)
    expect(controller.headingIndex('heading-release-1')).toBe(4)
    expect(controller.getMarkdown()).toBe(markdown)
  }
})

it('local link suggestions share heading anchors without loading the target into the editor', () => {
  const { controller } = controllerFixture('draft')
  const headings = controller.linkHeadings('---\na: b\n---\n## Release\n\n## Release')
  expect(headings.map(heading => heading.anchor)).toEqual(['release', 'release-1'])
  expect(controller.getMarkdown()).toBe('draft')
})

it('标题转换只操作目标顶层标题，保留行内格式并支持撤销', () => {
  const markdown = '## **Title**\n\n> ### Nested'
  const { controller, editor } = controllerFixture(markdown)
  const { docVersion, contentRevision } = controller.captureSelectionBookmark()
  const target = { kind: 'heading' as const, docVersion, contentRevision, pos: 0 }
  const body = { kind: 'heading' as const, level: 0 }
  const nested = controller.editor.state.doc.firstChild!.nodeSize + 1
  expect(controller.applyAtNodeTarget({ ...target, pos: nested }, body)).toBe(false)
  expect(controller.applyAtNodeTarget({ ...target, docVersion: 2 }, body)).toBe(false)
  controller.setMode('readonly')
  expect(controller.applyAtNodeTarget(target, body)).toBe(false)
  controller.setMode('wysiwyg')
  expect(controller.applyAtNodeTarget(target, body)).toBe(true)
  expect(controller.getMarkdown()).toBe('**Title**\n\n> ### Nested')
  expect(controller.execCommand('undo')).toBe(true)
  expect(controller.getMarkdown()).toBe(markdown)
  editor.dispatchEvent(new CompositionEvent('compositionstart'))
  expect(controller.applyAtNodeTarget({ ...target, contentRevision: controller.getDocumentDetails().contentRevision }, body)).toBe(false)
})
