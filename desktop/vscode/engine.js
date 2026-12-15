// The engine as a process (`y3 serve`): a JSON request a line, an answer a line, in order.
const { spawn } = require("child_process");
const readline = require("readline");

class Engine {
  constructor(command, failed) {
    this.waiting = [];
    this.process = spawn(command, ["serve"], { stdio: ["pipe", "pipe", "ignore"], windowsHide: true });
    readline.createInterface({ input: this.process.stdout }).on("line", (line) => {
      const { resolve, reject } = this.waiting.shift();
      const answer = JSON.parse(line);
      answer.error === undefined ? resolve(answer.result) : reject(new Error(answer.error));
    });
    const ended = (why) => {
      if (this.over) return;
      this.over = true;
      for (const w of this.waiting.splice(0)) w.reject(why);
      failed(why);
    };
    this.process.on("error", ended);
    this.process.on("exit", (code) => ended(new Error(`${command} serve ended (${code})`)));
    this.process.stdin.on("error", () => {}); // "exit" says it better
  }

  ask(op, fields) {
    if (this.over) return Promise.reject(new Error("the Y3 engine is not running"));
    return new Promise((resolve, reject) => {
      this.waiting.push({ resolve, reject });
      this.process.stdin.write(`${JSON.stringify({ op, ...fields })}\n`);
    });
  }

  stop() {
    this.over = true;
    this.process.stdin.end();
  }
}

module.exports = { Engine };
