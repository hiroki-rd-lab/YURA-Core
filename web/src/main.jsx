import { useEffect, useRef, useState } from 'react';
import { createRoot } from 'react-dom/client';
import { ActionBoard } from './actions';
import { post, useYuraState } from './bridge';
import { submitComposerOnEnter } from './chat-composer';
import { CollectiveWorkspace } from './collective';
import { EngineSettings, engineTitle, modelTitle, routeInfo } from './engines';
import { EvolutionWorkspace } from './evolution';
import { useLanguage } from './i18n';
import { ApprovalMemoryChoices, MemoryInspector } from './memory-inspector';
import { Memories, suggestedNote } from './memories';
import { ResearchLab } from './research-lab';
import { SelfModelCard } from './self-model';
import { Transcript } from './transcript';
import { ContextPreview, IdentityTransfer } from './transfer';
import { VoiceActivity, VoiceInput, VoiceSettings } from './voice';
import './style.css';

const noExternalContext = { includeHistory: false, includeMemory: false };

function Pet({ state }) {
  return (
    <div className={`pet-stage ${state}`} aria-hidden="true">
      <span className="pet-orbit orbit-outer" />
      <span className="pet-orbit orbit-inner" />
      <span className="pet-spark spark-one" />
      <span className="pet-spark spark-two" />
      <span className="pet-spark spark-three" />
      <div className="pet">
        <div className="pet-dome" />
        <div className="pet-core" />
        <div className="pet-tendril tendril-left" />
        <div className="pet-tendril tendril-mid-left" />
        <div className="pet-tendril tendril-mid-right" />
        <div className="pet-tendril tendril-right" />
      </div>
    </div>
  );
}

function Composer({ state, kind, route, drafts, setDrafts, input, onMakeAction, reviewedRevision, setReviewedRevision, copy }) {
  const [includePersonality, setIncludePersonality] = useState(true);
  const [localContext, setLocalContext] = useState({ includeHistory: true, includeMemory: true });
  const [externalContext, setExternalContext] = useState({ key: null, ...noExternalContext });
  const [awaitingReceipt, setAwaitingReceipt] = useState(false);
  const pending = useRef(null);
  const draft = drafts[kind];
  const externalKey = route.external ? `${kind}:${route.id}:${route.model}` : null;
  const localCore = state.transferredCoreActive && !route.external;
  let context = localContext;
  if (route.external) context = externalContext.key === externalKey ? externalContext : noExternalContext;
  const canSend = route.status === 'ready' && draft.trim().length > 0 && !awaitingReceipt && !state.pendingApproval && !state.evolution?.gate?.stopped;
  useEffect(() => {
    setExternalContext((current) => current.key === externalKey ? current : { key: externalKey, ...noExternalContext });
  }, [externalKey]);
  useEffect(() => {
    const receipt = state.submissionReceipt;
    const submission = pending.current;
    if (!submission || receipt?.id !== submission.id) return;
    pending.current = null;
    setAwaitingReceipt(false);
    if (receipt.accepted) {
      setDrafts((current) => current[submission.kind] === submission.draft ? { ...current, [submission.kind]: '' } : current);
      if (submission.externalKey) {
        setExternalContext((current) => current.key === submission.externalKey ? { key: current.key, ...noExternalContext } : current);
      }
    }
  }, [state.submissionReceipt, setDrafts]);

  function updateContext(field, checked) {
    if (route.external) setExternalContext({ ...context, key: externalKey, [field]: checked });
    else setLocalContext((current) => ({ ...current, [field]: checked }));
  }

  return (
    <form
      className="composer"
      onSubmit={(event) => {
        event.preventDefault();
        if (!canSend || pending.current) return;
        const submissionId = crypto.randomUUID();
        pending.current = { id: submissionId, draft, kind, externalKey };
        const { includeHistory, includeMemory } = context;
        if (post('send', { submissionId, prompt: draft.trim(), kind, includePersonality, includeHistory, includeMemory })) {
          setAwaitingReceipt(true);
        } else {
          pending.current = null;
        }
      }}
    >
      <label className="visually-hidden" htmlFor="prompt">{copy.composerPlaceholder[kind]}</label>
      <textarea
        id="prompt"
        ref={input}
        rows={2}
        maxLength={16000}
        placeholder={copy.composerPlaceholder[kind]}
        value={draft}
        onChange={(event) => {
          const value = event.target.value;
          setDrafts((current) => ({ ...current, [kind]: value }));
        }}
        onKeyDown={(event) => submitComposerOnEnter(event, canSend && !pending.current)}
      />
      {kind === 'chat' && (
        <VoiceInput voice={state.voice} reviewedRevision={reviewedRevision} setReviewedRevision={setReviewedRevision} draft={draft}
          onUse={(text) => {
            setDrafts((current) => ({ ...current, chat: current.chat ? `${current.chat}\n${text}` : text }));
            input.current?.focus();
          }} />
      )}
      <fieldset className="send-options">
        <legend>{copy.sendOptions}</legend>
        <div className="option-grid">
          {localCore ? <span>{copy.coreActive}</span> : (
            <label><input type="checkbox" checked={includePersonality} onChange={(event) => setIncludePersonality(event.target.checked)} /> {copy.includePersonality}</label>
          )}
          <label><input type="checkbox" checked={context.includeHistory} onChange={(event) => updateContext('includeHistory', event.target.checked)} /> {copy.includeHistory}</label>
          <label><input type="checkbox" checked={context.includeMemory} onChange={(event) => updateContext('includeMemory', event.target.checked)} /> {copy.includeMemory}</label>
        </div>
        {route.status === 'ready' && (
          <p className="composer-route">
            {route.title}{route.model && ` · ${route.model}`}{route.external && copy.externalBadge}
          </p>
        )}
      </fieldset>
      <div className="composer-actions">
        <div className="composer-alternatives">
          <span className="shortcut">{copy.shiftEnter}</span>
          {kind === 'chat' && <button type="button" className="text-button" disabled={!draft.trim() || awaitingReceipt}
            onClick={() => onMakeAction(draft)}>{copy.makeAction}</button>}
        </div>
        <button className="primary" type="submit" disabled={!canSend}>{route.external ? copy.reviewExternalSend : copy.sendLabel[kind]} <span aria-hidden="true">↑</span></button>
      </div>
    </form>
  );
}

function Conversation({ state, kind, visible, onSettings, onSuggest, onLibrary, drafts, setDrafts, input, onMakeAction, reviewedRevision, setReviewedRevision, copy, lang }) {
  const entries = state.tasks.filter((task) => (task.kind || 'chat') === kind);
  const route = routeInfo(state, kind, copy);
  return (
    <div className="conversation">
      {kind === 'memory' && (
        <div className="memory-conversation-header">
          <h2>{copy.memoryOrganizeTitle}</h2>
          <button type="button" className="text-button" onClick={onLibrary}>{copy.backToMemories}</button>
        </div>
      )}
      <div className={entries.length ? 'scene scene-compact' : 'scene'}>
        <Pet state={state.petState} />
        <p className="pet-state" role="status">{copy.petLabels[state.petState] || copy.petLabels.idle}</p>
      </div>
      {route.status === 'unavailable' && (
        <div className="chat-notice">
          <span>{state.connection === 'unavailable' && state.connectionMessage ? state.connectionMessage : copy.noEngineAvailable}</span>
          <button type="button" className="text-button" onClick={onSettings}>{copy.connectionSettings}</button>
        </div>
      )}
      <Transcript
        tasks={entries}
        engines={state.engines}
        kind={kind}
        visible={visible}
        inspectableContextIds={state.inspectableContextIds}
        copy={copy}
        lang={lang}
        onInspectContext={(id) => post('inspectContext', { id })}
        onSuggest={onSuggest}
        onCancel={(id) => post('cancel', { id })}
        onSpeak={state.voice.voices.length && !state.voice.speaking && ['idle', 'unavailable'].includes(state.voice.inputStatus)
          ? (id) => post('speakTask', { id }) : null}
        onRetry={(task) => {
          setDrafts((current) => ({ ...current, [kind]: task.prompt }));
          input.current?.focus();
        }}
      />
      {state.notice && <div className="chat-notice" role="status">{state.notice}</div>}
      <Composer state={state} kind={kind} route={route} drafts={drafts} setDrafts={setDrafts} input={input}
        onMakeAction={onMakeAction} reviewedRevision={reviewedRevision} setReviewedRevision={setReviewedRevision} copy={copy} />
    </div>
  );
}

function Settings({ state, lang, setLang, copy }) {
  const [personality, setPersonality] = useState(state.personality);
  useEffect(() => { setPersonality(state.personality); }, [state.personality]);
  const startupEnabled = state.startup === 'enabled';

  return (
    <div className="settings" aria-label={copy.settingsAria}>
      {state.notice && <p className="settings-notice" role="status">{state.notice}</p>}
      <section className="settings-card" aria-labelledby="language-title">
        <h2 id="language-title">{copy.languageTitle}</h2>
        <div className="data-actions">
          <button type="button" aria-pressed={lang === 'en'} onClick={() => setLang('en')}>English</button>
          <button type="button" aria-pressed={lang === 'ja'} onClick={() => setLang('ja')}>日本語</button>
        </div>
      </section>
      {state.selfModel && <SelfModelCard status={state.selfModel} engines={state.engines} copy={copy} />}
      <EngineSettings engines={state.engines} preferences={state.preferences} activeTaskId={state.activeTaskId} copy={copy} />
      <VoiceSettings voice={state.voice} current={state.voiceSettings} />
      <section className="settings-card" aria-labelledby="startup-title">
        <h2 id="startup-title">{copy.startupTitle}</h2>
        {state.startupMessage && <p>{state.startupMessage}</p>}
        <button type="button" disabled={state.startup === 'unavailable'} aria-pressed={startupEnabled} onClick={() => post('setStartup', { enabled: !startupEnabled })}>
          {startupEnabled ? copy.startupOff : copy.startupOn}
        </button>
      </section>
      <section className="settings-card" aria-labelledby="personality-title">
        <h2 id="personality-title">{copy.personalityTitle}</h2>
        <form onSubmit={(event) => { event.preventDefault(); post('savePersonality', { text: personality }); }}>
          <label className="visually-hidden" htmlFor="personality">{copy.personalityLabel}</label>
          <textarea id="personality" rows={5} maxLength={10000} value={personality} onChange={(event) => setPersonality(event.target.value)} />
          <button type="submit" disabled={personality === state.personality || state.evolution?.gate?.stopped}>{copy.requestPersonalitySave}</button>
        </form>
      </section>
      <section className="settings-card" aria-labelledby="data-title">
        <h2 id="data-title">{copy.localDataTitle}</h2>
        <p>{copy.localDataDesc}</p>
        <div className="data-actions">
          <button type="button" onClick={() => post('exportData')}>{copy.exportJson}</button>
          <button type="button" onClick={() => post('importData')}>{copy.importData}</button>
          <button type="button" onClick={() => post('openDataFolder')}>{copy.openDataFolder}</button>
        </div>
        {state.exportLocation && <p className="export-location">{copy.exportLocation}<br />{state.exportLocation}</p>}
        {state.summary && <details className="local-summary"><summary>{copy.localSummary}</summary><p>{state.summary}</p></details>}
      </section>
    </div>
  );
}

function ExternalApproval({ approval, engines, notice, copy }) {
  const dialog = useRef(null);
  const cancel = useRef(null);
  const [deciding, setDeciding] = useState(null);
  const confirmedIds = new Set((approval.selectedMemoryIds ?? []).map((id) => id.toLowerCase()));
  const [selectedIds, setSelectedIds] = useState(confirmedIds);
  const changed = confirmedIds.size !== selectedIds.size || [...selectedIds].some((id) => !confirmedIds.has(id));
  const blocked = deciding?.notice === notice;
  useEffect(() => {
    dialog.current.showModal();
    cancel.current?.focus();
  }, []);

  function decide(action, payload = {}) {
    if (!blocked && post(action, { id: approval.id, ...payload })) setDeciding({ notice });
  }

  function choose(id, allowed) {
    setSelectedIds((current) => {
      const next = new Set(current);
      if (allowed) next.add(id);
      else next.delete(id);
      return next;
    });
  }

  return (
    <dialog ref={dialog} className="approval-dialog" aria-labelledby="approval-title" onCancel={(event) => {
      event.preventDefault();
      decide('rejectSend');
    }}>
      <div className="approval-body">
        <h2 id="approval-title">{copy.externalApprovalTitle}</h2>
        <dl className="approval-destination">
          <dt>{copy.destination}</dt><dd>{engineTitle(engines, approval.engine, copy)}</dd>
          <dt>{copy.model}</dt><dd>{modelTitle(engines, approval.engine, approval.model)}</dd>
        </dl>
        <ApprovalMemoryChoices choices={approval.memoryChoices} selectedIds={selectedIds} onChange={choose} disabled={blocked} />
        {changed && <div className="approval-actions approval-update">
          <button type="button" disabled={blocked} onClick={() => decide('updateApprovalMemories', { memoryIds: [...selectedIds] })}>{copy.updatePayload}</button>
        </div>}
        <MemoryInspector trace={approval.memoryTrace} />
        <p role="status">{changed ? copy.payloadPendingUpdate : copy.payloadReady}</p>
        {notice && <p className="settings-notice" role="status">{notice}</p>}
        <pre className="approval-payload" tabIndex={0}>{approval.payload}</pre>
        <div className="approval-actions">
          <button type="button" ref={cancel} disabled={blocked} onClick={() => decide('rejectSend')}>{copy.cancel}</button>
          <button className="primary" type="button" disabled={blocked || changed} onClick={() => decide('confirmSend')}>{copy.confirmExternalSend}</button>
        </div>
      </div>
    </dialog>
  );
}

function App() {
  const state = useYuraState();
  const [lang, setLang, copy] = useLanguage();
  const [view, setView] = useState('chat');
  const [lastConversation, setLastConversation] = useState('chat');
  const [memoryOrganizing, setMemoryOrganizing] = useState(false);
  const [drafts, setDrafts] = useState({ chat: '', task: '', memory: '' });
  const [memoryDraft, setMemoryDraft] = useState(null);
  const [actionView, setActionView] = useState(true);
  const [actionGoal, setActionGoal] = useState('');
  const [reviewedRevision, setReviewedRevision] = useState(0);
  const [focusedResearchID, setFocusedResearchID] = useState(null);
  const [requestedEvolutionTicket, setRequestedEvolutionTicket] = useState(null);
  const seenEvolutionTickets = useRef(null);
  const input = useRef(null);
  const actionInput = useRef(null);
  const labScroll = useRef(null);
  useEffect(() => { post('ready'); }, []);
  useEffect(() => {
    if (!state.voiceFocusRevision) return;
    setView('chat');
    setLastConversation('chat');
  }, [state.voiceFocusRevision]);
  useEffect(() => {
    if (state.researchFocus) setView('lab');
  }, [state.researchFocus]);
  const evolutionOpen = view === 'evolution';
  useEffect(() => { post('evolutionView', { open: evolutionOpen }); }, [evolutionOpen]);
  const evolutionTickets = state.evolution?.gate?.tickets;
  useEffect(() => {
    if (!evolutionTickets) return;
    const waiting = evolutionTickets.filter((ticket) => ticket.status === 'waiting');
    const current = new Set(waiting.map((ticket) => ticket.id));
    const fresh = seenEvolutionTickets.current ? waiting.find((ticket) => !seenEvolutionTickets.current.has(ticket.id)) : null;
    seenEvolutionTickets.current = current;
    if (fresh) {
      setRequestedEvolutionTicket(fresh.id);
      setView('evolution');
    }
  }, [evolutionTickets]);
  const organizing = view === 'memory' && memoryOrganizing;
  const showingConversation = view === 'chat' || (view === 'task' && !actionView) || organizing;
  const route = routeInfo(state, view === 'memory' ? 'memory' : lastConversation, copy);
  const pendingMemoryCount = state.memoryDrafts.length;
  const pendingActionCount = state.actionJobs.filter(({ status }) => status === 'awaitingApproval').length;
  const pendingEvolutionCount = evolutionTickets?.filter(({ status }) => status === 'waiting').length ?? 0;
  function selectView(next, researchID = null) {
    if (next === 'chat' || next === 'task') setLastConversation(next);
    if (next === 'task') setActionView(true);
    if (next === 'memory') setMemoryOrganizing(false);
    if (next === 'lab') {
      setFocusedResearchID(researchID);
      post('researchOpened');
      if (view === 'lab') labScroll.current?.scrollTo({ top: 0 });
    }
    setView(next);
  }

  return (
    <main className="app">
      <header className="header">
        <div className="brand">
          <span className="brand-mark" aria-hidden="true" />
          <div>
            <h1>{copy.appName}</h1>
            <span className={`connection ${route.status}`} title={route.model || state.connectionMessage}>{route.title} {copy.connectionLabels[route.status]}</span>
          </div>
        </div>
        <div className="header-controls">
          <nav className="views" aria-label="Navigation">
            {Object.entries(copy.modes).map(([kind, label]) => (
              <button key={kind} type="button" aria-pressed={view === kind} onClick={() => selectView(kind)}>
                {label}
                {kind === 'memory' && pendingMemoryCount > 0 && (
                  <span className="memory-pending-count" aria-hidden="true">{pendingMemoryCount}</span>
                )}
                {kind === 'task' && pendingActionCount > 0 && (
                  <span className="memory-pending-count" aria-hidden="true">{pendingActionCount}</span>
                )}
                {kind === 'evolution' && pendingEvolutionCount > 0 && (
                  <span className="memory-pending-count" aria-hidden="true">{pendingEvolutionCount}</span>
                )}
              </button>
            ))}
          </nav>
          <button type="button" className="lang-toggle" onClick={() => setLang(lang === 'en' ? 'ja' : 'en')} aria-label="Switch language">
            {lang === 'en' ? '日本語' : 'EN'}
          </button>
        </div>
      </header>
      <VoiceActivity voice={state.voice} visibleInChat={view === 'chat'} />
      {view === 'task' && (
        <nav className="action-tabs" aria-label="Task tabs">
          <button type="button" aria-pressed={actionView} onClick={() => setActionView(true)}>{copy.actionTabExecute}</button>
          <button type="button" aria-pressed={!actionView} onClick={() => setActionView(false)}>{copy.actionTabHistory}</button>
        </nav>
      )}
      <div hidden={view !== 'task' || !actionView} className="view">
        <ActionBoard state={state} goal={actionGoal} setGoal={setActionGoal} input={actionInput} />
      </div>
      <div hidden={!showingConversation} className="view">
        <Conversation
          state={state}
          kind={organizing ? 'memory' : lastConversation}
          visible={showingConversation}
          onSettings={() => selectView('settings')}
          onSuggest={(task) => { setMemoryDraft(suggestedNote(task)); selectView('memory'); }}
          onLibrary={() => setMemoryOrganizing(false)}
          drafts={drafts}
          setDrafts={setDrafts}
          input={input}
          onMakeAction={(goal) => {
            setActionGoal(goal);
            selectView('task');
            requestAnimationFrame(() => actionInput.current?.focus());
          }}
          reviewedRevision={reviewedRevision}
          setReviewedRevision={setReviewedRevision}
          copy={copy}
          lang={lang}
        />
      </div>
      {view === 'memory' && !organizing && <Memories state={state} editing={memoryDraft} setEditing={setMemoryDraft} onOrganize={() => setMemoryOrganizing(true)} />}
      {view === 'lab' && (
        <div className="view lab-viewport" ref={labScroll} tabIndex={0} role="region">
          <ResearchLab lab={state.research} engines={state.engines} focusedResearchID={focusedResearchID} />
        </div>
      )}
      {view === 'collective' && <CollectiveWorkspace state={state} onOpenResearch={(id) => selectView('lab', id)} />}
      {view === 'evolution' && <EvolutionWorkspace evolution={state.evolution} research={state.research} memories={state.memories}
        requestedTicket={requestedEvolutionTicket} onOpenResearch={(id) => selectView('lab', id)} />}
      {view === 'settings' && <Settings state={state} lang={lang} setLang={setLang} copy={copy} />}
      {state.pendingApproval && <ExternalApproval key={state.pendingApproval.id} approval={state.pendingApproval} engines={state.engines} notice={state.notice} copy={copy} />}
      {!state.pendingApproval && state.transferPreview && (
        <IdentityTransfer key={state.transferPreview.id} preview={state.transferPreview} personality={state.personality} notice={state.notice} />
      )}
      {!state.pendingApproval && !state.transferPreview && state.contextPreview && (
        <ContextPreview key={state.contextPreview.id} preview={state.contextPreview} engines={state.engines}
          completed={state.tasks.find((task) => task.id === state.contextPreview.id)?.status === 'completed'} />
      )}
    </main>
  );
}

createRoot(document.getElementById('root')).render(<App />);
