import { connectionLabels, engineTitle, modelTitle } from './engines';

const pathLabels = {
  available: '経路あり',
  unavailable: '経路なし',
  requiresConnection: '接続設定が必要',
  checking: '確認中',
};

const scopeLabels = { loopback: 'このMac内', approvedExternal: '承認付きの外部経路', none: '' };

function FunctionList({ heading, items }) {
  if (!items.length) return null;
  return (
    <section>
      <h3>{heading}</h3>
      <ul>{items.map((item) => <li key={item}>{item}</li>)}</ul>
    </section>
  );
}

export function SelfModelCard({ status, engines, copy }) {
  const s = copy.selfModel;
  const target = status.engine && engineTitle(engines, status.engine, copy);
  const model = target && status.model && modelTitle(engines, status.engine, status.model);
  const path = s.pathLabels[status.networkPath] || pathLabels[status.networkPath];
  const scope = s.scopeLabels[status.networkScope] ?? scopeLabels[status.networkScope];

  return (
    <section className="settings-card self-model" aria-labelledby="self-model-title">
      <div className="self-model-heading">
        <h2 id="self-model-title">{s.title}</h2>
        <span>v{status.appVersion}</span>
      </div>
      <dl className="self-model-facts">
        <dt>{s.target}</dt>
        <dd>{target || s.unselected}{model && ` · ${model}`} <span className={`connection ${status.connection}`}>{copy.connectionLabels[status.connection]}</span></dd>
        <dt>{s.networkPath}</dt><dd>{path}</dd>
        <dt>{s.networkScope}</dt><dd>{scope || s.unselected}</dd>
        <dt>{s.localStorage}</dt><dd>{status.storageAvailable ? s.available : s.unavailable}</dd>
        <dt>{s.history}</dt><dd>{status.conversationHistory ? s.available : s.unavailable}</dd>
        <dt>{s.memories}</dt><dd>{status.savedMemories ? s.available : s.unavailable} · {status.automaticMemoryWrite ? s.autoSave : s.manualSave}</dd>
        <dt>{s.fileTools}</dt><dd>{status.directFileTools ? s.fileToolsReady : s.fileToolsDisabled}</dd>
        <dt>{s.externalSend}</dt><dd>{status.externalApprovalRequired ? s.approvalRequired : s.noApproval}</dd>
      </dl>
      <details className="self-model-details">
        <summary>{s.detailsSummary}</summary>
        <FunctionList heading={s.supported} items={status.availableFunctions} />
        <FunctionList heading={s.unsupported} items={status.unavailableFunctions} />
        <FunctionList heading={s.constraints} items={status.constraints} />
      </details>
    </section>
  );
}
