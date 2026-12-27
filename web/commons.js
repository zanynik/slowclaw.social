// The controls of a slideshow, videos in finds, and the report form at the bottom of a piece in the commons. Everything else on those pages is plain HTML.
document.querySelectorAll('.strip').forEach(strip => slideControls(strip));
// A video plays in its card after a tap; until then only its still is loaded. One plays at a time.
let stopVideo = () => {};
document.querySelectorAll('.still[data-video]').forEach(still => still.addEventListener('click', e => {
  if (e.metaKey || e.ctrlKey || e.shiftKey) return;
  e.preventDefault();
  stopVideo();
  const player = Object.assign(document.createElement('iframe'), {
    title: still.getAttribute('aria-label').replace(/^Play /, ''), allow: 'autoplay; encrypted-media; picture-in-picture; fullscreen', allowFullscreen: true,
    // YouTube refuses to play for a page that does not say who it is.
    referrerPolicy: 'strict-origin-when-cross-origin',
    src: `https://www.youtube-nocookie.com/embed/${still.dataset.video}?autoplay=1&playsinline=1&rel=0&start=${still.dataset.start}`,
  });
  stopVideo = () => player.replaceWith(still);
  still.replaceWith(player);
}));
const form = document.querySelector('.report');
form?.querySelector('button').addEventListener('click', async e => {
  const button = e.currentTarget, status = form.querySelector('[role=status]');
  button.disabled = true;
  try {
    const res = await fetch('https://docmtelcjyvfyjlujibb.supabase.co/rest/v1/rpc/commons_report', {
      method: 'POST',
      headers: { apikey: 'sb_publishable_w9ZdQLfwKjo56BDs24ziag_tt2_X_Z3', 'Content-Type': 'application/json' },
      body: JSON.stringify({ p_piece: document.querySelector('[data-piece]').dataset.piece, p_reason: form.querySelector('select').value, p_note: form.querySelector('textarea').value }),
    });
    if (!res.ok) throw new Error();
    status.textContent = 'Thank you. It will be reviewed.';
  } catch {
    status.textContent = 'That did not go through. Please try again.';
    button.disabled = false;
  }
});
