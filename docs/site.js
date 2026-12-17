const root = document.documentElement;
const theme = document.querySelector('.theme-toggle');
function syncTheme() {
  theme.setAttribute('aria-pressed', String(root.dataset.theme === 'light'));
}
syncTheme();
theme.onclick = () => {
  root.dataset.theme = root.dataset.theme === 'light' ? 'dark' : 'light';
  syncTheme();
  try { localStorage.setItem('orra-theme', root.dataset.theme); } catch {}
};

const header = document.querySelector('.site-header');
function updateHeader() {
  header.classList.toggle('is-scrolled', scrollY > 18);
}
updateHeader();
addEventListener('scroll', updateHeader, { passive: true });

// Each section pivots around the same baseline, so the joins stay fixed.
const beats = document.querySelectorAll('.wave g > g');
for (let i = 0; i < 46; i++) {
  // Mirror each strand around y=75, including its opacity.
  const offset = (2 * i - 45) / 45;
  const curves = [
    `M0 75 C60 ${75 - 48 * offset} 140 ${75 - 55 * offset} 205 75`,
    `M205 75 C290 ${75 + 90 * offset} 300 ${75 + 140 * offset} 380 75`,
    `M380 75 C425 ${75 - 65 * offset} 470 ${75 - 45 * offset} 530 75 Q565 75 600 75`
  ];
  curves.forEach((curve, index) => {
    const path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
    path.setAttribute('d', curve);
    path.setAttribute('opacity', 0.4 + 0.4 * Math.abs(offset));
    beats[index].append(path);
  });
}

function bindMotionToggle(button, container, label) {
  button.onclick = () => {
    const paused = container.classList.toggle('paused');
    button.setAttribute('aria-label', (paused ? 'Resume ' : 'Pause ') + label);
  };
}
bindMotionToggle(document.querySelector('#wave-toggle'), document.querySelector('#demo'), 'waveform');
bindMotionToggle(document.querySelector('#banner-toggle'), document.querySelector('#install'), 'banner animation');

const modes = document.querySelectorAll('.modes button');
const examples = document.querySelectorAll('.result p');
const accept = document.querySelector('#accept');
const ghost = document.querySelector('#ghost');
function setAccepted(done) {
  ghost.classList.toggle('accepted', done);
  accept.textContent = done ? 'Accepted · Try again' : 'Press Tab or click to accept';
}
modes.forEach((button, index) => {
  button.onclick = () => {
    modes.forEach(mode => mode.setAttribute('aria-pressed', String(mode === button)));
    examples.forEach((example, i) => example.hidden = i !== index);
    accept.hidden = ghost.parentElement.hidden;
    setAccepted(false);
  };
});
accept.onclick = () => setAccepted(!ghost.classList.contains('accepted'));
modes[modes.length - 1].onkeydown = event => {
  if (event.key === 'Tab' && !event.shiftKey && !accept.hidden && !ghost.classList.contains('accepted')) {
    event.preventDefault();
    setAccepted(true);
    accept.focus();
  }
};

const commands = document.querySelectorAll('.commands button');
const rewrites = document.querySelector('.rewrites').children;
commands.forEach((button, index) => {
  button.onclick = () => {
    commands.forEach((choice, i) => {
      choice.setAttribute('aria-pressed', String(i === index));
      rewrites[i].hidden = i !== index;
    });
  };
});

// Reveal text without flattening the italic phrases or line breaks.
if (matchMedia('(prefers-reduced-motion: no-preference)').matches && 'IntersectionObserver' in window) {
  const reveal = new IntersectionObserver(entries => {
    for (const entry of entries) {
      if (!entry.isIntersecting) continue;
      entry.target.classList.add('is-visible');
      reveal.unobserve(entry.target);
    }
  }, { rootMargin: '0px 0px -40px' });

  document.querySelectorAll('main h1, main h2:not([aria-label])').forEach(heading => {
    const walker = document.createTreeWalker(heading, NodeFilter.SHOW_TEXT);
    const nodes = [];
    while (walker.nextNode()) nodes.push(walker.currentNode);
    let index = 0;
    for (const node of nodes) {
      const tokens = node.data.split(/(\s+)/).map(text => {
        if (!text.trim()) return text;
        const word = document.createElement('span');
        word.textContent = text;
        word.className = 'word-reveal';
        word.style.setProperty('--word-delay', index++ * 52 + 'ms');
        return word;
      });
      node.replaceWith(...tokens);
    }
    heading.classList.add('blur-in-ready');
    reveal.observe(heading);
  });
  document.querySelectorAll('[data-fade]').forEach(block => {
    block.classList.add('blur-fade-ready');
    reveal.observe(block);
  });
}
