import { NodeSelection } from '@tiptap/pm/state'
import type { NodeViewRendererProps } from '@tiptap/core'
import type { NodeView } from '@tiptap/pm/view'
import { bindCopyAction, blockAction } from '../block-actions.ts'
import { copyPNG } from '../clipboard.ts'
import { loadMermaid } from './bundle.ts'
import { mermaidFence } from './fence.ts'
import { diagramPNG } from './png.ts'

export const openMermaidSource = 'taro-open-mermaid-source'
export const requestMermaidEdit = 'taro-request-mermaid-edit'

function element<K extends keyof HTMLElementTagNameMap>(tag: K, className: string) {
  const result = document.createElement(tag)
  result.className = className
  return result
}

function errorMessage(error: unknown): string {
  const message = String(error instanceof Error ? error.message : error)
  const first = message.split(/\r?\n/, 1)[0] ?? ''
  return first.replace(/:\s*$/, '').slice(0, 180)
}

export function mermaidNodeView(
  { node, editor, getPos }: NodeViewRendererProps,
  copyImage: (png: Promise<Blob>) => Promise<boolean> = copyPNG,
): NodeView {
  let current = node
  let raw = String(node.attrs.raw)
  let fence = mermaidFence(raw)
  const fallback = element('pre', 'raw-source-block')
  fallback.dataset.rawKind = node.type.name
  fallback.dataset.codeLanguage = fence ? 'mermaid' : 'mermaid / math'
  const code = document.createElement('code')
  code.textContent = raw
  fallback.append(code)
  // ProseMirror recreates this static view when the math node's raw attribute changes.
  if (!fence) return { dom: fallback }

  const dom = element('div', 'mermaid-block')
  dom.contentEditable = 'false'
  const preview = element('div', 'mermaid-preview')
  const error = element('p', 'mermaid-error')
  error.setAttribute('role', 'status')
  const actions = element('div', 'block-actions')
  const edit = blockAction('editDiagram', 'mermaid-edit')
  const copy = blockAction('copyImage', 'mermaid-copy')
  copy.hidden = copy.disabled = true
  actions.append(edit, copy)
  dom.append(preview, fallback, error, actions)
  bindCopyAction(copy, () => {
    if (copy.disabled) return false
    const diagram = preview.querySelector('svg')
    return diagram !== null && copyImage(diagramPNG(diagram, dom))
  })
  preview.hidden = error.hidden = true

  let mode: string | undefined
  let render: AbortController | undefined
  function queueRender() {
    render?.abort()
    render = undefined
    if (!dom.isConnected || mode === 'source' || !fence) return
    render = new AbortController()
    const { signal } = render
    const source = fence.source
    void loadMermaid()
      .then(renderer => renderer.render(source, dom, signal))
      .then(svg => {
        if (signal.aborted) return
        preview.innerHTML = svg
        const diagram = preview.querySelector('svg')
        // Mermaid's responsive SVGs record their measured width in max-width.
        // Use that width as the intrinsic size so the viewport can scroll.
        if (diagram?.style.maxWidth.endsWith('px')) {
          diagram.style.width = diagram.style.maxWidth
          diagram.style.removeProperty('max-width')
        }
        preview.hidden = copy.hidden = copy.disabled = false
        fallback.hidden = error.hidden = true
      }, reason => {
        if (signal.aborted) return
        preview.replaceChildren()
        preview.hidden = copy.hidden = copy.disabled = true
        error.textContent = `Mermaid · ${errorMessage(reason)}`
        fallback.hidden = error.hidden = false
      })
  }

  function requestEdit(): void {
    const pos = getPos()
    if (!editor.isEditable || pos === undefined) return
    dom.dispatchEvent(new CustomEvent(requestMermaidEdit, { bubbles: true, detail: pos }))
  }

  edit.addEventListener('click', requestEdit)
  dom.addEventListener(openMermaidSource, requestEdit)
  dom.addEventListener('dblclick', event => {
    if (!editor.isEditable || actions.contains(event.target as Node)) return
    event.preventDefault()
    requestEdit()
  })
  preview.addEventListener('dragstart', event => event.preventDefault())
  preview.addEventListener('click', event => {
    if (!(event.target as Element).closest('a')) return
    event.preventDefault()
    event.stopPropagation()
  })

  let mount: HTMLElement | null = null
  const observer = new MutationObserver(records => {
    const previousMode = mode
    mode = mount?.dataset.mode
    if (previousMode === 'source' || mode === 'source' || records.some(record => record.target !== mount)) queueRender()
  })
  let destroyed = false
  queueMicrotask(() => {
    if (destroyed || !dom.isConnected) return
    mount = dom.closest('.editor-mount')
    mode = mount?.dataset.mode
    if (mount) observer.observe(mount, { attributes: true, attributeFilter: ['data-mode'] })
    observer.observe(document.documentElement, { attributes: true, attributeFilter: ['data-mdp-color-scheme'] })
    const overrides = document.getElementById('mdp-theme-overrides')
    if (overrides) observer.observe(overrides, { childList: true, characterData: true, subtree: true })
    queueRender()
  })

  return {
    dom,
    update(updated) {
      if (updated.type !== current.type) return false
      const updatedRaw = String(updated.attrs.raw)
      const updatedFence = mermaidFence(updatedRaw)
      if (!updatedFence) return false
      current = updated
      if (updatedRaw === raw) return true
      raw = updatedRaw
      fence = updatedFence
      code.textContent = raw
      queueRender()
      return true
    },
    stopEvent(event) {
      if (actions.contains(event.target as Node)) return true
      if (!preview.contains(event.target as Node)) return false
      if (!editor.isEditable) return true
      if (event instanceof MouseEvent && event.type === 'mousedown' && event.button === 0 &&
          !event.shiftKey && !event.ctrlKey && !event.metaKey && !event.altKey) {
        const pos = getPos()
        if (pos === undefined || editor.view.composing) return false
        event.preventDefault()
        const { state, view } = editor
        if (!(state.selection instanceof NodeSelection && state.selection.from === pos)) {
          view.dispatch(state.tr.setSelection(NodeSelection.create(state.doc, pos)))
        }
        if (!view.hasFocus()) view.focus()
        return true
      }
      return false
    },
    ignoreMutation: mutation => mutation.type !== 'selection' || !editor.isEditable || preview.contains(mutation.target),
    destroy() {
      destroyed = true
      render?.abort()
      observer.disconnect()
    },
  }
}
