import { preparePDF } from './pdf.ts'
import { getMarkRange, type Editor } from '@tiptap/core'
import { closeHistory } from '@tiptap/pm/history'
import { Fragment, Slice, type Node as ProseMirrorNode } from '@tiptap/pm/model'
import { Step, StepResult } from '@tiptap/pm/transform'
import { TextSelection } from '@tiptap/pm/state'
import type {
  BookmarkAction,
  CommandPayload,
  DocumentDetails,
  EditorCommand,
  EditorMode,
  EditorStateSnapshot,
  EditorTheme,
  ExternalReloadRequest,
  ExternalReloadResult,
  FindOptions,
  FindResult,
  HeadingItem,
  LoadDocumentRequest,
  NativeEvent,
  NativeEventPayloads,
  NodeTarget,
  NodeTargetAction,
  Outline,
  ReadingPosition,
  SelectionBookmark,
  TaroEditorBridge,
} from './bridge/protocol.ts'
import { ReadingIndex } from './reading-position.ts'
import { postToNative } from './bridge/protocol.ts'
import { localizeBlockActions } from './block-actions.ts'
import { copyPNG, pngBase64 } from './clipboard.ts'
import { menuContext } from './context-menu.ts'
import { codeWrapKeys } from './code-wrap.ts'
import { createEditor, requestCodeLanguage } from './editor.ts'
import { focusDocumentEnd, isVirtualEnd } from './end-of-document.ts'
import { indentSource } from './tab-indent.ts'
import { editTable } from './table-ux.ts'
import { pasteContent } from './paste.ts'
import { foldedKeys, revealPosition, setFolds } from './heading-fold.ts'
import { clearFind, findPluginKey, findTextRanges, getFindResult, moveFind, nearestMatchIndex, setFind } from './find.ts'
import { requestImageSize, updateImageWidth } from './image.ts'
import { editorLanguage, editorStrings } from './language.ts'
import { MarkdownSource } from './markdown-source.ts'
import { mermaidFence } from './mermaid/fence.ts'
import { requestMermaidEdit } from './mermaid/node-view.ts'
import { correspondingRange, VisibleText } from './mode-position.ts'
import { markdownImageDestination, MermaidOrMathFence } from './raw-nodes.ts'
import { SourceLayout } from './source-layout.ts'
import { SourceLineNumbers } from './source-line-numbers.ts'
import {
  applySourceEdit,
  normalizeLineEndings,
  propertyLine,
  parseMarkdownEnvelope,
  rawOffsetAt,
  wrapMarkdownBody,
  type MarkdownEnvelope,
} from './frontmatter.ts'

export interface EditorElements {
  editor: HTMLElement
  source: HTMLTextAreaElement
  sourceGutter: HTMLElement
  frontmatter?: HTMLElement
}

interface ModelSnapshot {
  body: ProseMirrorNode
  frontmatter: string
}

interface SourceBaseline {
  envelope: MarkdownEnvelope
  source: MarkdownSource
  model: ModelSnapshot
  markdown: string
}

// A typing history entry must also restore syntax that isn't represented by
// the ProseMirror document, including frontmatter and line endings.
class SourceBaselineStep extends Step {
  constructor(readonly before: SourceBaseline, readonly after: SourceBaseline) { super() }
  apply(doc: ProseMirrorNode) { return StepResult.ok(doc) }
  invert() { return new SourceBaselineStep(this.after, this.before) }
  map() { return this }
  toJSON() { return { stepType: 'sourceBaseline' } }
}

interface DocumentSnapshot {
  revision: number
  markdown: string
  model: ModelSnapshot | null
  sourceEnvelope?: MarkdownEnvelope
}

function sameModel(model: ModelSnapshot, baseline: ModelSnapshot | null): boolean {
  return baseline !== null && model.frontmatter === baseline.frontmatter && model.body.eq(baseline.body)
}

const HEADING_MARKER_WIDTH = 32
const ACTIVE_HEADING_TOP = 36
const JUMP_GUARD_MS = 1200
const JUMP_INTERRUPT_KEYS = new Set([' ', 'ArrowDown', 'ArrowUp', 'End', 'Home', 'PageDown', 'PageUp'])

interface HeadingEntry {
  id: string
  level: number
  text: string
  index: number
  position: number
}

interface HeadingRow {
  index: number
  element: HTMLElement
}

interface ModePosition {
  from: number
  to: number
  backwards: boolean
  progress: number
  caretFraction: number | null
}

function viewportPosition(top: number, height: number): number | null {
  return top >= 0 && top < height ? top / height : null
}

function documentScrollRange(): number {
  const scroller = document.scrollingElement ?? document.documentElement
  return scroller.scrollHeight - scroller.clientHeight
}

function isScrolledToBottom(scrollTop: number, range: number): boolean {
  return range > 1 && scrollTop >= range - 1
}

function headingSlug(text: string): string {
  const slug = text
    .normalize('NFKC')
    .trim()
    .toLowerCase()
    .replace(/[^\p{L}\p{N}\s-]/gu, '')
    .replace(/\s+/g, '-')
  return slug || 'section'
}

function headingID(text: string, identifiers: Map<string, number>): string {
  const base = `heading-${headingSlug(text)}`
  const occurrence = (identifiers.get(base) ?? 0) + 1
  identifiers.set(base, occurrence)
  return occurrence === 1 ? base : `${base}-${occurrence}`
}

function githubAnchor(text: string, used: Map<string, number>): string {
  const base = text.trim().toLowerCase().replace(/[^\p{L}\p{M}\p{N}_ -]/gu, '').replace(/ /g, '-')
  let anchor = base
  let suffix = used.get(base) ?? 0
  while (used.has(anchor)) anchor = base + '-' + ++suffix
  used.set(base, suffix)
  used.set(anchor, used.get(anchor) ?? 0)
  return anchor
}

export class TaroEditorController implements TaroEditorBridge {
  private currentEditor: Editor
  private envelope: MarkdownEnvelope = parseMarkdownEnvelope('')
  private cleanModelSnapshot: ModelSnapshot
  private cleanModelMarkdown = ''
  private savedMarkdown = ''
  private savedModelSnapshot: ModelSnapshot | null = null
  private mode: EditorMode = 'wysiwyg'
  private docVersion = 0
  private contentRevision = 0
  private documentSnapshot: DocumentSnapshot | null = null
  private dirty = false
  private composing = false
  private compositionSequence = 0
  private baseUrl = ''
  private richEnvelope = this.envelope
  private markdownSource: MarkdownSource | null = null
  private sourceTyping = false
  private sourceEntryMarkdown = ''
  private sourceLineEnding: MarkdownEnvelope['lineEnding'] = '\n'
  private search: { query: string; options: FindOptions; restore?: () => void } | null = null
  private sourceFind: { query: string; options: FindOptions; index: number } | null = null
  private findQueryId: number | undefined
  private lastFindResult: FindResult | null = null
  private sourceHeadingCache: { source: string; entries: HeadingEntry[] } | null = null
  private readonly sourceLayout: SourceLayout
  private readonly sourceLineNumbers: SourceLineNumbers
  private showSourceLineNumbers = true
  private defaultCodeWrap = false
  private codeWrapOverrides = new Map<string, boolean>()
  private codeWrapKeys = new Map<number, string>()
  private lastOutline: HeadingItem[] | null = null
  private richHeadingCache: { doc: ProseMirrorNode; entries: HeadingEntry[] } | null = null
  private headingRows: HeadingRow[] = []
  private headingRowsDirty = true
  private scrollFrame = 0
  private lastActiveHeading = -2
  private jumpGuardUntil = 0
  private jumpGuardTimer: ReturnType<typeof setTimeout> | null = null
  private zoomFactor = 1
  private pointerDownInCanvas = false
  private readonly abortController = new AbortController()

  constructor(
    private readonly elements: EditorElements,
    private readonly sendEvent: (event: NativeEvent) => boolean | void = postToNative,
  ) {
    this.sourceLayout = new SourceLayout(elements.source)
    this.sourceLineNumbers = new SourceLineNumbers(elements.source, elements.sourceGutter, this.sourceLayout)
    this.currentEditor = createEditor('', elements.editor, { editable: false })
    this.cleanModelSnapshot = this.modelSnapshot()
    this.bindDOMEvents()
    this.setLanguage(document.documentElement.lang)
    this.applyModeVisibility()
  }

  get editor(): Editor {
    return this.currentEditor
  }

  private bindDOMEvents(): void {
    const signal = this.abortController.signal
    this.elements.editor.style.setProperty('--heading-marker-width', HEADING_MARKER_WIDTH + 'px')
    for (const surface of [this.elements.editor, this.elements.source]) {
      surface.addEventListener('pointerdown', () => this.keepManualPosition(), { signal })
      for (const event of ['beforeinput', 'compositionstart', 'keydown']) {
        surface.addEventListener(event, e => {
          if (!this.search?.restore || this.mode === 'readonly') return
          if (e instanceof KeyboardEvent && (e.metaKey || e.ctrlKey || e.isComposing ||
              ['Shift', 'Alt', 'Escape'].includes(e.key))) return
          this.acceptMatch()
        }, { signal, capture: true })
      }
    }
    // WebKit may select a word before contextmenu. Capture the original selection
    // on mouse down, with contextmenu as fallback for keyboard invocation.
    let captured = false
    const capture = (event: MouseEvent) => {
      if (event.type === 'mousedown') {
        captured = false
        if (event.button !== 2 && !(event.button === 0 && event.ctrlKey)) return
      } else if (captured) {
        captured = false
        return
      }
      const payload = menuContext(this.currentEditor, this.elements.source, this.captureSelectionBookmark(), event)
      this.sendEvent({ type: 'contextMenu', payload })
      captured = event.type === 'mousedown'
    }
    document.addEventListener('mousedown', capture, { signal, capture: true })
    document.addEventListener('contextmenu', capture, { signal, capture: true })
    const scheduleCompositionEnd = () => {
      if (!this.composing) return
      const sequence = this.compositionSequence
      // Let the final input event and ProseMirror's DOM observer commit the text first.
      setTimeout(() => {
        if (!signal.aborted && sequence === this.compositionSequence) this.setComposing(false)
      }, 0)
    }
    const compositionElements = [this.elements.editor, this.elements.source]
    for (const element of compositionElements) {
      element.addEventListener('compositionstart', () => {
        this.compositionSequence += 1
        this.setComposing(true)
      }, { capture: true, signal })
      element.addEventListener('compositionend', scheduleCompositionEnd, { signal })
    }
    const recoverCompositionEnd = (event: Event) => {
      // ProseMirror can exit composition on the next ordinary key or input after a lost compositionend.
      if (this.composing && (event as InputEvent | KeyboardEvent).isComposing === false
        && (this.mode === 'source' || !this.currentEditor.view.composing)) {
        scheduleCompositionEnd()
      }
    }
    for (const eventName of ['beforeinput', 'input', 'keydown']) {
      this.elements.editor.addEventListener(eventName, recoverCompositionEnd, { signal })
    }
    this.elements.editor.addEventListener('mousedown', event => {
      const heading = event.target
      if (this.mode !== 'wysiwyg' || event.button !== 0 || event.ctrlKey || !(heading instanceof HTMLElement)
        || !heading.matches('.has-heading-margin .tiptap > :is(h1, h2, h3, h4, h5, h6)')) return
      const { left, top } = heading.getBoundingClientRect()
      if (event.clientX >= left) return
      event.preventDefault()
      event.stopPropagation()
      if (this.composing) return
      const pos = this.currentEditor.view.posAtDOM(heading, 0) - 1
      const width = HEADING_MARKER_WIDTH * this.zoomFactor
      const height = parseFloat(getComputedStyle(heading).lineHeight) * this.zoomFactor
      this.sendEvent({
        type: 'headingClicked',
        payload: {
          docVersion: this.docVersion,
          target: this.nodeTarget(pos, 'heading'),
          level: Number(heading.tagName[1]),
          rect: { x: left - width, y: top, width, height },
        },
      })
    }, { capture: true, signal })
    this.elements.editor.addEventListener(requestCodeLanguage, event => {
      if (this.mode !== 'wysiwyg' || !(event instanceof CustomEvent) || !(event.target instanceof HTMLElement)) return
      const pos = event.detail as number
      const node = this.nodeAt(pos)
      if (node?.type.name !== 'codeBlock') return
      const { x, y, width, height } = event.target.getBoundingClientRect()
      this.sendEvent({
        type: 'codeLanguageClicked',
        payload: {
          docVersion: this.docVersion,
          target: this.nodeTarget(pos, 'codeBlock'),
          language: node.attrs.language ?? '',
          rect: { x, y, width, height },
        },
      })
    }, { signal })
    this.elements.editor.addEventListener(requestImageSize, event => {
      if (this.mode !== 'wysiwyg' || !(event instanceof CustomEvent)) return
      const pos = event.detail as number
      const node = this.nodeAt(pos)
      if (node?.type.name !== 'image') return
      const block = this.currentEditor.view.nodeDOM(pos)
      if (!(block instanceof HTMLElement) || block !== event.target) return
      const image = block.querySelector('img')
      if (!image) return
      const { x, y, width, height } = image.getBoundingClientRect()
      this.sendEvent({
        type: 'imageSizeClicked',
        payload: {
          docVersion: this.docVersion, target: this.nodeTarget(pos, 'image'),
          width: node.attrs.width, naturalWidth: image.naturalWidth,
          rect: { x, y, width, height },
        },
      })
    }, { signal })
    this.elements.editor.addEventListener(requestMermaidEdit, event => {
      if (this.mode !== 'wysiwyg' || !(event instanceof CustomEvent)) return
      const pos = event.detail as number
      const node = this.nodeAt(pos)
      const fence = node?.type.name === MermaidOrMathFence.name ? mermaidFence(node.attrs.raw) : null
      if (!fence || this.currentEditor.view.nodeDOM(pos) !== event.target) return
      const payload: NativeEventPayloads['mermaidEditClicked'] = {
        docVersion: this.docVersion, target: this.nodeTarget(pos, 'mermaid'), source: fence.source,
      }
      if (this.sendEvent({ type: 'mermaidEditClicked', payload }) === false) {
        window.dispatchEvent(new CustomEvent('mermaidEditClicked', { detail: payload }))
      }
    }, { signal })
    this.elements.editor.addEventListener('click', event => {
      const target = event.target as Element | null
      const anchor = target?.closest('a[href]')
      if (!anchor) return
      event.preventDefault()
      if (this.mode === 'wysiwyg' && !event.metaKey) return
      const href = anchor.getAttribute('href') ?? ''
      let resolvedHref = href
      try {
        resolvedHref = new URL(href, this.baseUrl || document.baseURI).href
      } catch {
        // Keep the original href when the host supplied an invalid base URL.
      }
      this.sendEvent({
        type: 'linkClicked',
        payload: { docVersion: this.docVersion, href, resolvedHref, openInNewTab: event.metaKey },
      })
    }, { signal })

    this.elements.source.addEventListener('keydown', event => {
      if (this.mode !== 'source' || event.key !== 'Tab' || event.isComposing ||
          this.composing || event.altKey || event.ctrlKey || event.metaKey) return
      event.preventDefault()
      const source = this.elements.source
      indentSource(source, event.shiftKey, this.sourceTyping)
      this.sourceTyping = false
    }, { signal })
    let sourceEdit: { start: number; end: number; length: number; type: string } | undefined
    this.elements.source.addEventListener('beforeinput', event => {
      if (this.mode !== 'source') return
      const { selectionStart, selectionEnd, value } = this.elements.source
      sourceEdit = { start: selectionStart, end: selectionEnd, length: value.length, type: event.inputType }
    }, { signal })
    this.elements.source.addEventListener('input', event => {
      if (this.mode !== 'source') return
      this.sourceLineNumbers.schedule()
      this.sourceTyping = event.isTrusted && event instanceof InputEvent &&
        ['insertText', 'insertCompositionText', 'deleteContentBackward', 'deleteContentForward'].includes(event.inputType)
      const edit = sourceEdit
      sourceEdit = undefined
      const value = this.elements.source.value
      const previous = this.envelope.rawDiskMarkdown
      let selection: [number, number] | undefined
      if (edit?.type.startsWith('insert')) {
        selection = [edit.start, edit.end]
      } else if (edit?.type.startsWith('delete')) {
        const removed = edit.length - value.length
        if (edit.start !== edit.end) selection = [edit.start, edit.end]
        else if (edit.type.endsWith('Backward')) selection = [Math.max(0, edit.start - removed), edit.end]
        else if (edit.type.endsWith('Forward')) selection = [edit.start, edit.end + removed]
      }
      const raw = (event as InputEvent).inputType === 'historyUndo' &&
        value === normalizeLineEndings(this.sourceEntryMarkdown)
        ? this.sourceEntryMarkdown
        : applySourceEdit(previous, value, this.sourceLineEnding, selection)
      if (raw === previous) {
        recoverCompositionEnd(event)
        return
      }
      this.envelope = parseMarkdownEnvelope(raw)
      this.publishContentChange()
      this.publishOutline()
      if (this.sourceFind) this.findInSource()
      recoverCompositionEnd(event)
    }, { signal })
    window.addEventListener('scroll', () => {
      this.scheduleActiveHeading()
      if (this.mode !== 'source') this.publishScroll()
    }, { passive: true, signal })
    this.elements.source.addEventListener('scroll', () => {
      this.sourceLineNumbers.schedule()
      this.scheduleActiveHeading()
      if (this.mode === 'source') this.publishScroll()
    }, { passive: true, signal })
    this.elements.source.addEventListener('selectionchange', () => this.sourceLineNumbers.scheduleSelection(), { signal })
    for (const eventName of ['wheel', 'touchmove']) {
      window.addEventListener(eventName, () => this.interruptHeadingJump(), { passive: true, signal })
    }
    window.addEventListener('keydown', event => {
      if (JUMP_INTERRUPT_KEYS.has(event.key)) this.interruptHeadingJump()
    }, { signal })
    for (const eventName of ['select', 'keyup', 'click']) {
      this.elements.source.addEventListener(eventName, () => {
        if (this.mode === 'source') this.publishSelection()
      }, { signal })
    }
    document.addEventListener('pointerdown', event => {
      const target = event.target
      this.pointerDownInCanvas = target instanceof Node &&
        (this.elements.editor.contains(target) || this.elements.source.contains(target))
    }, { capture: true, signal })
    document.addEventListener('pointercancel', () => { this.pointerDownInCanvas = false }, { capture: true, signal })
    document.addEventListener('click', event => this.focusCanvasEnd(event), { signal })
    // Some WebKit versions include zoom twice in a child's line-height: 1lh.
    const probe = document.createElement('div')
    probe.style.cssText = 'position:absolute;visibility:hidden;zoom:2;line-height:20px'
    const child = probe.appendChild(document.createElement('span'))
    child.style.lineHeight = '1lh'
    document.body.append(probe)
    if (parseFloat(getComputedStyle(child).lineHeight) === 40) {
      this.elements.editor.style.setProperty('--heading-lh-scale', 'var(--editor-zoom)')
    }
    probe.remove()
    const updateLayout = () => {
      const editor = this.elements.editor
      editor.classList.toggle('has-fold-margin', editor.getBoundingClientRect().left >= 52 * this.zoomFactor)
      editor.classList.toggle('has-heading-margin', editor.getBoundingClientRect().left >= HEADING_MARKER_WIDTH * this.zoomFactor)
      this.sourceLayout.invalidate()
      this.sourceLineNumbers.schedule()
      this.scheduleActiveHeading()
    }
    window.addEventListener('resize', updateLayout, { signal })
    document.fonts?.addEventListener('loadingdone', updateLayout, { signal })
    if (typeof ResizeObserver !== 'undefined') {
      const observer = new ResizeObserver(updateLayout)
      observer.observe(this.elements.editor)
      observer.observe(this.elements.source)
      signal.addEventListener('abort', () => observer.disconnect(), { once: true })
    }
  }

  private focusCanvasEnd(event: MouseEvent): void {
    if (this.mode === 'readonly' || event.defaultPrevented || event.button !== 0 ||
        event.shiftKey || event.ctrlKey || event.altKey || event.metaKey ||
        document.getSelection()?.isCollapsed === false) return

    const { editor, source } = this.elements
    const { view, state } = this.currentEditor
    const target = event.target
    if (target !== editor && target !== view.dom && target !== editor.parentElement &&
        target !== source.parentElement &&
        target !== document.body && target !== document.documentElement) return
    // A drag that starts on the text area and releases outside it must keep its selection.
    if (event.detail !== 0 && this.pointerDownInCanvas && target !== view.dom) return

    if (this.mode === 'source') {
      source.focus({ preventScroll: true })
      return
    }

    const end = state.doc.content.size
    const last = state.doc.lastChild!
    const dom = view.nodeDOM(end - last.nodeSize)
    if (!(dom instanceof Element) || event.clientY < dom.getBoundingClientRect().bottom) return
    const wasAtBottom = isScrolledToBottom(window.scrollY, documentScrollRange())
    focusDocumentEnd(view)
    if (wasAtBottom && isVirtualEnd(view)) {
      window.scrollTo({ top: documentScrollRange(), behavior: 'instant' })
    }
  }

  preparePDF = preparePDF

  getFoldedHeadings(): string[] {
    return foldedKeys(this.currentEditor.state)
  }

  setFoldedHeadings(keys: string[]): void {
    setFolds(this.currentEditor.view, keys)
  }

  private recreateEditor(envelope: MarkdownEnvelope | null, editable: boolean, folds = this.getFoldedHeadings()): void {
    let previousKeys = folds
    this.headingRowsDirty = true
    this.lastActiveHeading = -2
    let ready = false
    let observedDoc: typeof this.currentEditor.state.doc
    const next = createEditor(envelope?.body ?? '', null, {
      editable,
      onToggleCodeWrap: pos => this.toggleCodeWrap(pos),
      onCopyCode: text => this.sendEvent({
        type: 'copyCode',
        payload: { docVersion: this.docVersion, text },
      }) !== false,
      onCopyImage: async png => {
        if (!window.webkit?.messageHandlers?.taroEditor) return copyPNG(png)
        const docVersion = this.docVersion
        const data = await pngBase64(await png)
        if (docVersion !== this.docVersion || this.mode === 'source') return false
        return this.sendEvent({ type: 'copyImage', payload: { docVersion, png: data } }) !== false
      },
      onTransaction: ({ state }, transaction) => {
        if (!ready) return
        const keys = foldedKeys(state)
        if (keys.length !== previousKeys.length || keys.some((key, i) => key !== previousKeys[i])) {
          previousKeys = keys
          this.headingRowsDirty = true
          this.scheduleActiveHeading()
          this.sendEvent({ type: 'foldedHeadingsChanged', payload: { docVersion: this.docVersion, keys } })
        }
        const baseline = transaction.steps.find(step => step instanceof SourceBaselineStep)
        if (baseline) {
          const { envelope, source, model, markdown } = baseline.after
          this.envelope = this.richEnvelope = envelope
          this.markdownSource = source
          this.cleanModelSnapshot = model
          this.cleanModelMarkdown = markdown
          this.savedModelSnapshot = null
          this.renderFrontmatter()
        }
        if (this.mode === 'source') {
          observedDoc = state.doc
          return
        }
        if (baseline || !observedDoc.eq(state.doc)) {
          observedDoc = state.doc
          this.refreshCodeWrap()
          this.headingRowsDirty = true
          this.publishContentChange()
          this.publishSelection()
          this.publishOutline()
        }
        if (this.findQueryId !== undefined) this.publishFindResult(getFindResult(this.currentEditor))
      },
      onSelectionUpdate: () => {
        if (ready) this.publishSelection()
      },
    })
    const staging = document.createElement('div')
    let markdownSource: MarkdownSource | null
    try {
      next.mount(staging)
      markdownSource = envelope && new MarkdownSource(next, envelope)
    } catch (error) {
      next.destroy()
      throw error
    }
    const previous = this.currentEditor
    this.currentEditor = next
    previous.destroy()
    this.elements.editor.replaceChildren(...Array.from(staging.childNodes))
    this.markdownSource = markdownSource
    if (folds.length) this.setFoldedHeadings(folds)
    previousKeys = this.getFoldedHeadings()
    observedDoc = next.state.doc
    this.refreshCodeWrap()
    ready = true
  }

  private readingCache?: { key: string | ProseMirrorNode; index: ReadingIndex }
  private findDepartureRecorded = false

  private readingLayout() {
    const source = this.elements.source
    const raw = this.mode === 'source'
    const key = raw ? source.value : this.currentEditor.state.doc
    if (this.readingCache?.key !== key) {
      const blocks: number[] = []
      if (typeof key === 'string') {
        for (const match of key.matchAll(/^\S.*|^[ \t]+\S.*/gm)) {
          if (!match.index || /^\s*$/.test(key.slice(key.lastIndexOf('\n', match.index - 2) + 1, match.index))
              || /^#{1,6}\s/.test(match[0])) blocks.push(match.index)
        }
      } else {
        key.forEach((_, offset) => blocks.push(offset))
      }
      const headings = raw ? this.sourceHeadings() : this.headingEntries()
      this.readingCache = { key, index: new ReadingIndex(blocks, headings) }
    }
    const top = (offset: number) => raw ? this.sourceLayout.topAt(offset)
      : ((this.currentEditor.view.nodeDOM(offset) as HTMLElement | null)?.getBoundingClientRect().top ?? 0) + window.scrollY
    return { index: this.readingCache.index, top, height: raw ? source.clientHeight : window.innerHeight,
      range: raw ? source.scrollHeight - source.clientHeight : documentScrollRange() }
  }

  private scrollUpdate() {
    const { index, top, height, range } = this.readingLayout()
    const scrollY = this.mode === 'source' ? this.elements.source.scrollTop : window.scrollY
    return { docVersion: this.docVersion, scrollY, position: index.capture(top, scrollY, height, range) }
  }

  private publishScroll(): void {
    window.webkit?.messageHandlers?.taroScroll?.postMessage(this.scrollUpdate())
  }

  private recordDeparture(): void {
    this.findDepartureRecorded = false
    window.webkit?.messageHandlers?.taroScroll?.postMessage({
      ...this.scrollUpdate(), departure: this.captureSelectionBookmark(),
    })
  }

  restoreReadingPosition(position: ReadingPosition | null, fallback: number, bookmark: SelectionBookmark | null): number {
    const source = this.elements.source
    this.interruptHeadingJump()
    if (bookmark && !this.composing) {
      if (bookmark.mode !== this.mode) this.setMode(bookmark.mode)
      if (this.mode === 'source') source.setSelectionRange(bookmark.from, bookmark.to)
      else if (this.mode === bookmark.mode) this.currentEditor.commands.setTextSelection(bookmark)
    }
    let top = fallback
    if (position) {
      const layout = this.readingLayout()
      const offset = layout.index.resolve(position)
      top = offset === undefined ? layout.range * position.progress
        : layout.top(offset) - position.fraction * layout.height
    }
    if (this.mode === 'source') source.scrollTop = top
    else window.scrollTo({ top, behavior: 'instant' })
    return this.mode === 'source' ? source.scrollTop : window.scrollY
  }

  private refreshCodeWrap(): void {
    this.codeWrapKeys = codeWrapKeys(this.currentEditor.state.doc)
    this.syncCodeWrap()
  }

  private syncCodeWrap(): void {
    for (const [pos, key] of this.codeWrapKeys) {
      this.applyCodeWrap(pos, this.codeWrapOverrides.get(key) ?? this.defaultCodeWrap)
    }
  }

  private applyCodeWrap(pos: number, wrapping: boolean): void {
    const pre = this.currentEditor.view.nodeDOM(pos)
    if (!(pre instanceof HTMLElement)) return
    pre.toggleAttribute('data-code-wrap', wrapping)
    pre.querySelector('.code-wrap')?.setAttribute('aria-pressed', String(wrapping))
  }

  private toggleCodeWrap(pos: number): void {
    const key = this.codeWrapKeys.get(pos)
    if (key === undefined) return
    const wrapping = !(this.codeWrapOverrides.get(key) ?? this.defaultCodeWrap)
    if (wrapping === this.defaultCodeWrap) this.codeWrapOverrides.delete(key)
    else this.codeWrapOverrides.set(key, wrapping)
    this.applyCodeWrap(pos, wrapping)
    this.publishCodeWrap()
  }

  private publishCodeWrap(): void {
    this.sendEvent({
      type: 'codeWrapChanged',
      payload: { docVersion: this.docVersion, overrides: Object.fromEntries(this.codeWrapOverrides) },
    })
  }

  setDefaultCodeWrap(enabled: boolean): void {
    if (enabled === this.defaultCodeWrap) return
    this.defaultCodeWrap = enabled
    const changed = this.pruneCodeWrapOverrides()
    this.syncCodeWrap()
    this.scheduleActiveHeading()
    if (changed) this.publishCodeWrap()
  }

  private pruneCodeWrapOverrides(): boolean {
    const size = this.codeWrapOverrides.size
    for (const [key, value] of this.codeWrapOverrides) {
      if (value === this.defaultCodeWrap) this.codeWrapOverrides.delete(key)
    }
    return size !== this.codeWrapOverrides.size
  }

  private publishContentChange(): void {
    this.contentRevision += 1
    const { model, markdown } = this.snapshot()
    const dirty = model !== null && this.savedModelSnapshot !== null
      ? !sameModel(model, this.savedModelSnapshot)
      : markdown !== this.savedMarkdown
    this.setDirty(dirty)
    const payload = { docVersion: this.docVersion, dirty, details: this.getDocumentDetails() }
    this.sendEvent({ type: 'contentChanged', payload: dirty ? { ...payload, markdown } : payload })
  }

  private modelSnapshot(): ModelSnapshot {
    return {
      body: this.currentEditor.state.doc,
      frontmatter: (this.envelope.frontmatter?.raw ?? '') + this.envelope.frontmatterSeparator,
    }
  }

  private setComposing(isComposing: boolean): void {
    if (isComposing === this.composing) return
    this.composing = isComposing
    this.sendEvent({ type: 'compositionChanged', payload: { docVersion: this.docVersion, isComposing } })
  }

  private setDirty(dirty: boolean): void {
    if (dirty === this.dirty) return
    this.dirty = dirty
    this.sendEvent({
      type: 'dirtyChanged',
      payload: { docVersion: this.docVersion, dirty },
    })
  }

  private setBaseUrl(baseUrl = ''): void {
    this.baseUrl = baseUrl
    let base = document.querySelector<HTMLBaseElement>('base#taro-asset-base')
    if (!base) {
      base = document.createElement('base')
      base.id = 'taro-asset-base'
      document.head.prepend(base)
    }
    if (baseUrl) base.setAttribute('href', baseUrl)
    else base.removeAttribute('href')
  }

  setAssetBaseUrl(baseUrl: string): void {
    this.setBaseUrl(baseUrl)
    this.elements.editor.querySelectorAll<HTMLImageElement>('img[src]').forEach(image => {
      const source = image.getAttribute('src')
      if (!source || /^(?:[a-z][a-z0-9+.-]*:|\/\/)/i.test(source)) return
      try {
        // Force a new image request while keeping the authored src for ProseMirror.
        image.srcset = new URL(source, baseUrl).href.replaceAll(',', '%2C')
      } catch {
        // Keep the browser's normal fallback for an invalid source URL.
      }
    })
  }

  loadDocument(request: LoadDocumentRequest): EditorStateSnapshot {
    this.findDepartureRecorded = false
    const markdown = request.draftMarkdown ?? request.markdown
    const hasDraft = markdown !== request.markdown
    this.resetActiveHeadingTracking()
    this.docVersion = request.docVersion
    this.documentSnapshot = null
    this.setBaseUrl(request.baseUrl)
    this.envelope = parseMarkdownEnvelope(markdown)
    this.richEnvelope = this.envelope
    this.cleanModelMarkdown = markdown
    this.savedMarkdown = request.markdown
    this.sourceTyping = false
    this.sourceEntryMarkdown = markdown
    this.sourceLineEnding = this.envelope.lineEnding
    this.search = null
    this.sourceFind = null
    this.findQueryId = undefined
    this.mode = request.mode ?? 'readonly'
    this.defaultCodeWrap = request.defaultCodeWrap ?? false
    this.codeWrapOverrides = new Map(Object.entries(request.codeWrapOverrides ?? {}))
    if (this.pruneCodeWrapOverrides()) this.publishCodeWrap()
    if (request.showSourceLineNumbers !== undefined) {
      this.showSourceLineNumbers = request.showSourceLineNumbers
    }
    this.compositionSequence += 1
    this.composing = false
    try {
      this.recreateEditor(this.envelope, this.mode === 'wysiwyg', request.foldedHeadings ?? [])
    } catch (error) {
      this.mode = 'source'
      this.recreateEditor(null, false, [])
      this.cleanModelSnapshot = this.modelSnapshot()
      this.savedModelSnapshot = null
      this.elements.source.value = markdown
      this.lastOutline = null
      this.setDirty(hasDraft)
      this.applyModeVisibility()
      this.publishOutline()
      this.publishSelection()
      this.sendEvent({
        type: 'modeChanged',
        payload: { docVersion: this.docVersion, mode: 'source' },
      })
      this.notifyContentError(error)
      return this.getState()
    }
    this.cleanModelSnapshot = this.modelSnapshot()
    this.savedModelSnapshot = hasDraft ? null : this.cleanModelSnapshot
    this.setDirty(hasDraft)
    this.elements.source.value = markdown
    this.lastOutline = null
    this.applyModeVisibility()
    this.publishOutline()
    this.publishSelection()
    return this.getState()
  }

  private notifyContentError(error: unknown): void {
    this.sendEvent({
      type: 'contentError',
      payload: {
        docVersion: this.docVersion,
        mode: 'source',
        message: error instanceof Error ? error.message : String(error),
      },
    })
  }

  applyExternalReload(request: ExternalReloadRequest): ExternalReloadResult {
    if (this.docVersion === 0) return { applied: false, reason: 'not-ready' }
    if (request.expectedDocVersion !== this.docVersion) {
      return { applied: false, reason: 'version-mismatch' }
    }
    if (this.composing) return { applied: false, reason: 'composing' }
    if (this.dirty) return { applied: false, reason: 'dirty' }
    const { editor, source } = this.elements
    const top = window.scrollY
    const sourceTop = source.scrollTop
    const focused = editor.contains(document.activeElement)
    this.loadDocument({
      markdown: request.markdown,
      baseUrl: request.baseUrl ?? this.baseUrl,
      docVersion: request.docVersion,
      mode: this.mode,
      defaultCodeWrap: this.defaultCodeWrap,
      foldedHeadings: this.getFoldedHeadings(),
      codeWrapOverrides: Object.fromEntries(this.codeWrapOverrides),
    })
    if (focused && this.mode === 'wysiwyg') this.currentEditor.view.dom.focus({ preventScroll: true })
    source.scrollTop = sourceTop
    if (top !== window.scrollY) window.scrollTo({ top, behavior: 'instant' })
    return { applied: true }
  }

  getMarkdown(): string {
    return this.snapshot().markdown
  }

  private snapshot(): DocumentSnapshot {
    if (this.documentSnapshot?.revision === this.contentRevision) return this.documentSnapshot
    const model = this.mode === 'source' ? null : this.modelSnapshot()
    const markdown = model ? this.markdownForModel(model) : this.envelope.rawDiskMarkdown
    const sourceEnvelope = markdown === this.envelope.rawDiskMarkdown ? this.envelope : undefined
    const snapshot = { revision: this.contentRevision, markdown, model, sourceEnvelope }
    this.documentSnapshot = snapshot
    return snapshot
  }

  getDocumentDetails(): DocumentDetails {
    const frontmatter = this.envelope.frontmatter
    return {
      contentRevision: this.contentRevision,
      frontmatter: frontmatter && { entries: frontmatter.entries, error: frontmatter.error },
    }
  }

  private markdownForModel(model: ModelSnapshot): string {
    if (sameModel(model, this.savedModelSnapshot)) return this.savedMarkdown
    if (sameModel(model, this.cleanModelSnapshot)) return this.cleanModelMarkdown
    return this.markdownSource ? wrapMarkdownBody(this.envelope, this.markdownSource.serialize()) : this.cleanModelMarkdown
  }

  markSaved(markdown: string, docVersion: number): boolean {
    if (docVersion !== this.docVersion) return false
    const { markdown: latest, model } = this.snapshot()
    this.savedMarkdown = markdown
    this.savedModelSnapshot = this.mode !== 'source' && latest === markdown ? model : null
    const dirty = latest !== markdown
    this.setDirty(dirty)
    this.sendEvent({
      type: 'saveConfirmed',
      payload: dirty ? { docVersion, dirty, markdown: latest } : { docVersion, dirty },
    })
    return true
  }

  getState(): EditorStateSnapshot {
    return {
      mode: this.mode,
      dirty: this.dirty,
      docVersion: this.docVersion,
      isComposing: this.composing || (this.mode !== 'source' && this.currentEditor.view.composing),
      selectionText: this.selectionText(),
    }
  }

  private selectionText(): string {
    if (this.mode === 'source') {
      const source = this.elements.source
      return source.value.slice(source.selectionStart, source.selectionEnd)
    }
    const { from, to } = this.currentEditor.state.selection
    return this.currentEditor.state.doc.textBetween(from, to, ' ')
  }

  private publishSelection(): void {
    this.sourceLineNumbers.scheduleSelection()
    this.sendEvent({
      type: 'selectionChanged',
      payload: {
        docVersion: this.docVersion,
        bookmark: this.captureSelectionBookmark(),
        selectionText: this.selectionText(),
      },
    })
  }

  private publishOutline(): void {
    const outline = this.getOutline()
    this.scheduleActiveHeading()
    const previous = this.lastOutline
    if (previous?.length === outline.items.length && outline.items.every(({ id, level, text, index }, i) => {
      const item = previous[i]!
      return item.id === id && item.level === level && item.text === text && item.index === index
    })) return
    this.lastOutline = outline.items
    this.sendEvent({ type: 'outlineChanged', payload: outline })
  }

  private renderFrontmatter(): void {
    const container = this.elements.frontmatter
    if (!container) return
    container.replaceChildren()
    const frontmatter = this.envelope.frontmatter
    container.hidden = !frontmatter || this.mode === 'source'
    if (container.hidden || !frontmatter) return

    const entries = frontmatter.error
      ? [...frontmatter.entries, { key: editorStrings().parseError, value: frontmatter.error }]
      : frontmatter.entries
    if (!entries.length) {
      container.hidden = true
      return
    }

    const table = document.createElement('table')
    const body = document.createElement('tbody')
    for (const entry of entries) {
      const row = document.createElement('tr')
      const heading = document.createElement('th')
      const cell = document.createElement('td')
      heading.scope = 'row'
      heading.textContent = entry.key
      if ('values' in entry) {
        for (const item of entry.values) {
          const pill = document.createElement('span')
          pill.className = 'md-fm-pill'
          pill.textContent = item
          cell.append(pill)
        }
      } else {
        if ('isEmpty' in entry && entry.isEmpty) cell.className = 'md-fm-empty'
        cell.textContent = entry.value
      }
      row.append(heading, cell)
      body.append(row)
    }
    table.append(body)
    container.append(table)
  }

  private applyModeVisibility(): void {
    const sourceMode = this.mode === 'source'
    this.elements.editor.hidden = sourceMode
    this.elements.source.hidden = !sourceMode
    this.sourceLineNumbers.setVisible(sourceMode && this.showSourceLineNumbers)
    this.sourceLineNumbers.schedule()
    this.currentEditor.setEditable(this.mode === 'wysiwyg', false)
    this.elements.editor.dataset.mode = this.mode
    this.elements.source.dataset.mode = this.mode
    this.renderFrontmatter()
  }

  private commitSourceEdit(envelope: MarkdownEnvelope, source: MarkdownSource): void {
    const editor = this.currentEditor
    const parsed = createEditor(envelope.body)
    let body: ProseMirrorNode
    try {
      body = editor.schema.nodeFromJSON(parsed.state.doc.toJSON())
      body.check()
    } finally {
      parsed.destroy()
    }
    const before = {
      envelope: this.richEnvelope, source, model: this.cleanModelSnapshot, markdown: this.cleanModelMarkdown,
    }
    const after = {
      envelope, source: new MarkdownSource(editor, envelope, body),
      model: { ...this.modelSnapshot(), body }, markdown: envelope.rawDiskMarkdown,
    }
    const tr = closeHistory(editor.state.tr)
    tr.replaceWith(0, tr.doc.content.size, body.content)
    tr.step(new SourceBaselineStep(before, after))
    editor.view.dispatch(tr)
    editor.view.dispatch(closeHistory(editor.state.tr))
    this.refreshCodeWrap()
  }

  setMode(mode: EditorMode): EditorStateSnapshot {
    if (mode === this.mode || this.composing) return this.getState()
    const previousMode = this.mode
    this.resetActiveHeadingTracking()
    const search = this.search
    const queryId = this.findQueryId
    const crossing = mode === 'source' || previousMode === 'source'
    const match = crossing && search?.restore ? this.matchInSource() : undefined
    if (crossing && search) this.clearFind(true)

    if (mode === 'source') {
      const snapshot = this.snapshot()
      this.sourceTyping = false
      this.sourceEntryMarkdown = snapshot.markdown
      this.envelope = snapshot.sourceEnvelope ??= parseMarkdownEnvelope(snapshot.markdown)
      this.sourceLineEnding = this.envelope.lineEnding
      this.elements.source.value = this.sourceEntryMarkdown
      const position = this.positionForSource()
      this.mode = 'source'
      this.applyModeVisibility()
      this.restoreSourcePosition(position)
    } else if (previousMode === 'source') {
      const source = this.elements.source
      const backwards = source.selectionDirection === 'backward'
      const head = backwards ? source.selectionStart : source.selectionEnd
      const { top, bottom } = source.getBoundingClientRect()
      const caret = top + (this.sourceCaretCenter(head) - source.scrollTop) * this.zoomFactor
      const position: ModePosition = {
        from: source.selectionStart,
        to: source.selectionEnd,
        backwards,
        progress: source.scrollTop / Math.max(1, source.scrollHeight - source.clientHeight),
        caretFraction: caret >= top && caret < bottom ? viewportPosition(caret, window.innerHeight) : null,
      }
      const snapshot = this.snapshot()
      const nextMarkdown = snapshot.markdown
      const { body } = this.envelope
      if (nextMarkdown !== this.sourceEntryMarkdown || this.markdownSource === null) {
        const nextEnvelope = this.envelope
        try {
          if (this.markdownSource) this.commitSourceEdit(nextEnvelope, this.markdownSource)
          else this.recreateEditor(nextEnvelope, mode === 'wysiwyg')
        } catch (error) {
          this.notifyContentError(error)
          this.publishSelection()
          return this.getState()
        }
        this.richEnvelope = nextEnvelope
        this.cleanModelSnapshot = this.modelSnapshot()
        this.cleanModelMarkdown = nextMarkdown
        this.savedModelSnapshot = nextMarkdown === this.savedMarkdown ? this.cleanModelSnapshot : null
      }
      this.sourceFind = null
      this.findQueryId = undefined
      this.envelope = this.richEnvelope
      snapshot.model = this.modelSnapshot()
      this.mode = mode
      this.applyModeVisibility()
      this.restoreEditorPosition(position, body)
    } else {
      this.mode = mode
      this.applyModeVisibility()
    }

    if (crossing && search) {
      let near = match
      if (match !== undefined && mode !== 'source') {
        const visible = new VisibleText(this.currentEditor.state.doc)
        const offset = Math.max(0, match - this.elements.source.value.length + this.envelope.body.length)
        near = visible.positionAt(correspondingRange(this.envelope.body, offset, offset, visible.text)[0])
      }
      this.find(search.query, search.options, queryId, near)
      if (!search.restore) {
        this.search?.restore?.()
        this.keepManualPosition()
      }
    }
    this.publishOutline()
    this.sendEvent({ type: 'modeChanged', payload: { docVersion: this.docVersion, mode, details: this.getDocumentDetails() } })
    this.publishSelection()
    return this.getState()
  }

  private positionForSource(): ModePosition {
    const { state, view } = this.currentEditor
    const { from, to, head, anchor } = state.selection
    const source = this.elements.source.value
    const body = this.envelope.body
    const prefix = source.length - body.length
    const visible = new VisibleText(state.doc)
    const [start, end] = correspondingRange(visible.text, visible.offsetAt(from), visible.offsetAt(to), body)
    return {
      from: prefix + start,
      to: prefix + end,
      backwards: head < anchor,
      progress: window.scrollY / Math.max(1, documentScrollRange()),
      caretFraction: this.editorCaretFraction(head),
    }
  }

  private restoreSourcePosition(position: ModePosition): void {
    const source = this.elements.source
    source.focus({ preventScroll: true })
    source.setSelectionRange(position.from, Math.max(position.from, position.to),
      position.backwards ? 'backward' : 'forward')
    const head = position.backwards ? source.selectionStart : source.selectionEnd
    const top = source.getBoundingClientRect().top
    source.scrollTop = position.caretFraction === null
      ? position.progress * (source.scrollHeight - source.clientHeight)
      : this.sourceCaretCenter(head) - (position.caretFraction * window.innerHeight - top) / this.zoomFactor
  }

  private restoreEditorPosition(position: ModePosition, body: string): void {
    const { state, view } = this.currentEditor
    const source = this.elements.source.value
    const prefix = source.length - body.length
    const visible = new VisibleText(state.doc)
    const [start, end] = correspondingRange(
      body, Math.max(0, position.from - prefix), Math.max(0, position.to - prefix), visible.text,
    )
    const from = visible.positionAt(start)
    const to = visible.positionAt(end)
    const selection = TextSelection.between(
      state.doc.resolve(position.backwards ? to : from),
      state.doc.resolve(position.backwards ? from : to),
    )
    view.dispatch(state.tr.setSelection(selection))
    if (this.mode === 'wysiwyg') view.focus()

    const range = documentScrollRange()
    if (range > 0 || window.scrollY > 0) {
      const caret = this.editorCaretCenter(selection.head)
      const top = caret === null || position.caretFraction === null
        ? position.progress * range
        : window.scrollY + caret - position.caretFraction * window.innerHeight
      window.scrollTo({ top, behavior: 'instant' })
    }
  }

  private sourceCaretCenter(position: number): number {
    const { lineHeight } = getComputedStyle(this.elements.source)
    return this.sourceLayout.topAt(position) + (Number.parseFloat(lineHeight) || 24) / 2
  }

  private editorCaretCenter(position: number): number | null {
    const view = this.currentEditor.view
    if (!view.dom.getClientRects().length) return null
    const { top, bottom } = view.coordsAtPos(position)
    return (top + bottom) / 2
  }

  private editorCaretFraction(position: number): number | null {
    const center = this.editorCaretCenter(position)
    return center === null ? null : viewportPosition(center, window.innerHeight)
  }

  setLanguage(language: string): void {
    const normalized = editorLanguage(language)
    const changed = document.documentElement.lang !== normalized
    document.documentElement.lang = normalized
    const labels = editorStrings()
    this.elements.source.setAttribute('aria-label', labels.source)
    if (!changed) return

    const props = this.currentEditor.options.editorProps
    this.currentEditor.setOptions({
      editorProps: { ...props, attributes: { ...props.attributes, 'aria-label': labels.editor } },
    })
    this.elements.editor.querySelectorAll<HTMLElement>('[data-code-language-trigger]').forEach(trigger => {
      trigger.setAttribute('aria-label', labels.setCodeLanguage)
      trigger.textContent = trigger.dataset.codeLanguage ?? labels.plainText
    })
    localizeBlockActions(this.elements.editor)
    this.renderFrontmatter()
  }

  setTheme(theme: EditorTheme): void {
    document.documentElement.dataset.mdpColorScheme = theme
    delete document.documentElement.dataset.theme
    document.documentElement.style.colorScheme = theme
  }

  setZoom(factor: number): void {
    const zoom = Number.isFinite(factor) ? Math.min(3, Math.max(0.5, factor)) : 1
    this.zoomFactor = zoom
    document.documentElement.style.setProperty('--editor-zoom', String(zoom))
    this.sourceLayout.invalidate()
    this.sourceLineNumbers.schedule()
    this.scheduleActiveHeading()
  }

  setSourceLineNumbers(visible: boolean): void {
    if (this.showSourceLineNumbers === visible) return
    this.showSourceLineNumbers = visible
    if (this.mode !== 'source') return
    const source = this.elements.source
    const top = source.scrollTop
    const anchor = top > 0 ? this.sourceLayout.offsetAtOrBelow(top) : 0
    const oldAnchorTop = this.sourceLayout.topAt(anchor)
    this.sourceLineNumbers.setVisible(visible)
    source.scrollTop = top + this.sourceLayout.topAt(anchor) - oldAnchorTop
    this.scheduleActiveHeading()
  }

  private headingEntries() {
    const doc = this.currentEditor.state.doc
    if (this.richHeadingCache?.doc === doc) return this.richHeadingCache.entries
    const entries: HeadingEntry[] = []
    const identifiers = new Map<string, number>()
    doc.descendants((node, position) => {
      if (node.type.name !== 'heading') return
      const text = node.textContent
      const id = headingID(text, identifiers)
      const index = entries.length
      entries.push({ id, level: Number(node.attrs.level), text, index, position })
    })
    this.richHeadingCache = { doc, entries }
    return entries
  }

  private sourceHeadings(): HeadingEntry[] {
    const source = this.elements.source.value
    if (this.sourceHeadingCache?.source === source) return this.sourceHeadingCache.entries

    const entries = this.parseHeadings(source, this.envelope.body)
    this.sourceHeadingCache = { source, entries }
    return entries
  }

  private parseHeadings(source: string, body: string): HeadingEntry[] {
    const marked = this.currentEditor.markdown?.instance
    const entries: HeadingEntry[] = []
    if (marked) {
      const identifiers = new Map<string, number>()
      let blockStart = source.length - body.length
      for (const block of marked.lexer(body)) {
        const located = source.indexOf(block.raw, blockStart)
        if (located >= 0) blockStart = located
        const blockEnd = blockStart + block.raw.length
        let cursor = blockStart
        marked.walkTokens([block], token => {
          if (token.type !== 'heading') return
          const level = Number(token.depth)
          const text = (token.tokens ?? []).map((inline: { text?: string; raw: string }) => inline.text ?? inline.raw).join('')
          const firstLine = token.raw.split('\n')[0] ?? ''
          const position = source.indexOf(firstLine, cursor)
          const start = position >= cursor && position < blockEnd ? position : cursor
          entries.push({
            id: headingID(text, identifiers), level, text, index: entries.length, position: start,
          })
          cursor = Math.min(start + firstLine.length, blockEnd)
        })
        blockStart = blockEnd
      }
    }

    return entries
  }

  getSectionMarkdown(index: number): string | null {
    const markdown = this.getMarkdown()
    const { body, rawBody } = parseMarkdownEnvelope(markdown)
    const headings = this.parseHeadings(body, body)
    const heading = headings[index]
    if (!heading || this.getOutline().items[index]?.level !== heading.level) return null
    const next = headings.slice(index + 1).find(item => item.level <= heading.level)
    const lineStart = (pos: number) => pos ? body.lastIndexOf('\n', pos - 1) + 1 : 0
    const start = rawOffsetAt(rawBody, lineStart(heading.position))
    const end = next ? rawOffsetAt(rawBody, lineStart(next.position)) : rawBody.length
    return rawBody.slice(start, end)
  }

  linkHeadings(markdown: string): HeadingItem[] {
    const body = parseMarkdownEnvelope(markdown).body
    return this.outlineItems(this.parseHeadings(body, body))
  }

  headingIndex(fragment: string): number {
    const { items } = this.getOutline()
    const legacy = 'heading-' + fragment.normalize('NFKC').toLowerCase()
    return items.find(item => item.anchor === fragment)?.index ??
      items.find(item => item.id === fragment)?.index ??
      items.find(item => item.id === legacy)?.index ?? -1
  }

  private outlineItems(entries: HeadingEntry[]): HeadingItem[] {
    const anchors = new Map<string, number>()
    return entries.map(({ id, level, text, index }) => ({ id, anchor: githubAnchor(text, anchors), level, text, index }))
  }

  getOutline(): Outline {
    const entries = this.mode === 'source' ? this.sourceHeadings() : this.headingEntries()
    return { docVersion: this.docVersion, items: this.outlineItems(entries) }
  }

  private resetActiveHeadingTracking(): void {
    this.sourceHeadingCache = null
    this.headingRowsDirty = true
    this.lastActiveHeading = -2
    this.jumpGuardUntil = 0
    if (this.scrollFrame) {
      cancelAnimationFrame(this.scrollFrame)
      this.scrollFrame = 0
    }
    if (this.jumpGuardTimer !== null) {
      clearTimeout(this.jumpGuardTimer)
      this.jumpGuardTimer = null
    }
  }

  private scheduleActiveHeading(): void {
    if (this.scrollFrame) return
    this.scrollFrame = requestAnimationFrame(() => {
      this.scrollFrame = 0
      if (!this.abortController.signal.aborted) this.publishActiveHeading()
    })
  }

  private publishActiveHeading(): void {
    if (performance.now() < this.jumpGuardUntil) return
    this.emitActiveHeading(this.activeHeadingIndex())
  }

  private emitActiveHeading(index: number): void {
    if (index === this.lastActiveHeading) return
    this.lastActiveHeading = index
    this.sendEvent({
      type: 'activeHeadingChanged',
      payload: { docVersion: this.docVersion, index },
    })
  }

  private beginHeadingJump(index: number): void {
    this.jumpGuardUntil = performance.now() + JUMP_GUARD_MS
    if (this.jumpGuardTimer !== null) clearTimeout(this.jumpGuardTimer)
    this.emitActiveHeading(index)
    this.jumpGuardTimer = setTimeout(() => {
      this.jumpGuardTimer = null
      if (performance.now() >= this.jumpGuardUntil) this.scheduleActiveHeading()
    }, JUMP_GUARD_MS)
  }

  private interruptHeadingJump(): void {
    if (performance.now() >= this.jumpGuardUntil) return
    this.jumpGuardUntil = 0
    if (this.jumpGuardTimer !== null) {
      clearTimeout(this.jumpGuardTimer)
      this.jumpGuardTimer = null
    }
    this.scheduleActiveHeading()
  }

  getActiveHeading(): number {
    if (performance.now() < this.jumpGuardUntil && this.lastActiveHeading !== -2) {
      return this.lastActiveHeading
    }
    return this.activeHeadingIndex()
  }

  private activeHeadingIndex(): number {
    if (this.mode === 'source') return this.sourceActiveHeadingIndex()
    const rows = this.getHeadingRows()
    if (!rows.length) return -1
    if (isScrolledToBottom(window.scrollY, documentScrollRange())) return rows[rows.length - 1]!.index

    const anchor = ACTIVE_HEADING_TOP * this.zoomFactor
    const tops = rows.map(row => row.element.getBoundingClientRect().top)
    for (let index = 1; index < tops.length; index += 1) {
      if (tops[index]! < tops[index - 1]!) {
        let active = -1
        for (let row = 0; row < tops.length; row += 1) {
          if (tops[row]! <= anchor) active = row
        }
        return rows[active]?.index ?? -1
      }
    }

    let low = 0
    let high = tops.length
    while (low < high) {
      const middle = (low + high) >>> 1
      if (tops[middle]! <= anchor) low = middle + 1
      else high = middle
    }
    return rows[low - 1]?.index ?? -1
  }

  private getHeadingRows(): HeadingRow[] {
    if (!this.headingRowsDirty && this.headingRows.every(row => row.element.isConnected)) {
      return this.headingRows
    }
    const rows: HeadingRow[] = []
    let index = 0
    this.currentEditor.state.doc.descendants((node, position) => {
      if (node.type.name !== 'heading') return
      const element = this.currentEditor.view.nodeDOM(position)
      if (element instanceof HTMLElement && !element.closest('.taro-heading-folded-content')) rows.push({ index, element })
      index += 1
    })
    this.headingRows = rows
    this.headingRowsDirty = false
    return rows
  }

  private sourceActiveHeadingIndex(): number {
    const source = this.elements.source
    const headings = this.sourceHeadings()
    if (!headings.length) return -1
    if (isScrolledToBottom(source.scrollTop, source.scrollHeight - source.clientHeight)) {
      return headings.length - 1
    }

    let low = 0
    let high = headings.length
    while (low < high) {
      const middle = (low + high) >>> 1
      if (this.sourceLayout.topAt(headings[middle]!.position) <= source.scrollTop + 1) low = middle + 1
      else high = middle
    }
    return low - 1
  }

  scrollToHeading(index: number, behavior: ScrollBehavior = 'smooth'): boolean {
    if (this.mode === 'source') {
      const entry = this.sourceHeadings()[index]
      if (!entry) return false
      if (behavior !== 'instant') this.recordDeparture()
      this.keepManualPosition()
      this.beginHeadingJump(index)
      this.revealSourceRange(entry.position, entry.position, 'start')
      return true
    }
    const entry = this.headingEntries()[index]
    if (!entry) return false
    revealPosition(this.currentEditor.view, entry.position)
    const dom = this.currentEditor.view.nodeDOM(entry.position)
    if (!(dom instanceof HTMLElement)) return false
    if (behavior !== 'instant') this.recordDeparture()
    this.keepManualPosition()
    const { state, view } = this.currentEditor
    const end = entry.position + state.doc.nodeAt(entry.position)!.nodeSize - 1
    view.dispatch(state.tr.setSelection(TextSelection.create(state.doc, end)))
    this.beginHeadingJump(index)
    dom.scrollIntoView?.({ block: 'start', behavior })
    return true
  }

  moveHeading(backwards: boolean): boolean {
    if (this.mode === 'source') {
      const headings = this.sourceHeadings()
      const top = this.elements.source.scrollTop
      const index = backwards
        ? headings.reduce((index, heading) =>
          this.sourceLayout.topAt(heading.position) < top - 1 ? heading.index : index, -1)
        : headings.findIndex(heading => this.sourceLayout.topAt(heading.position) > top + 1)
      return this.scrollToHeading(index)
    }
    const rows = this.getHeadingRows()
    const start = backwards ? rows.length - 1 : 0
    const step = backwards ? -1 : 1
    for (let index = start; index >= 0 && index < rows.length; index += step) {
      const row = rows[index]!
      const top = row.element.getBoundingClientRect().top
      if (backwards ? top < 27 : top > 37) return this.scrollToHeading(row.index)
    }
    return false
  }

  private keepManualPosition(): void {
    if (this.search) this.search.restore = undefined
  }

  private matchInSource(): number | undefined {
    if (this.mode === 'source') return this.elements.source.selectionEnd
    const { state } = this.currentEditor
    const find = findPluginKey.getState(state)
    const match = find?.ranges[find.activeIndex]
    if (!match) return
    const visible = new VisibleText(state.doc)
    const markdown = normalizeLineEndings(this.snapshot().markdown)
    const { body } = parseMarkdownEnvelope(markdown)
    return markdown.length - body.length + correspondingRange(
      visible.text, visible.offsetAt(match.from), visible.offsetAt(match.to), body,
    )[1]
  }

  private captureFindOrigin(): () => void {
    if (this.mode === 'source') {
      const source = this.elements.source
      const { selectionStart, selectionEnd, selectionDirection, scrollTop } = source
      return () => {
        source.setSelectionRange(selectionStart, selectionEnd, selectionDirection)
        source.scrollTop = scrollTop
      }
    }
    const top = window.scrollY
    return () => window.scrollTo({ top, behavior: 'instant' })
  }

  private acceptMatch(): void {
    if (!this.search?.restore) return
    this.keepManualPosition()
    if (this.sourceFind) {
      const source = this.elements.source
      if (this.sourceFind.index >= 0) source.setSelectionRange(source.selectionEnd, source.selectionEnd)
      return
    }
    const { state, view } = this.currentEditor
    const find = findPluginKey.getState(state)
    const match = find?.ranges[find.activeIndex]
    if (match && !find?.needsRefresh) view.dispatch(state.tr.setSelection(TextSelection.create(state.doc, match.to)))
  }

  find(query: string, options: FindOptions = {}, queryId?: number, near?: number): FindResult {
    if (!query) return this.clearFind(true)
    this.search = { query, options, restore: this.search?.restore ?? this.captureFindOrigin() }
    this.findQueryId = queryId
    this.lastFindResult = null
    const origin = !this.findDepartureRecorded && window.webkit?.messageHandlers?.taroScroll
      ? { ...this.scrollUpdate(), departure: this.captureSelectionBookmark() } : null
    let result: FindResult
    if (this.mode === 'source') {
      this.sourceFind = { query, options, index: -1 }
      result = this.findInSource(1, near)
    } else {
      result = setFind(this.currentEditor, query, options, near)
    }
    if (origin && result.total) {
      this.findDepartureRecorded = true
      window.webkit?.messageHandlers?.taroScroll?.postMessage(origin)
    }
    return result
  }

  findNext(): FindResult {
    if (this.search) this.search.restore ??= this.captureFindOrigin()
    return this.mode === 'source' ? this.findInSource(1) : moveFind(this.currentEditor, 1)
  }

  findPrev(): FindResult {
    if (this.search) this.search.restore ??= this.captureFindOrigin()
    return this.mode === 'source' ? this.findInSource(-1) : moveFind(this.currentEditor, -1)
  }

  clearFind(cancel = false): FindResult {
    this.findDepartureRecorded = false
    this.findQueryId = undefined
    if (cancel) this.search?.restore?.()
    else this.acceptMatch()
    this.search = null
    this.sourceFind = null
    return clearFind(this.currentEditor)
  }

  private publishFindResult(result: FindResult): void {
    if (this.findQueryId === undefined ||
        (this.lastFindResult?.total === result.total && this.lastFindResult.activeIndex === result.activeIndex)) return
    this.lastFindResult = result
    this.sendEvent({
      type: 'findResultChanged',
      payload: { docVersion: this.docVersion, queryId: this.findQueryId, ...result },
    })
  }

  private findInSource(direction?: 1 | -1, near?: number): FindResult {
    const source = this.elements.source
    const search = this.sourceFind
    if (!search) return { activeIndex: -1, total: 0 }
    const matches = findTextRanges(source.value, search.query, search.options)
    const total = matches.length
    if (!total) {
      search.index = -1
    } else if (direction !== undefined) {
      search.index = near !== undefined ? nearestMatchIndex(matches, near)
        : search.index < 0 ? (direction === 1 ? 0 : total - 1) : (search.index + direction + total) % total
      const match = matches[search.index]!
      this.revealSourceRange(match.from, match.to)
    } else {
      search.index = Math.max(0, Math.min(search.index, total - 1))
    }
    const result = { activeIndex: search.index, total }
    this.publishFindResult(result)
    return result
  }

  locateProperty(key: string | null, docVersion: number, contentRevision: number): boolean {
    const frontmatter = this.envelope.frontmatter
    if (!frontmatter || this.docVersion !== docVersion || this.contentRevision !== contentRevision
        || this.getState().isComposing) return false
    const line = propertyLine(frontmatter, key)
    this.recordDeparture()
    if (this.setMode('source').mode !== 'source') return false
    const source = this.elements.source
    const lines = source.value.split('\n', line + 1)
    const start = lines.slice(0, line).join('\n').length + 1
    source.focus({ preventScroll: true })
    this.revealSourceRange(start, start + (lines[line]?.length ?? 0))
    return true
  }

  private revealSourceRange(from: number, to: number, block: 'start' | 'center' = 'center'): void {
    const source = this.elements.source
    source.setSelectionRange(from, to)
    const offset = block === 'start' ? 0 : source.clientHeight / 2
    source.scrollTop = Math.max(0, this.sourceLayout.topAt(from) - offset)
  }

  private nodeAt(pos: number) {
    const { doc } = this.currentEditor.state
    return Number.isInteger(pos) && pos >= 0 && pos < doc.content.size ? doc.nodeAt(pos) : null
  }

  private nodeTarget(pos: number, kind: NodeTarget['kind']): NodeTarget {
    return { docVersion: this.docVersion, contentRevision: this.contentRevision, pos, kind }
  }

  performNodeAction(target: NodeTarget, action: 'edit' | 'delete' | 'wrap' | 'copyImage' | 'copyDiagram'): boolean {
    if (this.composing || this.mode === 'source' || target.docVersion !== this.docVersion ||
        target.contentRevision !== this.contentRevision) return false
    const { pos, kind } = target
    const node = this.nodeAt(pos)
    const { view } = this.currentEditor
    const dom = view.nodeDOM(pos)
    if (!node || !(dom instanceof HTMLElement)) return false
    if (kind === 'mermaid' ? node.type.name !== MermaidOrMathFence.name || !mermaidFence(node.attrs.raw)
      : node.type.name !== kind) return false
    if (action === 'wrap' && kind === 'codeBlock') {
      this.toggleCodeWrap(pos)
      return true
    }
    if (action === 'copyImage') {
      const image = dom.querySelector('img')
      if (!image?.naturalWidth) return false
      const canvas = document.createElement('canvas')
      canvas.width = image.naturalWidth
      canvas.height = image.naturalHeight
      const paint = canvas.getContext('2d')
      if (!paint) return false
      paint.drawImage(image, 0, 0)
      const png = canvas.toDataURL().split(',')[1]
      return !!png && this.sendEvent({ type: 'copyImage', payload: { docVersion: this.docVersion, png } }) !== false
    }
    if (action === 'copyDiagram') {
      const button = dom.querySelector<HTMLButtonElement>('.mermaid-copy')
      if (!button || button.disabled) return false
      button.click()
      return true
    }
    if (this.mode !== 'wysiwyg') return false
    if (action === 'delete') {
      view.dispatch(closeHistory(view.state.tr.delete(pos, pos + node.nodeSize)))
      view.focus()
      return true
    }
    if (action !== 'edit') return false
    const name = kind === 'image' ? requestImageSize : kind === 'mermaid' ? requestMermaidEdit : requestCodeLanguage
    const trigger = dom.querySelector('.code-language') ?? dom
    trigger.dispatchEvent(new CustomEvent(name, { bubbles: true, detail: pos }))
    return true
  }

  applyAtNodeTarget(target: NodeTarget, action: NodeTargetAction): boolean {
    if (this.mode !== 'wysiwyg' || !target || target.docVersion !== this.docVersion ||
        target.contentRevision !== this.contentRevision || target.kind !== action.kind) return false
    const { pos } = target
    const node = this.nodeAt(pos)
    const { view } = this.currentEditor
    if (action.kind === 'heading') {
      const { level } = action
      if (this.composing || node?.type.name !== 'heading' || view.state.doc.resolve(pos).depth !== 0 ||
          !Number.isInteger(level) || level < 0 || level > 6) return false
      if (node.attrs.level === level) return true
      const type = level ? view.state.schema.nodes.heading : view.state.schema.nodes.paragraph
      view.dispatch(closeHistory(view.state.tr.setNodeMarkup(pos, type, level ? { level } : null)))
      return true
    }
    if (action.kind === 'image') {
      return node?.type.name === 'image' && updateImageWidth(view, pos, action.width)
    }
    if (action.kind === 'codeBlock') {
      if (node?.type.name !== 'codeBlock') return false
      const language = action.language.trim() || null
      if (node.attrs.language === language) return true
      view.dispatch(closeHistory(view.state.tr.setNodeMarkup(pos, undefined, { ...node.attrs, language })))
      return true
    }
    if (node?.type.name !== MermaidOrMathFence.name) return false
    const fence = mermaidFence(node.attrs.raw)
    if (!fence) return false
    if (action.source === fence.source) return true
    const raw = fence.replaceSource(action.source)
    view.dispatch(closeHistory(view.state.tr.setNodeMarkup(pos, undefined, { ...node.attrs, raw })))
    view.focus()
    return true
  }

  pastePlainText(text: string, docVersion: number): boolean {
    if (this.mode !== 'wysiwyg' || docVersion !== this.docVersion) return false
    return pasteContent(this.currentEditor, { text, literal: true })
  }

  execCommand(command: EditorCommand, payload: CommandPayload = {}): boolean {
    if (this.mode !== 'wysiwyg') return false
    const editor = this.currentEditor
    const focused = document.activeElement
    const auxiliaryInput = focused?.matches('input, textarea, select') && editor.view.dom.contains(focused)
    if (command === 'undo' || command === 'redo') return editor.commands[command]()
    if (auxiliaryInput) return false
    const chain = editor.chain().focus()
    switch (command) {
      case 'bold': return chain.toggleBold().run()
      case 'italic': return chain.toggleItalic().run()
      case 'strike': return chain.toggleStrike().run()
      case 'inlineCode': return chain.toggleCode().run()
      case 'heading': {
        const level = payload.level
        if (level === 0) return chain.setParagraph().run()
        if (!level || level < 1 || level > 6) return false
        return chain.toggleHeading({ level: level as 1 | 2 | 3 | 4 | 5 | 6 }).run()
      }
      case 'bulletList': return chain.toggleBulletList().run()
      case 'orderedList': return chain.toggleOrderedList().run()
      case 'taskList': return chain.toggleTaskList().run()
      case 'blockquote': return chain.toggleBlockquote().run()
      case 'codeBlock': return chain.toggleCodeBlock().run()
      case 'horizontalRule': return chain.setHorizontalRule().run()
      case 'link': return payload.href
        ? chain.extendMarkRange('link').setLink({ href: payload.href }).run()
        : chain.extendMarkRange('link').unsetLink().run()
      case 'addRowBefore':
      case 'addRowAfter':
      case 'addColumnBefore':
      case 'addColumnAfter':
      case 'deleteRow':
      case 'deleteColumn':
      case 'deleteTable':
        return editTable(editor, command)
      case 'insertTable': return this.insertTable(payload)
      default: return false
    }
  }

  private insertTable(payload: CommandPayload): boolean {
    const rows = Math.max(1, payload.rows ?? 2)
    const columns = Math.max(1, payload.columns ?? 2)
    return this.currentEditor.chain().focus().insertTable({
      rows,
      cols: columns,
      withHeaderRow: true,
    }).command(({ tr }) => {
      let tablePosition: number | null = null
      for (let depth = tr.selection.$from.depth; depth > 0; depth -= 1) {
        if (tr.selection.$from.node(depth).type.name === 'table') {
          tablePosition = tr.selection.$from.before(depth)
          break
        }
      }
      const table = tablePosition === null ? null : tr.doc.nodeAt(tablePosition)
      const header = table?.firstChild
      if (tablePosition === null || !table || !header) return false

      tr.setNodeMarkup(tablePosition, undefined, { ...table.attrs, compactMarkdown: true })
      const headerCells: number[] = []
      header.forEach((_cell, offset) => headerCells.push(tablePosition + offset + 2))
      let headerTextLength = 0
      for (let index = headerCells.length - 1; index >= 0; index -= 1) {
        const text = `Column ${index + 1}`
        tr.insertText(text, headerCells[index]! + 2)
        headerTextLength += text.length
      }
      const firstBodyCell = table.childCount > 1
        ? tablePosition + header.nodeSize + 2
        : headerCells[0]!
      const cursor = firstBodyCell + 2 + headerTextLength
      tr.setSelection(TextSelection.near(tr.doc.resolve(cursor))).scrollIntoView()
      return true
    }).run()
  }

  dropTarget(x: number, y: number) {
    if (this.mode === 'readonly' || this.composing) return null
    const bookmark = this.captureSelectionBookmark()
    if (this.mode === 'source') {
      const caret = this.sourceLayout.caretAt(x, y)
      if (!caret) return null
      bookmark.from = bookmark.to = caret.offset
      return { bookmark, x: caret.x, y: caret.y, height: caret.height }
    }
    const { view, state } = this.currentEditor
    const point = view.posAtCoords({ left: x, top: y })
    if (!point) return null
    const parent = state.doc.resolve(point.pos).parent
    if (!parent.inlineContent || parent.type.spec.code) return null
    const rect = view.coordsAtPos(point.pos)
    bookmark.from = bookmark.to = point.pos
    return { bookmark, x: rect.left, y: rect.top, height: rect.bottom - rect.top }
  }

  private linkRect({ from, to }: SelectionBookmark) {
    const { view } = this.currentEditor
    if (from === to) {
      const { left, top, bottom } = view.coordsAtPos(from)
      return { x: left, y: top, width: 0, height: bottom - top }
    }
    const start = view.domAtPos(from)
    const end = view.domAtPos(to)
    const selection = document.createRange()
    selection.setStart(start.node, start.offset)
    selection.setEnd(end.node, end.offset)
    const visible = Array.from(selection.getClientRects()).find(r => r.bottom > 0 && r.top < innerHeight)
    if (visible) return { x: visible.x, y: visible.y, width: visible.width, height: visible.height }
  }

  captureLinkSelection(bookmark = this.captureSelectionBookmark()) {
    if (this.mode !== 'wysiwyg' || bookmark.mode !== this.mode || this.composing ||
        bookmark.docVersion !== this.docVersion || bookmark.contentRevision !== this.contentRevision) return null
    const { doc, schema } = this.currentEditor.state
    const link = schema.marks.link!
    const rect = this.linkRect(bookmark)
    const range = getMarkRange(doc.resolve(bookmark.from), link)
    if (range && bookmark.to <= range.to) {
      const href = link.isInSet(doc.nodeAt(range.from)!.marks)?.attrs.href as string
      return { rect, bookmark: { ...bookmark, ...range }, text: doc.textBetween(range.from, range.to), href }
    }
    return { rect, bookmark, text: doc.textBetween(bookmark.from, bookmark.to, '\n') }
  }

  captureSelectionBookmark(): SelectionBookmark {
    const context = {
      docVersion: this.docVersion,
      contentRevision: this.contentRevision,
      mode: this.mode,
    }
    if (this.mode === 'source') {
      return {
        ...context,
        from: this.elements.source.selectionStart,
        to: this.elements.source.selectionEnd,
      }
    }
    const { from, to } = this.currentEditor.state.selection
    return { ...context, from, to }
  }

  applyAtBookmark(bookmark: SelectionBookmark, action: BookmarkAction): boolean {
    if (this.mode === 'readonly' || this.composing || bookmark.docVersion !== this.docVersion
      || bookmark.contentRevision !== this.contentRevision || bookmark.mode !== this.mode) return false
    if (this.mode === 'source') {
      const source = this.elements.source
      if (action.type === 'selectAll') {
        source.focus()
        source.select()
        return true
      }
      if (action.type === 'command') return false
      if (action.type === 'cut' || action.type === 'paste') {
        source.focus()
        source.setSelectionRange(bookmark.from, bookmark.to)
        const text = action.type === 'cut' ? '' : action.text
        if (document.execCommand?.('insertText', false, text)) return true
        source.setRangeText(text, bookmark.from, bookmark.to, 'end')
        source.dispatchEvent(new Event('input', { bubbles: true }))
        return true
      }
      const selected = source.value.slice(bookmark.from, bookmark.to)
      let replacement = ''
      if (action.type === 'insertText') replacement = action.text
      if (action.type === 'insertLink') {
        const label = (action.text ?? (selected || action.href)).replace(/([\\[\]])/g, '\\$1')
        replacement = `[${label}](${action.href})`
      }
      if (action.type === 'insertImage') {
        const title = action.title ? ` "${action.title.replace(/(["\\])/g, '\\$1')}"` : ''
        const images = [`![${action.alt ?? ''}](${markdownImageDestination(action.src)}${title})`]
        for (const src of action.additionalSources ?? []) images.push(`![](${markdownImageDestination(src)})`)
        replacement = images.join(' ')
      }
      if (action.type === 'insertImage' || action.type === 'insertLink') {
        // Editing through WebKit keeps the textarea's native undo history.
        const { selectionStart, selectionEnd, selectionDirection } = source
        source.focus()
        source.setSelectionRange(bookmark.from, bookmark.to)
        if (document.execCommand('insertText', false, replacement)) return true
        source.setSelectionRange(selectionStart, selectionEnd, selectionDirection)
        return false
      }
      source.setRangeText(replacement, bookmark.from, bookmark.to, 'select')
      source.dispatchEvent(new Event('input', { bubbles: true }))
      source.focus()
      return true
    }

    const maximum = this.currentEditor.state.doc.content.size
    const from = Math.min(Math.max(0, bookmark.from), maximum)
    const to = Math.min(Math.max(from, bookmark.to), maximum)
    const range = { from, to }
    if (action.type === 'selectAll') return this.currentEditor.commands.selectAll()
    if (action.type === 'command' || action.type === 'paste' || action.type === 'cut') {
      const editor = this.currentEditor
      editor.commands.setTextSelection(range)
      editor.view.focus()
      if (action.type === 'command') return this.execCommand(action.command, action.payload)
      if (action.type === 'cut') return editor.commands.deleteSelection()
      return pasteContent(editor, action)
    }
    if (action.type === 'insertImage') {
      const { state, view } = this.currentEditor
      const image = state.schema.nodes.image!
      const images = [image.create({ src: action.src, alt: action.alt ?? '', title: action.title ?? null })]
      for (const src of action.additionalSources ?? []) images.push(image.create({ src }))
      const content = images.flatMap((node, index) => index === 0 ? [node] : [state.schema.text(' '), node])
      const tr = closeHistory(state.tr)
      tr.setSelection(TextSelection.between(tr.doc.resolve(from), tr.doc.resolve(to)))
      tr.replaceSelection(new Slice(Fragment.fromArray(content), 0, 0))
      // The schema may drop images when fitting the slice into a text-only node.
      const missing = new Set(images)
      tr.doc.descendants(node => { missing.delete(node) })
      if (missing.size > 0) return false
      view.dispatch(tr.scrollIntoView())
      view.focus()
      return true
    }
    const chain = this.currentEditor.chain().focus().setTextSelection(range)
    if (action.type === 'insertText') return chain.insertContent(action.text).run()
    if (action.text || from === to) {
      return chain.insertContent({
        type: 'text',
        text: action.text ?? action.href,
        marks: [{ type: 'link', attrs: { href: action.href } }],
      }).run()
    }
    return chain.extendMarkRange('link').setLink({ href: action.href }).run()
  }

  destroy(): void {
    this.resetActiveHeadingTracking()
    this.abortController.abort()
    this.sourceLineNumbers.destroy()
    this.sourceLayout.destroy()
    this.currentEditor.destroy()
  }
}
