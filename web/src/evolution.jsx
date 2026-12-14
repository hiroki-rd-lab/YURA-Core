import { useEffect, useState } from 'react';
import { post } from './bridge';
import './evolution.css';

const tabs = { learning: '学習', reflection: '審査', capability: '能力', gate: '承認', ledger: '作業台帳' };
const scopeLabels = { once: '今回のみ', project: 'この研究のみ', related: '類似の作業', preference: '継続する好み' };
const statusLabels = {
  queued: '待機', running: '実行中', waitingForUser: '本人待ち', awaitingApproval: '承認待ち',
  waitingForResponse: '外部応答待ち', waitingForResources: '資源待ち', interrupted: '中断',
  verifying: '検証中', revising: '修正中', onHold: '保留', failed: '失敗', completed: '完了', cancelled: '取消',
  candidate: '候補', verified: '検証済み', active: '有効', disabled: '無効', retired: '廃止',
  waiting: '承認待ち', used: '使用済み', rejected: '却下', expired: '期限切れ', changed: '内容変更',
  applied: '反映済み', applicationFailed: '反映失敗',
};
const sources = { conversation: '会話', action: '実行タスク', research: '研究', collective: '協調', evolution: 'Evolution' };
const evidenceLabels = {
  verifiedFile: '照合済みのファイル', toolReceipt: 'ツール結果', deliveredMessage: '応答の受領',
  executionCheckpoint: '実行記録', verificationRecord: '検証記録', retrievedSources: '取得した出典',
};
const approvalLabels = { notRequired: '不要', awaiting: '待機', recorded: '記録済み', unknown: '未確認' };
const operations = {
  enableSkill: 'スキルの有効化', activateCapability: '能力の登録', configureAgent: '担当と権限の変更',
  replaceIdentity: '人格設定の変更', deleteMemory: '記憶の削除',
};
const localTarget = {
  enableSkill: 'Macのスキル台帳', activateCapability: 'Macの能力台帳', configureAgent: 'Macの担当設定',
  replaceIdentity: 'Macの人格設定', deleteMemory: 'Macの記憶',
};
const reversal = {
  enableSkill: '個別に無効化できます。', activateCapability: '個別に無効化できます。',
  configureAgent: '担当を休止または登録解除できます。', replaceIdentity: '戻す場合も変更の承認が必要です。',
  deleteMemory: '削除後の復元にはバックアップが必要です。',
};

function date(value) {
  if (typeof value !== 'number' || !Number.isFinite(value)) return '記録なし';
  return new Date((value + 978307200) * 1000).toLocaleString('ja-JP', { dateStyle: 'medium', timeStyle: 'short' });
}

function State({ value }) {
  return <span className="evolution-state" data-state={value}>{statusLabels[value] ?? value}</span>;
}

function List({ values }) {
  if (!values?.length) return null;
  return <ul className="evolution-points">{values.map((value, index) => <li key={index}>{value}</li>)}</ul>;
}

function Scope({ scope, change, project }) {
  return <label>適用範囲
    <select value={scope} onChange={(event) => change(event.target.value)}>
      {Object.entries(scopeLabels).filter(([key]) => project || key !== 'project').map(([key, value]) => <option value={key} key={key}>{value}</option>)}
    </select>
  </label>;
}

function FeedbackForm({ feedbackChoices, disabled }) {
  const [scope, setScope] = useState('once');
  const [archiveScope, setArchiveScope] = useState('project');
  const [target, setTarget] = useState('');
  const [text, setText] = useState('');
  const [archive, setArchive] = useState('');
  const chosen = feedbackChoices.find(({ assetID }) => assetID === archive);
  return <section className="evolution-card" aria-labelledby="evolution-feedback-input">
    <h3 id="evolution-feedback-input">指摘を記録</h3>
    {feedbackChoices.length > 0 && <form className="evolution-form" onSubmit={(event) => {
      event.preventDefault();
      if (chosen) post('evolutionArchiveFeedback', { researchID: chosen.researchID, assetID: chosen.assetID, scope: archiveScope });
    }}>
      <label>研究に保存済みの指摘
        <select value={archive} onChange={(event) => setArchive(event.target.value)}>
          <option value="">選択してください</option>
          {feedbackChoices.map((choice) => <option value={choice.assetID} key={choice.assetID}>{choice.title}</option>)}
        </select>
      </label>
      {chosen && <>
        {chosen.text && <details><summary>元の記録</summary><p className="evolution-text">{chosen.text}</p></details>}
        <Scope scope={archiveScope} change={setArchiveScope} project />
        <button type="submit" disabled={disabled}>学習記録に取り込む</button>
      </>}
    </form>}
    <details>
      <summary>新しい指摘を記録する</summary>
      <form className="evolution-form" onSubmit={(event) => {
        event.preventDefault();
        if (post('evolutionRecord', { text, target, scope })) {
          setTarget(''); setText('');
        }
      }}>
        <label>対象<input required value={target} maxLength={160} onChange={(event) => setTarget(event.target.value)} /></label>
        <label>指摘の内容<textarea required value={text} rows={3} maxLength={3500} onChange={(event) => setText(event.target.value)} /></label>
        <Scope scope={scope} change={setScope} />
        <button type="submit" disabled={disabled || !target.trim() || !text.trim()}>記録する</button>
      </form>
    </details>
  </section>;
}

function SkillVerification({ verification }) {
  if (!verification) return null;
  const { baseline, revised } = verification;
  return <div className="evolution-evidence">
    <h4>比較結果</h4>
    <p>{verification.passed ? '基準を満たしました' : '基準を満たしていません'} · {verification.independentVerifier}</p>
    <dl>
      {baseline && <><dt>変更前</dt><dd>{baseline.title} · {baseline.checks.length} / {baseline.total}<List values={baseline.checks} /></dd></>}
      {revised && <><dt>変更後</dt><dd>{revised.title} · {revised.checks.length} / {revised.total}<List values={revised.checks} /></dd></>}
    </dl>
    {verification.fixture && <p>テスト資料による確認</p>}
    <p>{verification.limitations}</p>
  </div>;
}

function UseSkill({ skill, workChoices, disabled }) {
  const [assetID, setAssetID] = useState('');
  const chosen = workChoices.find((work) => work.assetID === assetID);
  return <form className="evolution-form" onSubmit={(event) => {
    event.preventDefault();
    if (chosen) post('evolutionUseSkill', { id: skill.id, researchID: chosen.researchID, assetID });
  }}>
    <label>作品
      <select value={assetID} onChange={(event) => setAssetID(event.target.value)}>
        <option value="">検証する作品を選択</option>
        {workChoices.map((work) => <option value={work.assetID} key={work.assetID}>{work.title}</option>)}
      </select>
    </label>
    <button type="submit" disabled={disabled || !chosen}>このスキルで確認する</button>
  </form>;
}

function Learning({ learning, feedbackChoices, workChoices, disabled }) {
  const feedback = learning.feedback ?? [];
  const skills = learning.skills ?? [];
  return <>
    <FeedbackForm feedbackChoices={feedbackChoices} disabled={disabled} />
    <section className="evolution-card" aria-labelledby="evolution-learning-history">
      <h3 id="evolution-learning-history">学習記録</h3>
      {feedback.length === 0 && <p>学習記録はまだありません。</p>}
      {[...feedback].reverse().map((entry) => <article className="evolution-record" key={entry.id}>
        <h4>{entry.target}</h4>
        <p className="evolution-meta">{scopeLabels[entry.scope] ?? entry.scope} · {date(entry.recordedAt)}</p>
        <blockquote className="evolution-text">{entry.text}</blockquote>
        {!skills.some((skill) => skill.feedbackID === entry.id) && <button type="button" disabled={disabled}
          onClick={() => post('evolutionProposeSkill', { id: entry.id })}>スキル候補を作る</button>}
      </article>)}
    </section>
    <section className="evolution-card" aria-labelledby="evolution-skills">
      <h3 id="evolution-skills">スキル</h3>
      {skills.length === 0 && <p>登録された候補はまだありません。</p>}
      {[...skills].reverse().map((skill) => <article className="evolution-record" key={skill.id}>
        <div className="evolution-line"><h4>{skill.title}</h4><State value={skill.status} /><span className="evolution-meta">v{skill.version}</span></div>
        <p>{skill.purpose}</p>
        <details><summary>根拠、手順、適用範囲</summary>
          <p>{skill.hypothesis}</p><p>{skill.appliesTo}</p><p>{skill.excludedFrom}</p>
          <ol className="evolution-points">{(skill.steps ?? []).map((step, index) => <li key={index}>{step}</li>)}</ol>
          <p>{skill.limitations}</p>
        </details>
        <SkillVerification verification={skill.verification} />
        <div className="evolution-buttons">
          {skill.status === 'candidate' && (skill.kind !== 'interactiveReview' || !skill.researchID) &&
            <p>自動検証は同じ研究のHTML作品が2版ある場合に利用できます。ほかの手順は候補として保管します。</p>}
          {skill.kind === 'interactiveReview' && skill.researchID && (skill.status === 'candidate' || (skill.status === 'verified' && !skill.verification?.passed))
            && <button type="button" disabled={disabled} onClick={() => post('evolutionVerifySkill', { id: skill.id })}>手順を検証</button>}
          {skill.verification?.passed && ['verified', 'awaitingApproval', 'disabled'].includes(skill.status)
            && <button type="button" disabled={disabled} onClick={() => post('evolutionRequestSkill', { id: skill.id })}>
              {skill.status === 'disabled' ? '同じ版の復元を申請' : '有効化を申請'}
            </button>}
          {skill.status === 'active' && <button type="button" onClick={() => post('evolutionDisableSkill', { id: skill.id })}>無効化</button>}
        </div>
        {skill.status === 'active' && <UseSkill skill={skill} workChoices={workChoices} disabled={disabled} />}
        {skill.uses?.length > 0 && <details><summary>使用履歴（{skill.uses.length}件）</summary>
          {[...skill.uses].reverse().slice(0, 10).map((use) => <p key={use.id}>{date(use.usedAt)} · {use.result}</p>)}
        </details>}
      </article>)}
    </section>
  </>;
}

function ScheduleForm({ schedule, disabled }) {
  const hour = typeof schedule.hour === 'number' ? schedule.hour : 20;
  const minute = typeof schedule.minute === 'number' ? schedule.minute : 0;
  const savedTime = [hour, minute].map((value) => String(value).padStart(2, '0')).join(':');
  const [enabled, setEnabled] = useState(Boolean(schedule.enabled));
  const [time, setTime] = useState(savedTime);
  useEffect(() => { setEnabled(Boolean(schedule.enabled)); setTime(savedTime); }, [schedule.enabled, savedTime]);
  return <form className="evolution-form" onSubmit={(event) => {
    event.preventDefault();
    const [newHour, newMinute] = time.split(':').map(Number);
    if (Number.isInteger(newHour) && Number.isInteger(newMinute)) post('evolutionSchedule', { enabled, hour: newHour, minute: newMinute });
  }}>
    <label className="evolution-check"><input type="checkbox" checked={enabled} onChange={(event) => setEnabled(event.target.checked)} />定期審査を有効にする</label>
    <label>予定時刻<input type="time" value={time} onChange={(event) => setTime(event.target.value)} required /></label>
    <button type="submit" disabled={(enabled && disabled) || !time || (enabled === Boolean(schedule.enabled) && time === savedTime)}>予定を保存</button>
  </form>;
}

function Reflection({ learning, resource, localUsage, disabled }) {
  const { schedule = {}, reviews = [], councils = [] } = learning;
  return <>
    <section className="evolution-card" aria-labelledby="evolution-reflection">
      <div className="evolution-line"><h3 id="evolution-reflection">活動の審査</h3><span className="evolution-meta">{schedule.enabled ? '定期実行' : '手動実行'}</span></div>
      <dl>
        <dt>前回</dt><dd>{date(schedule.lastRunAt)}</dd>
        <dt>次回</dt><dd>{schedule.enabled ? date(schedule.nextAt) : '設定なし'}</dd>
      </dl>
      {schedule.deferReason && <p>延期中 · {schedule.deferReason}</p>}
      <div className="evolution-buttons"><button type="button" disabled={disabled} onClick={() => post('evolutionReflect')}>今すぐ審査</button></div>
      <details><summary>審査の設定</summary><ScheduleForm schedule={schedule} disabled={disabled} /></details>
    </section>
    {localUsage && <section className="evolution-card">
      <h3>起動後のOllama直接接続</h3>
      <p>完了応答 {localUsage.completions}件 · 入力 {localUsage.inputTokens ?? '未取得'} / 出力 {localUsage.outputTokens ?? '未取得'} トークン</p>
      <p>推論 {localUsage.inferenceNanoseconds == null ? '未取得' : (localUsage.inferenceNanoseconds / 1e9).toFixed(2) + ' 秒'} · 外部AIの利用料は集計対象外</p>
    </section>}
    {resource && <section className="evolution-card">
      <h3>Macの資源</h3>
      <dl>
        <dt>CPU</dt><dd>{resource.cpuPercent == null ? '未取得' : `${resource.cpuPercent}%`}</dd>
        <dt>GPU</dt><dd>{resource.gpuPercent == null ? '未取得' : `${resource.gpuPercent}%`}</dd>
        <dt>メモリ</dt><dd>{resource.memoryUsedMB == null ? '未取得' : `${resource.memoryUsedMB} MiB`}</dd>
        <dt>メモリプレッシャー</dt><dd>{resource.memoryPressure ?? '未取得'}</dd>
        <dt>スワップ</dt><dd>{resource.swapMB == null ? '未取得' : `${resource.swapMB} MiB`}</dd>
        <dt>温度状態</dt><dd>{resource.thermal ?? '未取得'}</dd>
      </dl>
    </section>}
    <section className="evolution-card" aria-labelledby="evolution-review-records">
      <h3 id="evolution-review-records">審査の記録</h3>
      {reviews.length === 0 && <p>審査の記録はまだありません。</p>}
      {[...reviews].reverse().slice(0, 12).map((review) => <article className="evolution-record" key={review.id}>
        <h4>{date(review.ranAt)} · {review.trigger === 'scheduled' ? '定期' : '手動'}</h4>
        <p>審査対象 {review.reviewedCount}件 · 審査でのモデル呼び出し {review.modelCalls}回</p>
        {(review.recordedTaskModelCalls != null || review.measuredTaskSeconds != null) && <p className="evolution-meta">
          対象の保存記録　推論 {review.recordedTaskModelCalls ?? '未取得'}回 · 実行時間 {review.measuredTaskSeconds?.toFixed(2) ?? '未取得'}秒
        </p>}
        {review.findings.length === 0 && <p>新しい改善候補はありません。</p>}
        {review.findings.map((finding) => <div key={finding.id} className="evolution-evidence">
          <h4>{finding.title}</h4><p>{finding.detail}</p>
          <p>{finding.suggestion}</p>
          {[...finding.taskIDs, ...finding.feedbackIDs].length > 0 && <details><summary>根拠の記録ID</summary>
            <List values={[...finding.taskIDs, ...finding.feedbackIDs]} />
          </details>}
        </div>)}
        <p className="evolution-meta">{review.limitations}</p>
      </article>)}
    </section>
    <section className="evolution-card" aria-labelledby="evolution-council">
      <h3 id="evolution-council">根本原因の協調分析</h3>
      {councils.length === 0 && <p>同じ失敗の反復に基づく分析はまだありません。</p>}
      {[...councils].reverse().slice(0, 8).map((council) => <article className="evolution-record" key={council.id}>
        <h4>{council.title}</h4>
        <p className="evolution-meta">作業ID {council.taskID} · {date(council.createdAt)}</p>
        <details><summary>過去の試行</summary>
          <List values={council.attempts.map((attempt) => `${date(attempt.date)} · ${attempt.reason}`)} />
        </details>
        {council.assessments.map((judgment, index) => <div key={index} className="evolution-evidence">
          <h4>{judgment.reviewer}</h4><p>{judgment.conclusion}</p><p>{judgment.evidence}</p>
        </div>)}
        <p>{council.disagreement}</p><p>{council.recommendation}</p>
        {council.externalNeeded && <p>外部の確認が必要です。個別の承認を待ちます。</p>}
      </article>)}
    </section>
  </>;
}

function SpectrumForm({ proposal, disabled }) {
  const [label, setLabel] = useState(proposal.inquiry ? '保存研究の観測場の平均' : '');
  const [input, setInput] = useState(proposal.inquiry?.means?.join(', ') ?? '');
  const raw = input.trim() ? input.trim().split(/[\s,、;]+/u) : [];
  const samples = raw.map(Number);
  const valid = samples.length >= 8 && samples.length <= 256 && raw.every((value, index) => /^[-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?$/i.test(value)
    && Number.isFinite(samples[index]) && Math.abs(samples[index]) <= 1000000);
  return <form className="evolution-form" onSubmit={(event) => {
    event.preventDefault();
    if (valid && label.trim()) post('evolutionSpectrum', { id: proposal.id, label: label.trim(), samples });
  }}>
    <label>試験の名前<input required maxLength={180} value={label} onChange={(event) => setLabel(event.target.value)} /></label>
    <label>等間隔の測定値（8〜256点）
      <textarea required rows={3} maxLength={10000} value={input} onChange={(event) => setInput(event.target.value)} placeholder="例　0, 1, 0, -1, 0, 1, 0, -1" />
    </label>
    <button type="submit" disabled={disabled || !valid || !label.trim()}>周期成分を計算</button>
  </form>;
}

function Capabilities({ capability, research, disabled }) {
  const { catalog = [], proposals = [], usages = [] } = capability;
  const [researchID, setResearchID] = useState('');
  return <>
    <section className="evolution-card" aria-labelledby="evolution-capabilities">
      <h3 id="evolution-capabilities">利用できる能力</h3>
      {catalog.map((entry) => <details className="evolution-record" key={entry.id}><summary>{entry.name}</summary>
        <p>{entry.objective}</p><p>入力　{entry.input}</p><p>出力　{entry.output}</p><List values={entry.limits} />
      </details>)}
    </section>
    <section className="evolution-card" aria-labelledby="evolution-capability-proposals">
      <h3 id="evolution-capability-proposals">追加能力の提案</h3>
      {proposals.length === 0 && <form className="evolution-form" onSubmit={(event) => {
        event.preventDefault();
        post('evolutionProposeSpectrum', researchID ? { researchID } : {});
      }}>
        <label>関連する研究
          <select value={researchID} onChange={(event) => setResearchID(event.target.value)}>
            <option value="">保存した式からYURAが選ぶ</option>
            {(research?.projects ?? []).slice().reverse().map((project) => <option value={project.id} key={project.id}>{project.title}</option>)}
          </select>
        </label>
        <button type="submit" disabled={disabled}>周期成分の比較を提案</button>
      </form>}
      {[...proposals].reverse().map((proposal) => <article className="evolution-record" key={proposal.id}>
        <div className="evolution-line"><h4>{proposal.name}</h4><State value={proposal.stage} /><span className="evolution-meta">v{proposal.version}</span></div>
        <p>{proposal.gap}</p><p>{proposal.objective}</p>
        {proposal.inquiry ? <details><summary>再現した実験と測定値（{proposal.inquiry.means.length}点）</summary>
          <p>{research?.projects?.find((p) => p.id === proposal.inquiry.studyID)?.title ?? proposal.inquiry.studyID}</p>
          <p>更新ごとの空間平均　{proposal.inquiry.means.map((v) => v.toPrecision(5)).join('、')}</p>
          <p className="evolution-meta">実行式のSHA-256　{proposal.inquiry.sourceHash}</p>
        </details> : <p>適合する保存研究は未確認です。数値例でのみ検証します。</p>}
        <details><summary>代替手段、必要条件、制約</summary>
          <List values={proposal.alternatives} /><List values={proposal.requirements} /><List values={proposal.limits} />
        </details>
        {proposal.verification && <details><summary>独立検証 · {proposal.verification.passed ? '合格' : '不合格'}</summary>
          <p>{proposal.verification.verifier} · {proposal.verification.elapsedMilliseconds} ms</p>
          <ul className="evolution-points">{proposal.verification.checks.map((check, index) => <li key={index}>{check.name} · {check.details}</li>)}</ul>
        </details>}
        <div className="evolution-buttons">
          {proposal.stage === 'candidate' && <button type="button" disabled={disabled}
            onClick={() => post('evolutionVerifyCapability', { id: proposal.id })}>隔離して検証</button>}
          {proposal.stage === 'awaitingApproval' && <button type="button" disabled={disabled}
            onClick={() => post('evolutionRequestCapability', { id: proposal.id })}>登録を申請</button>}
          {proposal.stage === 'active' && <button type="button"
            onClick={() => post('evolutionDisableCapability', { id: proposal.id })}>無効化</button>}
          {proposal.stage === 'disabled' && <button type="button" disabled={disabled}
            onClick={() => post('evolutionRestoreCapability', { id: proposal.id })}>同じ版を復元候補に戻す</button>}
        </div>
        {proposal.stage === 'active' && <SpectrumForm proposal={proposal} disabled={disabled} />}
        {proposal.history?.length > 0 && <details><summary>版と状態の履歴</summary>
          {proposal.history.map((event, index) => <p key={index}>{date(event.at)} · {event.action} · {event.actor}</p>)}
        </details>}
      </article>)}
    </section>
    {usages.length > 0 && <section className="evolution-card">
      <h3>能力の使用履歴</h3>
      {[...usages].reverse().slice(0, 12).map((use) => <details className="evolution-record" key={use.id}>
        <summary>{use.task} · {date(use.at)}</summary>
        <p>{use.result.sampleCount}点 · {use.elapsedMilliseconds} ms</p>
        {use.result.dominantBins.length === 0 ? <p>周期候補を検出できませんでした。</p>
          : <ul className="evolution-points">{use.result.bins.filter((bin) => use.result.dominantBins.includes(bin.bin)).map((bin) => <li key={bin.bin}>
            周期 {bin.periodSamples.toLocaleString('ja-JP', { maximumFractionDigits: 3 })}サンプル · 振幅 {bin.amplitude.toLocaleString('ja-JP', { maximumFractionDigits: 5 })}
          </li>)}</ul>}
        <p className="evolution-meta">入力のSHA-256　{use.sourceSHA256}</p>
      </details>)}
    </section>}
  </>;
}

function Approval({ gate, disabled, memories }) {
  const tickets = [...(gate.tickets ?? [])].reverse();
  const pending = tickets.filter((ticket) => ticket.status === 'waiting');
  return <section className="evolution-card" aria-labelledby="evolution-approvals">
    <h3 id="evolution-approvals">承認を確認</h3>
    {pending.length === 0 && <p>承認待ちの操作はありません。</p>}
    {pending.map((ticket) => <article className="evolution-record evolution-ticket" key={ticket.id}>
      <div className="evolution-line"><h4>{operations[ticket.operation.kind] ?? ticket.operation.kind}</h4><State value={ticket.status} /></div>
      <p>{ticket.purpose}</p>
      {ticket.operation.kind === 'deleteMemory' && <blockquote className="evolution-text">
        {memories?.find(({ id }) => id === ticket.operation.target)?.text ?? '対象の記憶が変更された可能性があります。'}
      </blockquote>}
      <dl>
        <dt>申請者</dt><dd>{ticket.requestedBy}</dd>
        <dt>操作先</dt><dd>{localTarget[ticket.operation.kind] ?? 'Mac内'}</dd>
        <dt>対象</dt><dd>{ticket.operation.target}</dd>
        <dt>必要な権限</dt><dd>{ticket.permissions?.join('、') || '追加権限なし'}</dd>
        <dt>費用・外部通信</dt><dd>なし</dd>
        <dt>取り消し</dt><dd>{reversal[ticket.operation.kind] ?? '要確認'}</dd>
        <dt>有効期限</dt><dd>{date(ticket.expiresAt)}</dd>
      </dl>
      <details open><summary>承認対象の全文</summary><pre>{ticket.operation.body}</pre></details>
      <div className="evolution-buttons">
        <button type="button" className="primary" disabled={disabled || gate.stopped} onClick={() => post('evolutionApprove', { id: ticket.id })}>macOSで本人確認して承認</button>
        <button type="button" onClick={() => post('evolutionReject', { id: ticket.id })}>却下する</button>
      </div>
    </article>)}
    {tickets.some((ticket) => ticket.status !== 'waiting') && <details><summary>承認履歴</summary>
      {tickets.filter((ticket) => ticket.status !== 'waiting').map((ticket) => <article className="evolution-record" key={ticket.id}>
        <div className="evolution-line"><h4>{ticket.purpose}</h4><State value={ticket.status} /></div>
        <p className="evolution-meta">{date(ticket.resolvedAt ?? ticket.expiresAt)}</p>
      </article>)}
    </details>}
  </section>;
}

function Ledger({ rows, onOpenResearch }) {
  const [filter, setFilter] = useState('');
  const shown = rows
    .filter((row) => !filter || row.source === filter)
    .slice().sort((left, right) => (right.updatedAt ?? 0) - (left.updatedAt ?? 0));
  return <section className="evolution-card" aria-labelledby="evolution-ledger">
    <h3 id="evolution-ledger">作業と検証記録</h3>
    <label className="evolution-filter">種類
      <select value={filter} onChange={(event) => setFilter(event.target.value)}>
        <option value="">すべて</option>
        {Object.entries(sources).map(([key, value]) => <option value={key} key={key}>{value}</option>)}
      </select>
    </label>
    {shown.length === 0 && <p>表示できる作業記録はありません。</p>}
    {shown.slice(0, 80).map((row) => <details className="evolution-record" key={row.id}>
      <summary><span>{row.summary}</span> <State value={row.status} /></summary>
      <p className="evolution-meta">{sources[row.source]} · {date(row.updatedAt)}</p>
      <p className="evolution-text">{row.request}</p>
      <dl>
        <dt>作業ID</dt><dd>{row.id}</dd>
        {row.parentID && <><dt>親作業</dt><dd>{row.parentID}</dd></>}
        <dt>依頼者・担当</dt><dd>{row.requester} → {row.assignee}</dd>
        <dt>承認</dt><dd>{approvalLabels[row.approval] ?? row.approval}</dd>
        <dt>開始</dt><dd>{date(row.createdAt)}</dd>
        {row.dueAt != null && <><dt>期限</dt><dd>{date(row.dueAt)}</dd></>}
        {row.next && <><dt>次の行動</dt><dd>{row.next}</dd></>}
        {row.model && <><dt>モデル</dt><dd>{row.model}</dd></>}
        {row.modelCalls != null && <><dt>モデル呼び出し</dt><dd>{row.modelCalls}回</dd></>}
        {row.durationSeconds != null && <><dt>実行時間</dt><dd>{row.durationSeconds.toFixed(2)}秒</dd></>}
        {row.dependencies?.length > 0 && <><dt>先行作業</dt><dd>{row.dependencies.join('、')}</dd></>}
      </dl>
      {row.issue && <p>{row.issue}</p>}
      {row.evidence?.length > 0 && <ul className="evolution-points">{row.evidence.map((item, index) => <li key={index}>
        {evidenceLabels[item.kind] ?? item.kind} · {item.summary}
        <div className="evolution-meta">{item.reference}{item.sha256 && ` · SHA-256 ${item.sha256}`}</div>
      </li>)}</ul>}
      {row.researchID && <button type="button" onClick={() => onOpenResearch(row.researchID)}>研究室で開く</button>}
    </details>)}
  </section>;
}

export function EvolutionWorkspace({ evolution, research, memories, requestedTicket, onOpenResearch }) {
  const [tab, setTab] = useState(requestedTicket ? 'gate' : 'learning');
  useEffect(() => { if (requestedTicket) setTab('gate'); }, [requestedTicket]);
  if (!evolution) return <section className="view evolution-viewport" aria-label="Evolution"><p>Evolutionの記録を読み込んでいます。</p></section>;
  const { learning = {}, capability = {}, gate = {}, feedbackChoices = [], workChoices = [], rows = [], notice, activity } = evolution;
  const disabled = Boolean(gate.stopped || activity);
  const waitingCount = (gate.tickets ?? []).filter((ticket) => ticket.status === 'waiting').length;
  return <div className="view evolution-viewport" tabIndex={0} role="region" aria-label="Evolutionのスクロール領域">
    <section className="evolution-workspace">
      <header className="evolution-header">
        <h2>Evolution</h2>
        <div className="evolution-buttons">
          <button type="button" onClick={() => post('evolutionRefresh')}>更新</button>
          <button type="button" className={gate.stopped ? '' : 'evolution-stop'}
            onClick={() => post('evolutionStop', { stopped: !gate.stopped })}>{gate.stopped ? '緊急停止を解除' : 'YURAを緊急停止'}</button>
        </div>
      </header>
      <nav className="evolution-tabs" aria-label="Evolutionの表示切り替え">
        {Object.entries(tabs).map(([key, title]) => <button type="button" aria-pressed={tab === key} key={key}
          onClick={() => setTab(key)}>{title}{key === 'gate' && waitingCount > 0 ? `（${waitingCount}）` : ''}</button>)}
      </nav>
      {(notice || learning.notice || gate.stopped || activity) && <p className="evolution-notice" role="status">
        {notice || learning.notice || activity || '緊急停止中'}
      </p>}
      {tab === 'learning' && <Learning learning={learning} feedbackChoices={feedbackChoices} workChoices={workChoices} disabled={disabled} />}
      {tab === 'reflection' && <Reflection learning={learning} resource={research?.resource} localUsage={evolution.localUsage} disabled={disabled} />}
      {tab === 'capability' && <Capabilities capability={capability} research={research} disabled={disabled} />}
      {tab === 'gate' && <Approval gate={gate} memories={memories} disabled={disabled} />}
      {tab === 'ledger' && <Ledger rows={rows} onOpenResearch={onOpenResearch} />}
    </section>
  </div>;
}
