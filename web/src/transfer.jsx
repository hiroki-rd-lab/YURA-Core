import { useEffect, useRef, useState } from 'react';
import { post } from './bridge';
import { engineTitle, modelTitle } from './engines';
import { useI18n } from './i18n';
import { MemoryInspector } from './memory-inspector';
import { categoryLabel, confidenceLabel, evidenceLabel, transferKindLabel } from './memory-labels';

function useModal() {
  const dialog = useRef(null);
  const initialFocus = useRef(null);
  useEffect(() => {
    dialog.current.showModal();
    initialFocus.current?.focus();
  }, []);
  return { dialog, initialFocus };
}

function TransferEntry({ entry, value, selected, onChangeText, onSelect, locked, copy }) {
  const t = copy.transfer;
  const kind = transferKindLabel(entry.kind, copy) ?? categoryLabel(entry.category, copy);
  const canSelect = entry.status !== 'duplicate';
  return (
    <li className="transfer-entry">
      <label className="checkbox-option transfer-opt">
        <input type="checkbox" checked={selected} disabled={locked || !canSelect}
          aria-label={`${t.include}: ${entry.title}`} onChange={(event) => onSelect(event.target.checked)} />
        {t.include}
      </label>
      <details className="transfer-entry-details">
        <summary>
          <span className="transfer-entry-title">{entry.title}</span>
          <span className="transfer-entry-meta">{kind} · {t.statuses[entry.status]}</span>
        </summary>
        <dl className="transfer-entry-facts">
          <dt>{t.fields.category}</dt><dd>{categoryLabel(entry.category, copy)}</dd>
          <dt>{t.fields.source}</dt><dd>{entry.source}</dd>
          <dt>{t.fields.evidence}</dt><dd>{evidenceLabel(entry.evidence, copy)}</dd>
          <dt>{t.fields.docDate}</dt><dd>{entry.documentDate}</dd>
          {entry.occurredAt && <><dt>{t.fields.occurredAt}</dt><dd>{entry.occurredAt}</dd></>}
          <dt>{t.fields.confidence}</dt><dd>{confidenceLabel(entry.confidence, copy)}</dd>
          <dt>{t.fields.importance}</dt><dd>{confidenceLabel(entry.importance, copy)}</dd>
          {entry.tags?.length > 0 && <><dt>{t.fields.tags}</dt><dd>{entry.tags.join(', ')}</dd></>}
          <dt>{t.fields.external}</dt><dd>{entry.externalAllowed ? t.extRequired : t.extLocal}</dd>
        </dl>
        {entry.status === 'conflict' && entry.existingText && (
          <div className="transfer-existing">
            <p>{t.existingItem}</p>
            <pre>{entry.existingText}</pre>
          </div>
        )}
        {entry.status === 'conflict' && <p>{t.conflictNote}</p>}
        <label className="setting-field transfer-text">
          {t.fields.content}
          <textarea rows={5} maxLength={4000} value={value} readOnly={!canSelect} disabled={locked}
            onChange={(event) => onChangeText(event.target.value)} />
        </label>
      </details>
    </li>
  );
}

export function IdentityTransfer({ preview, personality, notice }) {
  const { copy } = useI18n();
  const t = copy.transfer;
  const { dialog, initialFocus } = useModal();
  const [core, setCore] = useState(preview.core);
  const [applyCore, setApplyCore] = useState(Boolean(preview.core) && !preview.identityConflict);
  const [selected, setSelected] = useState(() => new Set(preview.entries.filter((entry) => entry.status === 'new').map((entry) => entry.id)));
  const [edits, setEdits] = useState({});
  const [submitted, setSubmitted] = useState(null);
  const blocked = submitted && submitted.notice === notice;
  const included = preview.entries.filter((entry) => selected.has(entry.id));
  const duplicates = preview.entries.filter((entry) => entry.status === 'duplicate').length;
  const conflicts = preview.entries.filter((entry) => entry.status === 'conflict').length;
  const valueFor = (entry) => edits[entry.id] ?? entry.text;
  const canApprove = !blocked && (applyCore || included.length > 0) && (!applyCore || core.trim()) &&
    included.every((entry) => valueFor(entry).trim());

  function select(id, include) {
    setSelected((current) => {
      const next = new Set(current);
      if (include) next.add(id);
      else next.delete(id);
      return next;
    });
  }

  function reject() {
    if (!blocked && post('rejectTransfer', { id: preview.id })) setSubmitted({ notice });
  }

  return (
    <dialog ref={dialog} className="approval-dialog transfer-dialog" aria-labelledby="transfer-title" onCancel={(event) => {
      event.preventDefault();
      reject();
    }}>
      <form className="approval-body transfer-body" onSubmit={(event) => {
        event.preventDefault();
        if (!canApprove) return;
        const entries = included.map((entry) => ({ id: entry.id, text: valueFor(entry).trim() }));
        if (post('approveTransfer', { id: preview.id, applyCore, core: core.trim(), entries })) setSubmitted({ notice });
      }}>
        <h2 ref={initialFocus} tabIndex={-1} id="transfer-title">{t.title}</h2>
        <p>{preview.title} · {t.docDate} {preview.documentDate}</p>
        <p>{t.desc}</p>
        {notice && <p className="settings-notice" role="status">{notice}</p>}
        <fieldset className="transfer-core">
          <legend>{t.coreLegend}</legend>
          <label className="checkbox-option">
            <input type="checkbox" checked={applyCore} disabled={Boolean(blocked)}
              onChange={(event) => setApplyCore(event.target.checked)} />
            {t.applyCoreCheck}
          </label>
          <p>{t.coreNote}</p>
          {preview.identityConflict && (
            <details>
              <summary>{t.conflictDetails}</summary>
              <pre>{personality}</pre>
            </details>
          )}
          <label className="setting-field transfer-text">
            {t.coreToApply}
            <textarea rows={6} maxLength={2000} disabled={Boolean(blocked)} value={core} onChange={(event) => setCore(event.target.value)} />
          </label>
        </fieldset>
        <div className="transfer-list-heading">
          <h3>{t.candidates}</h3>
          <p>{duplicates > 0 || conflicts > 0 ? t.dupConflict(duplicates, conflicts) : t.openHint}</p>
        </div>
        <ul className="transfer-list">
          {preview.entries.map((entry) => (
            <TransferEntry key={entry.id} entry={entry} value={valueFor(entry)} selected={selected.has(entry.id)} locked={Boolean(blocked)}
              copy={copy} onSelect={(include) => select(entry.id, include)}
              onChangeText={(text) => setEdits((current) => ({ ...current, [entry.id]: text }))} />
          ))}
        </ul>
        <div className="approval-actions transfer-actions">
          <p role="status">{t.selectedCount(included.length, applyCore)}</p>
          <button type="button" disabled={Boolean(blocked)} onClick={reject}>{copy.cancel}</button>
          <button type="submit" className="primary" disabled={!canApprove}>{t.importSelected}</button>
        </div>
      </form>
    </dialog>
  );
}

export function ContextPreview({ preview, engines, completed }) {
  const { copy } = useI18n();
  const t = copy.transfer;
  const { dialog, initialFocus } = useModal();
  function close() {
    post('hideContext', { id: preview.id });
  }
  return (
    <dialog ref={dialog} className="approval-dialog" aria-labelledby="context-title" onCancel={(event) => {
      event.preventDefault();
      close();
    }}>
      <div className="approval-body">
        <h2 id="context-title">{completed ? t.ctxTitleDone : t.ctxTitlePending}</h2>
        <dl className="approval-destination">
          <dt>{t.ctxTarget}</dt><dd>{engineTitle(engines, preview.engine, copy)}</dd>
          <dt>{t.ctxModel}</dt><dd>{modelTitle(engines, preview.engine, preview.model)}</dd>
        </dl>
        <MemoryInspector trace={preview.memoryTrace} />
        <pre className="approval-payload" tabIndex={0}>{preview.payload}</pre>
        <div className="approval-actions">
          <button type="button" ref={initialFocus} onClick={close}>{t.close}</button>
        </div>
      </div>
    </dialog>
  );
}
