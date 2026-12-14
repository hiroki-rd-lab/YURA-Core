import { useSyncExternalStore } from 'react';

const handler = window.webkit?.messageHandlers?.yura;
const listeners = new Set();
let state = {
  connection: handler ? 'checking' : 'unavailable',
  connectionMessage: handler ? '' : 'Connect engines inside the YURA Core desktop app.',
  startup: 'unavailable',
  startupMessage: '',
  personality: '',
  transferredCoreActive: false,
  memories: [],
  memoryDrafts: [],
  tasks: [],
  engines: [],
  preferences: { engine: 'auto', models: {}, autoExternal: false },
  routes: null,
  activeTaskId: null,
  notice: '',
  petState: 'idle',
  exportLocation: null,
  submissionReceipt: null,
  pendingApproval: null,
  transferPreview: null,
  contextPreview: null,
  inspectableContextIds: [],
  summary: '',
  selfModel: null,
  actionJobs: [],
  actionTools: [],
  actionRoot: '',
  actionNotice: '',
  collective: null,
  evolution: null,
  voice: { inputStatus: 'idle', transcript: '', transcriptRevision: 0, notice: null, speaking: false, voices: [], supportsOnDeviceJapanese: false },
  voiceSettings: { enabled: false, voiceID: null, rate: 1 },
  voiceFocusRevision: 0,
};

function subscribe(listener) {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

function snapshot() {
  return state;
}

window.yuraUpdate = (next) => {
  state = {
    ...state, activeTaskId: null, exportLocation: null, pendingApproval: null, transferPreview: null,
    contextPreview: null, inspectableContextIds: [], summary: '', selfModel: null, ...next,
  };
  for (const listener of listeners) listener();
};

export function useYuraState() {
  return useSyncExternalStore(subscribe, snapshot);
}

export function post(action, payload = {}) {
  if (!handler) return false;
  handler.postMessage({ action, ...payload });
  return true;
}
