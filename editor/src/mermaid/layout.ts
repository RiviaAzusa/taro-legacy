// Adapted from https://github.com/RiviaAzusa/mermaid-beautified (d728215).
// Copyright (c) 2026 RiviaAzusa. MIT license, see editor/public/mermaid-LICENSE.txt.
import type { LayoutLoaderDefinition } from 'mermaid'

const decisions = new Set(['diamond', 'diam', 'decision', 'question'])
const rectangles = new Set(['rect', 'squareRect', 'proc', 'process', 'rectangle', 'rounded', 'roundedRect', 'event'])

export function beautifiedLayout(elk: LayoutLoaderDefinition): LayoutLoaderDefinition {
  return {
    ...elk,
    name: 'beautified-flowchart',
    async loader() {
      const renderer = await elk.loader()
      return {
        async render(graph, svg, helpers, options) {
          // Change the shape before ELK measures the node and routes its edges.
          for (const node of graph.nodes) {
            if (node.isGroup) continue
            if (node.img) {
              // Image nodes would load external resources during measurement.
              node.shape = 'rect'
              node.label ||= node.id
              delete node.img
            }
            if (decisions.has(node.shape ?? '')) {
              node.shape = 'rect'
              node.cssClasses = `${node.cssClasses ?? ''} beautified-decision`
            }
            if (rectangles.has(node.shape ?? '')) {
              node.shape = 'rect'
              node.padding = 10
              node.labelPaddingX = 18
              node.height = Math.max(node.height ?? 0, 40)
            }
          }
          await renderer.render(graph, svg, helpers, options)

          // ELK 1.0.1 draws the edge labels itself. Measure the rendered text.
          svg.node()?.querySelectorAll<SVGGElement>('.edgeLabel .label').forEach(label => {
            const text = label.querySelector('text')
            const rect = label.querySelector<SVGRectElement>('rect.background')
            if (!text?.textContent?.trim() || !rect) return
            const box = text.getBBox()
            const height = Math.max(22, box.height + 8)
            rect.setAttribute('x', String(box.x - 8))
            rect.setAttribute('y', String(box.y - (height - box.height) / 2))
            rect.setAttribute('width', String(box.width + 16))
            rect.setAttribute('height', String(height))
            rect.style.removeProperty('stroke')
            rect.style.setProperty('rx', '6px')
            rect.style.setProperty('ry', '6px')
            label.setAttribute('transform', `translate(${-box.x - box.width / 2},${-box.y - box.height / 2})`)
          })

          const diagonal = 4.5 / Math.SQRT2
          for (const [side, direction] of [['End', 1], ['Start', -1]] as const) {
            const tip = direction * 4
            const shoulder = direction * (4 - diagonal)
            svg.selectAll(`marker[id$="-point${side}"],marker[id*="-point${side}_"]`)
              .attr('viewBox', '-5 -5 10 10').attr('markerWidth', 10).attr('markerHeight', 10)
              .attr('refX', 0).attr('refY', 0)
              .selectAll('path')
              .attr('d', `M 0 0 L ${tip} 0 M ${shoulder} ${-diagonal} L ${tip} 0 L ${shoulder} ${diagonal}`)
              .style('fill', 'none').style('stroke-width', '1').style('stroke-dasharray', 'none')
              .style('stroke-linecap', 'round').style('stroke-linejoin', 'round')
          }
        },
      }
    },
  }
}
