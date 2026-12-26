// Pictures that people swipe through, in the Feed and on the public pages: adds the count, dots and arrows to a strip.
// Without this script the strip can still be scrolled.
globalThis.slideControls = (strip, start = 0, onturn = () => {}) => {
  const count = strip.children.length, make = (tag, name, text = '') => Object.assign(document.createElement(tag), { className: name, textContent: text });
  const box = make('div', 'slides'), number = make('span', 'slide-count'), dots = make('div', 'dots');
  const back = make('button', 'slide-back', '‹'), on = make('button', 'slide-on', '›');
  let now = -1;
  const show = i => {
    if (i === now) return;
    now = i;
    number.textContent = `${i + 1}/${count}`;
    [...dots.children].forEach((d, k) => d.classList.toggle('on', k === i));
    back.hidden = i === 0; on.hidden = i === count - 1;
    onturn(i);
  };
  const turn = by => strip.scrollTo({ left: (now + by) * strip.clientWidth, behavior: 'smooth' });
  for (let i = 0; i < count; i++) dots.append(make('span', ''));
  for (const b of [back, on]) b.type = 'button';
  back.setAttribute('aria-label', 'Previous slide'); on.setAttribute('aria-label', 'Next slide');
  dots.setAttribute('aria-hidden', 'true'); number.setAttribute('aria-hidden', 'true');
  back.addEventListener('click', () => turn(-1)); on.addEventListener('click', () => turn(1));
  strip.addEventListener('scroll', () => { if (strip.clientWidth) show(Math.min(count - 1, Math.max(0, Math.round(strip.scrollLeft / strip.clientWidth)))); }, { passive: true });
  strip.replaceWith(box);
  box.append(strip, number, back, on, dots);
  const first = Math.min(start, count - 1);
  show(first);
  // It has a width only once it is on the page.
  if (first) requestAnimationFrame(() => strip.scrollTo({ left: first * strip.clientWidth, behavior: 'instant' }));
  return box;
};
