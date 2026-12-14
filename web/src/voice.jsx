import { useEffect, useState } from 'react';
import { post } from './bridge';
import { useI18n } from './i18n';

const composerLimit = 16000;

export function VoiceActivity({ voice, visibleInChat }) {
  const { copy } = useI18n();
  const v = copy.voice;
  const label = v.inputStatus[voice.inputStatus];
  if (!label && !voice.speaking) return null;
  return (
    <div className="voice-activity" role="status">
      <span>{label || v.speaking}</span>
      {voice.speaking && <button type="button" className="text-button" onClick={() => post('stopSpeaking')}>{v.stopSpeaking}</button>}
      {label && !visibleInChat && (
        <>
          {voice.inputStatus === 'recording' && <button type="button" className="text-button" onClick={() => post('stopVoice')}>{v.stopVoice}</button>}
          <button type="button" className="text-button" onClick={() => post('cancelVoice')}>{v.cancelVoice}</button>
        </>
      )}
    </div>
  );
}

export function VoiceInput({ voice, reviewedRevision, setReviewedRevision, draft, onUse }) {
  const { copy } = useI18n();
  const v = copy.voice;
  const label = v.inputStatus[voice.inputStatus];
  const transcript = !label && voice.transcriptRevision !== reviewedRevision ? voice.transcript : '';
  const wouldExceedLimit = draft.length + transcript.length + (draft ? 1 : 0) > composerLimit;
  return (
    <div className="voice-input">
      <div className="voice-controls">
        {voice.inputStatus === 'recording' && (
          <button type="button" className="action-button microphone-active" onClick={() => post('stopVoice')}>{v.stopVoice}</button>
        )}
        {label ? (
          <button type="button" className="text-button" onClick={() => post('cancelVoice')}>{v.cancelVoice}</button>
        ) : (
          <button type="button" className="action-button voice-start" disabled={!voice.supportsOnDeviceJapanese}
            onClick={() => post('startVoice')}>
            <svg className="microphone-icon" viewBox="0 0 16 16" aria-hidden="true">
              <rect x="6" y="2" width="4" height="8" rx="2" />
              <path d="M4 7v1a4 4 0 0 0 8 0V7M8 12v2" />
            </svg>
            {v.startVoice}
          </button>
        )}
        <span className="voice-hint">{voice.supportsOnDeviceJapanese ? v.hintOn : v.hintOff}</span>
      </div>
      {voice.notice && <p className="voice-hint" role="status">{voice.notice}</p>}
      {label && voice.transcript && <p className="voice-transcript">{voice.transcript}</p>}
      {transcript && (
        <section className="voice-review" aria-label={v.startVoice}>
          <p className="voice-hint">{v.reviewHint}</p>
          <p className="voice-transcript">{transcript}</p>
          {wouldExceedLimit && <p className="voice-hint">{v.tooLongHint}</p>}
          <div className="voice-controls">
            <button type="button" className="action-button" disabled={wouldExceedLimit} onClick={() => {
              setReviewedRevision(voice.transcriptRevision);
              onUse(transcript);
            }}>{v.addToInput}</button>
            <button type="button" className="text-button" onClick={() => setReviewedRevision(voice.transcriptRevision)}>{v.discard}</button>
          </div>
        </section>
      )}
    </div>
  );
}

export function VoiceSettings({ voice, current }) {
  const { copy } = useI18n();
  const v = copy.voice;
  const [value, setValue] = useState(current);
  useEffect(() => { setValue(current); }, [current.enabled, current.voiceID, current.rate]);
  const changed = value.enabled !== current.enabled || (value.voiceID || '') !== (current.voiceID || '') || value.rate !== current.rate;
  const voices = voice.voices.filter(({ language }) => language.startsWith('ja') || language.startsWith('en'));
  return (
    <section className="settings-card" aria-labelledby="voice-settings-title">
      <h2 id="voice-settings-title">{v.settingsTitle}</h2>
      <p>{voice.supportsOnDeviceJapanese ? v.settingsHintOn : v.settingsHintOff}</p>
      <form onSubmit={(event) => {
        event.preventDefault();
        if (changed) post('saveVoice', { enabled: value.enabled, voiceID: value.voiceID || '', rate: value.rate });
      }}>
        <label className="checkbox-option">
          <input type="checkbox" checked={value.enabled} onChange={(event) => setValue({ ...value, enabled: event.target.checked })} />
          {v.autoSpeak}
        </label>
        <label className="setting-field">
          {v.voiceSelect}
          <select value={value.voiceID || ''} onChange={(event) => setValue({ ...value, voiceID: event.target.value || null })}>
            <option value="">{v.defaultVoice}</option>
            {value.voiceID && !voices.some(({ id }) => id === value.voiceID) &&
              <option value={value.voiceID}>{v.priorVoice}</option>}
            {voices.map(({ id, name, language }) => <option key={id} value={id}>{name} ({language})</option>)}
          </select>
        </label>
        <label className="setting-field">
          {v.rateLabel(value.rate.toFixed(1))}
          <input type="range" min="0.5" max="1.5" step="0.1" value={value.rate} onChange={(event) => setValue({ ...value, rate: Number(event.target.value) })} />
        </label>
        <button type="submit" disabled={!changed}>{v.saveVoice}</button>
      </form>
      {!voices.length && <p>{v.noVoices}</p>}
      {voice.notice && <p role="status">{voice.notice}</p>}
    </section>
  );
}
