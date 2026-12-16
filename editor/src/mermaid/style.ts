// Adapted from https://github.com/RiviaAzusa/mermaid-beautified (d728215).
// Copyright (c) 2026 RiviaAzusa. MIT license, see editor/public/mermaid-LICENSE.txt.
import type { DiagramPalette } from './theme.ts'

export function themeVariables(colors: DiagramPalette) {
  return {
    background: colors.canvas,
    primaryColor: colors.surface,
    secondaryColor: colors.cluster,
    tertiaryColor: colors.canvas,
    primaryTextColor: colors.text,
    secondaryTextColor: colors.text,
    tertiaryTextColor: colors.text,
    primaryBorderColor: colors.line,
    secondaryBorderColor: colors.line,
    tertiaryBorderColor: colors.line,
    lineColor: colors.line,
    arrowheadColor: colors.line,
    textColor: colors.text,
    actorBkg: colors.surface,
    actorBorder: colors.line,
    actorTextColor: colors.text,
    actorLineColor: colors.line,
    signalColor: colors.line,
    signalTextColor: colors.text,
    labelBoxBkgColor: colors.surface,
    labelBoxBorderColor: colors.line,
    labelTextColor: colors.text,
    noteBkgColor: colors.surface,
    noteBorderColor: colors.line,
    noteTextColor: colors.text,
    clusterBkg: colors.cluster,
    clusterBorder: colors.clusterBorder,
    titleColor: colors.clusterText,
    edgeLabelBackground: colors.canvas,
    mainBkg: colors.surface,
    nodeBorder: colors.line,
    nodeTextColor: colors.text,
    attributeBackgroundColorOdd: colors.surface,
    attributeBackgroundColorEven: colors.canvas,
    altSectionBkgColor: colors.canvas,
    sectionBkgColor: colors.cluster,
    sectionBkgColor2: colors.surface,
    excludeBkgColor: colors.cluster,
    gridColor: colors.grid,
    activeTaskBkgColor: colors.categories[1],
    activeTaskBorderColor: colors.line,
    doneTaskBkgColor: colors.cluster,
    doneTaskBorderColor: colors.line,
    vertLineColor: colors.line,
    pieStrokeColor: colors.line,
    pieOuterStrokeColor: colors.line,
    ...Object.fromEntries(colors.categories.map((color, index) => [`pie${index + 1}`, color])),
    fontSize: '13px',
  }
}

export function flowchartCSS(colors: DiagramPalette) {
  // Mermaid's RoughJS shapes emit separate fill and outline paths.
  return `
    .cluster rect { fill:${colors.cluster}; stroke:${colors.clusterBorder}; stroke-width:1px; }
    .cluster-label text { fill:${colors.clusterText}; }
    .node text { font-size:13px; font-weight:500; fill:${colors.text}; }
    .edgeLabels text { font-size:12px; font-weight:500; fill:${colors.text}; }
    .node tspan[font-weight="normal"], .edgeLabels tspan[font-weight="normal"] { font-weight:500; }
    .node rect { rx:10px; ry:10px; }
    .node :is(rect, path, polygon, circle, ellipse, .label-container) { stroke-width:1px; }
    .node .label-container > path[stroke="none"] { stroke:none; }
    .node .label-container > path[fill="none"] { fill:none; }
    .node.beautified-decision .label-container { fill:${colors.canvas}; stroke:${colors.line}; stroke-dasharray:2 2; }
    .edgeLabel .label rect { opacity:1; fill:${colors.canvas}; stroke:${colors.line}; stroke-width:1px; }
    .edgePaths .flowchart-link { stroke:${colors.line}; stroke-width:1px; stroke-linecap:round; stroke-linejoin:round; }
    .marker { fill:${colors.line}; stroke:${colors.line}; }
  `
}
