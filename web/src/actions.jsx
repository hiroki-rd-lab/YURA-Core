import { useState } from 'react';
import { post } from './bridge';
import { engineTitle, modelTitle } from './engines';
import { memoryCategories } from './memory-labels';

const states = {
  queued: '待機中',
  planning: '計画中',
  waiting: '実行待ち',
  awaitingApproval: '承認待ち',
  approved: '承認済み',
  running: '実行中',
  verifying: '検証中',
  completed: '完了',
  failed: '失敗',
  interrupted: '中断',
};
const argumentLabels = {
  category: '分類',
  path: '専用フォルダ内の相対パス',
  query: '検索語',
  sha256: '原本のSHA-256',
  source: '出典',
  text: '本文',
  title: 'タイトル',
  url: '公開ページのURL',
};
const permissionLabels = {
  'workspace.read': '専用作業フォルダの読み取り',
  'workspace.create': '専用作業フォルダへの新規作成',
  'workspace.edit': '専用作業フォルダへの編集版保存',
  'memory.read': '確認済みの記憶の読み取り',
  'memory.draft': '記憶候補の作成',
  'web.public': '指定先の公開情報を取得',
};
const mutations = {
  'file.create': '新しいMarkdown・テキスト資料を保存',
  'file.edit': '編集版を新しいファイルとして保存',
  'folder.create': '新しいフォルダを作成',
  'memory.draft': '確認待ちの記憶候補を追加',
};
const terminalStates = new Set(['completed', 'failed', 'interrupted']);
const timeFormat = new Intl.DateTimeFormat('ja-JP', { dateStyle: 'short', timeStyle: 'short' });
const swiftEpoch = Date.UTC(2001, 0, 1);
const goalByteLimit = 6000;
const encoder = new TextEncoder();

function displayDate(value) {
  const date = new Date(typeof value === 'number' ? swiftEpoch + value * 1000 : value);
  return Number.isFinite(date.getTime()) ? timeFormat.format(date) : value;
}

function displayValue(value) {
  return typeof value === 'string' ? value : JSON.stringify(value, null, 2);
}

function TaskState({ status }) {
  return <span className={`task-status action-status ${status}`}>{states[status] || status}</span>;
}

function DirectToolForm({ tool, onSubmitted }) {
  const [values, setValues] = useState({});
  const fields = [...tool.required, ...tool.optional];
  const canSubmit = tool.required.every((name) => values[name]?.trim());
  return (
    <form className="action-tool-form" onSubmit={(event) => {
      event.preventDefault();
      if (!canSubmit) return;
      const args = Object.fromEntries(fields.filter((name) => values[name]?.trim()).map((name) => [name, values[name]]));
      if (post('startTool', { tool: tool.id, args })) onSubmitted();
    }}>
      <p>{tool.description}</p>
      {fields.map((name) => {
        const Field = name === 'text' ? 'textarea' : 'input';
        return (
          <label key={name} className="setting-field action-tool-field">
            <span>{argumentLabels[name] || name}{tool.optional.includes(name) && <small>（任意）</small>}</span>
            {name === 'category' ? (
              <select required value={values.category || ''} onChange={(event) => setValues({ ...values, category: event.target.value })}>
                <option value="">分類を選択</option>
                {Object.entries(memoryCategories).filter(([id]) => id !== 'identity').map(([id, title]) => (
                  <option key={id} value={id}>{title}</option>
                ))}
              </select>
            ) : (
              <Field
                value={values[name] || ''}
                spellCheck={name === 'text'}
                required={tool.required.includes(name)}
                onChange={(event) => setValues({ ...values, [name]: event.target.value })}
              />
            )}
          </label>
        );
      })}
      <button type="submit" className="action-button" disabled={!canSubmit}>この操作を依頼</button>
    </form>
  );
}

function ToolPicker({ tools, onSubmitted }) {
  const [selectedId, setSelectedId] = useState('');
  const tool = tools.find((item) => item.id === selectedId);
  if (!tools.length) return null;
  return (
    <details className="action-tools">
      <summary>ツールを直接指定</summary>
      <label className="setting-field">
        操作
        <select value={selectedId} onChange={(event) => setSelectedId(event.target.value)}>
          <option value="">操作を選ぶ</option>
          {tools.map((item) => <option key={item.id} value={item.id}>{item.title}</option>)}
        </select>
      </label>
      {tool && <DirectToolForm key={tool.id} tool={tool} onSubmitted={onSubmitted} />}
    </details>
  );
}

function StepDetails({ step, tool, showOriginalNames }) {
  return (
    <>
      <dl className="action-facts">
        <dt>実行先</dt><dd>{step.destination || (tool?.external ? '未指定' : 'このMac内')}</dd>
        {tool?.scope && <><dt>権限の範囲</dt><dd>{permissionLabels[tool.scope] || tool.scope}</dd></>}
        <dt>外部通信</dt><dd>{tool?.external ? 'あり' : tool ? 'なし' : '不明'}</dd>
        <dt>変更内容</dt><dd>{mutations[step.tool] || (tool?.changesFiles ? 'ファイル変更あり' : tool ? 'なし' : '不明')}</dd>
        {step.approvedAt && <><dt>承認日時</dt><dd>{displayDate(step.approvedAt)}</dd></>}
        {step.startedAt && <><dt>開始日時</dt><dd>{displayDate(step.startedAt)}</dd></>}
        {step.endedAt && <><dt>終了日時</dt><dd>{displayDate(step.endedAt)}</dd></>}
      </dl>
      {Object.keys(step.args || {}).length > 0 && (
        <dl className="action-arguments">
          {Object.entries(step.args).map(([name, value]) => (
            <div key={name}>
              <dt>{argumentLabels[name] || name}{showOriginalNames && argumentLabels[name] && <code>{name}</code>}</dt>
              <dd><pre>{displayValue(value) || '（空）'}</pre></dd>
            </div>
          ))}
        </dl>
      )}
    </>
  );
}

function StepResult({ jobId, step }) {
  const result = step.result;
  if (!result) return null;
  const artifactPath = typeof result.artifact === 'string' ? result.artifact : result.artifact?.path;
  const sha256 = result.artifact?.sha256 || result.sha256;
  return (
    <div className="action-result">
      <p>{result.summary}</p>
      {artifactPath && (
        <p className="action-artifact">
          <span>成果物 <code>{artifactPath}</code></span>
          {step.status === 'completed' &&
            <button type="button" className="text-button" onClick={() => post('openActionArtifact', { id: jobId, stepId: step.id })}>保存先を表示</button>}
        </p>
      )}
      {sha256 && <p>SHA-256 <code>{sha256}</code></p>}
      {result.sources?.length > 0 && (
        <ul className="action-sources" aria-label="取得元">
          {result.sources.map((source, index) => (
            <li key={`${source.url || source.title}-${index}`}>
              <strong>{source.title || source.url}</strong>
              {source.title && source.url && <code>{source.url}</code>}
              {source.provider && <span>{source.provider}</span>}
              {source.retrievedAt && <span>取得日時 {displayDate(source.retrievedAt)}</span>}
              {source.text && !result.text && <details><summary>取得した本文</summary><pre>{source.text}</pre></details>}
            </li>
          ))}
        </ul>
      )}
      {result.text && (
        <details>
          <summary>取得・検証結果</summary>
          <pre>{result.text}</pre>
        </details>
      )}
    </div>
  );
}

function ActionStep({ job, step, tool }) {
  const awaitingApproval = job.status === 'awaitingApproval' && step.status === 'awaitingApproval';
  const canApprove = Boolean(awaitingApproval && tool && (!tool.external || step.destination));
  return (
    <li className={`action-step ${awaitingApproval ? 'needs-approval' : ''}`}>
      <div className="action-heading">
        <h4>{tool?.title || step.tool}</h4>
        <TaskState status={step.status} />
      </div>
      {awaitingApproval ? (
        <div className="action-approval">
          <StepDetails step={step} tool={tool} showOriginalNames />
          <button type="button" className="primary" disabled={!canApprove}
            onClick={() => post('approveAction', { id: job.id, stepId: step.id })}>
            {tool?.external ? 'この内容で外部通信を許可' : 'この操作を承認'}
          </button>
        </div>
      ) : (
        <details className="action-step-details">
          <summary>操作の対象と入力</summary>
          <StepDetails step={step} tool={tool} />
        </details>
      )}
      <StepResult jobId={job.id} step={step} />
      {step.error && <p className="action-error">{step.error}</p>}
    </li>
  );
}

function ActionJob({ job, state }) {
  const engine = job.engine && engineTitle(state.engines, job.engine);
  const model = job.model && modelTitle(state.engines, job.engine, job.model);
  const steps = job.steps || [];
  const finished = steps.filter((step) => step.status === 'completed').length;
  return (
    <article className="action-card action-job" aria-label="タスクの詳細">
      <div className="action-heading">
        <h3>依頼内容</h3>
        <TaskState status={job.status} />
      </div>
      <p className="action-goal">{job.goal}</p>
      <dl className="action-facts">
        <dt>エンジン</dt><dd>{engine || 'Mac内のツール'}{model && ` · ${model}`}</dd>
        {steps.length > 0 && <><dt>進捗</dt><dd>{steps.length}件中{finished}件完了</dd></>}
        {job.activity && <><dt>状況</dt><dd role="status">{job.activity}</dd></>}
      </dl>
      {job.error && <p className="action-error">{job.error}</p>}
      {steps.length > 0 && (
        <section aria-label="実行計画と履歴">
          <h3>実行計画と履歴</h3>
          <ol className="action-steps">
            {steps.map((step) => <ActionStep key={step.id} job={job} step={step} tool={state.actionTools.find(({ id }) => id === step.tool)} />)}
          </ol>
        </section>
      )}
      <div className="action-controls">
        {!terminalStates.has(job.status) && <button type="button" className="action-button"
          onClick={() => post('cancelAction', { id: job.id })}>{job.status === 'awaitingApproval' ? '承認せず中断' : 'タスクを中断'}</button>}
        {(job.status === 'failed' || job.status === 'interrupted') && (
          <button type="button" className="action-button" onClick={() => post('retryAction', { id: job.id })}>
            {steps.length ? '次の未完了操作を再試行' : 'タスクを再試行'}
          </button>
        )}
        {job.status === 'completed' && steps.some((step) => step.result?.sources?.length) && (
          <button type="button" className="action-button" onClick={() => post('synthesizeAction', { id: job.id })}>出典付きの調査資料を作る</button>
        )}
      </div>
    </article>
  );
}

export function ActionBoard({ state, goal, setGoal, input }) {
  const [selectedId, setSelectedId] = useState(null);
  const jobs = [...state.actionJobs].reverse();
  const selected = jobs.find((job) => job.id === selectedId) || jobs[0];
  const goalTooLong = encoder.encode(goal.trim()).length > goalByteLimit;
  const canPlan = goal.trim() && !goalTooLong && state.actionTools.length > 0;
  return (
    <div className="action-board" aria-label="タスク実行">
      <section className="action-card" aria-labelledby="action-start-title">
        <div className="action-heading">
          <h2 id="action-start-title">YURAに作業を頼む</h2>
          {state.actionRoot && <button type="button" className="text-button" onClick={() => post('openActionWorkspace')}>作業フォルダを開く</button>}
        </div>
        <form className="action-start" onSubmit={(event) => {
          event.preventDefault();
          if (canPlan && post('startAction', { goal: goal.trim() })) {
            setSelectedId(null);
          }
        }}>
          <label className="visually-hidden" htmlFor="action-goal">作業の目的</label>
          <textarea id="action-goal" placeholder="例：指定したテーマを整理し、Markdown資料として保存して" value={goal}
            ref={input} rows={2} maxLength={16000} onChange={(event) => setGoal(event.target.value)}
            aria-invalid={goalTooLong} aria-describedby={goalTooLong ? 'action-goal-length' : undefined} />
          {goalTooLong && <p id="action-goal-length" className="action-error" role="status">作業の依頼は6,000バイト以内です。内容を短くしてください。</p>}
          <button type="submit" className="primary" disabled={!canPlan}>実行計画を作る</button>
        </form>
        <ToolPicker tools={state.actionTools} onSubmitted={() => setSelectedId(null)} />
      </section>
      {state.actionNotice && <p className="settings-notice" role="status">{state.actionNotice}</p>}
      {jobs.length > 0 && (
        <div className="action-jobs">
          <section className="action-card action-index" aria-labelledby="actions-index-title">
            <h2 id="actions-index-title">タスク一覧</h2>
            <ul>
              {jobs.map((job) => (
                <li key={job.id}>
                  <button type="button" aria-pressed={selected?.id === job.id} onClick={() => setSelectedId(job.id)}>
                    <span>{job.goal}</span>
                    <TaskState status={job.status} />
                  </button>
                </li>
              ))}
            </ul>
          </section>
          {selected && <ActionJob key={selected.id} job={selected} state={state} />}
        </div>
      )}
    </div>
  );
}
