import { useI18n } from './i18n';

export function ReflectionResult({ reflection }) {
  const { copy } = useI18n();
  const r = copy.reflection;
  const status = reflection?.status;
  const label = status === 'checked' && reflection.reviewCalls === 0 ? r.checkedCitationsOnly : r.status[status];
  if (!label) return null;

  if (status === 'checking') return <p className="response-reflection checking">{label}</p>;

  const checks = (reflection.checks ?? []).filter(({ kind, state }) => r.checks[kind] && r.states[state]);
  const calls = reflection.reviewCalls;
  const notice = reflection.notice;
  const important = status === 'uncertain' || status === 'unavailable';
  const className = `response-reflection ${status}`;

  if (!checks.length && !(calls > 0) && !notice) return <p className={className}>{label}</p>;

  return (
    <details className={className} open={important ? true : undefined}>
      <summary>{label}</summary>
      {notice && <p>{notice}</p>}
      {checks.length > 0 && (
        <dl>
          {checks.map(({ kind, state }) => (
            <div key={kind}>
              <dt>{r.checks[kind]}</dt>
              <dd className={state}>{r.states[state]}</dd>
            </div>
          ))}
        </dl>
      )}
      {calls > 0 && <p>{r.reviewCalls(calls)}</p>}
    </details>
  );
}
