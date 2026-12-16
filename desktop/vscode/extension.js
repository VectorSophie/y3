// Y3 in VS Code. Everything about the language is the engine's answer (`y3 serve`): this
// file only asks, and puts the answers where VS Code wants them.
const vscode = require("vscode");
const path = require("path");
const { spawn } = require("child_process");
const { Engine } = require("./engine");

const Y3 = { language: "y3" };
const PAUSE = 200; // ms after typing before checking again
// The engine's word for each kind of word, as VS Code's token types.
const KINDS = { keyword: "keyword", temporal: "temporal", comment: "comment", literal: "number", noun: "variable", plane: "function", callable: "function", type: "type", variant: "enumMember", field: "property", module: "namespace" };
const LEGEND = new vscode.SemanticTokensLegend([...new Set(Object.values(KINDS))]);

const setting = (name) => vscode.workspace.getConfiguration("y3").get(name);
// The engine counts lines and columns from 1 in spans, and ranges from 0; both in UTF-16.
const range = ([l0, c0, l1, c1]) => new vscode.Range(Math.max(0, l0), Math.max(0, c0), Math.max(0, l1), Math.max(0, c1));
const span = (s) => range([s.start.line - 1, s.start.column - 1, s.end.line - 1, s.end.column - 1]);
const whole = (document) => new vscode.Range(0, 0, document.lineCount, 0);

class Session {
  constructor() {
    this.open = new Map(); // document uri → its workspace in the engine
    this.problems = vscode.languages.createDiagnosticCollection("y3");
    this.timers = new Map();
  }

  get engine() {
    if (!this.running || this.running.over) {
      this.open.clear();
      this.running = new Engine(setting("path"), (why) => {
        if (why.code === "ENOENT") vscode.window.showErrorMessage(`Y3: "${setting("path")}" was not found. Set y3.path to the y3 command line.`);
      });
    }
    return this.running;
  }

  // Asks about a document as it is now; null when the engine has nothing to say.
  async ask(op, document, fields = {}) {
    const engine = this.engine, uri = document.uri.toString(), source = document.getText();
    if (!this.open.has(uri)) this.open.set(uri, engine.ask("workspace.open", { source, path: document.isUntitled ? null : document.uri.fsPath }).then((r) => r.workspace));
    try {
      return await engine.ask(`workspace.${op}`, { workspace: await this.open.get(uri), source, ...fields });
    } catch {
      return null;
    }
  }

  at(op, document, position, fields) {
    return this.ask(op, document, { line: position.line + 1, column: position.character + 1, ...fields });
  }

  soon(document) {
    if (document.languageId !== "y3") return;
    const uri = document.uri.toString();
    clearTimeout(this.timers.get(uri));
    this.timers.set(uri, setTimeout(() => this.check(document), PAUSE));
  }

  async check(document) {
    const version = document.version, answer = await this.ask("check", document);
    if (!answer || document.isClosed || document.version !== version) return;
    const here = document.isUntitled ? null : path.resolve(document.uri.fsPath);
    const own = answer.diagnostics.filter((d) => d.path === null || (here && path.resolve(d.path) === here));
    this.problems.set(document.uri, own.map((d) => {
      const r = range(d.range);
      const found = new vscode.Diagnostic(r.isEmpty ? r.with(undefined, r.end.translate(0, 1)) : r, d.message, d.severity === "error" ? vscode.DiagnosticSeverity.Error : vscode.DiagnosticSeverity.Warning);
      return Object.assign(found, { code: d.code, source: "y3" });
    }));
  }

  close(document) {
    const uri = document.uri.toString(), workspace = this.open.get(uri);
    clearTimeout(this.timers.get(uri));
    this.open.delete(uri);
    this.problems.delete(document.uri);
    if (workspace && this.running && !this.running.over) workspace.then((w) => this.running.ask("workspace.close", { workspace: w })).catch(() => {});
  }

  dispose() {
    this.problems.dispose();
    this.timers.forEach(clearTimeout);
    this.running?.stop();
  }
}

function activate(context) {
  const s = new Session();
  const places = (document, found) => (found ?? []).filter((l) => l.span).map((l) => new vscode.Location(document.uri, span(l.span)));
  const saved = async (document) => (document.isUntitled || document.isDirty ? (await document.save()) && document : document);
  context.subscriptions.push(
    s,
    vscode.workspace.onDidOpenTextDocument((d) => s.soon(d)),
    vscode.workspace.onDidChangeTextDocument((e) => s.soon(e.document)),
    vscode.workspace.onDidCloseTextDocument((d) => d.languageId === "y3" && s.close(d)),
    vscode.languages.registerDocumentSemanticTokensProvider(Y3, {
      async provideDocumentSemanticTokens(document) {
        const answer = await s.ask("check", document), tokens = new vscode.SemanticTokensBuilder(LEGEND);
        for (const t of answer?.tokens ?? []) if (KINDS[t.type]) tokens.push(new vscode.Range(t.line - 1, t.column - 1, t.line - 1, t.column - 1 + t.length), KINDS[t.type]);
        return tokens.build();
      },
    }, LEGEND),
    vscode.languages.registerHoverProvider(Y3, {
      async provideHover(document, position) {
        const q = await s.at("query", document, position);
        return q?.hover ? new vscode.Hover(new vscode.MarkdownString().appendCodeblock(q.hover, "y3")) : null;
      },
    }),
    vscode.languages.registerDefinitionProvider(Y3, {
      async provideDefinition(document, position) {
        const q = await s.at("query", document, position);
        return places(document, q?.definition ? [q.definition] : []);
      },
    }),
    vscode.languages.registerReferenceProvider(Y3, {
      async provideReferences(document, position) {
        return places(document, (await s.at("query", document, position))?.references);
      },
    }),
    vscode.languages.registerCompletionItemProvider(Y3, {
      async provideCompletionItems(document, position) {
        const kinds = { module: vscode.CompletionItemKind.Module, noun: vscode.CompletionItemKind.Variable, callable: vscode.CompletionItemKind.Function, plane: vscode.CompletionItemKind.Function, type: vscode.CompletionItemKind.Struct };
        return ((await s.at("query", document, position))?.completion ?? []).map((c) => Object.assign(new vscode.CompletionItem(c.label, kinds[c.kind] ?? vscode.CompletionItemKind.Text), { detail: c.detail }));
      },
    }),
    vscode.languages.registerRenameProvider(Y3, {
      async provideRenameEdits(document, position, to) {
        const answer = await s.at("rename", document, position, { to });
        if (!answer || answer.refused) throw new Error(answer?.refused ?? "nothing here can be renamed");
        const edit = new vscode.WorkspaceEdit();
        edit.replace(document.uri, whole(document), answer.source);
        return edit;
      },
    }),
    vscode.languages.registerDocumentFormattingEditProvider(Y3, {
      async provideDocumentFormattingEdits(document) {
        const answer = await s.ask("format", document);
        return answer?.source !== undefined && answer.source !== document.getText() ? [vscode.TextEdit.replace(whole(document), answer.source)] : [];
      },
    }),
    vscode.commands.registerCommand("y3.run", async () => {
      const document = vscode.window.activeTextEditor && (await saved(vscode.window.activeTextEditor.document));
      if (!document) return;
      // As the terminal's own process, so nothing in a file's name is read by a shell.
      const terminal = vscode.window.createTerminal({ name: `Y3: ${path.basename(document.uri.fsPath)}`, shellPath: setting("path"), shellArgs: ["run", document.uri.fsPath], isTransient: true });
      terminal.show(true);
    }),
    vscode.commands.registerCommand("y3.ide", async () => {
      const document = vscode.window.activeTextEditor && (await saved(vscode.window.activeTextEditor.document));
      if (!document) return;
      spawn(setting("idePath"), [document.uri.fsPath], { detached: true, stdio: "ignore" }).on("error", () => vscode.window.showErrorMessage(`Y3: "${setting("idePath")}" did not start. Set y3.idePath to the Y3 IDE.`)).unref();
    }),
  );
  vscode.workspace.textDocuments.forEach((d) => s.soon(d));
  return s;
}

module.exports = { activate };
