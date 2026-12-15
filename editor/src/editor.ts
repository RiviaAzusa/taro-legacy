import { Editor, Extension, mergeAttributes, type JSONContent, type Mark, type Node as TiptapNode } from '@tiptap/core'
import CodeBlockLowlight, { type CodeBlockLowlightOptions } from '@tiptap/extension-code-block-lowlight'
import { closeHistory } from '@tiptap/pm/history'
import { NodeSelection, Plugin, TextSelection, type Transaction } from '@tiptap/pm/state'
import { Decoration, DecorationSet } from '@tiptap/pm/view'
import { ListItem, OrderedList, TaskItem, TaskList } from '@tiptap/extension-list'
import { Paragraph } from '@tiptap/extension-paragraph'
import { TableKit } from '@tiptap/extension-table'
import StarterKit from '@tiptap/starter-kit'
import { common, createLowlight } from 'lowlight'
import { copyPlainText, MarkdownClipboard } from './clipboard.ts'
import { HeadingFold } from './heading-fold.ts'
import { EndOfDocument, focusDocumentEnd } from './end-of-document.ts'
import { Find } from './find.ts'
import { InlineCode, MarkdownEscape, MarkdownWithCodeSpans } from './inline-code.ts'
import { bindCopyAction, blockAction } from './block-actions.ts'
import { editorStrings } from './language.ts'
import { BlockComposition } from './block-composition.ts'
import { isMermaidFence } from './mermaid/fence.ts'
import { rawMarkdownExtensions } from './raw-nodes.ts'
import { MarkdownTable, TableUX } from './table-ux.ts'
import { MarkdownTyping } from './markdown-typing.ts'
import { TabIndent } from './tab-indent.ts'

const IMEKeyGuard = Extension.create({
  name: 'imeKeyGuard',
  priority: 1400,

  addProseMirrorPlugins() {
    let endedAt = -Infinity
    let endedEmpty = false
    return [new Plugin({
      props: {
        handleDOMEvents: {
          compositionstart() {
            endedAt = -Infinity
            endedEmpty = false
            return false
          },
          compositionend(_view, event) {
            endedAt = performance.now()
            endedEmpty = event.data === ''
            return false
          },
          keydown(view, event) {
            const imeKey = event.keyCode === 229
            const recentlyEnded = imeKey && performance.now() - endedAt < 500
            const confirmsComposition = (event.key === 'Enter' || event.key === 'Tab') &&
              (event.isComposing || (imeKey && view.composing) || recentlyEnded)
            // WebKit reports the same Backspace after the IME has erased the last marked character.
            const clearedComposition = event.key === 'Backspace' && recentlyEnded && endedEmpty &&
              !event.isComposing && !view.composing
            endedAt = -Infinity
            endedEmpty = false
            if (!view.editable || (!confirmsComposition && !clearedComposition)) {
              return false
            }
            event.preventDefault()
            return true
          },
        },
      },
    })]
  },
})

const lowlight = createLowlight(common)

const EditorSelection = Extension.create({
  name: 'editorSelection',

  addProseMirrorPlugins() {
    return [new Plugin({
      props: {
        decorations(state) {
          const { from, to, empty } = state.selection
          if (empty) {
            const { $head } = state.selection
            if ($head.depth === 1 && $head.parent.type.name === 'heading') {
              return DecorationSet.create(state.doc, [Decoration.node($head.before(), $head.after(), {
                class: 'heading-caret',
              })])
            }
            const last = $head.nodeBefore
            if ($head.nodeAfter || !last || !['hardBreak', 'softBreak'].includes(last.type.name)) return null
            // Give the final visual line an inline box with the surrounding font metrics.
            return DecorationSet.create(state.doc, [Decoration.node(from - last.nodeSize, from, {
              nodeName: 'span', class: 'taro-break-caret',
            })])
          }
          const nodeSelection = state.selection instanceof NodeSelection ? state.selection.from : -1
          const decorations: Decoration[] = []
          state.doc.nodesBetween(from, to, (node, position) => {
            if (node.isAtom && (!node.isInline || node.type.name === 'image') && position !== nodeSelection) {
              decorations.push(Decoration.node(position, position + node.nodeSize, {
                class: 'taro-selected-block',
              }))
            }
          })
          return DecorationSet.create(state.doc, decorations)
        },
      },
    })]
  },
})

const nativeRichTextFormatting = new Set([
  'formatBold', 'formatItalic', 'formatUnderline', 'formatStrikeThrough',
  'formatSuperscript', 'formatSubscript',
  'formatJustifyFull', 'formatJustifyCenter', 'formatJustifyRight', 'formatJustifyLeft',
  'formatFontColor', 'formatFontName', 'formatBackColor', 'formatRemove',
  'formatSetBlockTextDirection', 'formatSetInlineTextDirection',
])

// Format commands are dispatched by the native menu. Keep the schema,
// commands and structural editing keys in place.
const NativeMenuStarterKit = StarterKit.extend({
  addExtensions() {
    return (this.parent?.() ?? []).map(extension => {
      switch (extension.name) {
        case 'bold':
        case 'italic':
          return (extension as Mark).extend({
            addKeyboardShortcuts: () => ({}),
            addAttributes() {
              return { delimiter: { default: null, rendered: false } }
            },
            parseMarkdown(token, helpers) {
              return helpers.applyMark(extension.name, helpers.parseInline(token.tokens ?? []), {
                delimiter: token.raw?.startsWith('_') ? '_' : null,
              })
            },
            renderMarkdown(node, helpers) {
              const delimiter = (node.attrs?.delimiter ?? '*').repeat(extension.name === 'bold' ? 2 : 1)
              return delimiter + helpers.renderChildren(node) + delimiter
            },
          })
        case 'link':
          return (extension as Mark).extend({ exitable: false })
        case 'bulletList':
          return (extension as TiptapNode).extend({
            addKeyboardShortcuts: () => ({}),
            addAttributes() {
              return { marker: { default: null, rendered: false } }
            },
            parseMarkdown(token, helpers) {
              if (token.ordered || !token.items) return []
              return helpers.createNode('bulletList', { marker: bulletMarker(token.items[0]?.raw) },
                helpers.parseChildren(token.items))
            },
          })
        case 'strike':
        case 'heading':
          return extension.extend({ addKeyboardShortcuts: () => ({}) })
        case 'blockquote':
          return extension.extend({
            addKeyboardShortcuts() {
              const shortcuts = { ...this.parent?.() }
              delete shortcuts['Mod-Shift-b']
              return shortcuts
            },
          })
        case 'undoRedo':
          return extension.extend({
            addKeyboardShortcuts() {
              const shortcuts = { ...this.parent?.() }
              delete shortcuts['Mod-y']
              return shortcuts
            },
          })
        default:
          return extension
      }
    })
  },
})

function bulletMarker(raw?: string): string | null {
  return /^ {0,3}([+*])[ \t]/.exec(raw ?? '')?.[1] ?? null
}

// Tiptap's lettered-list tokenizer adds one space to fenced code on each parse.
// CommonMark's numeric lists already cover the document format supported here.
export const CommonMarkOrderedList = OrderedList.extend({
  addAttributes() {
    return { ...this.parent?.(), delimiter: { default: null, rendered: false } }
  },
  addKeyboardShortcuts: () => ({}),
  markdownTokenizer: {
    name: 'orderedList',
    level: 'block',
    start: () => -1,
    tokenize: () => undefined,
  },
  parseMarkdown: (token, helpers) => {
    if (token.type !== 'list' || !token.ordered) return []
    return {
      type: 'orderedList',
      attrs: {
        start: token.start ?? 1,
        delimiter: /^ {0,3}\d{1,9}\)/.test(token.items?.[0]?.raw ?? '') ? ')' : null,
      },
      content: helpers.parseChildren(token.items ?? []),
    }
  },
})

const MarkdownTaskList = TaskList.extend({
  addAttributes() {
    return { marker: { default: null, rendered: false } }
  },
  addKeyboardShortcuts: () => ({}),
  // Run ahead of the default list handlers (priority 100) to split mixed GFM
  // list tokens into task and bullet lists before BulletList claims them.
  priority: 110,
  markdownTokenName: 'list',
  markdownTokenizer: {
    name: 'taskList',
    level: 'block',
    start: () => -1,
    tokenize: () => undefined,
  },
  parseMarkdown(token, helpers) {
    if (token.ordered || !token.items?.length) return []

    const items = token.items.map(item => {
      if (item.task) return { item, checked: Boolean(item.checked), prefix: '' }

      // Marked only sets `task` if the checkbox is followed by non-blank text.
      const inlines = item.tokens?.[0]?.tokens
      const first = inlines?.[0]
      const marker = first?.type === 'text' ? /^\[([ xX])\](?:[ \t]+|$)/.exec(first.raw ?? '') : null
      if (!marker || (marker[0].endsWith(']') && inlines?.length !== 1)) {
        return { item, checked: null, prefix: '' }
      }
      return { item, checked: marker[1]?.toLowerCase() === 'x', prefix: marker[0] }
    })
    if (items.every(({ checked }) => checked === null)) return []

    const lists: { type: 'taskList' | 'bulletList'; attrs: { marker: string | null }; content: JSONContent[] }[] = []
    for (const { item, checked, prefix } of items) {
      const type = checked === null ? 'bulletList' : 'taskList'
      let list = lists.at(-1)
      if (list?.type !== type) {
        list = { type, attrs: { marker: bulletMarker(item.raw) }, content: [] }
        lists.push(list)
      }
      if (checked === null) {
        list.content.push(...helpers.parseChildren([item]))
        continue
      }

      // Marked puts the checkbox inside the leading paragraph for loose lists,
      // and before the leading text block for tight lists.
      const blocks = (item.tokens ?? []).filter(block => block.type !== 'checkbox').map((block, index) => {
        if (block.type !== 'paragraph' && block.type !== 'text') return block
        const tokens = block.tokens?.filter(inline => inline.type !== 'checkbox')
        const first = tokens?.[0]
        if (index === 0 && prefix && tokens && first) {
          const text = first.text?.slice(prefix.length)
          if (text) tokens[0] = { ...first, text, raw: first.raw?.slice(prefix.length) }
          else tokens.shift()
        }
        return { ...block, type: 'paragraph', tokens }
      })
      const content = helpers.parseChildren(blocks)
      if (content[0]?.type !== 'paragraph') content.unshift({ type: 'paragraph' })
      list.content.push({ type: 'taskItem', attrs: { checked }, content })
    }
    return lists
  },
})

function matchFenceMarker(line: string): { char: string; length: number; rest: string; indent: number } | null {
  const stripped = line.replace(/^(?:[ \t]*>(?:[ \t]?)|[ \t]*(?:[-*+]|\d+[.)])[ \t]+)*/g, '')
  const match = stripped.match(/^([ \t]*)(`{3,}|~{3,})(.*)$/)
  const marker = match?.[2]
  if (!marker) return null
  const prefixLength = line.length - stripped.length + (match[1]?.length ?? 0)
  return { char: marker.charAt(0), length: marker.length, rest: match[3] ?? '', indent: prefixLength }
}

function trimBlankLinesOutsideFences(text: string): string {
  let fenceChar = ''
  let fenceLength = 0
  let fenceIndent = 0
  return text
    .split('\n')
    .map(line => {
      const fence = matchFenceMarker(line)
      if (!fenceChar && fence) {
        fenceChar = fence.char
        fenceLength = fence.length
        fenceIndent = fence.indent
        return line
      }
      if (fenceChar) {
        if (fence && fence.char === fenceChar && fence.length >= fenceLength && !fence.rest.trim()) {
          fenceChar = ''
          fenceLength = 0
          fenceIndent = 0
          return line
        }
        // Only strip list-indentation padding on truly empty code lines; preserve intentional code whitespace.
        if (!line.trim() && line.length <= fenceIndent) return ''
        return line
      }
      return line.trim() ? line : ''
    })
    .join('\n')
}

function hasUnsafeNestedLink(markdown: string): boolean {
  let fenceChar = ''
  let fenceLength = 0
  for (const line of markdown.split('\n')) {
    const fence = matchFenceMarker(line)
    if (!fenceChar && fence) {
      fenceChar = fence.char
      fenceLength = fence.length
      continue
    }
    if (fenceChar) {
      if (fence && fence.char === fenceChar && fence.length >= fenceLength && !fence.rest.trim()) {
        fenceChar = ''
        fenceLength = 0
      }
      continue
    }
    // Strip inline code spans and backslash-escaped brackets before testing.
    const plain = line.replace(/(`+)[^`]*?\1/g, '').replace(/\\[\[\]()]/g, '')
    if (/\[\[[^\]\n]+\]\([^)\n]+\)\]\([^)\n]+\)/.test(plain)) return true
  }
  return false
}

// A code-only list item has an empty paragraph before its code block. Move the
// opening fence onto the marker line so Markdown readers retain the list item.
export const MarkdownListItem = ListItem.extend({
  renderMarkdown(node, helpers, context) {
    const attrs = context.meta?.parentAttrs
    const ordered = context.parentType === 'orderedList'
    const start = attrs?.start as number | undefined
    // The upstream list item renderer treats 0 as a missing start.
    const renderContext = ordered && start === 0
      ? { ...context, index: context.index + 1, meta: { ...context.meta, parentAttrs: { ...attrs, start: -1 } } }
      : context
    let output = this.parent?.(node, helpers, renderContext) ?? ''
    if (ordered && attrs?.delimiter === ')') output = output.replace(/^(\d+)\./, '$1)')
    else if (context.parentType === 'bulletList' && attrs?.marker) output = String(attrs.marker) + output.slice(1)
    const hasLeadingText = Boolean(node.content?.[0]?.content?.length)
    const next = node.content?.[1]
    const hasCodeBlock = next?.type === 'codeBlock'
      || (next?.type === 'mermaidOrMathFence' && isMermaidFence(String(next.attrs?.raw)))
    if (hasLeadingText && next?.type === 'codeBlock') {
      output = output.replace(/\n(?=[ \t]+(?:`{3,}|~{3,}))/, '\n\n')
    } else if (!hasLeadingText && hasCodeBlock) {
      output = output.replace(/^([-*+]|\d+[.)]) (?:&nbsp;)?\n[ \t]+(?=`{3,}|~{3,})/, '$1 ')
    }
    return trimBlankLinesOutsideFences(output)
  },
})

const MarkdownTaskItem = TaskItem.extend({
  renderMarkdown(node, helpers, context) {
    const output = this.parent?.(node, helpers, context) ?? ''
    const marker = context.meta?.parentAttrs?.marker
    return marker ? String(marker) + output.slice(1) : output
  },
})

export const MarkdownParagraph = Paragraph.extend({
  // ProseMirror fills block+ with the first generatable block in schema order.
  // Keep the raw fence parser ahead of the regular code fence parser.
  priority: 1300,
  parseMarkdown(token, helpers) {
    if (token.tokens?.length === 1 && token.tokens[0]?.type === 'image') {
      return { type: 'paragraph', content: helpers.parseInline(token.tokens) }
    }
    return this.parent?.(token, helpers) ?? []
  },
  renderMarkdown(node, helpers, context) {
    const markdown = this.parent?.(node, helpers, context) ?? ''
    return markdown.replace(/^ +/, spaces => '&#32;'.repeat(spaces.length))
  },
})

export const requestCodeLanguage = 'taro-request-code-language'

const codeFenceOpening = /^( {0,3})(`{3,}|~{3,})([^\n]*)/

export const FencedCodeBlock = CodeBlockLowlight.extend<CodeBlockLowlightOptions & {
  onCopyCode?: (text: string) => boolean
  onToggleCodeWrap?: (pos: number) => void
}>({
  addAttributes() {
    return {
      ...this.parent?.(),
      fence: { default: null, rendered: false },
    }
  },
  parseMarkdown(token, helpers) {
    const opening = codeFenceOpening.exec(token.raw ?? '')
    if (!opening) return this.parent?.(token, helpers) ?? []
    const [, indent = '', marker = '', info = ''] = opening
    const lines = (token.raw ?? '').replace(/\n+$/, '').split('\n')
    const last = lines.length > 1 ? lines.at(-1) ?? '' : ''
    const end = /^([ ]{0,3})(`{3,}|~{3,})([ \t]*)$/.exec(last)
    const closingMarker = end?.[2] ?? ''
    const closing = closingMarker[0] === marker[0] && closingMarker.length >= marker.length ? last : ''
    const language = /^\S+/.exec(info.trimStart())?.[0] ?? ''
    const text: string = token.text ?? ''
    const code = indent && marker[0] === '~'
      ? text.replace(new RegExp(`^ {1,${indent.length}}`, 'gm'), '')
      : text
    return helpers.createNode('codeBlock', {
      language: language || null,
      fence: indent || marker !== '```' || info !== language || closing !== marker
        ? { indent, marker, info, closing }
        : null,
    }, code ? [helpers.createTextNode(code)] : [])
  },
  addKeyboardShortcuts() {
    const shortcuts = { ...this.parent?.() }
    delete shortcuts['Mod-Alt-c']
    return {
      ...shortcuts,
      ArrowDown: props => {
        const { state, view } = this.editor
        const { selection } = state
        if (!view.editable || view.composing || !(selection instanceof TextSelection) || !selection.empty) return false
        const { $head } = selection
        if ($head.parent.type !== this.type) return false
        if ($head.depth !== 1 || $head.after() !== state.doc.content.size) return shortcuts.ArrowDown?.(props) ?? false
        if (!view.endOfTextblock('down')) return false
        focusDocumentEnd(view, true)
        return true
      },
      Backspace: () => {
        const { state, view } = this.editor
        const { selection } = state
        if (!this.editor.isEditable || view.composing || !(selection instanceof TextSelection) || !selection.empty) return false
        const { $head } = selection
        if ($head.parent.type !== this.type || $head.parentOffset !== 0) return false
        if ($head.parent.textContent.startsWith('\n')) {
          const tr = closeHistory(state.tr).delete($head.pos, $head.pos + 1)
          view.dispatch(tr.setSelection(TextSelection.create(tr.doc, $head.pos)))
        } else if ($head.parent.content.size === 0) {
          this.editor.chain().command(({ tr }) => {
            closeHistory(tr)
            return true
          }).setParagraph().run()
        }
        return true
      },
    }
  },
  renderHTML({ node, HTMLAttributes }) {
    const language = typeof node.attrs.language === 'string' ? node.attrs.language : ''
    return [
      'pre',
      mergeAttributes(this.options.HTMLAttributes, HTMLAttributes, {
        'data-code-language': language || null,
      }),
      [
        'code',
        {
          class: language
            ? this.options.languageClassPrefix + language
            : null,
        },
        0,
      ],
    ]
  },
  addNodeView() {
    return ({ node, HTMLAttributes, getPos, editor }) => {
      const pre = document.createElement('pre')
      const toolbar = document.createElement('div')
      const trigger = document.createElement('span')
      const actions = document.createElement('div')
      const wrap = blockAction('wrapCode', 'code-wrap')
      const copy = blockAction('copyCode', 'code-copy')
      const code = document.createElement('code')

      Object.entries(mergeAttributes(this.options.HTMLAttributes, HTMLAttributes)).forEach(([name, value]) => {
        if (value !== null && value !== undefined) pre.setAttribute(name, String(value))
      })
      trigger.addEventListener('mousedown', event => event.preventDefault())
      trigger.addEventListener('click', event => {
        event.preventDefault()
        const pos = getPos()
        if (editor.isEditable && typeof pos === 'number') {
          trigger.dispatchEvent(new CustomEvent(requestCodeLanguage, { bubbles: true, detail: pos }))
        }
      })
      trigger.setAttribute('data-code-language-trigger', '')
      trigger.setAttribute('contenteditable', 'false')
      trigger.setAttribute('aria-label', editorStrings().setCodeLanguage)
      toolbar.className = 'code-toolbar'
      toolbar.contentEditable = 'false'
      actions.className = 'block-actions'
      wrap.setAttribute('aria-pressed', 'false')
      wrap.addEventListener('click', () => {
        const pos = getPos()
        if (typeof pos === 'number') this.options.onToggleCodeWrap?.(pos)
      })
      bindCopyAction(copy, () => {
        const pos = getPos()
        if (typeof pos !== 'number') return false
        const current = editor.state.doc.nodeAt(pos)
        return current?.type === this.type
          ? copyPlainText(current.textContent, this.options.onCopyCode)
          : false
      })
      actions.append(wrap, copy)
      toolbar.append(trigger, actions)
      pre.append(toolbar, code)

      const syncLanguage = (currentNode: typeof node) => {
        const language = typeof currentNode.attrs.language === 'string' ? currentNode.attrs.language : ''
        if (language) pre.dataset.codeLanguage = language
        else delete pre.dataset.codeLanguage
        trigger.className = `code-language${language ? '' : ' is-empty'}`
        trigger.textContent = language || editorStrings().plainText
        if (language) trigger.dataset.codeLanguage = language
        else delete trigger.dataset.codeLanguage
        if (language) code.setAttribute('class', this.options.languageClassPrefix + language)
        else code.removeAttribute('class')
      }
      syncLanguage(node)

      return {
        dom: pre,
        contentDOM: code,
        update: updatedNode => {
          if (updatedNode.type !== this.type || pre.childNodes.length !== 2 ||
              pre.firstChild !== toolbar || pre.lastChild !== code) return false
          syncLanguage(updatedNode)
          return true
        },
        stopEvent: event => event.target instanceof Node &&
          (trigger.contains(event.target) || actions.contains(event.target)),
        ignoreMutation: mutation => toolbar.contains(mutation.target) ||
          (mutation.type === 'attributes' && (mutation.target === pre || mutation.target === code)),
      }
    }
  },
  renderMarkdown(node) {
    const code = node.content?.map(child => child.text ?? '').join('') ?? ''
    const authored = node.attrs?.fence
    const language = node.attrs?.language ?? ''
    const indent = authored?.indent ?? ''
    const marker = authored?.marker ?? '```'
    const info: string = authored?.info ?? ''
    const suffix = language
      ? info.replace(/^([ \t]*)([^ \t]*)/, (_, space: string) => space + language)
      : info.trim() ? '' : info
    const char = marker[0] === '`' && suffix.includes('`') ? '~' : marker[0]
    const closingPattern = new RegExp(`^ {0,3}(${char}{3,})[ \t]*$`)
    const fenceLength = code.split('\n').reduce((length, line) => {
      const run = closingPattern.exec(indent + line)?.[1]
      return run ? Math.max(length, run.length + 1) : length
    }, marker.length)
    const fence = char.repeat(fenceLength)
    const closing = authored?.closing
      ? authored.closing.replace(/[`~]+/, (run: string) => char.repeat(Math.max(fenceLength, run.length)))
      : indent + fence
    const body = code.split('\n').map(line => indent + line).join('\n')
    return `${indent}${fence}${suffix}\n${body}\n${closing}`
  },
})

export interface CreateEditorOptions {
  editable?: boolean
  onUpdate?: (editor: Editor) => void
  onSelectionUpdate?: (editor: Editor) => void
  onTransaction?: (editor: Editor, transaction: Transaction) => void
  onContentError?: (error: Error) => void
  onCopyCode?: (text: string) => boolean
  onToggleCodeWrap?: (pos: number) => void
  onCopyImage?: (png: Promise<Blob>) => Promise<boolean>
}

export function createEditor(
  markdown: string,
  element: HTMLElement | null = null,
  options: CreateEditorOptions = {},
) {
  if (hasUnsafeNestedLink(markdown)) {
    throw new Error('Nested link markup requires source mode')
  }
  const content = markdown.trim() ? markdown : { type: 'doc', content: [{ type: 'paragraph' }] }
  return new Editor({
    element,
    content,
    contentType: typeof content === 'string' ? 'markdown' : 'json',
    editable: options.editable ?? true,
    enableContentCheck: true,
    // markdown-typing.ts handles real-time Markdown input for all extensions.
    enableInputRules: false,
    enablePasteRules: false,
    extensions: [
      NativeMenuStarterKit.configure({
        code: false,
        codeBlock: false,
        hardBreak: false,
        paragraph: false,
        orderedList: false,
        listItem: false,
        link: { openOnClick: false },
        trailingNode: false,
        underline: false,
      }),
      MarkdownParagraph,
      IMEKeyGuard,
      EditorSelection,
      EndOfDocument,
      HeadingFold,
      InlineCode,
      MarkdownEscape,
      MarkdownTyping,
      FencedCodeBlock.configure({ lowlight, onCopyCode: options.onCopyCode, onToggleCodeWrap: options.onToggleCodeWrap }),
      MarkdownListItem,
      BlockComposition,
      CommonMarkOrderedList,
      TableKit.configure({ table: false }),
      MarkdownTable,
      TableUX,
      TabIndent,
      MarkdownTaskList,
      MarkdownTaskItem.configure({ nested: true }),
      ...rawMarkdownExtensions(options.onCopyImage),
      Find,
      MarkdownWithCodeSpans.configure({ markedOptions: { gfm: true } }),
      MarkdownClipboard,
    ],
    editorProps: {
      handleDOMEvents: {
        // WebKit can apply rich-text formatting without a ProseMirror keymap.
        beforeinput: (_view, event) => {
          if (!nativeRichTextFormatting.has(event.inputType)) return false
          event.preventDefault()
          return true
        },
      },
      attributes: {
        'aria-label': editorStrings().editor,
        'aria-multiline': 'true',
        role: 'textbox',
      },
    },
    onUpdate: ({ editor }) => options.onUpdate?.(editor),
    onSelectionUpdate: ({ editor }) => options.onSelectionUpdate?.(editor),
    onTransaction: ({ editor, transaction }) => options.onTransaction?.(editor, transaction),
    onContentError: ({ error }) => options.onContentError?.(error),
  })
}
