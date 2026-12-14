import { useEffect, useId, useMemo, useRef, useState } from 'react';
import { post } from './bridge';
import { MarkdownResponse } from './markdown';
import { LiteratureApproval, LiteratureCitation, LiteratureSearch } from './research-literature';
import { StudioGallery } from './studio-gallery';
import './research-lab.css';

const categories = {
  research: '研究', literature: '文献', hypothesis: '仮説', experiment: '実験', simulation: 'シミュレーション',
  works: '作品', questions: '問い', feedback: '感想', connections: 'つながり',
  sourceCode: '数理モデル・ソースコード', shader: 'シェーダー', executionLog: '実行ログ',
  verification: '検証', failedExperiment: '失敗した実験',
};
const stages = {
  candidate: '候補', planning: '探索・計画', awaitingApproval: '承認待ち', research: '研究中',
  designing: '数理モデル・コード設計', computing: '計算中', experiment: '実験・照合', verifying: '検証中', creating: '制作中', completed: '完了',
  paused: '継続待ち', ended: '終了', failed: 'エラー',
};
const evidence = {
  original: '原資料', hypothesis: '仮説', model: '数値モデル', creation: '創作表現',
  metadata: '書誌情報', abstract: '抄録の抜粋', fullText: '全文を確認', unverified: '未確認', feedback: '原文を保存',
};
const labels = {
  manual: '手動', assisted: '支援', autonomous: '自律', paused: '休止',
  time: '指定時刻', interval: '時間間隔', afterCompletion: '前回完了のあと', idle: 'Macがアイドル',
  light: '軽量ローカルモデル優先', quality: '高性能ローカルモデル優先', selected: 'YURAの設定に従う（Mac内のみ）',
  local: 'ローカルモデルを指定', opencode: 'OpenCode（Mac内）', codex: 'Codex（送信ごとに承認）', adaptive: '自動（ローカル優先）',
  pet: 'ペットとメニューバー', quiet: 'メニューバーのみ', daily: '一日最初の発見のみ', off: '通知なし',
};
const seedID = '59555241-0000-4000-8000-000000000001';
const researchID = (id) => id === seedID ? 'Research 001' : 'Research ' + id.slice(0, 8);

const metrics = {
  wonder: '不思議さ', novelty: '未知性', mechanism: '仕組みの面白さ', visual: '視覚的な魅力',
  play: '操作する楽しさ', return: 'もう一度試したくなる', applications: '他分野への応用可能性', spark: '創作の種火',
};

function dateLabel(seconds, withYear = false) {
  return typeof seconds === 'number'
    ? new Date((seconds + 978307200) * 1000).toLocaleString('ja-JP', {
      year: withYear ? 'numeric' : undefined, month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit',
    })
    : '';
}

function Select({ label, value, options, change, required }) {
  return <label className="lab-control">{label}<select value={value}
    onChange={(event) => change(event.target.value)} required={required}>
    {options.map((option) => typeof option === 'string'
      ? <option key={option} value={option}>{labels[option] ?? option}</option>
      : <option key={option.id} value={option.id}>{option.title}</option>)}
  </select></label>;
}

function NumberInput({ label, value, min, max, change }) {
  const name = useId();
  return <label className="lab-control">{label}<input type="number" required min={min} max={max} value={value}
    aria-describedby={name}
    onChange={(event) => change(event.target.value === '' ? '' : Number(event.target.value))} />
    <small className="lab-number-range" id={name}>{min.toLocaleString('ja-JP')}〜{max.toLocaleString('ja-JP')}</small>
  </label>;
}

const modeDescriptions = {
  manual: '題材を頼むか、その場で研究を始めます。',
  assisted: 'YURAが候補を提案し、選んだ題材から研究を始めます。',
  autonomous: '保存した開始条件と上限に従い、YURAが題材を選んで始めます。',
  paused: '新しい研究の開始を止めます。進行中の研究は「現在の研究を中断」で保留できます。',
};
const modeOptions = Object.keys(modeDescriptions);
const engineNames = { local: 'Ollama', opencode: 'OpenCode（Mac内）', codex: 'Codex' };
const engineLabel = (target) => target
  ? [engineNames[target.engine] ?? target.engine, target.model].filter(Boolean).join(' ／ ')
  : '未接続';
const presetNames = { light: '軽量研究', standard: '通常研究', intensive: '集中研究', extended: '長期研究', custom: 'カスタム' };
const presetFields = ['minutesLimit', 'modelCallsLimit', 'dailyLimit'];
const activePreset = (presets, settings) => presets.find((preset) =>
  presetFields.every((key) => settings[key] === preset[key]))?.id ?? 'custom';

function EngineModelSelect({ engine, engines, value, change, required }) {
  const available = engines.find((item) => item.id === engine);
  const options = [{ id: '', title: required ? 'モデルを選択' : 'エンジンの既定モデル' }, ...(available?.models ?? [])];
  if (value && !options.some(({ id }) => id === value)) options.push({ id: value, title: `${value}（現在未取得）` });
  return <Select label="研究用モデル" value={value} options={options} change={change} required={required} />;
}

function LabSettings({ lab, engines }) {
  const { settings, philosophy, engine, presets = [] } = lab;
  const [draft, setDraft] = useState(settings);
  const [text, setText] = useState(philosophy);
  const [showCustom, setShowCustom] = useState(false);
  const saved = JSON.stringify(Object.keys(settings).sort().map((key) => [key, settings[key]]));
  useEffect(() => { setDraft(settings); setShowCustom(false); }, [saved]);
  useEffect(() => { setText(philosophy); }, [philosophy]);
  const update = (key) => (value) => setDraft((old) => ({ ...old, [key]: value }));
  const pending = Object.keys(draft).some((key) => settings[key] !== draft[key]);
  const enabling = draft.mode === 'autonomous' && settings.mode !== 'autonomous';
  const field = (key, label) => lab.limits?.[key] &&
    <NumberInput label={label} value={draft[key]} {...lab.limits[key]} change={update(key)} />;
  const applyPreset = (value) => {
    setShowCustom(value === 'custom');
    const preset = presets.find(({id}) => id === value);
    if (preset) setDraft((old) => ({ ...old, ...Object.fromEntries(presetFields.map((key) => [key, preset[key]])) }));
  };
  return <section className="lab-settings" aria-labelledby="lab-settings-title">
    <h3 id="lab-settings-title">研究理念と活動設定</h3>
    <form onSubmit={(event) => { event.preventDefault(); post('researchSettings', { settings: draft }); }}>
      <fieldset className="lab-mode-field">
        <legend>活動モード</legend>
        <div className="lab-modes">
          {modeOptions.map((mode) => <label key={mode}>
            <input type="radio" name="research-mode" value={mode} checked={draft.mode === mode}
              onChange={() => update('mode')(mode)} />
            <span>{labels[mode]}</span>
          </label>)}
        </div>
        <p className="lab-muted">{modeDescriptions[draft.mode]}</p>
      </fieldset>
      <details className="lab-settings-group" id="lab-schedule-settings">
        <summary>開始条件と活動上限</summary>
        <Select label="活動プリセット" value={showCustom ? 'custom' : activePreset(presets, draft)}
          options={[...presets.map(({ id }) => id), 'custom'].map((id) => ({ id, title: presetNames[id] ?? id }))}
          change={applyPreset} />
        <p className="lab-muted">プリセットで研究時間・モデル呼び出し・研究件数の上限を設定できます。数値は個別に変更できます。</p>
        <div className="lab-grid">
          <Select label="自律研究の開始条件" value={draft.trigger}
            options={['manual', 'time', 'interval', 'afterCompletion', 'idle']} change={update('trigger')} />
          {field('startHour', '活動開始（時）')}
          {field('endHour', '活動終了（時）')}
          {draft.trigger === 'time' && <>{field('timeHour', '指定時刻（時）')}{field('timeMinute', '指定時刻（分）')}</>}
          {['interval', 'afterCompletion', 'idle'].includes(draft.trigger) && field('intervalMinutes', '最短の間隔（分）')}
          {draft.trigger === 'idle' && field('idleMinutes', 'アイドル時間（分）')}
          {field('dailyLimit', '一日の研究件数')}
          {field('minutesLimit', '一回の研究時間（分）')}
          {field('modelCallsLimit', '一日のモデル呼び出し')}
          {field('networkCallsLimit', '一日の文献通信')}
          {field('storageMB', '研究アーカイブ容量（MiB）')}
        </div>
        <label className="lab-inline"><input type="checkbox" checked={draft.allowBattery}
          onChange={(event) => update('allowBattery')(event.target.checked)} /> バッテリー駆動時の自律研究を許可</label>
        <p className="lab-muted">24時間活動する場合は0時から24時に設定します。自律研究はMacが起きていて、YURAが起動している間に実行します。文献通信は個別に承認します。</p>
      </details>
      <details className="lab-settings-group" id="lab-engine-settings">
        <summary>エンジンと通知</summary>
        <p className="lab-muted">保存済みの接続先　{engineLabel(engine)}</p>
        <div className="lab-grid">
          <Select label="研究に使うエンジン" value={draft.modelPolicy}
            options={['light', 'quality', 'local', 'selected', 'opencode', 'adaptive', 'codex']} change={update('modelPolicy')} />
          {draft.modelPolicy === 'local' &&
            <EngineModelSelect engine="local" engines={engines} value={draft.localModel ?? ''} change={update('localModel')} required />}
          {draft.modelPolicy === 'codex' &&
            <EngineModelSelect engine="codex" engines={engines} value={draft.codexModel ?? ''} change={update('codexModel')} />}
          <Select label="発見時の通知" value={draft.notifications}
            options={['pet', 'quiet', 'daily', 'off']} change={update('notifications')} />
        </div>
        {draft.modelPolicy === 'codex' && <p className="lab-muted">送信内容とモデルを表示し、一回ごとの承認を待ちます。</p>}
      </details>
      <details className="lab-settings-group">
        <summary>Simulation &amp; Creative Studio</summary>
        <label className="lab-inline"><input type="checkbox" checked={draft.studioEnabled === true}
          onChange={(event) => update('studioEnabled')(event.target.checked)} /> 新しい数理モデルを生成して研究する</label>
        <p className="lab-muted">題材から計算式を設計し、基準・再現・対照を計算します。この設定は保存後の新規研究に適用されます。</p>
      </details>
      <details className="lab-settings-group">
        <summary>Scientific Exploration</summary>
        <label className="lab-inline"><input type="checkbox" checked={draft.scientificEnabled === true}
          onChange={(event) => update('scientificEnabled')(event.target.checked)} /> 実験結果から仮説と実験を見直す</label>
        <label className="lab-inline"><input type="checkbox" disabled={draft.scientificEnabled !== true}
          checked={draft.scientificAwaitLiterature === true}
          onChange={(event) => update('scientificAwaitLiterature')(event.target.checked)} /> 初回実験を保存したあと、文献確認を待つ</label>
        <p className="lab-muted">文献を待つ場合、検索語の候補を保存して研究を一時停止します。検索の送信には個別承認が必要です。</p>
      </details>
      <div className="lab-settings-save">
        <button type="submit" className={enabling ? 'lab-primary' : ''} disabled={!pending || !lab.available}>
          {enabling ? '設定を保存して自律研究を許可' : '活動設定を保存'}
        </button>
        {pending && <small>変更は保存後に反映されます。</small>}
      </div>
    </form>
    <details className="lab-settings-group">
      <summary>研究理念</summary>
      <form className="lab-philosophy" onSubmit={(event) => { event.preventDefault(); post('researchPhilosophy', { text }); }}>
        <label className="lab-control">研究理念<textarea value={text} rows={7} maxLength={4000}
          onChange={(event) => setText(event.target.value)} /></label>
        <button type="submit" disabled={text === philosophy || !text.trim()}>研究理念を保存</button>
      </form>
    </details>
  </section>;
}

const scheduleLabels = { inactive: '自動開始なし', scheduled: '開始予定', waiting: '条件待ち', ready: '開始判定待ち', running: '実行中' };

function durationLabel(seconds) {
  if (seconds == null) return '未取得';
  const total = Math.max(0, Math.floor(seconds));
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor(total / 60) % 60;
  if (hours) return `${hours}時間${minutes}分`;
  if (minutes) return `${minutes}分${total % 60}秒`;
  return total + '秒';
}

function archiveUsage({ usage, settings }) {
  if (settings.storageMB >= 1024) return `${(usage.bytes / 1073741824).toFixed(2)} / ${(settings.storageMB / 1024).toFixed(2)} GiB`;
  return `${(usage.bytes / 1048576).toFixed(1)} / ${settings.storageMB} MiB`;
}

function ScheduleStatus({ lab, active }) {
  const { settings, schedule, currentStage, running, pending, modelApproval, usage, progress, presets = [] } = lab;
  const timer = progress && running;
  const activity = modelApproval ? '承認待ち' : running
    ? stages[currentStage] ?? '開始準備中'
    : pending ? '承認待ち' : currentStage === 'paused' ? '継続待ち' : currentStage === 'failed' ? '要確認' : '待機中';
  return <div className="lab-status">
    <dl className="lab-status-summary">
      <div><dt>設定中のモード</dt><dd data-lab-mode>{labels[settings.mode]}</dd></div>
      <div><dt>現在の活動</dt><dd data-lab-activity>{activity}</dd></div>
      <div><dt>活動プリセット</dt><dd data-lab-active-preset>{presetNames[activePreset(presets, settings)]}</dd></div>
      <div><dt>{progress?.engine ? '使用中のエンジン' : '研究用エンジン'}</dt><dd>{engineLabel(progress?.engine ?? lab.engine)}</dd></div>
      {running && <div className="lab-status-wide"><dt>現在の研究</dt>
        <dd>{active?.title ?? '題材を探索中'}{currentStage && ` ／ ${stages[currentStage] ?? currentStage}`}</dd></div>}
      {timer && <>
        <div><dt>研究の経過時間</dt><dd>{durationLabel(progress.elapsedSeconds)}</dd></div>
        <div><dt>今回の研究時間の残り</dt><dd>{durationLabel(progress.remainingSeconds)}</dd></div>
        {progress.activeWindowRemainingSeconds != null &&
          <div><dt>活動時間帯の残り</dt><dd>{durationLabel(progress.activeWindowRemainingSeconds)}</dd></div>}
      </>}
      <div className="lab-status-schedule">
        <dt>次回の自律研究</dt>
        <dd>
          <strong data-lab-schedule>{schedule?.nextAt != null ? dateLabel(schedule.nextAt) : scheduleLabels[schedule?.status] ?? '確認中'}</strong>
          {schedule?.reason && <span>{schedule.reason}</span>}
        </dd>
      </div>
    </dl>
    <dl className="lab-status-usage">
      <div><dt>今日の研究</dt><dd>{usage.runs} / {settings.dailyLimit}</dd></div>
      <div><dt>モデル呼び出し</dt><dd>{usage.modelCalls} / {settings.modelCallsLimit}</dd></div>
      <div><dt>文献通信</dt><dd>{usage.networkCalls} / {settings.networkCallsLimit}</dd></div>
      <div><dt>研究アーカイブ</dt><dd>{archiveUsage(lab)}</dd></div>
    </dl>
  </div>;
}

const reading = (value, unit = '') => value == null ? '未取得' : value + unit;

function RunMetrics({ metrics, label }) {
  if (!metrics) return null;
  return <details className="lab-section">
    <summary>{label}</summary>
    <p className="lab-muted">記録した{metrics.samples}回の測定値のうち最大の値を表示します。</p>
    <dl className="lab-readings">
      <div><dt>観測時間</dt><dd>{durationLabel(metrics.elapsedSeconds)}</dd></div>
      <div><dt>CPU（Mac全体）</dt><dd>{reading(metrics.cpuPeakPercent, '%')}</dd></div>
      <div><dt>メモリ（Mac全体）</dt><dd>{reading(metrics.memoryPeakMB, ' MiB')}</dd></div>
      <div><dt>メモリ（YURA本体）</dt><dd>{reading(metrics.processMemoryPeakMB, ' MiB')}</dd></div>
      <div><dt>スワップ</dt><dd>{reading(metrics.swapPeakMB, ' MiB')}</dd></div>
      <div><dt>モデル呼び出し</dt><dd>{metrics.modelCalls}回</dd></div>
      <div><dt>モデル処理の合計</dt><dd>{metrics.modelSeconds.toFixed(2)}秒</dd></div>
    </dl>
  </details>;
}

function Usage({ lab }) {
  const { resource } = lab;
  const thresholds = {
    normal: '正常', warning: '警告', critical: '危険', nominal: '平常', fair: 'やや高温', serious: '高温', unknown: '未取得',
  };
  return <details className="lab-section">
    <summary>Macの計算資源</summary>
    <dl className="lab-readings">
      <div><dt>CPU（Mac全体）</dt><dd>{reading(resource?.cpuPercent, '%')}</dd></div>
      <div><dt>CPU（YURA本体）</dt><dd>{reading(resource?.processCPUPercent, '%')}</dd></div>
      <div><dt>GPU（Mac全体）</dt><dd>{reading(resource?.gpuPercent, '%')}</dd></div>
      <div><dt>メモリ使用量（Mac全体）</dt><dd>{reading(resource?.memoryUsedMB, ' MiB')}</dd></div>
      <div><dt>メモリ使用量（YURA本体）</dt><dd>{reading(resource?.processMemoryMB, ' MiB')}</dd></div>
      <div><dt>メモリ圧力</dt><dd>{thresholds[resource?.memoryPressure] || '未取得'}</dd></div>
      <div><dt>スワップ</dt><dd>{reading(resource?.swapMB, ' MiB')}</dd></div>
      <div><dt>温度状態</dt><dd>{thresholds[resource?.thermal] || '未取得'}</dd></div>
      <div><dt>ディスク空き</dt><dd>{reading(resource?.diskFreeMB, ' MiB')}</dd></div>
      <div><dt>電源</dt><dd>{resource?.battery == null ? '未取得' : resource.battery ? 'バッテリー' : '外部電源'}</dd></div>
      <div><dt>バッテリー残量</dt><dd>{reading(resource?.batteryPercent, '%')}</dd></div>
      <div><dt>アイドル</dt><dd>{reading(resource?.idleSeconds, ' 秒')}</dd></div>
    </dl>
  </details>;
}

function EndResearch({ id }) {
  const [confirming, setConfirming] = useState(false);
  if (!confirming) return <button type="button" onClick={() => setConfirming(true)}>この研究を終了</button>;
  return <div className="lab-confirm-end">
    <p>保存済みの成果を残して、この研究の継続を取りやめます。</p>
    <div className="lab-actions">
      <button type="button" onClick={() => setConfirming(false)}>戻る</button>
      <button type="button" onClick={() => { post('researchEnd', { id }); setConfirming(false); }}>終了を確定</button>
    </div>
  </div>;
}

function PendingModelApproval({ approval }) {
  return <section className="lab-approval" aria-label="Codexへの送信承認">
    <h3>Codexへの送信承認</h3>
    <p>{approval.model}へ以下の本文を送信します。承認期限は{dateLabel(approval.expiresAt)}です。</p>
    <pre>{approval.request}</pre>
    <div className="lab-actions">
      <button type="button" onClick={() => post('researchApproveModel', { id: approval.id })}>
        この一回を承認
      </button>
      <button type="button" onClick={() => post('researchRejectModel', { id: approval.id })}>拒否する</button>
    </div>
  </section>;
}

function Continuations({ lab, busy, stopped, showLiterature }) {
  const ids = new Set(lab.continuations ?? []);
  const resumable = lab.projects.filter(({ id }) => ids.has(id));
  if (!resumable.length) return null;
  return <section className="lab-section" aria-label="継続待ちの研究">
    <h3>継続待ちの研究</h3>
    <div className="lab-candidates">
      {resumable.map((project) => <article key={project.id} className="lab-candidate">
        <h4>{project.title}</h4>
        {project.error && <p className="lab-muted">{project.error}</p>}
        {project.checkpoint?.next && <p>次の工程　{project.checkpoint.next}</p>}
        <div className="lab-actions">
          <ResumeResearch project={project} disabled={busy || stopped} showLiterature={showLiterature} />
          <EndResearch id={project.id} />
        </div>
      </article>)}
    </div>
  </section>;
}

function ResumeResearch({ project, disabled, showLiterature }) {
  const id = project.id;
  if (project.scientific?.awaitingLiterature) return <>
    {showLiterature && <button type="button" onClick={() => showLiterature(id)}>検索語と文献を確認</button>}
    <button type="button" disabled={disabled} onClick={() => post('researchSkipLiterature', { id })}>文献なしで続ける</button>
  </>;
  return <button type="button" disabled={disabled} onClick={() => post('researchResume', { id })}>この研究を再開</button>;
}

function ProjectActions({ project, busy, stopped, resumable, providers, searchDisabled, openLiterature }) {
  const [text, setText] = useState('');
  const [ratings, setRatings] = useState({});
  const pendingFeedback = useRef(null);
  const id = project.id;
  const canBranch = ['completed', 'paused', 'failed', 'ended'].includes(project.stage);
  const canReverify = project.method === 'generated' && project.assets.some(
    ({ category, path }) => category === 'experiment' && path,
  );
  useEffect(() => {
    const request = pendingFeedback.current;
    if (!request) return;
    const recorded = project.assets.some((asset) => !request.previous.has(asset.id) &&
      asset.category === 'feedback' && asset.text.startsWith(request.text));
    if (!recorded) return;
    pendingFeedback.current = null;
    setText((current) => current === request.text ? '' : current);
    setRatings((current) => current === request.ratings ? {} : current);
  }, [project.assets]);
  return <>
    <div className="lab-actions">
      <button type="button" onClick={() => post('researchExport', { id })}>書き出す</button>
      {resumable && <ResumeResearch project={project} disabled={busy || stopped} />}
      {canBranch && <button type="button" disabled={busy || stopped} onClick={() => post('researchBranch', { id })}>発展研究を始める</button>}
      {canBranch && canReverify && <button type="button" disabled={busy || stopped} onClick={() => post('researchReverify', { id })}>保存した実験を再検証</button>}
      {project.stage === 'failed' && <button type="button" onClick={() => post('researchArchive', { id })}>保留にする</button>}
    </div>
    <LiteratureSearch project={project} providers={providers} disabled={searchDisabled} openRequest={openLiterature} />
    <details className="lab-form">
      <summary>感想を残す</summary>
      <form onSubmit={(event) => {
        event.preventDefault();
        if (post('researchFeedback', { id, text, ratings })) {
          pendingFeedback.current = { text, ratings, previous: new Set(project.assets.map((asset) => asset.id)) };
        }
      }}>
        <label className="lab-control">触って気づいたこと<textarea rows={4} value={text} maxLength={4000}
          onChange={(event) => setText(event.target.value)} /></label>
        <div className="lab-grid">
          {Object.entries(metrics).map(([key, label]) => <label className="lab-control" key={key}>{label}
            <select value={ratings[key] ?? ''} onChange={(event) => {
              const value = Number(event.target.value);
              setRatings((old) => ({ ...old, [key]: value }));
            }}><option value="">未評価</option>{[1, 2, 3, 4, 5].map((score) => <option key={score}>{score}</option>)}</select>
          </label>)}
        </div>
        <button type="submit" disabled={!text.trim() && !Object.values(ratings).some(Boolean)}>感想を保存</button>
      </form>
    </details>
  </>;
}

function Asset({ asset, project, names, searchDisabled }) {
  const linked = asset.relatedIDs?.map((id) => names.get(id)).filter(Boolean) ?? [];
  const rendered = project.method === 'generated' && ['research', 'experiment', 'verification'].includes(asset.category);
  return <article className="lab-asset">
    <h4>{asset.citation?.title ?? asset.title}</h4>
    {asset.evidence && !asset.citation && <p className="lab-muted">{evidence[asset.evidence]}{asset.category === 'literature' && ' ／ ' + dateLabel(asset.createdAt)}</p>}
    {asset.citation && <LiteratureCitation asset={asset} project={project} formatDate={dateLabel} searchDisabled={searchDisabled} />}
    {asset.text && (rendered ? <MarkdownResponse text={asset.text} className="markdown lab-note" /> : <p className="lab-note">{asset.text}</p>)}
    {asset.source && asset.source !== asset.citation?.url && <code className="lab-source">{asset.source}</code>}
    {linked.length > 0 && <p className="lab-muted">関連 {linked.join(' ／ ')}</p>}
    {asset.category === 'works' && <button type="button" onClick={() => post('researchPreview', { id: project.id, assetId: asset.id })}>
      {project.id === seedID ? '安全なプレビュー（しきい値モデル）' : '安全なプレビュー'}
    </button>}
    {['sourceCode', 'shader'].includes(asset.category) && asset.path &&
      <button type="button" onClick={() => post('researchSource', { id: project.id, assetId: asset.id })}>ソースを表示</button>}
  </article>;
}

function ScientificHistory({ project }) {
  if (!project.scientific) return null;
  const steps = project.assets.filter(({ category }) =>
    ['hypothesis', 'experiment', 'verification', 'failedExperiment'].includes(category));
  if (!steps.length) return null;
  return <details className="lab-section">
    <summary>仮説と実験の経過</summary>
    <ol className="lab-history">
      {steps.map(({ id, title, category, createdAt }) => (
        <li key={id}><time>{dateLabel(createdAt)}</time>　{categories[category]}　{title}</li>
      ))}
    </ol>
  </details>;
}

export function ResearchLab({ lab, engines = [], focusedResearchID = null }) {
  const [search, setSearch] = useState('');
  const [category, setCategory] = useState('');
  const [selectedID, setSelectedID] = useState(focusedResearchID);
  const [topic, setTopic] = useState('');
  const [literatureFocus, setLiteratureFocus] = useState(null);
  const names = useMemo(() => new Map((lab?.projects ?? []).flatMap((project) =>
    project.assets.map((asset) => [asset.id, asset.title]))), [lab?.projects]);
  if (!lab) return <section className="lab"><h2>研究室</h2><p>研究アーカイブを開いています。</p></section>;
  const words = search.toLocaleLowerCase().trim().split(/\s+/).filter(Boolean);
  const projects = lab.projects.filter((project) => {
    if (category && !project.assets.some((asset) => asset.category === category)) return false;
    const searchable = [project.title, project.question, project.reason, researchID(project.id),
      ...project.assets.flatMap(({ title, text, source, citation }) => [
        title, text, source, citation?.title, citation?.doi, citation?.year, ...(citation?.authors ?? []),
      ])].join(' ').toLocaleLowerCase();
    return words.every((word) => searchable.includes(word));
  }).sort((a, b) => b.updatedAt - a.updatedAt);
  const selected = projects.find((project) => project.id === selectedID) ?? projects[0];
  const busy = lab.running;
  const stopped = lab.settings.mode === 'paused';
  const active = lab.projects.find((project) => project.id === lab.activeID);
  const searchDisabled = busy || stopped || Boolean(lab.pending || lab.modelApproval);
  const parent = lab.projects.find((project) => project.id === selected?.scientific?.parentID);
  const showProject = (id) => {
    setSearch('');
    setCategory('');
    setSelectedID(id);
  };
  const showLiterature = (id) => {
    showProject(id);
    setLiteratureFocus({ id });
  };
  return <section className="lab" aria-label="研究室">
    <header className="lab-heading"><h2>研究室</h2></header>
    <ScheduleStatus lab={lab} active={active} />
    <LabSettings lab={lab} engines={engines} />
    <div className="lab-now">
      {lab.activity !== '待機中' && <p role="status">{lab.activity}</p>}
      {lab.notice && <p className="lab-muted">{lab.notice}</p>}
      <div className="lab-actions">
        {stopped ? <button type="button" onClick={() => post('researchResume')}>研究活動の休止を解除</button>
          : <button type="button" onClick={() => post('researchPause')}>研究活動を休止</button>}
        {busy && <button type="button" onClick={() => post('researchInterrupt')}>現在の研究を中断</button>}
        {active && busy && <EndResearch key={active.id} id={active.id} />}
        <button type="button" disabled={!lab.available || busy || stopped} className="lab-primary" onClick={() => post('researchExplore')}>候補を探す</button>
        <button type="button" disabled={!lab.available || busy || stopped} onClick={() => post('researchStart')}>研究を始める</button>
      </div>
      <details className="lab-form">
        <summary>題材を直接頼む</summary>
        <form onSubmit={(event) => { event.preventDefault(); post('researchStart', { topic }); }}>
          <label className="lab-control">研究したいこと<input value={topic} maxLength={500} onChange={(event) => setTopic(event.target.value)} /></label>
          <button type="submit" disabled={busy || stopped || !topic.trim()}>依頼する</button>
        </form>
      </details>
    </div>
    <RunMetrics metrics={lab.progress?.peaks} label="進行中の研究の測定値" />
    {lab.modelApproval && <PendingModelApproval approval={lab.modelApproval} />}
    {lab.pending && <LiteratureApproval pending={lab.pending} providers={lab.literatureProviders}
      busy={busy} stopped={stopped} remaining={lab.settings.networkCallsLimit - lab.usage.networkCalls} />}
    <Continuations lab={lab} busy={busy || Boolean(lab.pending || lab.modelApproval)} stopped={stopped}
      showLiterature={showLiterature} />
    {lab.candidates.length > 0 && <section className="lab-section">
      <h3>次の研究候補</h3>
      <div className="lab-candidates">
        {lab.candidates.map((candidate) => <article key={candidate.id} className="lab-candidate">
          <p className="lab-muted">{candidate.area}</p><h4>{candidate.title}</h4><p>{candidate.question}</p>
          <p className="lab-muted">{candidate.reason}</p>
          <button type="button" disabled={busy || stopped} onClick={() => post('researchStart', { id: candidate.id })}>この問いを調べる</button>
        </article>)}
      </div>
    </section>}
    <StudioGallery projects={lab.projects} />
    <section className="lab-section">
      <h3>アーカイブ</h3>
      <div className="lab-filters">
        <label className="lab-control">研究を検索<input type="search" value={search} onChange={(event) => setSearch(event.target.value)} /></label>
        <label className="lab-control">資産の種類<select value={category} onChange={(event) => setCategory(event.target.value)}>
          <option value="">すべて</option>{Object.entries(categories).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
        </select></label>
      </div>
      {projects.length > 0 ? <>
        <div className="lab-projects" aria-label="研究一覧">
          {projects.map((project) => <button type="button" key={project.id} aria-pressed={selected?.id === project.id}
            onClick={() => setSelectedID(project.id)}>{project.title}<small>{researchID(project.id)} ／ {stages[project.stage]} ／ {dateLabel(project.updatedAt)}</small></button>)}
        </div>
        <article className="lab-project" key={selected.id}>
          <h3>{selected.title}</h3>
          <p className="lab-muted" role="status">
            {selected.scientific ? '反復研究' : selected.method === 'generated' ? '生成した数理モデル' : '既存の実験'}
            {' ／ '}{stages[selected.stage] ?? selected.stage}
          </p>
          <p>{selected.question}</p>
          {selected.error && <p className="lab-muted">{selected.error}</p>}
          {parent && <p className="lab-project-origin"><span>元の研究</span>
            <button type="button" onClick={() => showProject(parent.id)}>{parent.title}</button></p>}
          <RunMetrics metrics={selected.runMetrics} label="実行中の計算資源の記録" />
          <ScientificHistory project={selected} />
          {selected.checkpoint && <details className="lab-section">
            <summary>工程の記録</summary>
            {selected.checkpoint.completed?.length > 0 && <ul>
              {selected.checkpoint.completed.map((item) => <li key={item}>{item}</li>)}
            </ul>}
            {selected.checkpoint.next && <p>次の工程　{selected.checkpoint.next}</p>}
            {selected.checkpoint.history?.length > 0 && <ul className="lab-history">
              {selected.checkpoint.history.map((item, index) => <li key={index}>{item}</li>)}
            </ul>}
          </details>}
          <ProjectActions project={selected} busy={busy || Boolean(lab.pending || lab.modelApproval)} stopped={stopped}
            resumable={lab.continuations?.includes(selected.id)} providers={lab.literatureProviders}
            searchDisabled={searchDisabled} openLiterature={literatureFocus?.id === selected.id ? literatureFocus : null} />
          {Object.keys(categories).filter((key) => !category || key === category).map((key) => {
            const assets = selected.assets.filter((asset) => asset.category === key);
            if (!assets.length) return null;
            return <details className="lab-asset-group" key={key} open={key === 'works' || category === key || undefined}>
              <summary>{categories[key]} <span>{assets.length}</span></summary>
              {assets.map((asset) => <Asset key={asset.id} asset={asset} names={names} project={selected} searchDisabled={searchDisabled} />)}
            </details>;
          })}
        </article>
      </> : <p className="lab-muted">{words.length || category ? '該当する研究はありません。' : '研究が完了すると、ここで読めます。'}</p>}
    </section>
    <Usage lab={lab} />
    <details className="lab-section"><summary>活動履歴</summary>
      <ul className="lab-history">{[...lab.history].reverse().map((item, index) => <li key={index}>{item}</li>)}</ul>
    </details>
  </section>;
}
