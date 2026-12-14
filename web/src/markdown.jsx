import { memo } from 'react';
import ReactMarkdown from 'react-markdown';
import remarkGfm from 'remark-gfm';
import { markdownForDisplay } from './markdown-newlines';

const plugins = [remarkGfm];
const components = {
  a: ({ children, href }) => <span className="markdown-link" title={href}>{children}</span>,
  img: ({ alt }) => alt ? <span className="markdown-image">{alt}</span> : null,
  table: ({ children }) => <div className="markdown-table" tabIndex={0} role="region" aria-label="表"><table>{children}</table></div>,
};

export const MarkdownResponse = memo(function MarkdownResponse({ text, engine, className = 'chat-bubble assistant markdown' }) {
  return (
    <div className={className}>
      <ReactMarkdown remarkPlugins={plugins} components={components} skipHtml>{markdownForDisplay(text, engine)}</ReactMarkdown>
    </div>
  );
});
