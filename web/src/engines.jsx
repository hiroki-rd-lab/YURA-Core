import { useEffect, useState } from 'react';
import { post } from './bridge';

export const engineLabels = { auto: '自動選択', codex: 'Codex', opencode: 'OpenCode', local: 'ローカルモデル' };
export const connectionLabels = { checking: '確認中', ready: '接続済み', unavailable: '未接続' };

export function engineTitle(engines, id, copy) {
  return engines.find((engine) => engine.id === id)?.title || copy?.engineLabels?.[id] || engineLabels[id] || id;
}

export function modelTitle(engines, engineId, modelId) {
  return engines.find((engine) => engine.id === engineId)?.models?.find((model) => model.id === modelId)?.title || modelId;
}

export function routeInfo(state, kind, copy) {
  const route = state.routes?.[kind];
  const routeId = route?.engine || state.preferences.engine;
  const engine = state.engines.find((option) => option.id === routeId);
  const allowAutoExternal = kind === 'task' && state.preferences.autoExternal;
  const eligible = engine ? [engine] : state.engines.filter((option) => !option.external || allowAutoExternal);
  const checking = eligible.some((option) => option.status === 'checking');
  let status = state.connection;
  if (route) status = engine?.status || 'ready';
  if (!route && state.routes) status = checking ? 'checking' : 'unavailable';
  return {
    id: routeId,
    title: engineTitle(state.engines, routeId, copy),
    model: modelTitle(state.engines, routeId, route?.model),
    external: engine?.external ?? routeId === 'codex',
    status,
  };
}

export function EngineSettings({ engines, preferences, activeTaskId, copy }) {
  const [draft, setDraft] = useState(preferences);
  useEffect(() => { setDraft(preferences); }, [preferences.engine, preferences.autoExternal, preferences.models.codex, preferences.models.opencode, preferences.models.local]);
  const unchanged = draft.engine === preferences.engine && draft.autoExternal === preferences.autoExternal &&
    engines.every((engine) => draft.models[engine.id] === preferences.models[engine.id]);
  const conn = copy?.connectionLabels || connectionLabels;
  return (
    <section className="settings-card engine-settings" aria-labelledby="engine-title">
      <h2 id="engine-title">{copy?.engineTitle || 'エンジンとモデル'}</h2>
      <form onSubmit={(event) => { event.preventDefault(); post('saveEnginePreferences', draft); }}>
        <label className="setting-field">{copy?.selectEngine || '利用するエンジン'}
          <select value={draft.engine} onChange={(event) => setDraft({ ...draft, engine: event.target.value })}>
            <option value="auto">{copy?.autoSelect || '自動選択'}</option>
            {engines.map((engine) => <option key={engine.id} value={engine.id}>{engine.title}</option>)}
          </select>
        </label>
        {draft.engine === 'auto' && (
          <label className="checkbox-option">
            <input type="checkbox" checked={draft.autoExternal} onChange={(event) => setDraft({ ...draft, autoExternal: event.target.checked })} />
            {copy?.autoExternal || '自動選択でタスクに外部エンジンを使う'}
          </label>
        )}
        <p>{copy?.externalConfirmNote || '外部エンジンへの送信は、毎回、送信先と内容を確認して承認します。'}</p>
        <ul className="engine-list">
          {engines.map((engine) => {
            const model = draft.models[engine.id] || '';
            const listed = engine.models.some((option) => option.id === model);
            return (
              <li key={engine.id}>
                <div className="engine-heading">
                  <h3>{engine.title}</h3>
                  <span className={`connection ${engine.status}`}>{conn[engine.status]}</span>
                </div>
                {engine.message && <p>{engine.message}</p>}
                <label className="setting-field">{engine.title} — {copy?.model || 'モデル'}
                  <select value={model} onChange={(event) => {
                    const models = { ...draft.models };
                    if (event.target.value) models[engine.id] = event.target.value;
                    else delete models[engine.id];
                    setDraft({ ...draft, models });
                  }}>
                    <option value="">{copy?.defaultModel || 'エンジンの既定モデル'}</option>
                    {model && !listed && <option value={model}>{model}</option>}
                    {engine.models.map((option) => <option key={option.id} value={option.id}>{option.title}</option>)}
                  </select>
                </label>
              </li>
            );
          })}
        </ul>
        <div className="data-actions">
          <button type="submit" disabled={unchanged}>{copy?.saveEnginePreferences || 'エンジン設定を保存'}</button>
          <button type="button" onClick={() => post('retryConnection')} disabled={Boolean(activeTaskId) || engines.some((engine) => engine.status === 'checking')}>{copy?.recheckConnection || '接続を再確認'}</button>
        </div>
      </form>
    </section>
  );
}
