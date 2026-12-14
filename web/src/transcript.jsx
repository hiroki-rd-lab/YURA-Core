// Adapted from OpenDots src/client/ChatTranscript.tsx, MIT, Copyright (c) Atai Barkai.
import { useLayoutEffect, useRef } from 'react';
import { engineTitle, modelTitle } from './engines';
import { MarkdownResponse } from './markdown';
import { GroundedMemorySources } from './memory-inspector';
import { ReflectionResult } from './reflection';

function TranscriptTask({ task, engines, copy, lang, onCancel, onRetry, onSuggest, onInspectContext, onSpeak }) {
  const inProgress = task.status === 'queued' || task.status === 'running';
  const canRetry = ['failed', 'interrupted', 'cancelled'].includes(task.status);
  const createdAt = new Date(task.createdAt);
  const showTime = task.createdAt > 0 && Number.isFinite(createdAt.getTime());
  const model = modelTitle(engines, task.engine, task.model);
  const time = new Intl.DateTimeFormat(lang === 'en' ? 'en-US' : 'ja-JP', { hour: 'numeric', minute: '2-digit' });
  const t = copy.transcript;
  return (
    <article className="task" aria-label={task.kind === 'task' ? copy.modes.task : copy.modes.chat}>
      <div className="user-message message">
        <div className="message-byline">
          <span>{t.you}</span>
          {showTime && <time dateTime={createdAt.toISOString()}>{time.format(createdAt)}</time>}
        </div>
        <p className="chat-bubble user">{task.prompt}</p>
      </div>
      <div className="assistant-message message">
        <div className="message-byline">
          <span>{copy.appName}</span>
          <span className={`task-status ${task.status}`}>{t.statuses[task.status]}</span>
        </div>
        {task.engine && <div className="task-engine">{engineTitle(engines, task.engine, copy)}{model && ` · ${model}`}</div>}
        {task.verifiedFacts?.length > 0 && (
          <details className="turn-facts" open>
            <summary>{t.verifiedFacts}</summary>
            <ul>{task.verifiedFacts.map((fact) => <li key={fact}>{fact}</li>)}</ul>
          </details>
        )}
        <ReflectionResult reflection={task.reflection?.status === 'checking' && !inProgress ? undefined : task.reflection} />
        {task.response && <MarkdownResponse text={task.response} engine={task.engine} />}
        <GroundedMemorySources sources={task.memorySources} invalidCount={task.invalidCitationCount} sentCount={task.sentMemoryIds?.length} />
        {task.activity && (inProgress || task.status !== 'completed' || !task.response) && (
          <p className="task-activity">{task.activity}</p>
        )}
        <div className="turn-actions">
          {inProgress && <button type="button" className="text-button" onClick={() => onCancel(task.id)}>{t.cancelRun}</button>}
          {canRetry && <button type="button" className="text-button" onClick={() => onRetry(task)}>{t.retry}</button>}
          {task.status === 'completed' && task.response && <button type="button" className="text-button" onClick={() => onSuggest(task)}>{t.suggestMemory}</button>}
          {task.status === 'completed' && task.response && onSpeak &&
            <button type="button" className="text-button" onClick={() => onSpeak(task.id)}>{t.speak}</button>}
          {onInspectContext && <button type="button" className="text-button" onClick={() => onInspectContext(task.id)}>{task.status === 'completed' ? t.inspectDone : t.inspectPending}</button>}
        </div>
      </div>
    </article>
  );
}

export function Transcript({ tasks, engines, kind, visible, inspectableContextIds, copy, lang, onCancel, onRetry, onSuggest, onInspectContext, onSpeak }) {
  const log = useRef(null);
  const pinned = useRef(true);
  const previousKind = useRef(kind);
  const latest = tasks.at(-1);
  const inspectable = new Set(inspectableContextIds);
  useLayoutEffect(() => {
    if (kind !== previousKind.current) pinned.current = true;
    previousKind.current = kind;
    if (visible && pinned.current && log.current) log.current.scrollTop = log.current.scrollHeight;
  }, [kind, visible, latest?.id, latest?.response, latest?.activity, latest?.status, latest?.reflection?.status]);

  return (
    <section
      className="transcript"
      ref={log}
      role="log"
      aria-label={copy.transcript.logLabels[kind]}
      aria-relevant="additions text"
      onScroll={({ currentTarget: element }) => {
        pinned.current = element.scrollHeight - element.scrollTop - element.clientHeight < 40;
      }}
    >
      {tasks.map((task) => (
        <TranscriptTask key={task.id} task={task} engines={engines} copy={copy} lang={lang} onCancel={onCancel} onRetry={onRetry} onSuggest={onSuggest}
          onInspectContext={inspectable.has(task.id) ? onInspectContext : null} onSpeak={onSpeak} />
      ))}
    </section>
  );
}
