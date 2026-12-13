Object.defineProperty(process, 'arch', { value: 'x64', configurable: true });
const target = process.argv[2];
if (!target) {
  console.error('Usage: node scripts/lib/run-as-x64.mjs <script-path> [args...]');
  process.exit(1);
}
await import(new URL(target, `file://${process.cwd()}/`).href);
