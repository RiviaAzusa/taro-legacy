export type EditorMode = 'wysiwyg' | 'readonly' | 'source'
export type EditorTheme = 'light' | 'dark'

export type FrontmatterEntry =
  | { key: string; value: string; isEmpty?: true }
  | { key: string; values: string[] }

export interface FrontmatterDetails {
  entries: FrontmatterEntry[]
  error?: string
}

export interface DocumentDetails {
  contentRevision: number
  frontmatter: FrontmatterDetails | null
}

export interface FrontmatterState extends FrontmatterDetails {
  format: 'yaml' | 'toml'
  raw: string
  data: Readonly<Record<string, unknown>> | null
}

export interface ViewportRect {
  x: number
  y: number
  width: number
  height: number
}

export interface EditorStateSnapshot {
  mode: EditorMode
  dirty: boolean
  docVersion: number
  isComposing: boolean
  selectionText: string
}

export interface LoadDocumentRequest {
  markdown: string
  draftMarkdown?: string
  showSourceLineNumbers?: boolean
  defaultCodeWrap?: boolean
  foldedHeadings?: string[]
  codeWrapOverrides?: Record<string, boolean>
  baseUrl?: string
  mode?: EditorMode
  docVersion: number
}

export interface ExternalReloadRequest {
  markdown: string
  baseUrl?: string
  docVersion: number
  expectedDocVersion: number
}

export type ExternalReloadResult =
  | { applied: true }
  | { applied: false; reason: 'composing' | 'version-mismatch' | 'dirty' | 'not-ready' }

export interface HeadingItem {
  anchor: string
  id: string
  level: number
  text: string
  index: number
}

export interface Outline {
  docVersion: number
  items: HeadingItem[]
}

export interface FindOptions {
  beginsWith?: boolean
}

export interface FindResult {
  activeIndex: number
  total: number
}

export type EditorCommand =
  | 'bold'
  | 'italic'
  | 'strike'
  | 'inlineCode'
  | 'heading'
  | 'bulletList'
  | 'orderedList'
  | 'taskList'
  | 'blockquote'
  | 'codeBlock'
  | 'horizontalRule'
  | 'link'
  | 'insertTable'
  | 'addRowBefore'
  | 'addRowAfter'
  | 'addColumnBefore'
  | 'addColumnAfter'
  | 'deleteRow'
  | 'deleteColumn'
  | 'deleteTable'
  | 'undo'
  | 'redo'

export interface CommandPayload {
  level?: number
  href?: string
  rows?: number
  columns?: number
}

export interface ReadingPosition {
  path: string
  paragraph: number
  fraction: number
  progress: number
}

export interface SelectionBookmark {
  docVersion: number
  contentRevision: number
  mode: EditorMode
  from: number
  to: number
}

export interface NodeTarget {
  docVersion: number
  contentRevision: number
  pos: number
  kind: 'codeBlock' | 'image' | 'mermaid' | 'heading'
}

export type NodeTargetAction =
  | { kind: 'heading'; level: number }
  | { kind: 'codeBlock'; language: string }
  | { kind: 'image'; width: number | null }
  | { kind: 'mermaid'; source: string }

export interface EditorMenuContext {
  mode: EditorMode
  docVersion: number
  bookmark: SelectionBookmark
  cellBookmark?: SelectionBookmark
  localMarkdown?: boolean
  localImage?: boolean
  hit: 'canvas' | 'image' | 'codeBlock' | 'mermaid' | 'link' | 'table'
  selectionText: string
  markdown?: string
  target?: NodeTarget
  href?: string
  resolvedHref?: string
  src?: string
  text?: string
  language?: string
  wrapping?: boolean
}

export type BookmarkAction =
  | { type: 'command'; command: EditorCommand; payload?: CommandPayload }
  | { type: 'paste'; text: string; html?: string; literal: boolean }
  | { type: 'cut' }
  | { type: 'selectAll' }
  | { type: 'insertText'; text: string }
  | { type: 'insertLink'; href: string; text?: string }
  | { type: 'insertImage'; src: string; alt?: string; title?: string; additionalSources?: string[] }

export interface TaroEditorBridge {
  loadDocument(request: LoadDocumentRequest): EditorStateSnapshot
  applyExternalReload(request: ExternalReloadRequest): ExternalReloadResult
  getMarkdown(): string
  getDocumentDetails(): DocumentDetails
  markSaved(markdown: string, docVersion: number): boolean
  setAssetBaseUrl(baseUrl: string): void
  getState(): EditorStateSnapshot
  setMode(mode: EditorMode): EditorStateSnapshot
  setTheme(theme: EditorTheme): void
  setLanguage(language: string): void
  setZoom(factor: number): void
  setSourceLineNumbers(visible: boolean): void
  preparePDF(): Promise<{ width: number; height: number; headings: { level: number; text: string; top: number }[] }>
  getFoldedHeadings(): string[]
  setFoldedHeadings(keys: string[]): void
  setDefaultCodeWrap(enabled: boolean): void
  getOutline(): Outline
  getSectionMarkdown(index: number): string | null
  linkHeadings(markdown: string): HeadingItem[]
  headingIndex(fragment: string): number
  dropTarget(x: number, y: number): { bookmark: SelectionBookmark; x: number; y: number; height: number } | null
  getActiveHeading(): number
  locateProperty(key: string | null, docVersion: number, contentRevision: number): boolean
  restoreReadingPosition(position: ReadingPosition | null, fallback: number, bookmark: SelectionBookmark | null): number
  scrollToHeading(index: number, behavior?: ScrollBehavior): boolean
  moveHeading(backwards: boolean): boolean
  find(query: string, options?: FindOptions, queryId?: number): FindResult
  findNext(): FindResult
  findPrev(): FindResult
  clearFind(cancel?: boolean): FindResult
  performNodeAction(target: NodeTarget, action: 'edit' | 'delete' | 'wrap' | 'copyImage' | 'copyDiagram'): boolean
  applyAtNodeTarget(target: NodeTarget, action: NodeTargetAction): boolean
  execCommand(command: EditorCommand, payload?: CommandPayload): boolean
  pastePlainText(text: string, docVersion: number): boolean
  captureLinkSelection(bookmark?: SelectionBookmark): { bookmark: SelectionBookmark; text: string; href?: string; rect?: ViewportRect } | null
  captureSelectionBookmark(): SelectionBookmark
  applyAtBookmark(bookmark: SelectionBookmark, action: BookmarkAction): boolean
}

export type NativeEvent = {
  [Type in keyof NativeEventPayloads]: {
    type: Type
    payload: NativeEventPayloads[Type]
  }
}[keyof NativeEventPayloads]

export interface NativeEventPayloads {
  contextMenu: EditorMenuContext
  ready: { version: 1 }
  compositionChanged: { docVersion: number; isComposing: boolean }
  dirtyChanged: { docVersion: number; dirty: boolean }
  contentChanged: { docVersion: number; dirty: boolean; markdown?: string; details: DocumentDetails }
  findResultChanged: FindResult & { docVersion: number; queryId: number }
  saveConfirmed: { docVersion: number; dirty: boolean; markdown?: string }
  selectionChanged: {
    docVersion: number
    bookmark?: SelectionBookmark
    selectionText: string
  }
  outlineChanged: Outline
  activeHeadingChanged: { docVersion: number; index: number }
  modeChanged: { docVersion: number; mode: EditorMode; details?: DocumentDetails }
  linkClicked: { docVersion: number; href: string; resolvedHref: string; openInNewTab?: boolean }
  headingClicked: {
    docVersion: number
    target: NodeTarget
    level: number
    rect: ViewportRect
  }
  codeLanguageClicked: {
    docVersion: number
    target: NodeTarget
    language: string
    rect: ViewportRect
  }
  imageSizeClicked: {
    docVersion: number
    target: NodeTarget
    width: number | null
    naturalWidth: number
    rect: ViewportRect
  }
  mermaidEditClicked: {
    docVersion: number
    target: NodeTarget
    source: string
    rect?: ViewportRect
  }
  foldedHeadingsChanged: { docVersion: number; keys: string[] }
  codeWrapChanged: { docVersion: number; overrides: Record<string, boolean> }
  copyCode: { docVersion: number; text: string }
  copyImage: { docVersion: number; png: string }
  contentError: { docVersion: number; mode: 'source'; message: string }
}

declare global {
  interface Window {
    __taroEditor: TaroEditorBridge
    webkit?: {
      messageHandlers?: {
        taroEditor?: { postMessage(message: NativeEvent): void }
        taroScroll?: { postMessage(message: { docVersion: number; scrollY: number; position: ReadingPosition; departure?: SelectionBookmark }): void }
      }
    }
  }
}

export function postToNative(message: NativeEvent): boolean {
  const host = window.webkit?.messageHandlers?.taroEditor
  if (!host) return false
  host.postMessage(message)
  return true
}
