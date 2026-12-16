// The extension in the real editor, against the real engine:
//   Y3=<y3 command line> code --extensionDevelopmentPath=desktop/vscode --extensionTestsPath=desktop/vscode/test.js
//     --user-data-dir=<empty> --extensions-dir=<empty>
const assert = require("assert");
const vscode = require("vscode");

exports.run = async () => {
  await vscode.workspace.getConfiguration("y3").update("path", process.env.Y3, vscode.ConfigurationTarget.Global);
  const until = async (what, ready) => {
    for (let i = 0; i < 100; i++) {
      const value = await ready();
      if (value) return value;
      await new Promise((r) => setTimeout(r, 100));
    }
    throw new Error(`never: ${what}`);
  };
  const ask = (command, ...args) => vscode.commands.executeCommand(`vscode.execute${command}`, ...args);
  const document = await vscode.workspace.openTextDocument({ language: "y3", content: "⟦\n[수는 1이다.] [수를 말한다.]\n[끝이다.]  [ ]\n⟧\n" });
  const editor = await vscode.window.showTextDocument(document);
  const noun = new vscode.Position(1, 1);

  const hover = await until("hover", async () => (await ask("HoverProvider", document.uri, noun))[0]);
  assert.match(hover.contents[0].value, /수: /u);
  const definition = await ask("DefinitionProvider", document.uri, new vscode.Position(1, 12));
  assert.strictEqual(definition[0].range.start.character, 0);
  assert.strictEqual((await ask("ReferenceProvider", document.uri, noun)).length, 2);
  assert.ok((await ask("CompletionItemProvider", document.uri, noun)).items.length > 5);
  const colours = await vscode.commands.executeCommand("vscode.provideDocumentSemanticTokens", document.uri);
  assert.ok(colours.data.length > 0);

  const renamed = await ask("DocumentRenameProvider", document.uri, noun, "개수");
  await vscode.workspace.applyEdit(renamed);
  assert.match(document.getText(), /개수는 1이다.*개수를 말한다/u);
  await editor.edit((e) => e.insert(new vscode.Position(1, 0), "     "));
  const [edit] = await ask("FormatDocumentProvider", document.uri, { insertSpaces: true, tabSize: 4 });
  assert.match(edit.newText, /\n\[개수는/u);

  assert.deepStrictEqual(vscode.languages.getDiagnostics(document.uri), []);
  await editor.edit((e) => e.insert(new vscode.Position(2, 1), "없는것을 말한다. "));
  const problem = await until("a diagnostic", () => vscode.languages.getDiagnostics(document.uri)[0]);
  assert.strictEqual(problem.source, "y3");
  await editor.edit((e) => e.delete(new vscode.Range(2, 1, 2, 11)));
  await until("no diagnostic", () => vscode.languages.getDiagnostics(document.uri).length === 0);
  console.log("y3 extension: all checks passed");
};
