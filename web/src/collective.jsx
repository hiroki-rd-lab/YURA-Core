import { useEffect, useState } from 'react';
import { post } from './bridge';
import { MarkdownResponse } from './markdown';

const taskStatus = { queued: '待機', running: '実行中', paused: '中断', completed: '完了', failed: '失敗', ended: '終了' };
const agentStatus = { enabled: '有効', disabled: '無効', paused: '休止', retired: '登録解除済み' };
const roles = { orchestrator: '統括', researcher: '研究・仮説', engineer: '実装・計算', verifier: '独立検証', custom: '独自の役割' };
const rights = { localInference: 'ローカル推論', experiment: '検証済み数式の計算', archiveRead: '選択済み資料の照合', projectWrite: '成果の保存' };
const roleRights = { researcher: ['localInference'], engineer: ['localInference', 'experiment'], verifier: ['archiveRead', 'experiment'], custom: ['localInference'] };
const kinds = { assignment: '委任', result: '結果', verification: '検証結果', revisionRequested: '差し戻し', completion: '完了', failure: '失敗', approval: '承認', question: '質問', answer: '回答', problem: '指摘・見解の相違', status: '状態変更' };
const emptyAgent = { name: '', role: 'custom', specialty: '', instructions: '', engine: 'local', model: '', permissions: [] };

function date(value) {
  return new Date((value + 978307200) * 1000).toLocaleString('ja-JP', { month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit' });
}

function AgentForm({ agent, engines, close }) {
  const [form, setForm] = useState(agent || emptyAgent);
  const models = engines.find((engine) => engine.id === form.engine)?.models ?? [];
  function edit(key, value) { setForm((old) => ({ ...old, [key]: value })); }
  return (
    <form className="collective-form" onSubmit={(event) => {
      event.preventDefault();
      if (post('collectiveSaveAgent', form)) close();
    }}>
      <label>名前<input value={form.name} maxLength={60} onChange={(e) => edit('name', e.target.value)} required /></label>
      <label>実行上の役割<select value={form.role} onChange={(e) => setForm((old) => ({ ...old, role: e.target.value, permissions: [] }))}>
        {Object.entries(roles).filter(([key]) => key !== 'orchestrator').map(([key, name]) => <option key={key} value={key}>{name}</option>)}
      </select></label>
      <label>担当分野<input value={form.specialty ?? ''} maxLength={60} onChange={(e) => edit('specialty', e.target.value)} /></label>
      <label>作業指針<textarea value={form.instructions} maxLength={900} onChange={(e) => edit('instructions', e.target.value)} /></label>
      {form.role !== 'verifier' && <label>この担当者だけの参照メモ<textarea value={form.privateNote ?? ''} maxLength={600} onChange={(e) => edit('privateNote', e.target.value)} /></label>}
      {form.role !== 'verifier' && <>
        <label>利用エンジン<select value={form.engine} onChange={(e) => setForm((old) => ({ ...old, engine: e.target.value, model: '' }))}>
          <option value="local">Ollama（ローカル）</option><option value="opencode">OpenCode（ローカル）</option>
        </select></label>
        <label>利用モデル<select value={form.model} onChange={(e) => edit('model', e.target.value)}>
          <option value="">研究設定・実機のモデルから選択</option>
          {form.model && !models.some(({ id }) => id === form.model) && <option value={form.model}>{form.model}（利用不可）</option>}
          {models.map(({ id, title }) => <option value={id} key={id}>{title}</option>)}
        </select></label>
      </>}
      <fieldset><legend>許可する操作</legend>
        {(roleRights[form.role] ?? []).map((right) => <label className="collective-check" key={right}><input type="checkbox" checked={form.permissions.includes(right)}
          onChange={(e) => edit('permissions', e.target.checked ? [...form.permissions, right] : form.permissions.filter((value) => value !== right))} />{rights[right]}</label>)}
      </fieldset>
      <div className="collective-buttons"><button type="submit">{agent ? '設定を保存' : '承認して登録'}</button><button type="button" onClick={close}>キャンセル</button></div>
    </form>
  );
}

function AgentManager({ agents, tasks, engines }) {
  const [editing, setEditing] = useState(null);
  const [removing, setRemoving] = useState(null);
  return <section className="collective-card" aria-label="エージェント管理">
    <h3>エージェント管理</h3>
    {editing && <AgentForm key={editing.id ?? 'new'} agent={editing.id ? editing : null} engines={engines} close={() => setEditing(null)} />}
    {!editing && <button type="button" onClick={() => setEditing(emptyAgent)}>エージェントを追加</button>}
    <ul className="collective-list">
      {agents.map((agent) => {
        const assigned = tasks.filter(({ agentID }) => agentID === agent.id);
        const active = assigned.find(({ status }) => status === 'running');
        const calls = assigned.reduce((total, task) => total + task.modelCalls, 0);
        const names = agent.permissions.map((right) => rights[right]).join('、');
        return <li className="collective-item" key={agent.id}>
          <strong>{agent.name}</strong> <small>{roles[agent.role]} {agent.specialty} ／ {agentStatus[agent.status]}</small>
          <p>{agent.permissions.includes('localInference')
            ? `${agent.engine === 'opencode' ? 'OpenCode' : 'Ollama'} ／ ${active?.model || agent.model || '自動選択'}`
            : 'アプリ内処理'} ／ {names || '許可なし'}</p>
          <p>{active?.title ?? '実行中の担当なし'} ／ 表示中の推論 {calls}回</p>
          {agent.role !== 'orchestrator' && agent.status !== 'retired' && <div className="collective-buttons">
            <button type="button" onClick={() => setEditing(agent)}>設定</button>
            {agent.status !== 'enabled' && <button type="button" onClick={() => post('collectiveAgentStatus', { id: agent.id, status: 'enabled' })}>再開・有効化</button>}
            {agent.status === 'enabled' && <button type="button" onClick={() => post('collectiveAgentStatus', { id: agent.id, status: 'paused' })}>休止</button>}
            {agent.status !== 'disabled' && <button type="button" onClick={() => post('collectiveAgentStatus', { id: agent.id, status: 'disabled' })}>無効化</button>}
            {removing === agent.id ? <>
              <button type="button" onClick={() => { post('collectiveAgentStatus', { id: agent.id, status: 'retired' }); setRemoving(null); }}>確認して登録解除</button>
              <button type="button" onClick={() => setRemoving(null)}>キャンセル</button>
            </> : <button type="button" onClick={() => setRemoving(agent.id)}>登録解除</button>}
          </div>}
        </li>;
      })}
    </ul>
  </section>;
}

export function CollectiveWorkspace({ state, onOpenResearch }) {
  const [section, setSection] = useState('activity');
  const [kind, setKind] = useState('research');
  const [goal, setGoal] = useState('');
  const [source, setSource] = useState('');
  const [parent, setParent] = useState('');
  const [selected, setSelected] = useState(null);
  const team = state.collective;
  const latest = team?.projects.at(-1)?.id;
  useEffect(() => { if (latest) setSelected(latest); }, [latest]);
  if (!team) return <section className="view collective-workspace" aria-label="協調">協調の記録を読み込んでいます。</section>;
  const current = team.projects.find(({ id }) => id === selected) ?? team.projects.at(-1);
  const tasks = team.tasks.filter((task) => task.projectID === current?.id);
  const messages = team.messages.filter((message) => message.projectID === current?.id);
  const research = state.research;
  const resource = research?.resource;
  const busy = team.tasks.some(({ status }) => status === 'running');
  const researchPaused = research?.settings?.mode === 'paused';
  return <div className="view collective-viewport" tabIndex={0} role="region" aria-label="協調のスクロール領域">
    <section className="collective-workspace">
      <div className="collective-header">
        <h2>協調</h2>
        <div className="collective-buttons">
          <button type="button" aria-pressed={section === 'activity'} onClick={() => setSection('activity')}>活動</button>
          <button type="button" aria-pressed={section === 'agents'} onClick={() => setSection('agents')}>エージェント管理</button>
          <button type="button" onClick={() => post(team.stopped ? 'collectiveUnstop' : 'collectiveStop')}>{team.stopped ? '緊急停止を解除' : '協調を緊急停止'}</button>
        </div>
      </div>
      {team.notice && <p role="status">{team.notice}</p>}
      {team.stopped && <p role="status">緊急停止中。再開操作を行うまで作業は始まりません。</p>}
      {section === 'agents' ? <AgentManager agents={team.agents} tasks={team.tasks} engines={state.engines} /> : <>
        <section className="collective-card">
          <h3>YURAに依頼する</h3>
          <form className="collective-form" onSubmit={(e) => { e.preventDefault(); post('collectiveStart', { kind, goal, source, ...(parent && kind === 'research' ? { researchID: parent } : {}) }); }}>
            <label>依頼の種類<select value={kind} onChange={(e) => setKind(e.target.value)}><option value="research">協調研究</option><option value="organization">資料整理</option></select></label>
            <label>{kind === 'research' ? '研究の目的（空欄ならYURAが選ぶ）' : '整理の目的'}<input maxLength={500} value={goal} onChange={(e) => setGoal(e.target.value)} required={kind !== 'research'} /></label>
            {kind === 'research' && <label>再検証する研究<select value={parent} onChange={(e) => setParent(e.target.value)}>
              <option value="">新しい研究</option>
              {(research?.projects ?? []).filter((item) => item.stage === 'completed' && item.method === 'generated').slice().reverse().map((item) => <option value={item.id} key={item.id}>{item.title}</option>)}
            </select></label>}
            {kind === 'organization' && <label>担当者に渡す資料<textarea rows={4} maxLength={4000} value={source} onChange={(e) => setSource(e.target.value)} required /></label>}
            {kind === 'research' && researchPaused && <p>研究室の活動が休止中です。</p>}
            <button type="submit" disabled={team.stopped || busy || (kind === 'research' && researchPaused)}>依頼する</button>
          </form>
          <label className="collective-check"><input type="checkbox" checked={research?.settings?.collectiveEnabled === true}
            onChange={(e) => post('collectiveAuto', { enabled: e.target.checked })} />自律モードの研究で協調を使う</label>
          {resource && <p>Mac CPU {resource.cpuPercent ?? '不明'}% ／ GPU {resource.gpuPercent ?? '計測なし'} ／ メモリ {resource.memoryUsedMB ?? '不明'} MiB ／ 温度 {resource.thermal} ／ スワップ {resource.swapMB ?? '不明'} MiB</p>}
          {research?.pending && <p>文献通信の承認待ち <button type="button" onClick={() => onOpenResearch(research.pending.projectID)}>研究室で確認</button></p>}
          {research?.modelApproval && <p>研究モデルへの外部送信の承認待ち <button type="button" onClick={() => onOpenResearch(null)}>研究室で確認</button></p>}
        </section>
        {current && <section className="collective-card">
          <h3>活動記録</h3>
          <label className="collective-form">依頼<select value={current.id} onChange={(e) => setSelected(e.target.value)}>
            {[...team.projects].reverse().map((project) => <option key={project.id} value={project.id}>{project.goal} ／ {taskStatus[project.status]}</option>)}
          </select></label>
          <p><strong>{taskStatus[current.status]}</strong> ／ {current.goal}</p>
          {current.reason && <p role="status">{current.reason}</p>}
          {current.summary && <MarkdownResponse text={current.summary} className="markdown" />}
          <div className="collective-buttons">
            {current.researchID && <button type="button" onClick={() => onOpenResearch(current.researchID)}>研究成果を開く</button>}
            {current.status === 'running' && <button type="button" onClick={() => post('collectivePause', { id: current.id })}>中断</button>}
            {['queued', 'paused', 'failed'].includes(current.status) && <button type="button" disabled={team.stopped || busy}
              onClick={() => post('collectiveResume', { id: current.id })}>{current.status === 'failed' ? '未完了の担当を再試行' : '再開'}</button>}
          </div>
          <ul className="collective-list">
            {tasks.map((task) => <li key={task.id}><details className="collective-item">
              <summary>{task.title} ／ {team.agents.find(({ id }) => id === task.agentID)?.name ?? task.agentID} ／ {taskStatus[task.status]}</summary>
              <p>{task.engine ? `${task.engine} ／ ${task.model}` : 'アプリ内処理'} ／ 推論 {task.modelCalls}回 ／ {task.elapsedSeconds.toFixed(1)}秒</p>
              {task.resource && <p>Macの観測値 CPU {task.resource.cpuPercent ?? '不明'}% ／ メモリ {task.resource.memoryUsedMB ?? '不明'} MiB</p>}
              {task.dependencies.length > 0 && <p>先行作業 {task.dependencies.map((id) => tasks.find((item) => item.id === id)?.title ?? id).join('、')}</p>}
              {task.error && <p>{task.error}</p>}
              <details><summary>入力</summary><pre>{task.input}</pre></details>
              {task.output && <details><summary>出力</summary><pre>{task.output}</pre></details>}
              {task.artifacts.map(({ reference, title }) => <p key={reference}>{title}</p>)}
            </details></li>)}
          </ul>
          <details className="collective-item"><summary>担当間の通信（{messages.length}件）</summary>
            <ol className="collective-list">{messages.map((message) => <li className="collective-item" key={message.id}>
              <strong>{kinds[message.kind]}</strong> ／ {message.sender} → {message.recipient} ／ {date(message.createdAt)}<p>{message.content}</p>
            </li>)}</ol>
          </details>
        </section>}
      </>}
    </section>
  </div>;
}
