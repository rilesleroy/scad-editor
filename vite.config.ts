import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import preact from '@preact/preset-vite'
import { defineConfig } from 'vite'
import { scadFiles } from './server/plugin.ts'

const here = fileURLToPath(new URL('.', import.meta.url))
const keyFile = path.join(process.env.XDG_CONFIG_HOME ?? path.join(os.homedir(), '.config'), 'scad-editor', 'keys.json')

export default defineConfig({
  plugins: [preact(), scadFiles(process.env.CAD_ROOT ?? '../cad', keyFile)],
  server: {
    host: '127.0.0.1',
    port: 5173,
    strictPort: true,
    // The page is same-origin; no other site or localhost port gets CORS access, and Vite may
    // only serve files from this folder (its default would expose the whole git repo via /@fs/).
    cors: false,
    fs: { allow: [here] },
  },
  optimizeDeps: { exclude: ['manifold-3d'] },
  worker: { format: 'es' },
})
