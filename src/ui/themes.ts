// Themes: CSS custom properties for the whole UI, plus the colours the three.js viewport and
// CodeMirror can't take from CSS. Effects (the sonar console, Liquid Glass) hang off data-fx on
// <html>; data-scheme (light | dark) is there for CSS that has to pick a palette per scheme.
import { signal } from '@preact/signals'
import type { Look } from './viewport'
import { loadLS, saveLS } from './util'

export type Motion = 'auto' | 'full' | 'reduced' | 'off'

export type SceneColors = {
  /** solid viewport background; null lets the themed CSS background show through the canvas */
  background: string | null
  grid: [string, string]
  edges: string
  /** back faces seen through a section cut */
  cut: string
  /** default part colours, in order */
  palette: string[]
  /** the selected instance, as the program the theme follows draws it */
  select: string
  /** how the model is drawn unless a 3D view picks another look */
  look: Look
  /** hemisphere / key light intensity */
  light: [number, number]
}

export type Theme = {
  id: string
  label: string
  /** where it sits in the picker */
  group: 'Editor' | 'Atmosphere' | 'CAD programs'
  dark: boolean
  /** an extra visual layer in themes.css: a sonar console, or Liquid Glass */
  fx?: 'sonar' | 'glass'
  vars: Record<string, string>
  scene: SceneColors
}

const mono = 'ui-monospace, SFMono-Regular, Menlo, monospace'
const apple = '-apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", system-ui, sans-serif'
const autodesk = '"Artifakt Element", "Segoe UI", system-ui, sans-serif'

/** Shared defaults; each theme overrides what it changes. */
const base: Record<string, string> = {
  '--radius': '5px',
  '--blur': 'none',
  '--font': 'system-ui, -apple-system, sans-serif',
  '--mono': mono,
  '--shadow': '0 10px 30px #0008',
  '--ease': 'cubic-bezier(.2, .8, .2, 1)',
}

export const THEMES: Theme[] = [
  {
    id: 'midnight', label: 'Midnight', group: 'Editor', dark: true,
    vars: {
      ...base,
      '--bg': '#1b1d21', '--panel': '#22252a', '--head': '#272a30', '--line': '#33373e', '--text': '#d7dae0', '--dim': '#8b919a',
      '--accent': '#f2c14e', '--on-accent': '#1b1d21', '--bad': '#ff7b72', '--ok': '#7ee787', '--warn': '#e3b341',
      '--button': '#2d3137', '--input': '#15171a', '--hover': '#2a2e34', '--active': '#313640', '--select': '#3d3424', '--modifier': '#ff8fc0',
      '--banner': '#3a2f12', '--user-msg': '#2f3640', '--card': '#1d2024', '--overlay': '#0008', '--view-bg': '#1b1d21',
      '--syn-keyword': '#c678dd', '--syn-builtin': '#61afef', '--syn-number': '#d19a66', '--syn-string': '#98c379', '--syn-comment': '#7f848e',
      '--syn-atom': '#e5c07b', '--syn-def': '#e06c75', '--syn-operator': '#56b6c2', '--cm-bg': '#1e2125', '--cm-gutter': '#1b1d21',
      '--cm-selection': '#3e4451', '--cm-cursor': '#f2c14e', '--cm-active': '#2a2e3480',
    },
    scene: { background: '#1b1d21', grid: ['#555a63', '#33363c'], edges: '#15171a', cut: '#c8553d', palette: ['#f2c14e', '#5fa8d3', '#e07a5f', '#81b29a', '#b388eb', '#f4a261'], select: '#ff9f1c', look: 'standard', light: [1.4, 1.6] },
  },
  {
    id: 'daylight', label: 'Daylight', group: 'Editor', dark: false,
    vars: {
      ...base, '--shadow': '0 10px 30px #0002',
      '--bg': '#f4f5f7', '--panel': '#ffffff', '--head': '#eef0f3', '--line': '#d8dbe0', '--text': '#1f2328', '--dim': '#6b7280',
      '--accent': '#b45309', '--on-accent': '#ffffff', '--bad': '#cf222e', '--ok': '#1a7f37', '--warn': '#9a6700',
      '--button': '#f6f7f9', '--input': '#ffffff', '--hover': '#eef1f5', '--active': '#e2e8f0', '--select': '#fde9c8', '--modifier': '#bf3989',
      '--banner': '#fff4d6', '--user-msg': '#e8eef7', '--card': '#f8f9fb', '--overlay': '#0004', '--view-bg': '#e9ecf1',
      '--syn-keyword': '#a626a4', '--syn-builtin': '#4078f2', '--syn-number': '#986801', '--syn-string': '#50a14f', '--syn-comment': '#a0a1a7',
      '--syn-atom': '#c18401', '--syn-def': '#e45649', '--syn-operator': '#0184bc', '--cm-bg': '#ffffff', '--cm-gutter': '#f6f7f9',
      '--cm-selection': '#d7e4f7', '--cm-cursor': '#b45309', '--cm-active': '#f3f6fa',
    },
    scene: { background: '#e9ecf1', grid: ['#9aa3ad', '#cdd3da'], edges: '#4b5563', cut: '#d9480f', palette: ['#e8a33d', '#3b82c4', '#d9644a', '#4f9d7a', '#8b6fd0', '#e07b39'], select: '#ff8a00', look: 'standard', light: [1.2, 1.5] },
  },
  {
    // A Cold War attack-sub sonar console: P1 phosphor green on black glass, amber for cautions,
    // red for alarms, stencilled caps labels, square bezels. The 3D view is the sonar scope.
    id: 'aquatic', label: 'Aquatic (sonar)', group: 'Atmosphere', dark: true, fx: 'sonar',
    vars: {
      ...base, '--radius': '2px', '--shadow': '0 0 0 1px #000, 0 10px 28px #000d',
      '--font': '"Share Tech Mono", "IBM Plex Mono", "SF Mono", ui-monospace, Menlo, monospace', '--mono': '"Share Tech Mono", "IBM Plex Mono", "SF Mono", ui-monospace, Menlo, monospace',
      '--bg': '#030604', '--panel': '#07100a', '--head': '#0c1a10', '--line': '#1d3d24', '--text': '#a6f5b5', '--dim': '#68a676',
      '--accent': '#3dff7a', '--on-accent': '#021006', '--bad': '#ff4b3e', '--ok': '#3dff7a', '--warn': '#ffb000',
      '--button': '#0b170e', '--input': '#020503', '--hover': '#12261a', '--active': '#173a20', '--select': '#1c3d16', '--modifier': '#ffb000',
      '--banner': '#2a1d00', '--user-msg': '#0e2214', '--card': '#050b07', '--overlay': '#000000c0',
      '--view-bg': 'radial-gradient(closest-side, #0b2412 0%, #061409 60%, #020604 100%)',
      '--syn-keyword': '#ffb000', '--syn-builtin': '#3dff7a', '--syn-number': '#c8ff9a', '--syn-string': '#6ed38c', '--syn-comment': '#3f6e48',
      '--syn-atom': '#ffd36b', '--syn-def': '#ff8a5c', '--syn-operator': '#8cffb0', '--cm-bg': '#030805', '--cm-gutter': '#050b07',
      '--cm-selection': '#1b4a25', '--cm-cursor': '#3dff7a', '--cm-active': '#0b1d10',
    },
    scene: { background: null, grid: ['#2f8f45', '#11351a'], edges: '#010803', cut: '#ffb000', palette: ['#3dff7a', '#7fe8c0', '#c8ff9a', '#2bd4a0', '#ff6a4d', '#d8e86a'], select: '#ffb000', look: 'phosphor', light: [1.1, 1.3] },
  },
  {
    // macOS 26 / iOS 26: translucent glass that bends the light under it, floating capsule bars,
    // concentric corners, SF type, system colours. The wallpaper is a quiet single-hue gradient.
    id: 'glass', label: 'Liquid Glass', group: 'Atmosphere', dark: false, fx: 'glass',
    vars: {
      ...base, '--radius': '16px', '--blur': 'blur(28px) saturate(180%)', '--font': apple, '--mono': '"SF Mono", ui-monospace, Menlo, monospace',
      '--shadow': '0 12px 40px #0000002e, 0 2px 6px #0000001a', '--ease': 'cubic-bezier(.3, 1.35, .5, 1)',
      '--glass-rim': 'inset 0 0 0 0.5px #ffffffd9, inset 0 1px 1px #ffffff, inset 0 -1px 1px #ffffff4d', '--glass-drop': '0 8px 28px #0000001f, 0 1px 2px #00000014',
      '--glass-spec': '#ffffff8c', '--glass-pill': '#ffffffd9',
      '--bg': '#e4e8ef', '--panel': '#ffffff8a', '--head': '#ffffff4d', '--line': '#0000001a', '--text': '#1d1d1f', '--dim': '#6e6e73',
      '--accent': '#007aff', '--on-accent': '#ffffff', '--bad': '#ff3b30', '--ok': '#28a745', '--warn': '#c77700',
      '--button': '#ffffff73', '--input': '#ffffffa6', '--hover': '#ffffffb3', '--active': '#007aff24', '--select': '#007aff2e', '--modifier': '#af52de',
      '--banner': '#ff950026', '--user-msg': '#007aff1f', '--card': '#ffffff59', '--overlay': '#00000029', '--view-bg': 'transparent',
      '--syn-keyword': '#9b2393', '--syn-builtin': '#0f68a0', '--syn-number': '#1c00cf', '--syn-string': '#c41a16', '--syn-comment': '#5d6c79',
      '--syn-atom': '#643820', '--syn-def': '#0b4f79', '--syn-operator': '#262626', '--cm-bg': '#ffffff52', '--cm-gutter': '#ffffff29',
      '--cm-selection': '#b4d8fd', '--cm-cursor': '#007aff', '--cm-active': '#ffffff8c',
    },
    scene: { background: null, grid: ['#9ea8b6', '#cfd6df'], edges: '#3a3a3c', cut: '#ff3b30', palette: ['#007aff', '#ff9500', '#34c759', '#af52de', '#ff2d55', '#32ade6'], select: '#ffcc00', look: 'glass', light: [1.3, 1.6] },
  },
  {
    id: 'glass-dark', label: 'Liquid Glass Dark', group: 'Atmosphere', dark: true, fx: 'glass',
    vars: {
      ...base, '--radius': '16px', '--blur': 'blur(28px) saturate(170%)', '--font': apple, '--mono': '"SF Mono", ui-monospace, Menlo, monospace',
      '--shadow': '0 14px 44px #00000080, 0 2px 6px #0000004d', '--ease': 'cubic-bezier(.3, 1.35, .5, 1)',
      '--glass-rim': 'inset 0 0 0 0.5px #ffffff33, inset 0 1px 1px #ffffff40, inset 0 -1px 1px #ffffff0f', '--glass-drop': '0 10px 32px #00000066, 0 1px 2px #00000040',
      '--glass-spec': '#ffffff26', '--glass-pill': '#ffffff2e',
      '--bg': '#0d0f13', '--panel': '#2a2c3270', '--head': '#ffffff0d', '--line': '#ffffff1a', '--text': '#f5f5f7', '--dim': '#98989d',
      '--accent': '#0a84ff', '--on-accent': '#ffffff', '--bad': '#ff453a', '--ok': '#30d158', '--warn': '#ff9f0a',
      '--button': '#ffffff14', '--input': '#0000004d', '--hover': '#ffffff1f', '--active': '#0a84ff40', '--select': '#0a84ff4d', '--modifier': '#bf5af2',
      '--banner': '#ff9f0a26', '--user-msg': '#0a84ff2e', '--card': '#ffffff0d', '--overlay': '#0000006b', '--view-bg': 'transparent',
      '--syn-keyword': '#fc5fa3', '--syn-builtin': '#5dd8ff', '--syn-number': '#d0bf69', '--syn-string': '#fc6a5d', '--syn-comment': '#7f8c98',
      '--syn-atom': '#fd8f3f', '--syn-def': '#67b7a4', '--syn-operator': '#e5e5e7', '--cm-bg': '#00000033', '--cm-gutter': '#0000001a',
      '--cm-selection': '#3f638b', '--cm-cursor': '#0a84ff', '--cm-active': '#ffffff0a',
    },
    scene: { background: null, grid: ['#5a5f6b', '#2c2f36'], edges: '#0b0c10', cut: '#ff453a', palette: ['#0a84ff', '#ff9f0a', '#30d158', '#bf5af2', '#ff375f', '#64d2ff'], select: '#ffd60a', look: 'glass', light: [1.4, 1.7] },
  },
  {
    id: 'blender', label: 'Blender', group: 'CAD programs', dark: true,
    vars: {
      ...base, '--radius': '4px', '--font': '"DejaVu Sans", system-ui, sans-serif',
      '--bg': '#1d1d1d', '--panel': '#303030', '--head': '#424242', '--line': '#232323', '--text': '#e6e6e6', '--dim': '#9a9a9a',
      '--accent': '#ff8c19', '--on-accent': '#000000', '--bad': '#ff5050', '--ok': '#6fd36f', '--warn': '#f0c040',
      '--button': '#545454', '--input': '#1d1d1d', '--hover': '#3d3d3d', '--active': '#4772b3', '--select': '#5c4a2e', '--modifier': '#ff8fc0',
      '--banner': '#4a3b1d', '--user-msg': '#3d3d3d', '--card': '#282828', '--overlay': '#0009', '--view-bg': 'linear-gradient(#3d3d3d, #262626)',
      '--syn-keyword': '#ff8c19', '--syn-builtin': '#7ab1f0', '--syn-number': '#a4d6ff', '--syn-string': '#9bd17a', '--syn-comment': '#7a7a7a',
      '--syn-atom': '#e8c06a', '--syn-def': '#f08080', '--syn-operator': '#cfcfcf', '--cm-bg': '#1d1d1d', '--cm-gutter': '#262626',
      '--cm-selection': '#33558a', '--cm-cursor': '#ff8c19', '--cm-active': '#2a2a2a',
    },
    scene: { background: null, grid: ['#5c5c5c', '#3c3c3c'], edges: '#111111', cut: '#ff8c19', palette: ['#b5b5b5', '#ff8c19', '#4772b3', '#7fbf7f', '#c9a0dc', '#e6c35c'], select: '#ffaa40', look: 'clay', light: [1.3, 1.7] },
  },
  {
    // Fusion 360: white toolbars, light grey browser, Autodesk blue, a grey-blue canvas gradient
    id: 'fusion', label: 'Fusion 360', group: 'CAD programs', dark: false,
    vars: {
      ...base, '--radius': '3px', '--font': autodesk, '--shadow': '0 4px 16px #00000026',
      '--bg': '#e3e5e8', '--panel': '#ffffff', '--head': '#f5f5f5', '--line': '#d6d6d6', '--text': '#3c3c3c', '--dim': '#808080',
      '--accent': '#0696d7', '--on-accent': '#ffffff', '--bad': '#d74e26', '--ok': '#5e9d1f', '--warn': '#c77d00',
      '--button': '#ffffff', '--input': '#ffffff', '--hover': '#e7f3fa', '--active': '#cfe9f6', '--select': '#cfe9f6', '--modifier': '#d74e26',
      '--banner': '#fff3df', '--user-msg': '#e7f3fa', '--card': '#fafafa', '--overlay': '#0000002e',
      '--view-bg': 'linear-gradient(#f6f7f9 0%, #dfe3e8 55%, #bcc4ce 100%)',
      '--syn-keyword': '#0000ff', '--syn-builtin': '#267f99', '--syn-number': '#098658', '--syn-string': '#a31515', '--syn-comment': '#008000',
      '--syn-atom': '#0070c1', '--syn-def': '#795e26', '--syn-operator': '#3c3c3c', '--cm-bg': '#ffffff', '--cm-gutter': '#f5f5f5',
      '--cm-selection': '#add6ff', '--cm-cursor': '#0696d7', '--cm-active': '#f2f8fc',
    },
    scene: { background: null, grid: ['#98a2ad', '#c9d0d8'], edges: '#2b2b2b', cut: '#d74e26', palette: ['#c3c8ce', '#0696d7', '#faa21b', '#87b340', '#d74e26', '#7f5fbf'], select: '#0696d7', look: 'cad', light: [1.2, 1.45] },
  },
  {
    // SolidWorks: grey CommandManager, black model edges, the blue-to-white viewport gradient
    id: 'solidworks', label: 'SolidWorks', group: 'CAD programs', dark: false,
    vars: {
      ...base, '--radius': '2px', '--font': '"Segoe UI", system-ui, sans-serif', '--shadow': '0 4px 14px #0000002e',
      '--bg': '#dcdcdc', '--panel': '#f2f2f2', '--head': '#e4e4e4', '--line': '#c4c4c4', '--text': '#1e1e1e', '--dim': '#6d6d6d',
      '--accent': '#da291c', '--on-accent': '#ffffff', '--bad': '#c4161c', '--ok': '#2e7d32', '--warn': '#b26a00',
      '--button': '#fbfbfb', '--input': '#ffffff', '--hover': '#e5eefb', '--active': '#cfdff7', '--select': '#cfdff7', '--modifier': '#da291c',
      '--banner': '#fdf0d5', '--user-msg': '#e5eefb', '--card': '#f8f8f8', '--overlay': '#0000002e',
      '--view-bg': 'linear-gradient(#a7bdd3 0%, #d9e3ee 55%, #ffffff 100%)',
      '--syn-keyword': '#0033b3', '--syn-builtin': '#00627a', '--syn-number': '#1750eb', '--syn-string': '#067d17', '--syn-comment': '#8c8c8c',
      '--syn-atom': '#871094', '--syn-def': '#00627a', '--syn-operator': '#1e1e1e', '--cm-bg': '#ffffff', '--cm-gutter': '#f2f2f2',
      '--cm-selection': '#c9dbf5', '--cm-cursor': '#1e1e1e', '--cm-active': '#f4f7fc',
    },
    scene: { background: null, grid: ['#8496a8', '#b7c5d3'], edges: '#000000', cut: '#da291c', palette: ['#b9c3cf', '#3e7dff', '#f2a900', '#4caf50', '#da291c', '#8e6bbf'], select: '#3e7dff', look: 'cad', light: [1.2, 1.45] },
  },
  {
    // Onshape: white chrome, hairline greys, its blue, a near-white canvas
    id: 'onshape', label: 'Onshape', group: 'CAD programs', dark: false,
    vars: {
      ...base, '--radius': '4px', '--font': '"Noto Sans", "Segoe UI", system-ui, sans-serif', '--shadow': '0 6px 20px #00000024',
      '--bg': '#eef0f3', '--panel': '#ffffff', '--head': '#fafbfc', '--line': '#e1e4e8', '--text': '#333333', '--dim': '#757575',
      '--accent': '#1676d2', '--on-accent': '#ffffff', '--bad': '#d32f2f', '--ok': '#2e7d32', '--warn': '#c05f00',
      '--button': '#ffffff', '--input': '#ffffff', '--hover': '#eef4fb', '--active': '#dcebfb', '--select': '#dcebfb', '--modifier': '#8e24aa',
      '--banner': '#fff4e5', '--user-msg': '#eef4fb', '--card': '#fafbfc', '--overlay': '#00000029',
      '--view-bg': 'linear-gradient(#ffffff 0%, #f1f3f6 60%, #e3e7ec 100%)',
      '--syn-keyword': '#d73a49', '--syn-builtin': '#005cc5', '--syn-number': '#005cc5', '--syn-string': '#032f62', '--syn-comment': '#6a737d',
      '--syn-atom': '#e36209', '--syn-def': '#6f42c1', '--syn-operator': '#333333', '--cm-bg': '#ffffff', '--cm-gutter': '#fafbfc',
      '--cm-selection': '#c8e1ff', '--cm-cursor': '#1676d2', '--cm-active': '#f6f8fa',
    },
    scene: { background: null, grid: ['#aab3bd', '#d8dde3'], edges: '#1f1f1f', cut: '#e53935', palette: ['#c4c9cf', '#1676d2', '#f5a623', '#43a047', '#e53935', '#8e24aa'], select: '#ff9800', look: 'cad', light: [1.2, 1.4] },
  },
  {
    // FreeCAD: Qt grey panels, the classic indigo-to-lilac 3D view, selection green
    id: 'freecad', label: 'FreeCAD', group: 'CAD programs', dark: false,
    vars: {
      ...base, '--radius': '3px', '--font': '"Segoe UI", "Noto Sans", system-ui, sans-serif', '--shadow': '0 4px 14px #00000033',
      '--bg': '#d6d6d6', '--panel': '#efefef', '--head': '#e2e2e2', '--line': '#b9b9b9', '--text': '#1e1e1e', '--dim': '#5f5f5f',
      '--accent': '#308cc6', '--on-accent': '#ffffff', '--bad': '#c42b1c', '--ok': '#1a8f1a', '--warn': '#a86b00',
      '--button': '#f7f7f7', '--input': '#ffffff', '--hover': '#e2edf7', '--active': '#cde3f4', '--select': '#cde3f4', '--modifier': '#a020f0',
      '--banner': '#fbf0d0', '--user-msg': '#e2edf7', '--card': '#f5f5f5', '--overlay': '#00000033',
      '--view-bg': 'linear-gradient(#333365, #9797df)',
      '--syn-keyword': '#0000c8', '--syn-builtin': '#7a1fa2', '--syn-number': '#0000ff', '--syn-string': '#b30000', '--syn-comment': '#008000',
      '--syn-atom': '#a65e00', '--syn-def': '#00627a', '--syn-operator': '#1e1e1e', '--cm-bg': '#ffffff', '--cm-gutter': '#efefef',
      '--cm-selection': '#cde3f4', '--cm-cursor': '#1e1e1e', '--cm-active': '#f3f8fc',
    },
    scene: { background: null, grid: ['#9c9ce0', '#6262a8'], edges: '#000000', cut: '#e6b84c', palette: ['#cccccc', '#e6b84c', '#6fa8dc', '#d06060', '#7fc97f', '#b07fd0'], select: '#1cad1c', look: 'cad', light: [1.25, 1.5] },
  },
  {
    // AutoCAD: dark blue-grey ribbon, the #212830 model space, ACI colours, Autodesk blue
    id: 'autocad', label: 'AutoCAD', group: 'CAD programs', dark: true,
    vars: {
      ...base, '--radius': '2px', '--font': autodesk,
      '--bg': '#2b313b', '--panel': '#333b47', '--head': '#3b4453', '--line': '#4a5363', '--text': '#eef1f5', '--dim': '#9aa4b1',
      '--accent': '#0696d7', '--on-accent': '#ffffff', '--bad': '#ff6b4a', '--ok': '#87b340', '--warn': '#faa21b',
      '--button': '#444e5e', '--input': '#22272f', '--hover': '#4a5466', '--active': '#0696d74d', '--select': '#1f4a63', '--modifier': '#ff6b4a',
      '--banner': '#4a3b14', '--user-msg': '#3f4a5a', '--card': '#2e353f', '--overlay': '#000a', '--view-bg': '#212830',
      '--syn-keyword': '#569cd6', '--syn-builtin': '#4ec9b0', '--syn-number': '#b5cea8', '--syn-string': '#ce9178', '--syn-comment': '#6a9955',
      '--syn-atom': '#dcdcaa', '--syn-def': '#9cdcfe', '--syn-operator': '#d4d4d4', '--cm-bg': '#212830', '--cm-gutter': '#262d37',
      '--cm-selection': '#264f78', '--cm-cursor': '#50b4e6', '--cm-active': '#2a323e',
    },
    scene: { background: '#212830', grid: ['#3b4555', '#2a313c'], edges: '#0d1015', cut: '#ff5c5c', palette: ['#e6e6e6', '#ff5c5c', '#ffe45c', '#5cff7a', '#5cf2ff', '#7a9cff'], select: '#50b4e6', look: 'cad', light: [1.3, 1.5] },
  },
  {
    // KiCad: native dark chrome around the navy board canvas
    id: 'kicad', label: 'KiCad', group: 'CAD programs', dark: true,
    vars: {
      ...base, '--radius': '3px',
      '--bg': '#1e1e1e', '--panel': '#2b2b2b', '--head': '#353535', '--line': '#454545', '--text': '#e3e3e3', '--dim': '#9b9b9b',
      '--accent': '#5aa0ff', '--on-accent': '#001023', '--bad': '#ff5c5c', '--ok': '#7fd37f', '--warn': '#e6c34a',
      '--button': '#3c3c3c', '--input': '#1b1b1b', '--hover': '#3a3a3a', '--active': '#2f4a6e', '--select': '#2f4a6e', '--modifier': '#e07ce0',
      '--banner': '#4a3d14', '--user-msg': '#33404f', '--card': '#262626', '--overlay': '#000a', '--view-bg': '#001023',
      '--syn-keyword': '#c586c0', '--syn-builtin': '#5aa0ff', '--syn-number': '#e6c34a', '--syn-string': '#8fce7f', '--syn-comment': '#7f8890',
      '--syn-atom': '#e6c34a', '--syn-def': '#ff8f8f', '--syn-operator': '#d4d4d4', '--cm-bg': '#1e1e1e', '--cm-gutter': '#242424',
      '--cm-selection': '#2f4a6e', '--cm-cursor': '#5aa0ff', '--cm-active': '#262a30',
    },
    scene: { background: '#001023', grid: ['#3d5170', '#14243a'], edges: '#000000', cut: '#c2c200', palette: ['#c8c8c8', '#c83434', '#4d7fc4', '#c2c200', '#7fc87f', '#ce7d2c'], select: '#ffffff', look: 'cad', light: [1.3, 1.6] },
  },
]

// The demo the Lahiti site serves at /editor/ opens in its sonar livery; local dev stays Midnight. A stored pick wins.
export const theme = signal<Theme>(THEMES.find(t => t.id === loadLS('scad.theme', location.pathname.startsWith('/editor') ? 'aquatic' : 'midnight')) ?? THEMES[0])
export const motion = signal<Motion>(loadLS('scad.motion', 'auto') as Motion)

// cache the query: pointermove calls motionLevel() constantly, and matchMedia is not free
const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)')
/** The motion level actually in effect. */
export const motionLevel = () => (motion.value === 'auto' ? (reducedMotion.matches ? 'reduced' : 'full') : motion.value)

function apply(t: Theme) {
  const root = document.documentElement
  for (const [k, v] of Object.entries(t.vars)) root.style.setProperty(k, v)
  root.dataset.theme = t.id
  root.dataset.fx = t.fx ?? ''
  root.dataset.scheme = t.dark ? 'dark' : 'light'
  root.style.colorScheme = t.dark ? 'dark' : 'light'
}

// Liquid Glass catches the light where the pointer is: themes.css paints a specular highlight
// at (--gx, --gy) across every glass surface. One update per frame, only while it shows.
// The variables live on #app (all glass surfaces are inside it), and an unchanged rounded position
// is not written again.
const app = document.getElementById('app') ?? document.documentElement
let gx = 0, gy = 0, frame = 0, lastX = NaN, lastY = NaN
addEventListener('pointermove', (e: PointerEvent) => {
  gx = e.clientX; gy = e.clientY
  if (frame || theme.value.fx !== 'glass' || motionLevel() !== 'full') return
  frame = requestAnimationFrame(() => {
    frame = 0
    const x = Math.round(gx), y = Math.round(gy)
    if (x === lastX && y === lastY) return
    lastX = x; lastY = y
    app.style.setProperty('--gx', `${x}px`)
    app.style.setProperty('--gy', `${y}px`)
  })
}, { passive: true })

function applyMotion() {
  document.documentElement.dataset.motion = motionLevel()
}

/** Switch theme; with full motion the new theme spreads out from `from` (the click point). */
export function setTheme(id: string, from?: { x: number; y: number }) {
  const t = THEMES.find(x => x.id === id)
  if (!t || t.id === theme.value.id) return
  saveLS('scad.theme', id)
  const doc = document as Document & { startViewTransition?: (cb: () => void) => { ready: Promise<void> } }
  const swap = () => { apply(t); theme.value = t }
  if (motionLevel() === 'off') return swap() // .theme-fade's !important would beat [data-motion=off]
  if (motionLevel() !== 'full' || !doc.startViewTransition) {
    document.documentElement.classList.add('theme-fade')
    swap()
    setTimeout(() => document.documentElement.classList.remove('theme-fade'), 500)
    return
  }
  const x = from?.x ?? innerWidth / 2, y = from?.y ?? 0
  const r = Math.hypot(Math.max(x, innerWidth - x), Math.max(y, innerHeight - y))
  doc.startViewTransition(swap).ready.then(() => {
    document.documentElement.animate(
      { clipPath: [`circle(0px at ${x}px ${y}px)`, `circle(${r}px at ${x}px ${y}px)`] },
      { duration: 650, easing: 'cubic-bezier(.2, .8, .2, 1)', pseudoElement: '::view-transition-new(root)' },
    )
  }).catch(() => { /* interrupted by another switch */ })
}

export function setMotion(m: Motion) {
  motion.value = m
  saveLS('scad.motion', m)
  applyMotion()
}

apply(theme.value)
applyMotion()
reducedMotion.addEventListener('change', applyMotion)
