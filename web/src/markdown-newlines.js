const proseStart = /^ {0,3}[「『（【]*[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}]/u;
const paragraphBoundary = /([。！？][」』）】]*[ \t]*)((?:\\r\\n|\\n)+)(?=[ \t]*[「『（【]*[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}])/gu;

// Some Local LLM replies contain escaped paragraphs rather than line breaks.
// Repair only recognizable prose for display. The recorded reply stays intact.
export function markdownForDisplay(text, engine) {
  if (engine !== 'local' || !proseStart.test(text) || /[\r\n\u2028\u2029`"']|~~~/.test(text)) return text;

  const breaks = [];
  let quoteDepth = 0;
  let index = 0;
  for (const match of text.matchAll(paragraphBoundary)) {
    const start = match.index + match[1].length;
    for (; index < start; index += 1) {
      const character = text[index];
      if (character === '「' || character === '『') quoteDepth += 1;
      if (character === '」' || character === '』') quoteDepth = Math.max(0, quoteDepth - 1);
    }
    if (quoteDepth) continue;
    const escape = match[2];
    const lines = escape.split('n').length - 1;
    breaks.push({ start, end: start + escape.length, lines });
  }
  if (!breaks.some(({ lines }) => lines >= 2)) return text;

  let display = '';
  let last = 0;
  for (const { start, end, lines } of breaks) {
    display += text.slice(last, start) + (lines === 1 ? '\\\n' : '\n'.repeat(lines));
    last = end;
  }
  return display + text.slice(last);
}
