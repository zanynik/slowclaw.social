// Runs before the page is drawn: someone who is signed in, or on the phone's local view, never sees the front page flash by.
(() => {
  let signedIn = false;
  try { signedIn = !!localStorage.getItem('slowclaw.session.v2'); } catch {}
  document.documentElement.classList.toggle('in-app', window.SLOWCLAW_MODE === 'local' || signedIn || /^#\/?[^/]/.test(location.hash));
})();
