import type { Editor } from '@tiptap/core'
import { TextSelection } from '@tiptap/pm/state'
import type { EditorMenuContext, SelectionBookmark } from './bridge/protocol.ts'
import { mermaidFence } from './mermaid/fence.ts'

function localPath(value: string): string | null {
  if (!value || /^(?:[a-z][a-z0-9+.-]*:|\/\/|#)/i.test(value)) return null
  try {
    const url = new URL(value, 'md-asset:///')
    return url.host ? null : decodeURIComponent(url.pathname)
  } catch {
    return null
  }
}

export function menuContext(editor: Editor, source: HTMLTextAreaElement, bookmark: SelectionBookmark,
  event: MouseEvent): EditorMenuContext {
  const { mode, docVersion, contentRevision } = bookmark
  const context: EditorMenuContext = { mode, docVersion, bookmark, hit: 'canvas', selectionText: '' }
  if (mode === 'source') {
    context.selectionText = source.value.slice(bookmark.from, bookmark.to)
    context.markdown = context.selectionText
    return context
  }
  const { view, state } = editor
  const element = event.target instanceof Element ? event.target : null
  const point = typeof document.elementFromPoint === 'function'
    ? view.posAtCoords({ left: event.clientX, top: event.clientY })?.pos : undefined
  const cell = element?.closest('th, td')
  if (point != null && (point < bookmark.from || point > bookmark.to || bookmark.from === bookmark.to)) {
    bookmark.from = bookmark.to = point
  }
  const block = element?.closest('.mermaid-block') ?? element?.closest('.image-block, pre')
  if (block?.parentNode && view.dom.contains(block)) {
    const offset = Array.prototype.indexOf.call(block.parentNode.childNodes, block)
    const pos = view.posAtDOM(block.parentNode, offset)
    const node = state.doc.nodeAt(pos)
    const target = { pos, docVersion, contentRevision }
    if (node?.type.name === 'image') {
      return { ...context, hit: 'image', src: node.attrs.src, localImage: localPath(node.attrs.src) !== null,
        target: { ...target, kind: 'image' } }
    }
    if (node?.type.name === 'codeBlock') {
      if (bookmark.from < bookmark.to && bookmark.from < pos + node.nodeSize && bookmark.to > pos) {
        context.selectionText = state.doc.textBetween(bookmark.from, bookmark.to, '\n')
      }
      return { ...context, hit: 'codeBlock', text: node.textContent, language: node.attrs.language ?? '',
        wrapping: block.hasAttribute('data-code-wrap'), target: { ...target, kind: 'codeBlock' } }
    }
    const fence = block.matches('.mermaid-block') && mermaidFence(node?.attrs.raw)
    if (fence) {
      const preview = block.querySelector('.mermaid-preview')
      const selection = window.getSelection()
      if (mode === 'readonly' && selection && preview?.contains(selection.anchorNode) && preview.contains(selection.focusNode)) {
        context.selectionText = selection.toString()
      }
      return { ...context, hit: 'mermaid', text: fence.source, target: { ...target, kind: 'mermaid' } }
    }
  }

  if (cell && view.dom.contains(cell) && mode === 'wysiwyg' && bookmark.from === bookmark.to) {
    context.hit = 'table'
    const start = view.posAtDOM(cell, 0)
    const end = view.posAtDOM(cell, cell.childNodes.length)
    if (bookmark.from <= start || bookmark.to >= end) {
      bookmark.from = bookmark.to = point && point > start && point < end ? point : start + 1
    }
    if (bookmark.from === bookmark.to) {
      context.cellBookmark = { ...bookmark, from: start + 1, to: end - 1 }
      const content = state.doc.nodeAt(start)
      if (content) context.markdown = editor.markdown!.serialize(content.toJSON())
    }
  }

  const anchor = element?.closest('a[href]')
  if (anchor && view.dom.contains(anchor)) {
    const from = view.posAtDOM(anchor, 0)
    const to = view.posAtDOM(anchor, anchor.childNodes.length)
    if (bookmark.from === bookmark.to || (bookmark.from >= from && bookmark.to <= to)) {
      context.href = anchor.getAttribute('href') ?? ''
      context.resolvedHref = (anchor as HTMLAnchorElement).href
      context.localMarkdown = /\.(?:md|markdown|mdown|mkdn|mkd|mdx)$/i.test(localPath(context.href) ?? '')
    }
    if (bookmark.from === bookmark.to) {
      context.hit = 'link'
      bookmark.from = from
      bookmark.to = to
      return context
    }
  }
  if (bookmark.from < bookmark.to) {
    const selection = TextSelection.between(state.doc.resolve(bookmark.from), state.doc.resolve(bookmark.to))
    context.selectionText = state.doc.textBetween(selection.from, selection.to, '\n')
    context.markdown = view.serializeForClipboard(selection.content()).text
  }
  return context
}
