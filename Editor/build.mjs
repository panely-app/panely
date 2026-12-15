// Bundles the CodeMirror editor into Support/Editor/editor.js (loaded by the app from its resources).
import { build } from "esbuild";

await build({
  entryPoints: ["src/main.js"],
  bundle: true,
  minify: true,
  format: "iife",
  target: "safari16",
  outfile: "../Support/Editor/editor.js",
  legalComments: "none",
});
