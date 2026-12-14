import { useEffect, useRef, useState } from 'react';
import { post } from './bridge';
import { useI18n } from './i18n';
import { categoryLabel, confidenceLabel, evidenceLabel, memoryCategories, transferKindLabel } from './memory-labels';

export function suggestedNote(task) {
  return {
    text: task.response.slice(0, 1400),
    category: 'working',
    source: `${task.kind === 'task' ? 'task' : 'chat'} ${task.id}`,
    confidence: null,
    suggested: true,
  };
}

function MemoryDate({ value, lang }) {
  const date = new Date(value);
  const format = new Intl.DateTimeFormat(lang === 'en' ? 'en-US' : 'ja-JP', { dateStyle: 'medium' });
  return value > 0 && Number.isFinite(date.getTime())
    ? <time dateTime={date.toISOString()}>{format.format(date)}</time>
    : null;
}

function MemoryRelationships({ items, title }) {
  if (!items?.length) return null;
  return (
    <details className="memory-relationships">
      <summary>{title}</summary>
      <ul>
        {items.map((item, index) => (
          <li key={index}>{item.subject} → {item.relation} → {item.object}</li>
        ))}
      </ul>
    </details>
  );
}

export function Memories({ state, editing, setEditing, onOrganize }) {
  const { lang, copy } = useI18n();
  const m = copy.memories;
  const [filter, setFilter] = useState('all');
  const editorText = useRef(null);
  const staged = state.memoryDrafts;
  const notes = state.memories.filter((item) => !item.transfer || item.transfer.kind === 'note');
  const visible = filter === 'all' ? notes : filter === 'example' || filter === 'extended'
    ? state.memories.filter((item) => item.transfer?.kind === filter)
    : notes.filter((item) => item.category === filter);
  const blank = { text: '', category: 'working', source: m.manualSource, confidence: null };
  function update(changes) { setEditing((current) => ({ ...current, ...changes })); }
  const activeDraft = editing?.draftId;
  useEffect(() => {
    if (activeDraft && !staged.some((item) => item.id === activeDraft)) setEditing(null);
  }, [activeDraft, staged, setEditing]);
  useEffect(() => {
    if (activeDraft) editorText.current?.focus();
  }, [activeDraft]);

  return (
    <div className="settings memories" aria-label={m.title}>
      {state.notice && <p className="settings-notice" role="status">{state.notice}</p>}
      <section className="settings-card" aria-labelledby="memory-title">
        <h2 id="memory-title">{m.title}</h2>
        <div className="memory-toolbar">
          <label className="setting-field">{m.filterLabel}
            <select value={filter} onChange={(event) => setFilter(event.target.value)}>
              <option value="all">{m.allCount(notes.length)}</option>
              <option value="extended">{m.extendedOpt}</option>
              <option value="example">{m.exampleOpt}</option>
              {Object.keys(memoryCategories).map((key) => <option key={key} value={key}>{categoryLabel(key, copy)}</option>)}
            </select>
          </label>
          <div className="data-actions">
            <button type="button" onClick={() => setEditing({ ...blank })}>{m.add}</button>
            <button type="button" onClick={onOrganize}>{m.organize}</button>
          </div>
        </div>
        {staged.length > 0 && (
          <div className="memory-draft-list" aria-labelledby="memory-draft-title">
            <h3 id="memory-draft-title">{m.draftHeading}</h3>
            <p>{m.draftHelp}</p>
            <ul className="memory-list">
              {staged.map(({ id, ...item }) => (
                <li key={id}>
                  <div className="memory-content">
                    <h3>{item.transfer?.title || item.title || categoryLabel(item.category, copy)}</h3>
                    <p className="memory-draft-excerpt">{item.text}</p>
                    <p>{item.source || m.noSource}</p>
                  </div>
                  <button type="button" className="text-button" onClick={() => setEditing({ ...item, draftId: id })}>{m.reviewDraft}</button>
                </li>
              ))}
            </ul>
          </div>
        )}
        {editing && (
          <form className="memory-editor" onSubmit={(event) => {
            event.preventDefault();
            const { id, draftId, text, category, source, confidence, transfer } = editing;
            const memoryId = draftId ? { draftId } : id ? { id } : {};
            const permission = transfer && !draftId ? { externalAllowed: transfer.externalAllowed } : {};
            if (text.trim() && post('saveMemory', { ...memoryId, text: text.trim(), category, source: source.trim(), confidence: confidence ?? null, ...permission }) && !draftId) setEditing(null);
          }}>
            <h3>{editing.suggested || editing.draftId ? m.editTitles.suggest : editing.id ? m.editTitles.edit : m.editTitles.create}</h3>
            {editing.suggested && <p>{m.suggestNote}</p>}
            <label className="setting-field">{m.text}
              <textarea ref={editorText} rows={4} maxLength={4000} value={editing.text} onChange={(event) => update({ text: event.target.value })} />
            </label>
            <label className="setting-field">{m.category}
              <select value={editing.category} onChange={(event) => update({ category: event.target.value })}>
                {Object.keys(memoryCategories).map((key) => <option key={key} value={key}>{categoryLabel(key, copy)}</option>)}
              </select>
            </label>
            <div className="memory-fields">
              <label className="setting-field">{m.source}
                <input type="text" maxLength={600} value={editing.source} onChange={(event) => update({ source: event.target.value })} />
              </label>
              <label className="setting-field">{m.confidence}
                <input type="number" min="0" max="100" step="1" value={editing.confidence == null ? '' : Math.round(editing.confidence * 100)} onChange={(event) => {
                  update({ confidence: Number.isNaN(event.target.valueAsNumber) ? null : event.target.valueAsNumber / 100 });
                }} />
              </label>
            </div>
            {editing.transfer && !editing.draftId && <label className="checkbox-option">
              <input type="checkbox" checked={editing.transfer.externalAllowed} onChange={(event) => {
                update({ transfer: { ...editing.transfer, externalAllowed: event.target.checked } });
              }} /> {m.allowExternal}
            </label>}
            <MemoryRelationships items={editing.relationships} title={m.relationships} />
            <div className="data-actions">
              <button type="submit" disabled={!editing.text.trim()}>{editing.draftId ? m.saveDraft : m.save}</button>
              <button type="button" onClick={() => setEditing(null)}>{copy.cancel}</button>
            </div>
          </form>
        )}
        {visible.length ? (
          <ul className="memory-list">
            {visible.map((item) => (
              <li key={item.id}>
                <div className="memory-content">
                  <div className="memory-meta">
                    <span className="task-status">{transferKindLabel(item.transfer?.kind, copy) ?? categoryLabel(item.category, copy)}</span>
                    <MemoryDate value={item.updatedAt || item.createdAt} lang={lang} />
                  </div>
                  {item.transfer?.title && <h3>{item.transfer.title}</h3>}
                  <span className="memory-text">{item.text}</span>
                  <p>{item.source || m.noSource} · {m.confidencePrefix} {confidenceLabel(item.confidence, copy)}</p>
                  {item.transfer && <p>
                    {item.transfer.editedFromSource && m.editedPrefix}
                    {evidenceLabel(item.transfer.evidence, copy)} · {m.docDate} {item.transfer.documentDate}
                    {item.transfer.occurredAt && ` · ${m.eventDate} ${item.transfer.occurredAt}`}
                    {' · '}{m.importance} {confidenceLabel(item.transfer.importance, copy)}
                    {' · '}{item.transfer.externalAllowed ? m.extAllowed : m.localOnly}
                    {item.transfer.tags?.length ? ` · ${item.transfer.tags.join(', ')}` : ''}
                  </p>}
                  <MemoryRelationships items={item.relationships} title={m.relationships} />
                </div>
                <div className="data-actions memory-actions">
                  <button type="button" className="text-button" onClick={() => setEditing({ ...item })}>{m.editBtn}</button>
                  <button type="button" className="text-button" onClick={() => post('deleteMemory', { id: item.id })}>{m.deleteBtn}</button>
                </div>
              </li>
            ))}
          </ul>
        ) : <p>{filter === 'all' ? m.emptyAll : m.emptyFilter}</p>}
      </section>
      <section className="settings-card" aria-labelledby="memory-file-title">
        <h2 id="memory-file-title">{m.fileTitle}</h2>
        <p>{m.fileDesc}</p>
        <div className="data-actions">
          <button type="button" onClick={() => post('importData')}>{m.importBtn}</button>
          <button type="button" onClick={() => post('exportData')}>{m.exportBtn}</button>
        </div>
      </section>
    </div>
  );
}
