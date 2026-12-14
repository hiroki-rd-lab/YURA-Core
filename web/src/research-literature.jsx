import { useEffect, useId, useRef, useState } from 'react';
import { post } from './bridge';

const defaultProviders = [
  { id: 'crossref', title: 'Crossref（書誌）' },
  { id: 'europePMC', title: 'Europe PMC（公開抄録）' },
];

const languages = { ja: '日本語', en: '英語' };
const coverageLabels = { metadata: '書誌情報のみ', abstract: '抄録を取得', fullText: '本文テキストを取得' };

function JStageTerms() {
  return <p className="lab-muted">J-STAGE WebAPIの利用条件は送信の承認時に同意します。
    <button type="button" onClick={() => post('researchOpenJstage')}>利用条件を開く</button>
  </p>;
}

export function LiteratureSearch({ project, providers, disabled, openRequest }) {
  const [query, setQuery] = useState('');
  const [selected, setSelected] = useState(['crossref']);
  const details = useRef(null);
  const input = useRef(null);
  const options = providers ?? defaultProviders;
  const chosen = options.filter(({ id }) => selected.includes(id)).map(({ id }) => id);
  useEffect(() => {
    if (!openRequest || !details.current) return;
    details.current.open = true;
    details.current.scrollIntoView({ block: 'nearest' });
    input.current?.focus({ preventScroll: true });
  }, [openRequest]);

  return <details className="lab-form" ref={details}>
    <summary>文献を探す</summary>
    <form onSubmit={(event) => {
      event.preventDefault();
      if (disabled || !query.trim() || !chosen.length) return;
      post('researchLiterature', { id: project.id, query, providers: chosen, mode: 'search' });
    }}>
      {project.scientific?.queries?.length > 0 && <div className="lab-actions lab-query-options" aria-label="研究の検索語候補">
        {project.scientific.queries.map(({ text, language }) => (
          <button key={language + ':' + text} type="button" onClick={() => setQuery(text)}>{languages[language] ?? language}　{text}</button>
        ))}
      </div>}
      <label className="lab-control">外部に送る検索語<input ref={input} value={query} maxLength={160}
        onChange={(event) => setQuery(event.target.value)} /></label>
      <fieldset className="lab-source-options">
        <legend>検索先</legend>
        <div className="lab-actions">
          {options.map(({ id, title }) => (
            <label key={id}><input type="checkbox" checked={selected.includes(id)}
              onChange={(event) => {
                const { checked } = event.target;
                setSelected((old) => checked ? [...old, id] : old.filter((value) => value !== id));
              }} /> {title}</label>
          ))}
        </div>
      </fieldset>
      {chosen.includes('jstage') && <JStageTerms />}
      <button type="submit" disabled={disabled || !query.trim() || !chosen.length}>送信内容を確認</button>
    </form>
  </details>;
}

export function LiteratureApproval({ pending, providers, busy, stopped, remaining }) {
  const section = useRef(null);
  const heading = useId();
  const requests = pending.requests ?? (pending.destination ? [pending] : []);
  const options = providers ?? defaultProviders;
  const enough = remaining >= requests.length;
  useEffect(() => {
    section.current?.scrollIntoView({ block: 'nearest' });
  }, [pending.id]);

  return <section className="lab-approval" aria-labelledby={heading} ref={section}>
    <h3 id={heading}>文献通信の承認待ち</h3>
    <p>承認した宛先と検索条件を各1回送信します。</p>
    {requests.length > 0 && <ol className="lab-outbound">
      {requests.map(({ provider, query, destination }) => (
        <li key={destination}>
          <strong>{options.find(({ id }) => id === provider)?.title ?? provider}</strong>
          {query && <pre>{query}</pre>}
          <code className="lab-source">{destination}</code>
        </li>
      ))}
    </ol>}
    {requests.some(({ provider }) => provider === 'jstage') && <JStageTerms />}
    <div className="lab-actions">
      <button type="button" disabled={busy || stopped || !requests.length || !enough}
        onClick={() => post('researchApprove', { id: pending.id })}>
        {requests.length > 1 ? requests.length + '件の送信を承認' : 'この一回を承認'}
      </button>
      <button type="button" onClick={() => post('researchReject', { id: pending.id })}>取り消す</button>
    </div>
    {!enough && <p className="lab-muted">この検索には文献通信の残り枠が{requests.length}回必要です。</p>}
  </section>;
}

export function LiteratureCitation({ asset, project, formatDate, searchDisabled }) {
  const citation = asset.citation;
  const jstage = citation.provider === 'J-STAGE' || citation.observations?.some(({ provider }) => provider === 'J-STAGE');
  const scope = coverageLabels[citation.coverage] ?? citation.coverage;
  const date = formatDate(citation.retrievedAt, true);
  return <>
    <dl className="lab-citation">
      <div><dt>取得範囲</dt><dd>{scope || '取得範囲未記録'}</dd></div>
      {citation.authors?.length > 0 && <div><dt>著者</dt><dd>{citation.authors.join('、')}</dd></div>}
      {citation.year != null && <div><dt>公開年</dt><dd>{citation.year}</dd></div>}
      {citation.doi && <div><dt>DOI</dt><dd>{citation.doi}</dd></div>}
      {citation.provider && <div><dt>取得元</dt><dd>{citation.provider === 'J-STAGE' ? 'J-STAGE（科学技術振興機構 JST）' : citation.provider}</dd></div>}
      {date && <div><dt>取得日時</dt><dd>{date}</dd></div>}
      {citation.observations?.length > 1 && <div><dt>照合した取得元</dt><dd>{citation.observations.map(({ provider, retrievedAt }) =>
        provider + ' ' + (formatDate(retrievedAt, true) ?? '')).join(' ／ ')}</dd></div>}
      {citation.license && <div><dt>本文のライセンス</dt><dd>{citation.license}</dd></div>}
      <div><dt>関連研究</dt><dd>{project.displayID ?? project.id}</dd></div>
    </dl>
    {citation.url && <code className="lab-source">{citation.url}</code>}
    <div className="lab-actions">
      {citation.identifiers?.openalex && <><button type="button" disabled={searchDisabled} onClick={() => post('researchLiterature', {
        id: project.id, assetId: asset.id, providers: ['openalex'], mode: 'related',
      })}>関連論文の送信内容を確認</button>
      <button type="button" disabled={searchDisabled} onClick={() => post('researchLiterature', {
        id: project.id, assetId: asset.id, providers: ['openalex'], mode: 'references',
      })}>引用文献の送信内容を確認</button></>}
      {citation.identifiers?.['pmc-open'] && citation.coverage !== 'fullText' &&
        <button type="button" disabled={searchDisabled} onClick={() => post('researchLiterature', {
          id: project.id, assetId: asset.id, providers: ['europePMC'], mode: 'fullText',
        })}>全文取得の送信内容を確認</button>}
      {jstage && <button type="button" onClick={() => post('researchOpenSource', { id: project.id, assetId: asset.id })}>
        J-STAGEの公式ページを開く
      </button>}
    </div>
  </>;
}
