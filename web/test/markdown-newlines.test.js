import assert from 'node:assert/strict';
import test from 'node:test';
import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import ReactMarkdown from 'react-markdown';
import { markdownForDisplay } from '../src/markdown-newlines.js';

test('renders escaped Japanese Local LLM paragraphs and line breaks', () => {
  const reply = String.raw`一つ目の段落です。\n\n二つ目の段落です。\n続きを書きます。\nもう一行あります。`;
  const markdown = markdownForDisplay(reply, 'local');
  assert.equal(markdown, ['一つ目の段落です。', '', '二つ目の段落です。\\', '続きを書きます。\\', 'もう一行あります。'].join('\n'));
  const html = renderToStaticMarkup(createElement(ReactMarkdown, null, markdown));
  assert.equal((html.match(/<p>/g) || []).length, 2);
  assert.equal((html.match(/<br\/>/g) || []).length, 2);
  assert.ok(!html.includes(String.raw`\n`));
});

test('repairs structural escapes while preserving a Japanese quoted sample', () => {
  const reply = String.raw`前の段落です。\r\n\r\nここで「例です。\n\n引用が続きます。」と説明します。`;
  assert.equal(markdownForDisplay(reply, 'local'), '前の段落です。\n\n' + String.raw`ここで「例です。\n\n引用が続きます。」と説明します。`);
});

test('preserves ambiguous escapes and existing Markdown', () => {
  const examples = [
    String.raw`改行の記法は\nです。`,
    String.raw`最初の文です。\n次の文です。`,
    String.raw`二重エスケープです。\\n\\nそのままにします。`,
    String.raw`printf '日本語です。\n\nそのまま書き出します。'`,
    String.raw`{"text":"日本語です。\n\nそのまま書き出します。"}`,
    '説明です。\\n\\n次は `一行です。\\n\\n続きです。` です。',
    '説明です。\\n\\n次は ```txt\\n一行です。\\n\\n続きです。\\n``` です。',
    '説明です。\\n\\n次は ~~~txt\\n一行です。\\n\\n続きです。\\n~~~ です。',
    '説明です。\n\n```txt\n一行です。\\n\\n続きです。\n```',
    '    インデントされたコードです。\\n\\n内容を保持します。',
    '## 見出し\n\n説明です。\\n\\n続きを書きます。',
    '「例です。\\n\\nそのまま書きます。」',
  ];
  for (const reply of examples) assert.equal(markdownForDisplay(reply, 'local'), reply);
});

test('does not infer structural escapes for other engines', () => {
  const reply = String.raw`最初の段落です。\n\n続きです。`;
  for (const engine of ['codex', 'opencode', undefined]) assert.equal(markdownForDisplay(reply, engine), reply);
});
