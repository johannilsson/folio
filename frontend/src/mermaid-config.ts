// How mermaid is drawn, in Folio's colours: the editor page's diagrams and the native preview's (diagram.ts) share it.
import { themes, type ThemeID } from './tokens'

const FONT = "-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"

// From design/tokens.json, which the app's colours come from too. A theme the page does not know is Folio's.
export function colours(id: string, dark: boolean) {
  return (themes[id as ThemeID] ?? themes.folio)[dark ? 'dark' : 'light']
}

export function mermaidConfig(id: string, theme: 'dark' | 'default') {
  const t = colours(id, theme === 'dark')
  const p = {
    bg: t.background, node: t.diagramNode, border: t.diagramBorder, text: t.diagramText,
    line: t.diagramLine, accent: t.diagramAccent, cluster: t.diagramCluster,
  }
  return {
    startOnLoad: false,
    theme: 'base' as const,
    fontFamily: FONT,
    themeVariables: {
      darkMode: theme === 'dark',
      background: p.bg,
      fontFamily: FONT,
      fontSize: '13px',
      primaryColor: p.node,
      primaryTextColor: p.text,
      primaryBorderColor: p.border,
      secondaryColor: p.cluster,
      tertiaryColor: p.cluster,
      lineColor: p.line,
      textColor: p.text,
      mainBkg: p.node,
      nodeBorder: p.border,
      clusterBkg: p.cluster,
      clusterBorder: p.border,
      edgeLabelBackground: p.bg,
      titleColor: p.text,
      noteBkgColor: p.cluster,
      noteTextColor: p.text,
      noteBorderColor: p.border,
      actorBkg: p.node,
      actorBorder: p.border,
      actorTextColor: p.text,
      actorLineColor: p.line,
      signalColor: p.line,
      signalTextColor: p.text,
      labelBoxBkgColor: p.node,
      labelBoxBorderColor: p.border,
      labelTextColor: p.text,
      loopTextColor: p.text,
      activationBkgColor: p.cluster,
      activationBorderColor: p.accent,
    },
  }
}
