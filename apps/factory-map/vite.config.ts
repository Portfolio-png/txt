import { defineConfig } from 'vite';

// The site talks to the Paper backend through this proxy, so the browser
// only ever sees one origin. Point it elsewhere with PAPER_API.
const api = process.env.PAPER_API || 'http://localhost:18080';

export default defineConfig({
  server: {
    port: 5199,
    proxy: { '/api': { target: api, changeOrigin: true } },
  },
  preview: {
    port: 5199,
    proxy: { '/api': { target: api, changeOrigin: true } },
  },
});
