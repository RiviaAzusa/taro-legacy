import { undoDepth } from '@tiptap/pm/history'
import { TextSelection } from '@tiptap/pm/state'
import { expect, it } from 'vitest'
import { appendToFirstTextblock, controllerFixture } from './helpers.ts'

it('正文折叠仅按顶层标题计数，去除过期键并独立于编辑历史', () => {
  const markdown = '\uFEFF# A\r\n\r\n> # A\r\n\r\n# A\r\n\r\nbody\r\n\r\n# Empty\r\n'
  const { controller, editor, events } = controllerFixture(null)
  controller.loadDocument({ markdown, docVersion: 12, mode: 'readonly', foldedHeadings: [
    'L1:A#1', 'L1:Empty#0', 'L1:A#2',
  ] })
  expect(controller.getFoldedHeadings()).toEqual(['L1:A#1'])
  expect(editor.querySelector('blockquote .fold-chevron')).toBeNull()
  expect(editor.querySelector('.taro-heading-folded-content')?.textContent).toBe('body')
  controller.setMode('wysiwyg')
  controller.setFoldedHeadings(['L1:A#0'])
  expect(events.filter(event => event.type === 'foldedHeadingsChanged').at(-1)?.payload)
    .toEqual({ docVersion: 12, keys: ['L1:A#0'] })
  expect(undoDepth(controller.editor.state)).toBe(0)
  expect(controller.getMarkdown()).toBe(markdown)
  expect(controller.getState().dirty).toBe(false)
  appendToFirstTextblock(controller, 'B')
  expect(controller.getFoldedHeadings()).toEqual(['L1:AB#0'])
  expect(events.filter(event => event.type === 'foldedHeadingsChanged').at(-1)?.payload)
    .toEqual({ docVersion: 12, keys: ['L1:AB#0'] })
})

it('折叠区的插入点随移动方向落到可见标题', () => {
  const { controller } = controllerFixture('# First\n\nbody\n\n# Last')
  const { view } = controller.editor
  controller.setFoldedHeadings(['L1:First#0'])
  const move = () => view.dispatch(view.state.tr.setSelection(TextSelection.create(view.state.doc, 9)))
  move()
  expect(view.state.selection.$head.parent.textContent).toBe('Last')
  move()
  expect(view.state.selection.$head.parent.textContent).toBe('First')
  expect(view.state.selection.head).toBe(6)
  expect(controller.getState().dirty).toBe(false)
})

it('查找换项时仅展开当前匹配所在的祖先', () => {
  const { controller } = controllerFixture('# A\n\nneedle\n\n# B\n\nneedle')
  controller.setFoldedHeadings(['L1:A#0', 'L1:B#0'])
  controller.find('needle')
  expect(controller.getFoldedHeadings()).toEqual(['L1:B#0'])
  controller.findNext()
  expect(controller.getFoldedHeadings()).toEqual([])
  expect(controller.getState().dirty).toBe(false)
})
