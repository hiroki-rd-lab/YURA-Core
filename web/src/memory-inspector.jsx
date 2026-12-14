import { useI18n } from './i18n';
import { categoryLabel, confidenceLabel } from './memory-labels';

const idKey = (id) => String(id).toLowerCase();

function Candidate({ entry, attached, prepared, lang, copy }) {
  const ins = copy.inspector;
  const classification = categoryLabel(entry.category, copy);
  const scoreFormat = new Intl.NumberFormat(lang === 'en' ? 'en-US' : 'ja-JP', { maximumFractionDigits: 2 });
  return (
    <li className="memory-trace-entry">
      <div className="memory-trace-item-heading">
        <strong>{entry.title || ins.untitled}</strong>
        {classification && <span className="memory-trace-meta">{classification}</span>}
      </div>
      <p>
        {attached ? ins.sentBadge : prepared ? ins.preparedBadge : entry.selected ? ins.selectedBadge : ins.excludedBadge}
        {Number.isFinite(entry.score) && ` · ${ins.relevance} ${scoreFormat.format(entry.score)}`}
        {entry.reason && ` · ${ins.reason[entry.reason] ?? entry.reason}`}
      </p>
      <details>
        <summary>{ins.idsAndSource}</summary>
        <dl className="approval-destination memory-trace-meta">
          <dt>{ins.memoryId}</dt><dd><code>{entry.id}</code></dd>
          {entry.source && <><dt>{ins.source}</dt><dd>{entry.source}</dd></>}
          {entry.confidence != null && <><dt>{ins.confidence}</dt><dd>{confidenceLabel(entry.confidence, copy)}</dd></>}
        </dl>
      </details>
    </li>
  );
}

export function MemoryInspector({ trace }) {
  const { lang, copy } = useI18n();
  if (!trace) return null;
  const ins = copy.inspector;
  const locale = lang === 'en' ? 'en-US' : 'ja-JP';
  const candidates = trace.candidates ?? [];
  const sentIds = new Set((trace.sentIds ?? []).map(idKey));
  const includedIds = new Set((trace.includedIds ?? trace.sentIds ?? []).map(idKey));
  const withAttachment = (entry) => includedIds.has(idKey(entry.id));
  const ordered = [...candidates.filter(withAttachment), ...candidates.filter((entry) => !withAttachment(entry))];
  const status = ins.availability[trace.memoryAvailability] ?? trace.summary;
  return (
    <details className="memory-inspector">
      <summary>{ins.summary}</summary>
      <dl className="approval-destination memory-trace-overview">
        <dt>{ins.query}</dt><dd>{trace.query || ins.none}</dd>
        {trace.queryTerms?.length > 0 && <><dt>{ins.terms}</dt><dd>{trace.queryTerms.join(', ')}</dd></>}
        <dt>{ins.searched}</dt><dd>{ins.countUnit(trace.searchedCount ?? 0)}</dd>
        <dt>{ins.included}</dt><dd>{ins.countUnit(includedIds.size)}</dd>
        <dt>{ins.sent}</dt><dd>{ins.countUnit(sentIds.size)}</dd>
        {trace.approvalState && <><dt>{ins.approvalState}</dt><dd>{ins.approval[trace.approvalState] ?? trace.approvalState}</dd></>}
        {trace.characterCount != null && <><dt>{ins.chars}</dt><dd>{trace.characterCount.toLocaleString(locale)}</dd></>}
        {trace.estimatedTokens != null && <><dt>{ins.tokens}</dt><dd>{ins.tokenEst(trace.estimatedTokens.toLocaleString(locale))}</dd></>}
      </dl>
      {status && <p>{status}</p>}
      {ordered.length ? (
        <ul className="memory-trace-list">
          {ordered.map((entry) => <Candidate key={entry.id} entry={entry} attached={sentIds.has(idKey(entry.id))}
            prepared={withAttachment(entry)} lang={lang} copy={copy} />)}
        </ul>
      ) : (
        <p>{ins.noCandidates}</p>
      )}
      {!status && !includedIds.size && ordered.some((entry) => ['外部送信の個別許可なし', '依頼の記憶添付がオフ', 'externalRestricted', 'notApproved', 'attachmentDisabled'].includes(entry.reason)) && (
        <p>{ins.withheldHint}</p>
      )}
    </details>
  );
}

export function ApprovalMemoryChoices({ choices, selectedIds, onChange, disabled }) {
  const { copy } = useI18n();
  if (!choices?.length) return null;
  const ins = copy.inspector;
  return (
    <fieldset className="approval-memory-choices" disabled={disabled}>
      <legend>{ins.oneTimeLegend}</legend>
      <p>{ins.oneTimeHint}</p>
      <ul className="memory-trace-list">
        {choices.map((entry) => (
          <li key={entry.id} className="memory-trace-entry">
            <label className="checkbox-option">
              <input type="checkbox" checked={selectedIds.has(idKey(entry.id))}
                onChange={(event) => onChange(idKey(entry.id), event.target.checked)} />
              {entry.title || ins.untitled}
            </label>
            {(entry.text || entry.source) && (
              <details>
                <summary>{ins.contentAndSource}</summary>
                {entry.text && <p className="memory-trace-excerpt">{entry.text}</p>}
                {entry.source && <p>{ins.source}: {entry.source}</p>}
              </details>
            )}
          </li>
        ))}
      </ul>
    </fieldset>
  );
}

export function GroundedMemorySources({ sources, invalidCount, sentCount }) {
  const { copy } = useI18n();
  if (!sources?.length && !invalidCount && !sentCount) return null;
  const ins = copy.inspector;
  return (
    <details className="turn-facts memory-grounding">
      <summary>{ins.groundedHeading(sources?.length)}</summary>
      {sources?.length > 0 && (
        <ul>
          {sources.map((entry) => (
            <li key={entry.id}>
              {entry.citation && <span className="memory-citation">[{entry.citation}] </span>}
              <strong>{entry.title || ins.untitled}</strong>{entry.source && ` · ${entry.source}`}
              <code>{entry.id}</code>
            </li>
          ))}
        </ul>
      )}
      {sentCount > 0 && !sources?.length && <p>{ins.sentWithoutCitation(sentCount)}</p>}
      {invalidCount > 0 && <p>{ins.invalidCitations(invalidCount)}</p>}
    </details>
  );
}
