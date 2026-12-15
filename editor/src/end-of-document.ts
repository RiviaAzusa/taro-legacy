import { Extension } from '@tiptap/core'
import type { Node as ProseMirrorNode } from '@tiptap/pm/model'
import { GapCursor } from '@tiptap/pm/gapcursor'
import { closeHistory } from '@tiptap/pm/history'
import { Plugin, Selection, TextSelection, type EditorState } from '@tiptap/pm/state'
import type { Mappable } from '@tiptap/pm/transform'
import { applyMarkdownTyping, typingLexer } from './markdown-typing.ts'
import { Decoration, DecorationSet, type EditorView } from '@tiptap/pm/view'

class EndOfDocumentSelection extends Selection {
  constructor(doc: ProseMirrorNode) {
    const end = doc.resolve(doc.content.size)
    super(end, end)
  }

  eq(other: Selection): boolean {
    return other instanceof EndOfDocumentSelection && other.head === this.head
  }

  map(doc: ProseMirrorNode, mapping: Mappable): Selection {
    const position = mapping.map(this.head, -1)
    if (position === doc.content.size) return new EndOfDocumentSelection(doc)
    return Selection.near(doc.resolve(position), -1)
  }

  toJSON() {
    return { type: 'taroEndOfDocument' }
  }

  static fromJSON(doc: ProseMirrorNode) {
    return new EndOfDocumentSelection(doc)
  }
}

Selection.jsonID('taroEndOfDocument', EndOfDocumentSelection)

export function focusDocumentEnd(view: EditorView, afterBlock = false): void {
  const { state } = view
  let last = state.doc.lastChild
  while (last && !last.isTextblock && !last.isAtom && last.type.name !== 'table') {
    last = last.lastChild
  }
  const selection = last?.isTextblock && !afterBlock ? Selection.atEnd(state.doc) : new EndOfDocumentSelection(state.doc)
  view.dispatch(state.tr.setSelection(selection))
  view.focus()
  placeNativeCaret(view)
}

function placeNativeCaret(view: EditorView): void {
  const caret = view.dom.querySelector('.taro-end-caret > span')?.firstChild
  // WebKit needs a native DOM insertion point to start text input and composition.
  if (caret) view.dom.ownerDocument.getSelection()?.collapse(caret, 1)
}

function appendParagraph(state: EditorState, text?: string) {
  const { doc, schema } = state
  const end = doc.content.size
  const paragraph = schema.nodes.paragraph!.create(null, text ? schema.text(text) : undefined)
  const tr = closeHistory(state.tr).insert(end, paragraph)
  return tr.setSelection(TextSelection.create(tr.doc, end + 1 + (text?.length ?? 0))).scrollIntoView()
}

export function isVirtualEnd(view: EditorView): boolean {
  return view.editable && view.state.selection instanceof EndOfDocumentSelection
}

export const EndOfDocument = Extension.create({
  name: 'endOfDocument',
  priority: 1100,

  addStorage() {
    return { compositionStart: null as ProseMirrorNode | null }
  },

  dispatchTransaction({ transaction, next }) {
    if (this.storage.compositionStart && transaction.getMeta('composition') != null) {
      transaction.setMeta('addToHistory', false)
    }
    next(transaction)
  },

  addProseMirrorPlugins() {
    const storage = this.storage
    const lex = typingLexer(this.editor)
    const commitText = (state: EditorState, text: string) => {
      const tr = appendParagraph(state, text)
      applyMarkdownTyping(tr, { from: state.doc.content.size + 1, to: tr.selection.head }, lex)
      return tr
    }
    return [new Plugin({
      appendTransaction: (_, __, state) => {
        if (!this.editor.isEditable || !(state.selection instanceof GapCursor) ||
            state.selection.head !== state.doc.content.size) return null
        const view = this.editor.view
        const scroller = view.dom.ownerDocument.scrollingElement
        const atBottom = scroller && scroller.scrollTop > 0 &&
          scroller.scrollTop + scroller.clientHeight >= scroller.scrollHeight - 1
        queueMicrotask(() => {
          if (view.isDestroyed || !isVirtualEnd(view)) return
          if (view.hasFocus()) placeNativeCaret(view)
          if (atBottom) scroller.scrollTop = scroller.scrollHeight
        })
        return state.tr.setSelection(new EndOfDocumentSelection(state.doc))
      },
      props: {
        decorations(state) {
          if (!(state.selection instanceof EndOfDocumentSelection)) return null
          return DecorationSet.create(state.doc, [Decoration.widget(state.doc.content.size, view => {
            const { ownerDocument } = view.dom
            const caret = ownerDocument.createElement('p')
            const anchor = ownerDocument.createElement('span')
            caret.className = 'taro-end-caret'
            caret.setAttribute('aria-hidden', 'true')
            anchor.textContent = '\u200b'
            caret.append(anchor)
            return caret
          }, { key: 'taro-end-caret', raw: true, ignoreSelection: true })])
        },
        handleKeyDown(view, event) {
          if (!isVirtualEnd(view) || view.composing || event.metaKey || event.ctrlKey || event.altKey) {
            return false
          }
          if (event.key === 'Enter') {
            view.dispatch(appendParagraph(view.state))
            return true
          }
          if (event.key === 'Backspace' || event.key === 'ArrowUp' || event.key === 'ArrowLeft') {
            const { state } = view
            const end = state.doc.resolve(state.doc.content.size)
            const selection = Selection.findFrom(end, -1, true) ?? Selection.atEnd(state.doc)
            view.dispatch(state.tr.setSelection(selection).scrollIntoView())
            return true
          }
          return false
        },
        handleTextInput(view, _from, _to, text) {
          if (!isVirtualEnd(view) || !text) return false
          view.dispatch(commitText(view.state, text))
          return true
        },
        handlePaste(view, _event, slice) {
          if (!isVirtualEnd(view) || !slice.size) return false
          const tr = appendParagraph(view.state).replaceSelection(slice)
          view.dispatch(tr.setMeta('paste', true).setMeta('uiEvent', 'paste'))
          return true
        },
        handleDOMEvents: {
          beforeinput(view, event) {
            if (!isVirtualEnd(view) || view.composing || !event.inputType.startsWith('insert')) return false
            if (!event.cancelable) {
              view.dispatch(appendParagraph(view.state))
              return false
            }
            event.preventDefault()
            const text = event.data ?? event.dataTransfer?.getData('text/plain')
            if (text || event.inputType === 'insertParagraph' || event.inputType === 'insertLineBreak') {
              view.dispatch(event.inputType === 'insertText' && text
                ? commitText(view.state, text) : appendParagraph(view.state, text))
            }
            return true
          },
          compositionstart(view) {
            if (!isVirtualEnd(view)) return false
            // handleDOMEvents runs before ProseMirror sets view.composing, so the
            // native selection moves into the paragraph before WebKit inserts marked text.
            storage.compositionStart = view.state.doc
            view.dispatch(appendParagraph(view.state).setMeta('addToHistory', false))
            return false
          },
          compositionend(view, event) {
            const original = storage.compositionStart
            if (!original) return false
            // ProseMirror queues its final DOM flush after this handler returns.
            queueMicrotask(() => queueMicrotask(() => {
              if (view.isDestroyed || storage.compositionStart !== original) return
              storage.compositionStart = null

              const { state } = view
              const start = original.content.size
              const paragraph = state.doc.lastChild
              if (!paragraph || paragraph.type !== state.schema.nodes.paragraph ||
                  state.doc.content.size - paragraph.nodeSize !== start ||
                  !state.doc.cut(0, start).eq(original)) return

              const reset = state.tr.delete(start, state.doc.content.size)
                .setMeta('addToHistory', false)
                .setMeta('preventUpdate', paragraph.content.size > 0)
              const atParagraph = state.selection.from > start
              if (atParagraph) reset.setSelection(new EndOfDocumentSelection(reset.doc))
              view.dispatch(reset)

              if (paragraph.content.size > 0) {
                // Record the committed paragraph as one undo event. Preedit and
                // cancellation are transient, so neither creates undo entries.
                const tr = closeHistory(view.state.tr).insert(start, paragraph)
                tr.setSelection(Selection.fromJSON(tr.doc, state.selection.toJSON()))
                if (atParagraph && paragraph.textContent === event.data) {
                  applyMarkdownTyping(tr, { from: start + 1, to: start + 1 + event.data.length }, lex)
                }
                view.dispatch(tr)
              } else if (atParagraph && view.hasFocus()) {
                placeNativeCaret(view)
              }
            }))
            return false
          },
        },
      },
    })]
  },
})
