import { Extension, type Editor } from '@tiptap/core'
import { focusDocumentEnd } from './end-of-document.ts'
import { Table } from '@tiptap/extension-table'
import { GapCursor } from '@tiptap/pm/gapcursor'
import { Plugin, PluginKey, Selection, TextSelection, type EditorState } from '@tiptap/pm/state'
import { addRowAfter, cellAround, findTable, goToNextCell, isInTable, TableMap } from '@tiptap/pm/tables'
import { Decoration, DecorationSet, type EditorView } from '@tiptap/pm/view'

interface ActiveCellState {
  position: number | null
  focused: boolean
  editable: boolean
  decorations: DecorationSet
}

interface ActiveCellMeta {
  focused: boolean
  editable: boolean
}

const activeCellPluginKey = new PluginKey<ActiveCellState>('taroActiveTableCell')

function compactCellText(value: string): string {
  return value
    .replace(/[ \t]*\r?\n[ \t]*/g, '<br>')
    .replaceAll('\u001f', ' ')
    .replace(/\s+/g, ' ')
    .trim()
    .replace(/\\.|\|/g, match => match === '|' ? '\\|' : match)
}

export const MarkdownTable = Table.extend({
  addAttributes() {
    return {
      ...this.parent?.(),
      compactMarkdown: { default: false, rendered: false },
    }
  },
  renderMarkdown(node, helpers, context) {
    if (!node.attrs?.compactMarkdown) return this.parent?.(node, helpers, context) ?? ''
    const rows = (node.content ?? []).map(row => (row.content ?? []).map(cell => {
      const content = cell.content ?? []
      const raw = content.length > 1
        ? content.map(child => helpers.renderChildren(child)).join('\n')
        : helpers.renderChildren(content)
      const align = cell.attrs?.align
      return {
        text: compactCellText(raw),
        header: cell.type === 'tableHeader',
        align: align === 'left' || align === 'right' || align === 'center' ? align : null,
      }
    }))
    const columnCount = rows.reduce((count, row) => Math.max(count, row.length), 0)
    if (!columnCount) return ''
    const hasHeader = rows[0]?.some(cell => cell.header) ?? false
    const textAt = (row: number, column: number) => rows[row]?.[column]?.text ?? ''
    const renderRow = (row: number) => `| ${Array.from(
      { length: columnCount },
      (_, column) => textAt(row, column),
    ).join(' | ')} |`
    const header = hasHeader ? renderRow(0) : `| ${Array(columnCount).fill('').join(' | ')} |`
    const separator = Array.from({ length: columnCount }, (_, column) => {
      const cellAlign = rows.map(row => row[column]?.align).find(Boolean)
      return cellAlign === 'left' ? ':---'
        : cellAlign === 'right' ? '---:'
          : cellAlign === 'center' ? ':---:' : '---'
    })
    const body = rows.slice(hasHeader ? 1 : 0).map((_, index) => renderRow(index + (hasHeader ? 1 : 0)))
    return `\n${[header, `| ${separator.join(' | ')} |`, ...body].join('\n')}\n`
  },
})

function selectionCellPosition(state: EditorState): number | null {
  if (!(state.selection instanceof TextSelection)) return null
  const { $from } = state.selection
  for (let depth = $from.depth; depth > 0; depth -= 1) {
    const name = $from.node(depth).type.name
    if (name === 'tableHeader' || name === 'tableCell') return $from.before(depth)
  }
  return null
}

function activeCellDecorations(state: EditorState, position: number | null): DecorationSet {
  if (position === null) return DecorationSet.empty
  const cell = state.doc.nodeAt(position)
  if (!cell) return DecorationSet.empty
  return DecorationSet.create(state.doc, [
    Decoration.node(position, position + cell.nodeSize, { class: 'is-active-cell' }),
  ])
}

function goForward(view: EditorView): boolean {
  if (goToNextCell(1)(view.state, view.dispatch)) return true
  if (!addRowAfter(view.state, view.dispatch)) return false
  return goToNextCell(1)(view.state, view.dispatch)
}

function leaveTable(view: EditorView, direction: -1 | 1): boolean {
  const { state } = view
  const cursor = state.selection instanceof TextSelection ? state.selection.$cursor : null
  if (!cursor) return false
  const table = findTable(cursor)
  const cell = cellAround(cursor)
  if (!table || !cell?.nodeAfter) return false

  const map = TableMap.get(table.node)
  const rect = map.findCell(cell.pos - table.start)
  if (direction === 1 ? rect.bottom !== map.height : rect.top !== 0) return false
  if (!view.endOfTextblock(direction === 1 ? 'down' : 'up')) return false

  const textblockEdge = state.doc.resolve(direction === 1 ? cursor.after() : cursor.before())
  const nextInCell = Selection.findFrom(textblockEdge, direction, true)
  if (nextInCell && nextInCell.from > cell.pos && nextInCell.to < cell.pos + cell.nodeAfter.nodeSize) {
    return false
  }

  const edge = direction === 1 ? table.pos + table.node.nodeSize : table.pos
  const boundary = state.doc.resolve(edge)
  const sibling = direction === 1 ? boundary.nodeAfter : boundary.nodeBefore
  if (sibling) {
    const text = Selection.findFrom(boundary, direction, true)
    const next = text && Math.abs(text.from - edge) < sibling.nodeSize
      ? text : Selection.findFrom(boundary, direction)
    if (next) view.dispatch(state.tr.setSelection(next).scrollIntoView())
    return true
  }
  if (direction === 1 && edge === state.doc.content.size) {
    focusDocumentEnd(view)
    view.dom.querySelector('.taro-end-caret')?.scrollIntoView({ block: 'nearest' })
    return true
  }
  if (direction === 1) {
    const paragraph = state.schema.nodes.paragraph!
    const index = boundary.index()
    if (boundary.parent.canReplaceWith(index, index, paragraph)) {
      const tr = state.tr.insert(edge, paragraph.create())
      view.dispatch(tr.setSelection(TextSelection.create(tr.doc, edge + 1)).scrollIntoView())
    }
  }
  return true
}

function handleTableKeyDown(editor: Editor, view: EditorView, event: KeyboardEvent): boolean {
  if (!view.editable || view.composing || event.altKey || event.ctrlKey || event.metaKey) return false
  if (event.key === 'Backspace') {
    const { selection } = view.state
    return selection instanceof GapCursor && selection.$from.nodeBefore?.type.spec.tableRole === 'table'
  }
  if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
    if (event.shiftKey) return false
    return leaveTable(view, event.key === 'ArrowDown' ? 1 : -1)
  }
  if (event.key !== 'Tab' && event.key !== 'Enter') return false
  if (!isInTable(view.state)) return false
  if (event.key === 'Tab') {
    if (event.shiftKey) goToNextCell(-1)(view.state, view.dispatch)
    else goForward(view)
    return true
  }
  if (event.shiftKey) return editor.commands.setHardBreak()
  return goForward(view)
}

function createActiveCellPlugin(editor: Editor): Plugin<ActiveCellState> {
  const syncFocus = (view: EditorView, focused: boolean) => {
    const previous = activeCellPluginKey.getState(view.state)
    if (!previous || (previous.focused === focused && previous.editable === view.editable)) return
    view.dispatch(view.state.tr.setMeta(activeCellPluginKey, {
      focused,
      editable: view.editable,
    } satisfies ActiveCellMeta))
  }

  return new Plugin<ActiveCellState>({
    key: activeCellPluginKey,
    state: {
      init: () => ({
        position: null,
        focused: false,
        editable: editor.isEditable,
        decorations: DecorationSet.empty,
      }),
      apply: (transaction, previous, _oldState, state) => {
        const meta = transaction.getMeta(activeCellPluginKey) as ActiveCellMeta | undefined
        if (!meta && (editor.view.composing || transaction.getMeta('composition') != null)) {
          return previous
        }
        const focused = meta?.focused ?? previous.focused
        const editable = meta?.editable ?? previous.editable
        const position = focused && editable ? selectionCellPosition(state) : null
        if (position === previous.position && focused === previous.focused && editable === previous.editable) {
          return previous
        }
        return {
          position,
          focused,
          editable,
          decorations: activeCellDecorations(state, position),
        }
      },
    },
    props: {
      decorations: state => activeCellPluginKey.getState(state)?.decorations ?? DecorationSet.empty,
      handleKeyDown: (view, event) => handleTableKeyDown(editor, view, event),
      handleDOMEvents: {
        focus(view) {
          syncFocus(view, true)
          return false
        },
        blur(view) {
          syncFocus(view, false)
          return false
        },
      },
    },
    view: () => ({
      update(view) {
        const previous = activeCellPluginKey.getState(view.state)
        if (!view.composing && previous && previous.editable !== view.editable) {
          syncFocus(view, previous.focused)
        }
      },
    }),
  })
}

export const TableUX = Extension.create({
  name: 'taroTableUX',
  priority: 1000,
  addProseMirrorPlugins() {
    return [createActiveCellPlugin(this.editor)]
  },
})

type TableEdit = 'addRowBefore' | 'addRowAfter' | 'addColumnBefore' | 'addColumnAfter'
  | 'deleteRow' | 'deleteColumn' | 'deleteTable'

export function editTable(editor: Editor, command: TableEdit): boolean {
  const table = findTable(editor.state.selection.$from)
  if (!table) return false
  const chain = editor.chain().focus()[command]()
  if (command !== 'addRowBefore' && command !== 'deleteRow') return chain.run()
  // GFM always has exactly one header row, including after replacing row zero.
  return chain.command(({ tr }) => {
    const current = tr.doc.nodeAt(table.pos)
    if (current?.type.name !== 'table') return true
    current.forEach((row, rowOffset, index) => {
      if (index > 1) return
      const type = editor.schema.nodes[index === 0 ? 'tableHeader' : 'tableCell']!
      row.forEach((cell, cellOffset, column) => {
        if (cell.type === type) return
        const align = table.node.firstChild?.maybeChild(column)?.attrs.align
        tr.setNodeMarkup(table.pos + rowOffset + cellOffset + 2, type, { ...cell.attrs, align })
      })
    })
    return true
  }).run()
}
