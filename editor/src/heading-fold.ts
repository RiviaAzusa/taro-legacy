import { Extension } from '@tiptap/core'
import type { Node } from '@tiptap/pm/model'
import { NodeSelection, Plugin, PluginKey, Selection, TextSelection, type EditorState } from '@tiptap/pm/state'
import { Decoration, DecorationSet, type EditorView } from '@tiptap/pm/view'

interface Section {
  pos: number
  from: number
  to: number
  level: number
  title: string
  key: string
}

interface Folds {
  folded: Section[]
  decorations: DecorationSet
}

const plugin = new PluginKey<Folds>('headingFold')

function contains(section: Section, pos: number) {
  return section.from <= pos && pos < section.to
}

export function foldedKeys(state: EditorState): string[] {
  return plugin.getState(state)?.folded.map(section => section.key) ?? []
}

export function setFolds(view: EditorView, keys: string[]) {
  if (view.composing) return
  const { state } = view
  const requested = new Set(keys)
  const next = build(state.doc, section => requested.has(section.key))
  const tr = state.tr.setMeta(plugin, next)
  const parent = next.folded.find(section => contains(section, state.selection.from) ||
    contains(section, state.selection.to))
  if (parent) tr.setSelection(TextSelection.create(state.doc, parent.from - 1))
  view.dispatch(tr)
}

export function revealPosition(view: EditorView, pos: number) {
  const folded = plugin.getState(view.state)?.folded
  if (folded?.some(section => contains(section, pos))) {
    setFolds(view, folded.filter(section => !contains(section, pos)).map(section => section.key))
  }
}

function control(section: Section, folded: boolean, pill = false) {
  return Decoration.widget(section.from - 1, view => {
    const button = document.createElement('button')
    button.className = pill ? 'fold-pill' : 'fold-chevron'
    button.type = 'button'
    button.contentEditable = 'false'
    button.tabIndex = -1
    button.setAttribute('aria-expanded', String(!folded))
    button.setAttribute('aria-label', section.title)
    if (pill) button.textContent = '…'
    else button.innerHTML = '<svg width="12" height="12" viewBox="0 0 12 12"><path d="M2 4l4 4 4-4" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/></svg>'
    button.onmousedown = event => {
      event.preventDefault()
      event.stopPropagation()
    }
    button.onclick = event => {
      event.stopPropagation()
      const keys = foldedKeys(view.state)
      setFolds(view, folded ? keys.filter(key => key !== section.key) : [...keys, section.key])
    }
    return button
  }, {
    side: 1,
    ignoreSelection: true,
    stopEvent: () => true,
    key: JSON.stringify([section.key, folded, pill]),
  })
}

function build(doc: Node, isFolded: (section: Section) => boolean): Folds {
  const counts = new Map<string, number>()
  const stack: Section[] = []
  const sections: Section[] = []
  doc.forEach((node, pos) => {
    if (node.type.name !== 'heading') return
    const level = Number(node.attrs.level)
    while (stack.length && stack.at(-1)!.level >= level) stack.pop()!.to = pos
    const title = node.textContent.trim()
    const prefix = 'L' + level + ':' + title
    const count = counts.get(prefix) ?? 0
    counts.set(prefix, count + 1)
    const section = { pos, level, title, from: pos + node.nodeSize, to: doc.content.size, key: prefix + '#' + count }
    stack.push(section)
    sections.push(section)
  })

  const decorations: Decoration[] = []
  const folded: Section[] = []
  for (const section of sections) {
    if (section.from === section.to) continue
    const closed = isFolded(section)
    decorations.push(control(section, closed))
    if (!closed) continue
    folded.push(section)
    decorations.push(control(section, true, true))
    decorations.push(Decoration.node(section.pos, section.from, { class: 'taro-heading-is-folded' }))
  }

  // A folded parent covers its descendants. Decorate each hidden block once.
  if (folded.length) {
    let index = 0
    doc.forEach((node, pos) => {
      while (index < folded.length && folded[index]!.to <= pos) index++
      const section = folded[index]
      if (section && contains(section, pos)) {
        decorations.push(Decoration.node(pos, pos + node.nodeSize, { class: 'taro-heading-folded-content' }))
      }
    })
  }
  return { folded, decorations: DecorationSet.create(doc, decorations) }
}

export const HeadingFold = Extension.create({
  name: 'headingFold',
  priority: 1100,
  addProseMirrorPlugins() {
    return [new Plugin<Folds>({
      key: plugin,
      state: {
        init: (_, state) => build(state.doc, () => false),
        apply(tr, previous) {
          if (tr.getMeta(plugin)) return tr.getMeta(plugin)
          if (!tr.docChanged) return previous
          // Source mode replaces the whole body, leaving no interior positions to map.
          if (previous.folded.length && tr.mapping.mapResult(1).deletedAcross &&
              tr.mapping.mapResult(tr.before.content.size - 1).deletedAcross) {
            const keys = new Set(previous.folded.map(section => section.key))
            return build(tr.doc, section => keys.has(section.key))
          }
          const positions = new Set<number>()
          for (const section of previous.folded) {
            const mapped = tr.mapping.mapResult(section.pos + 1, -1)
            if (!mapped.deletedAcross) positions.add(mapped.pos - 1)
          }
          return build(tr.doc, section => positions.has(section.pos))
        },
      },
      appendTransaction(_, old, state) {
        const { selection, doc } = state
        if (!selection.empty && !(selection instanceof NodeSelection)) return null
        const parent = plugin.getState(state)?.folded.find(section => contains(section, selection.from))
        if (!parent) return null
        const next = selection.head > old.selection.head && parent.to < doc.content.size
          ? Selection.near(doc.resolve(parent.to)) : TextSelection.create(doc, parent.from - 1)
        return state.tr.setSelection(next)
      },
      props: {
        decorations: state => plugin.getState(state)?.decorations,
        handleKeyDown(view, event) {
          if (!view.editable || view.composing || event.isComposing) return false
          const { state } = view
          const { $head, empty } = state.selection
          if (!empty || !$head.depth) return false
          const folded = plugin.getState(state)!.folded
          const current = folded.find(section => section.from === $head.pos + 1)
          if (current && (event.key === 'Enter' || event.key === 'Delete')) {
            revealPosition(view, current.from)
            return event.key === 'Delete'
          }
          const plain = !event.shiftKey && !event.metaKey && !event.ctrlKey && !event.altKey
          if (plain && current && event.key === 'ArrowRight') {
            if (current.to < state.doc.content.size) {
              view.dispatch(state.tr.setSelection(Selection.near(state.doc.resolve(current.to))).scrollIntoView())
            }
            return true
          }
          if ($head.parentOffset || $head.pos !== $head.before(1) + $head.depth) return false
          const previous = folded.find(section => section.to === $head.before(1))
          if (!previous) return false
          if (event.key === 'Backspace') {
            revealPosition(view, previous.to - 1)
            return true
          }
          if (plain && event.key === 'ArrowLeft') {
            view.dispatch(state.tr.setSelection(TextSelection.create(state.doc, previous.from - 1)).scrollIntoView())
            return true
          }
          return false
        },
      },
    })]
  },
})
