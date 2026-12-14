// Adapted from OpenDots src/client/chat-composer.ts, MIT, Copyright (c) Atai Barkai.
export function shouldSubmitComposerOnKeyDown(event) {
  return (
    event.key === 'Enter' &&
    !event.shiftKey &&
    !event.nativeEvent.isComposing &&
    event.nativeEvent.keyCode !== 229
  );
}

export function submitComposerOnEnter(event, canSubmit) {
  if (!shouldSubmitComposerOnKeyDown(event)) return;
  event.preventDefault();
  if (canSubmit) event.currentTarget.form?.requestSubmit();
}
