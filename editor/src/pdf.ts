function frame(): Promise<void> {
  // Offscreen WebKit can suspend animation frames.
  return new Promise(resolve => {
    const fallback = setTimeout(resolve, 50)
    requestAnimationFrame(() => {
      clearTimeout(fallback)
      resolve()
    })
  })
}

function fitDiagram(svg: SVGSVGElement) {
  const container = svg.parentElement!
  const width = svg.width.baseVal.value || svg.clientWidth
  const height = svg.height.baseVal.value || svg.clientHeight
  if (svg.clientWidth < container.clientWidth && width <= container.clientWidth) return
  if (!svg.viewBox.baseVal.width && width && height) svg.setAttribute('viewBox', `0 0 ${width} ${height}`)
  if (!svg.viewBox.baseVal.width) return
  svg.removeAttribute('height')
  svg.style.width = '100%'
  svg.style.aspectRatio = `${svg.viewBox.baseVal.width} / ${svg.viewBox.baseVal.height}`
}

export async function preparePDF() {
  if (document.documentElement.dataset.export !== 'pdf') throw new Error('Missing PDF canvas')
  const deadline = performance.now() + 8000
  const diagrams = Array.from(document.querySelectorAll<HTMLElement>('.mermaid-block'))
  const pending = (block: HTMLElement) =>
    !block.querySelector('.mermaid-preview:not([hidden]) svg, .mermaid-error:not([hidden])')
  const images = Array.from(document.images)
  for (const image of images) image.loading = 'eager'
  await Promise.race([document.fonts.ready, new Promise(resolve => setTimeout(resolve, 8000))])
  while (performance.now() < deadline && (diagrams.some(pending) || images.some(image => !image.complete))) {
    await frame()
  }
  // Keep the fence source if a diagram misses the deadline. Late resources
  // must not change the height between measurement and createPDF.
  for (const block of diagrams.filter(pending)) block.classList.add('pdf-source')
  for (const image of images) if (!image.complete) image.removeAttribute('src')
  document.querySelectorAll<SVGSVGElement>('.mermaid-preview > svg').forEach(fitDiagram)
  for (const wrapper of document.querySelectorAll<HTMLElement>('.tiptap .tableWrapper')) {
    const table = wrapper.querySelector('table')
    const available = wrapper.getBoundingClientRect().width
    const width = table?.getBoundingClientRect().width ?? 0
    if (table && width > available && available) {
      const scale = available / width
      wrapper.style.height = (table.offsetHeight * scale) + 'px'
      table.style.transformOrigin = 'top left'
      table.style.transform = 'scale(' + scale + ')'
    }
  }
  await frame()
  await frame()
  const root = document.documentElement
  const width = Math.ceil(root.clientWidth)
  const height = Math.ceil(Math.max(document.body.scrollHeight, root.scrollHeight, width * 841.89 / 595.28))
  const headings = Array.from(document.querySelectorAll('.tiptap :is(h1,h2,h3,h4,h5,h6)'))
    .filter(node => node.getClientRects().length)
    .map(node => ({
      level: Number(node.tagName[1]),
      text: node.textContent?.trim() ?? '',
      top: node.getBoundingClientRect().top + window.scrollY,
    }))
  return { width, height, headings }
}
