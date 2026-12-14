// A custom editor for .y3: the document stays text (VS Code's own editor and undo), the
// view beside it is the building, asked of the same bridge process the native viewer uses.
const vscode = require("vscode");
const { spawn } = require("child_process");
const path = require("path");
const readline = require("readline");

let bridge, lines, waiting = [];
function ask(source) {
  if (!bridge) {
    const file = process.env.Y3_BRIDGE || path.join(__dirname, "..", "bridge", "bridge.mjs");
    bridge = spawn("node", [file], { stdio: ["pipe", "pipe", "inherit"] });
    lines = readline.createInterface({ input: bridge.stdout });
    lines.on("line", (l) => waiting.shift()?.(legacy(JSON.parse(l))));
  }
  return new Promise((done) => {
    waiting.push(done);
    bridge.stdin.write(JSON.stringify({ op: "scene", source, path: "main.y3" }) + "\n");
  });
}

// The view was written for the first bridge; this maps the current scene onto it.
// ponytail: no ribbons here (tris stay empty); the native IDE draws them from scene.routes.
function legacy(scene) {
  for (const c of scene.cubes ?? []) {
    Object.assign(c, c.roof ?? {});
    c.ran = (c.visits ?? 0) > 0;
    [c.line, c.col] = c.range ?? [null, null];
  }
  return { ...scene, tris: [], colors: [] };
}

class Space {
  constructor(context) { this.context = context; }
  async resolveCustomTextEditor(document, panel) {
    const media = vscode.Uri.joinPath(this.context.extensionUri, "media");
    panel.webview.options = { enableScripts: true, localResourceRoots: [media] };
    panel.webview.html = page(panel.webview.asWebviewUri(vscode.Uri.joinPath(media, "Pretendard-Medium.otf")), panel.webview.asWebviewUri(vscode.Uri.joinPath(media, "view.js")), panel.webview.cspSource);
    let epoch = 0, timer;
    const send = () => {
      clearTimeout(timer);
      timer = setTimeout(async () => {
        const mine = ++epoch, t0 = Date.now();
        const scene = await ask(document.getText());
        if (mine === epoch) panel.webview.postMessage({ scene, bridgeMs: Date.now() - t0 });
      }, 150);
    };
    const sub = vscode.workspace.onDidChangeTextDocument((e) => e.document === document && send());
    panel.onDidDispose(() => sub.dispose());
    // The cell picked in space is the sentence shown in the text.
    panel.webview.onDidReceiveMessage(async (m) => {
      if (m.type === "ready") send();
      if (m.type === "pick" && m.line != null) {
        const at = new vscode.Position(m.line, m.col);
        const shown = vscode.window.visibleTextEditors.find((e) => e.document === document);
        await vscode.window.showTextDocument(document, { viewColumn: shown?.viewColumn ?? vscode.ViewColumn.One, selection: new vscode.Range(at, at), preserveFocus: true });
      }
    });
  }
}

const page = (font, script, csp) => `<!DOCTYPE html><html><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; font-src ${csp}; script-src ${csp}; style-src 'unsafe-inline';">
<style>@font-face{font-family:Pretendard;src:url(${font});font-weight:500}
html,body{margin:0;height:100%;background:#000c18;overflow:hidden;font:13px Pretendard;color:#6688cc}
canvas{display:block;width:100vw;height:100vh}#s{position:fixed;left:14px;bottom:10px}</style></head>
<body><canvas></canvas><div id="s"></div><script src="${script}"></script></body></html>`;

exports.activate = (context) => {
  context.subscriptions.push(vscode.window.registerCustomEditorProvider("y3.space", new Space(context), { webviewOptions: { retainContextWhenHidden: true } }));
  // Text on the left, its building on the right: open the space beside each .y3 once.
  const opened = new Set();
  const beside = (doc) => {
    if (doc?.languageId !== "y3" || opened.has(doc.uri.toString())) return;
    opened.add(doc.uri.toString());
    vscode.commands.executeCommand("vscode.openWith", doc.uri, "y3.space", { viewColumn: vscode.ViewColumn.Beside, preserveFocus: true });
  };
  vscode.window.visibleTextEditors.forEach((e) => beside(e.document));
  context.subscriptions.push(vscode.window.onDidChangeActiveTextEditor((e) => beside(e?.document)));
};
exports.deactivate = () => bridge?.kill();
