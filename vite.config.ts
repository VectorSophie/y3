import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

export default defineConfig({
  plugins: [react()],
  // MathJax's font ranges load on demand and import the font module by path: it must
  // be the same module the app imports, so it is not pre-bundled.
  optimizeDeps: { exclude: ["@mathjax/mathjax-stix2-font"] },
  build: {
    outDir: "web-dist",
  },
});
