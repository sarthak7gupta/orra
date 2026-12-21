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

// Realistic Hanning-windowed multi-harmonic acoustic waveform with natural speech cadence.
const waveGroup = document.querySelector('.wave g');
const demoContainer = document.querySelector('#demo');
if (waveGroup) {
  waveGroup.textContent = '';
  const strands = [
    { amp: 52, freq: 2.1, speed: 3.1, phase: 0.0, width: 2.1, opacity: 0.92 },
    { amp: 40, freq: 3.2, speed: 4.3, phase: 1.4, width: 1.5, opacity: 0.62 },
    { amp: 32, freq: 4.7, speed: 5.4, phase: 2.7, width: 1.2, opacity: 0.44 },
    { amp: 24, freq: 6.1, speed: 6.8, phase: 4.1, width: 1.0, opacity: 0.28 },
    { amp: 14, freq: 8.3, speed: 8.2, phase: 0.8, width: 0.8, opacity: 0.18 }
  ];
  const paths = strands.map(s => {
    const p = document.createElementNS('http://www.w3.org/2000/svg', 'path');
    p.setAttribute('stroke-width', String(s.width));
    p.setAttribute('opacity', String(s.opacity));
    p.setAttribute('stroke-linecap', 'round');
    waveGroup.append(p);
    return p;
  });

  const points = 72;
  const width = 600;
  const midY = 75;
  const reduceWave = matchMedia('(prefers-reduced-motion: reduce)').matches;

  function drawWave(t) {
    // Organic syllable-like speech envelope (peaks + brief natural pauses).
    const syllable =
      0.52
      + 0.26 * Math.sin(t * 2.4)
      + 0.18 * Math.sin(t * 5.7 + 0.9)
      + 0.12 * Math.sin(t * 9.3 + 2.1);
    const breathGate = Math.max(0.18, Math.min(1.0, syllable * (0.72 + 0.28 * Math.sin(t * 0.9))));

    strands.forEach((s, idx) => {
      let d = '';
      for (let i = 0; i <= points; i++) {
        const u = i / points; // 0..1
        const x = u * width;
        // Hanning window pins edges smoothly to baseline y=75.
        const win = Math.pow(Math.sin(Math.PI * u), 1.85);
        const carrier =
          Math.sin(u * Math.PI * 2 * s.freq - t * s.speed + s.phase) * 0.68
          + Math.sin(u * Math.PI * 2 * (s.freq * 1.65) + t * (s.speed * 0.7) + s.phase * 1.3) * 0.32;
        const y = midY + carrier * s.amp * win * breathGate;
        d += (i === 0 ? 'M' : 'L') + x.toFixed(1) + ' ' + y.toFixed(1);
      }
      paths[idx].setAttribute('d', d);
    });
  }

  let waveTime = 1.6;
  let lastFrame = performance.now();
  drawWave(waveTime);

  if (!reduceWave) {
    function tickWave(now) {
      const dt = Math.min(0.05, (now - lastFrame) / 1000);
      lastFrame = now;
      if (!demoContainer?.classList.contains('paused')) {
        waveTime += dt;
        drawWave(waveTime);
      }
      requestAnimationFrame(tickWave);
    }
    requestAnimationFrame(tickWave);
  }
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
const acUndo = document.querySelector('#ac-undo');
const acDemo = document.querySelector('#autocorrect-demo');
const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)').matches;
let typingTimer = null;

function stopTyping() {
  if (typingTimer) {
    clearTimeout(typingTimer);
    typingTimer = null;
  }
}

function makeCaret(mode = 'voice') {
  const c = document.createElement('span');
  c.className = mode === 'tab' ? 'typing-caret is-tab' : 'typing-caret';
  c.setAttribute('aria-hidden', 'true');
  const badge = document.createElement('span');
  badge.className = 'caret-badge';
  if (mode === 'tab') {
    badge.innerHTML = '<span>⇥</span><span class="caret-badge-sep"></span><span>TAB</span>';
  } else if (mode === 'autocorrect') {
    badge.innerHTML = '<svg viewBox="0 0 24 24"><path d="M20 6 9 17l-5-5"/></svg><span class="caret-badge-sep"></span><span>LOCAL</span>';
  } else {
    badge.innerHTML = '<svg viewBox="0 0 24 24"><rect x="9" y="2" width="6" height="12" rx="3"/><path d="M5 10v2a7 7 0 0 0 14 0v-2M12 19v3"/></svg><span class="caret-badge-sep"></span><span>EN</span>';
  }
  c.append(badge);
  return c;
}

function typeTextInto(el, text) {
  stopTyping();
  if (reducedMotion || document.querySelector('#demo')?.classList.contains('paused')) {
    el.innerHTML = text.replace(/\n/g, '<br>');
    el.append(makeCaret());
    return;
  }
  el.textContent = '';
  const caret = makeCaret();
  el.append(caret);
  let i = 0;
  function step() {
    if (i >= text.length) {
      typingTimer = null;
      return;
    }
    const ch = text[i++];
    if (ch === '\n') {
      caret.before(document.createElement('br'));
    } else {
      caret.before(document.createTextNode(ch));
    }
    typingTimer = setTimeout(step, ch === ' ' ? 24 : 15);
  }
  step();
}

let acReverted = false;
function renderAutocorrectDemo(animate) {
  stopTyping();
  acReverted = false;
  acUndo.innerHTML = '<span class="backspace-key" aria-hidden="true">⌫</span>Undo "review" → "reveiw"';
  if (!animate || reducedMotion || document.querySelector('#demo')?.classList.contains('paused')) {
    acDemo.innerHTML =
      'Hey <span class="ac-learned" title="Protected personal vocabulary">Maya</span>, ' +
      '<span class="ac-fix" data-from="teh" data-to="the">the</span> design ' +
      '<span class="ac-fix" data-from="reveiw" data-to="review">review</span> is at 2 PM.';
    acDemo.append(makeCaret('autocorrect'));
    return;
  }

  const tokens = [
    { type: 'text', value: 'Hey ' },
    { type: 'learned', value: 'Maya' },
    { type: 'text', value: ', ' },
    { type: 'fix', from: 'teh', to: 'the' },
    { type: 'text', value: ' design ' },
    { type: 'fix', from: 'reveiw', to: 'review' },
    { type: 'text', value: ' is at 2 PM.' }
  ];

  acDemo.textContent = '';
  const caret = makeCaret('autocorrect');
  acDemo.append(caret);

  let tIdx = 0;
  let cIdx = 0;
  let activeSpan = null;

  function step() {
    if (tIdx >= tokens.length) {
      typingTimer = null;
      return;
    }
    const tok = tokens[tIdx];
    if (tok.type === 'text') {
      caret.before(document.createTextNode(tok.value[cIdx++]));
      if (cIdx >= tok.value.length) { tIdx++; cIdx = 0; }
      typingTimer = setTimeout(step, 26);
    } else if (tok.type === 'learned') {
      if (!activeSpan) {
        activeSpan = document.createElement('span');
        activeSpan.className = 'ac-learned';
        activeSpan.title = 'Protected personal vocabulary';
        caret.before(activeSpan);
      }
      activeSpan.textContent += tok.value[cIdx++];
      if (cIdx >= tok.value.length) { activeSpan = null; tIdx++; cIdx = 0; }
      typingTimer = setTimeout(step, 28);
    } else if (tok.type === 'fix') {
      if (!activeSpan) {
        activeSpan = document.createElement('span');
        activeSpan.className = 'ac-fix is-typo';
        activeSpan.dataset.from = tok.from;
        activeSpan.dataset.to = tok.to;
        caret.before(activeSpan);
      }
      if (cIdx < tok.from.length) {
        activeSpan.textContent += tok.from[cIdx++];
        typingTimer = setTimeout(step, 34);
      } else {
        const spanToFix = activeSpan;
        activeSpan = null;
        tIdx++;
        cIdx = 0;
        typingTimer = setTimeout(() => {
          spanToFix.textContent = tok.to;
          spanToFix.classList.remove('is-typo');
          spanToFix.classList.add('is-pop');
          setTimeout(() => spanToFix.classList.remove('is-pop'), 260);
          typingTimer = setTimeout(step, 140);
        }, 280);
      }
    }
  }
  step();
}

function setAccepted(done) {
  ghost.classList.toggle('accepted', done);
  accept.textContent = done ? 'Accepted · Try again' : 'Press Tab or click to accept';
}

function showDictation(el) {
  stopTyping();
  const fullHTML = el.dataset.type.replace(/\n/g, '<br>');
  if (reducedMotion || document.querySelector('#demo')?.classList.contains('paused')) {
    el.innerHTML = fullHTML;
    el.append(makeCaret('voice'));
  } else {
    el.textContent = '';
    el.append(makeCaret('voice'));
    typingTimer = setTimeout(() => {
      el.innerHTML = fullHTML;
      el.append(makeCaret('voice'));
      typingTimer = null;
    }, 550);
  }
}

modes.forEach((button, index) => {
  button.onclick = () => {
    stopTyping();
    modes.forEach(mode => mode.setAttribute('aria-pressed', String(mode === button)));
    examples.forEach((example, i) => example.hidden = i !== index);
    accept.hidden = ghost.parentElement.hidden;
    acUndo.hidden = acDemo.hidden;
    setAccepted(false);

    const active = examples[index];
    if (active.dataset.type) {
      showDictation(active);
    } else if (active.dataset.tabPrefix) {
      const prefixEl = active.querySelector('.typed-prefix');
      const existingCaret = active.querySelector('.typing-caret');
      if (existingCaret) existingCaret.replaceWith(makeCaret('tab'));
      if (prefixEl && !reducedMotion && !document.querySelector('#demo')?.classList.contains('paused')) {
        // Simulate typing where 5-word ghost suggestions adapt as context changes,
        // and matching ghost words turn into solid text as the user types through them.
        const frames = [
          { prefix: 'Hey Maya, ', ghost: 'are you free for a quick', delay: 280 },
          { prefix: 'Hey Maya, can we ', ghost: 'push the sync to tomorrow?', delay: 300 },
          { prefix: 'Hey Maya, can we move ', ghost: 'the design review to Friday?', delay: 280 },
          { prefix: 'Hey Maya, can we move the ', ghost: 'design review to Friday?', delay: 220 },
          { prefix: 'Hey Maya, can we move the design ', ghost: 'review to Friday at 2 PM?', delay: 220 },
          { prefix: 'Hey Maya, can we move the design review ', ghost: 'to Friday at 2 PM?', delay: 0 }
        ];
        let stepIdx = 0;
        function advanceTabFrame() {
          const frame = frames[stepIdx++];
          prefixEl.textContent = frame.prefix;
          ghost.textContent = frame.ghost;
          ghost.style.opacity = '';
          if (stepIdx < frames.length) {
            typingTimer = setTimeout(advanceTabFrame, frame.delay);
          } else {
            typingTimer = null;
          }
        }
        advanceTabFrame();
      } else if (prefixEl) {
        prefixEl.textContent = active.dataset.tabPrefix;
        ghost.textContent = 'to Friday at 2 PM?';
        ghost.style.opacity = '';
      }
    } else if (active === acDemo) {
      renderAutocorrectDemo(true);
    }
  };
});

accept.onclick = () => setAccepted(!ghost.classList.contains('accepted'));
acUndo.onclick = () => {
  const fixes = acDemo.querySelectorAll('.ac-fix');
  const last = fixes[fixes.length - 1];
  if (!last) return;
  if (!acReverted) {
    acReverted = true;
    last.textContent = last.dataset.from;
    last.classList.add('is-typo');
    acUndo.textContent = 'Reverted & protected · Replay animation';
  } else {
    renderAutocorrectDemo(true);
  }
};

modes[3].onkeydown = event => {
  if (event.key === 'Tab' && !event.shiftKey && !accept.hidden && !ghost.classList.contains('accepted')) {
    event.preventDefault();
    setAccepted(true);
    accept.focus();
  }
};

// Play the same 550ms dictation beat on first page load for the default Slack tab.
if (examples[0]?.dataset.type) {
  showDictation(examples[0]);
}

// Hero ghost word: first Tab press on the page (or click) completes "finish." and moves the caret after it.
const heroGhost = document.querySelector('.hero-ghost');
const heroCaret = document.querySelector('.hero-caret');
let heroTabConsumed = false;

function setHeroAccepted(accepted) {
  if (!heroGhost || !heroCaret) return;
  heroGhost.classList.toggle('is-accepted', accepted);
  if (accepted) {
    heroGhost.after(heroCaret);
  } else {
    heroGhost.before(heroCaret);
  }
}

if (heroGhost && heroCaret) {
  heroGhost.onclick = () => {
    const next = !heroGhost.classList.contains('is-accepted');
    heroTabConsumed = next;
    setHeroAccepted(next);
  };

  document.addEventListener('keydown', event => {
    if (
      !heroTabConsumed
      && event.key === 'Tab'
      && !event.shiftKey
      && !event.metaKey
      && !event.ctrlKey
      && !event.altKey
      && !heroGhost.classList.contains('is-accepted')
    ) {
      event.preventDefault();
      heroTabConsumed = true;
      setHeroAccepted(true);
    }
  });
}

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

const copyPrompt = document.querySelector('#copy-prompt');
copyPrompt.onclick = async () => {
  await navigator.clipboard.writeText(document.querySelector('#agent-prompt').textContent);
  copyPrompt.textContent = 'Copied';
  setTimeout(() => { copyPrompt.textContent = 'Copy prompt'; }, 2000);
};
