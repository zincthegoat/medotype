const SB_URL = 'https://vytsbblyrkdcakovhzyx.supabase.co';
const SB_KEY = 'sb_publishable_TuE2_I-wAEOy7hH8xJPHSQ_97H6-UDd';
const _supabase = supabase.createClient(SB_URL, SB_KEY);

let availableModes = [];
let activeModeConfig = null;
let wordsList = [];

let isStarted = false;
let isFinishing = false;
let activeWordIdx = 0;
let activeCharIdx = 0;
let startTime = null;
let timerInterval = null;
let correctChars = 0;
let totalKeystrokes = 0;

let keyPressTimestamps = [];
let currentCombo = 0;
let wpmTimeline = [];

// ---- Spelling Bee state: one word, 3-2-1, then spell it as fast as you can ----
// phases: 'ready' (waiting for Space) -> 'countdown' -> 'live' -> 'done'
let beePhase = 'ready';
let beeWord = '';
let beeRevealAt = 0;
let beeCountdownTimers = [];
let beeRaf = null;
let lastBeeWord = null;

const container = document.getElementById('word-container');
const statVal = document.getElementById('stat-val');
const wpmVal = document.getElementById('wpm-val');
const comboStat = document.getElementById('combo-stat');
const comboVal = document.getElementById('combo-val');
const modeIcon = document.getElementById('mode-icon');
const results = document.getElementById('results-screen');
const beePrompt = document.getElementById('spelling-bee-prompt');
const beeHint = document.getElementById('spelling-bee-hint');

const isBee = () => activeModeConfig && activeModeConfig.script === 'spelling_bee';

window.addEventListener('click', function () {
    const menu = document.getElementById('overflow-menu');
    if (menu) menu.classList.remove('show');
});

async function initModes() {
    try {
        const response = await fetch('../../data/json/modelist.json');
        if (!response.ok) throw new Error("File not found");
        availableModes = await response.json();
        buildNav();

        const requestedId = new URLSearchParams(window.location.search).get('mode');
        const requestedMode = requestedId ? availableModes.find(m => m.id === requestedId) : null;

        if (requestedMode) selectMode(requestedMode);
        else if (availableModes.length > 0) selectMode(availableModes[0]);
    } catch (e) {
        console.error(e);
        statVal.innerText = "Err";
    }
}

function buildNav() {
    const nav = document.getElementById('mode-nav');
    nav.innerHTML = '';

    if (availableModes.length <= 5) {
        availableModes.forEach(mode => nav.appendChild(createModeElement(mode)));
        return;
    }

    for (let i = 0; i < 4; i++) nav.appendChild(createModeElement(availableModes[i]));

    const wrapper = document.createElement('div');
    wrapper.className = 'dropdown-wrapper';

    const menu = document.createElement('div');
    menu.className = 'dropdown-menu';
    menu.id = 'overflow-menu';

    const moreBtn = document.createElement('div');
    moreBtn.className = 'mode-item';
    moreBtn.id = 'more-toggle-btn';
    moreBtn.innerHTML = `<i class="fa-solid fa-ellipsis"></i> Other`;
    moreBtn.onclick = (e) => {
        e.stopPropagation();
        menu.classList.toggle('show');
    };

    for (let i = 4; i < availableModes.length; i++) menu.appendChild(createModeElement(availableModes[i]));

    wrapper.appendChild(moreBtn);
    wrapper.appendChild(menu);
    nav.appendChild(wrapper);
}

function createModeElement(mode) {
    const div = document.createElement('div');
    div.className = 'mode-item';
    div.id = `mode-${mode.id}`;
    const targetIcon = mode.icon || (mode.type === 'time' ? 'fa-clock' : 'fa-font');
    div.innerHTML = `<i class="fa-solid ${targetIcon}"></i> ${mode.label}`;
    div.onclick = () => selectMode(mode);
    return div;
}

async function selectMode(mode) {
    clearInterval(timerInterval);
    cancelBee();
    isStarted = false;
    activeModeConfig = mode;

    // Keep the address bar in sync so refresh / "play again" returns to this mode
    const url = new URL(window.location.href);
    url.searchParams.set('mode', mode.id);
    history.replaceState(null, '', url);

    document.querySelectorAll('.mode-item').forEach(el => el.classList.remove('active', 'blitz-active'));
    const activeEl = document.getElementById(`mode-${mode.id}`);
    const moreToggle = document.getElementById('more-toggle-btn');

    if (activeEl) {
        activeEl.classList.add(mode.id === 'blitz' ? 'blitz-active' : 'active');
        if (activeEl.parentElement.classList.contains('dropdown-menu') && moreToggle) {
            moreToggle.classList.add('active');
        }
    }

    container.className = '';
    if (mode.script === 'blind') container.classList.add('mode-blind');

    try {
        const rawPath = mode.wordpool || '/data/json/wordlistcommon.json';
        const safeUrl = rawPath.includes('data/') ? '/data/' + rawPath.split('data/')[1] :
            (!rawPath.startsWith('/') && !rawPath.startsWith('http') ? '/' + rawPath : rawPath);

        const resp = await fetch(safeUrl);
        if (!resp.ok) throw new Error(`HTTP error! status: ${resp.status}`);
        wordsList = await resp.json();
        if (Array.isArray(wordsList) && wordsList.length > 0) resetGame();
        else throw new Error("Wordlist empty");
    } catch (err) {
        console.error("Failed to load words:", err);
        statVal.innerText = "Err";
    }
}

function shuffle(arr) {
    const a = [...arr];
    for (let i = a.length - 1; i > 0; i--) {
        const j = Math.floor(Math.random() * (i + 1));
        [a[i], a[j]] = [a[j], a[i]];
    }
    return a;
}

function wordMarkup(w, extraClass = '') {
    return `<span class="word ${extraClass}">${w.split('').map(c => `<span class="letter">${c}</span>`).join('')}</span>`;
}

function updateCaret() {
    document.querySelectorAll('.active-char, .active-end, .word.active').forEach(el => {
        el.classList.remove('active-char', 'active-end', 'active');
    });

    const words = container.querySelectorAll('.word');
    const currentWord = words[activeWordIdx];
    if (!currentWord) return;

    currentWord.classList.add('active');
    const letters = currentWord.querySelectorAll('.letter');

    if (activeCharIdx < letters.length) letters[activeCharIdx].classList.add('active-char');
    else currentWord.classList.add('active-end');
}

function updateCombo(reset = false) {
    if (reset) {
        currentCombo = 0;
        comboStat.classList.add('broken');
        setTimeout(() => comboStat.classList.remove('broken'), 200);
    } else {
        currentCombo++;
    }
    comboVal.innerText = currentCombo;
}

function resetGame() {
    clearInterval(timerInterval);
    cancelBee();
    isStarted = false;
    isFinishing = false;
    activeWordIdx = 0;
    activeCharIdx = 0;
    correctChars = 0;
    totalKeystrokes = 0;
    startTime = null;

    keyPressTimestamps = [];
    wpmTimeline = [];
    currentCombo = 0;
    comboVal.innerText = "0";
    wpmVal.innerText = "0";

    container.style.top = "0px";
    results.style.display = 'none';
    container.classList.remove('hidden');

    const targetIcon = activeModeConfig.icon || (activeModeConfig.type === 'time' ? 'fa-clock' : 'fa-font');
    modeIcon.className = `fa-solid ${targetIcon}`;

    const bee = isBee();
    document.body.classList.toggle('bee-mode', bee);
    container.classList.toggle('spelling-bee-mode', bee);
    beePrompt.classList.toggle('hidden', !bee);
    beeHint.classList.toggle('hidden', !bee);

    if (!wordsList || wordsList.length === 0) return;

    if (bee) {
        setupBeeReady();
        return;
    }

    statVal.innerText = activeModeConfig.type === 'time'
        ? activeModeConfig.value
        : `0 / ${activeModeConfig.value}`;

    const count = activeModeConfig.renderCount || 50;
    container.innerHTML = shuffle(wordsList).slice(0, count).map(w => wordMarkup(w)).join('');
    updateCaret();
}

// =====================================================================
// SPELLING BEE
// =====================================================================

let audioCtx = null;
function beep(freq, duration = 0.12, volume = 0.25) {
    try {
        audioCtx = audioCtx || new (window.AudioContext || window.webkitAudioContext)();
        const osc = audioCtx.createOscillator();
        const gain = audioCtx.createGain();
        osc.type = 'sine';
        osc.frequency.setValueAtTime(freq, audioCtx.currentTime);
        gain.gain.setValueAtTime(volume, audioCtx.currentTime);
        gain.gain.exponentialRampToValueAtTime(0.001, audioCtx.currentTime + duration);
        osc.connect(gain);
        gain.connect(audioCtx.destination);
        osc.start();
        osc.stop(audioCtx.currentTime + duration);
    } catch (e) { /* audio is optional */ }
}

function cancelBee() {
    beeCountdownTimers.forEach(clearTimeout);
    beeCountdownTimers = [];
    cancelAnimationFrame(beeRaf);
    beeRaf = null;
    beePhase = 'ready';
    beePrompt.classList.remove('go');
}

function pickBeeWord() {
    let w = wordsList[Math.floor(Math.random() * wordsList.length)];
    while (wordsList.length > 1 && w === lastBeeWord) {
        w = wordsList[Math.floor(Math.random() * wordsList.length)];
    }
    lastBeeWord = w;
    return w;
}

function setupBeeReady() {
    beePhase = 'ready';
    beeWord = pickBeeWord();
    statVal.innerText = '0.00s';
    wpmVal.innerText = '--';
    beePrompt.innerText = 'One word. One shot.';
    beeHint.innerHTML = 'Press <kbd>Space</kbd> to start &nbsp;·&nbsp; <kbd>Tab</kbd> for a new word';
    const dots = '•'.repeat(Math.min(beeWord.length, 14)).split('').map(c => `<span class="letter">${c}</span>`).join('');
    container.innerHTML = `<span class="word spelling-word bee-hidden">${dots}</span>`;
}

// The countdown number takes the word's place, then the word pops in on "GO"
function showCountdownNumber(n) {
    container.innerHTML = `<span class="bee-count">${n}</span>`;
}

function startBeeCountdown() {
    if (beePhase !== 'ready') return;
    beePhase = 'countdown';
    beePrompt.innerText = 'Get ready...';
    beeHint.innerHTML = 'Don’t type yet!';

    const STEP = 750;
    [3, 2, 1].forEach((n, i) => {
        beeCountdownTimers.push(setTimeout(() => {
            showCountdownNumber(n);
            beep(520, 0.12);
        }, i * STEP));
    });
    beeCountdownTimers.push(setTimeout(revealBeeWord, 3 * STEP));
}

function revealBeeWord() {
    beePhase = 'live';
    beep(880, 0.25, 0.3);

    beePrompt.innerText = 'GO!';
    beePrompt.classList.add('go');
    beeHint.innerHTML = 'Fix mistakes with <kbd>Backspace</kbd> — the clock stops when it’s spelled right';
    activeWordIdx = 0;
    activeCharIdx = 0;
    container.innerHTML = wordMarkup(beeWord, 'spelling-word bee-reveal');
    updateCaret();

    beeRevealAt = performance.now();
    startTime = Date.now();
    isStarted = true;
    const tick = () => {
        if (beePhase !== 'live') return;
        statVal.innerText = ((performance.now() - beeRevealAt) / 1000).toFixed(2) + 's';
        beeRaf = requestAnimationFrame(tick);
    };
    beeRaf = requestAnimationFrame(tick);
}

function shakeWord() {
    const el = container.querySelector('.word, .bee-count');
    if (!el) return;
    el.classList.remove('shake');
    void el.offsetWidth;
    el.classList.add('shake');
}

function handleBeeKey(e) {
    if (e.key === 'Tab') { e.preventDefault(); resetGame(); return; }

    if (beePhase === 'ready') {
        if (e.key === ' ' || e.key === 'Enter') { e.preventDefault(); startBeeCountdown(); }
        return;
    }
    if (beePhase === 'countdown') {
        if (e.key.length === 1) { e.preventDefault(); shakeWord(); } // too early!
        return;
    }
    if (beePhase !== 'live') return;
    if (e.key === ' ') { e.preventDefault(); return; }

    const wordEl = container.querySelector('.word');
    const letters = wordEl.querySelectorAll('.letter');

    if (e.key === 'Backspace') {
        if (activeCharIdx > 0) {
            activeCharIdx--;
            letters[activeCharIdx].className = 'letter';
        }
        updateCaret();
        return;
    }
    if (e.key.length !== 1) return;

    if (activeCharIdx >= letters.length) {
        // Word is full but still has a mistake in it
        shakeWord();
        return;
    }

    totalKeystrokes++;
    keyPressTimestamps.push(Date.now());
    if (e.key.toLowerCase() === letters[activeCharIdx].innerText.toLowerCase()) {
        letters[activeCharIdx].classList.add('correct');
        correctChars++;
        updateCombo(false);
    } else {
        letters[activeCharIdx].classList.add('incorrect');
        updateCombo(true);
    }
    activeCharIdx++;
    updateCaret();

    if (activeCharIdx === letters.length) {
        if (!wordEl.querySelector('.letter.incorrect')) finishBee();
        else shakeWord();
    }
}

async function finishBee() {
    if (isFinishing) return;
    isFinishing = true;
    beePhase = 'done';
    cancelAnimationFrame(beeRaf);

    const timeMs = Math.max(1, Math.round(performance.now() - beeRevealAt));
    statVal.innerText = (timeMs / 1000).toFixed(2) + 's';
    container.querySelector('.word')?.classList.add('bee-done');
    beep(1200, 0.18, 0.2);

    const wpm = Math.round((beeWord.length / 5) / (timeMs / 60000));
    const acc = totalKeystrokes > 0 ? Math.round((beeWord.length / totalKeystrokes) * 100) : 0;
    wpmVal.innerText = wpm;

    // Anti-cheat: perfectly even keystrokes or physically impossible speed
    let isBot = wpm > 400 || timeMs < beeWord.length * 25;
    if (keyPressTimestamps.length > 4) {
        const intervals = keyPressTimestamps.slice(1).map((t, i) => t - keyPressTimestamps[i]);
        const avg = intervals.reduce((a, b) => a + b, 0) / intervals.length;
        const sd = Math.sqrt(intervals.reduce((a, b) => a + (b - avg) ** 2, 0) / intervals.length);
        if (sd < 3) isBot = true;
    }

    await saveAndShowResults({ wpm, acc, isBot, timeMs, word: beeWord });
}

// =====================================================================
// CLASSIC MODES
// =====================================================================

function updateLiveStats() {
    if (!startTime) return;
    const elapsedMs = Date.now() - startTime;
    const currentWpm = Math.round((correctChars / 5) / (elapsedMs / 60000)) || 0;
    wpmVal.innerText = currentWpm;
    wpmTimeline.push(currentWpm);

    if (activeModeConfig.type === 'time') {
        let left = Math.ceil(activeModeConfig.value - (elapsedMs / 1000));
        if (left <= 0) {
            left = 0;
            finish();
        }
        statVal.innerText = left;
    }
}

window.addEventListener('keydown', (e) => {
    if (results.style.display === 'block' || !activeModeConfig || isFinishing) return;
    if (e.ctrlKey || e.metaKey || e.altKey) return;

    if (isBee()) { handleBeeKey(e); return; }

    if (e.key === 'Tab') { e.preventDefault(); resetGame(); return; }
    if (e.key.length !== 1 && e.key !== 'Backspace') return;
    if (e.key === ' ') e.preventDefault();

    if (!isStarted && e.key.length === 1 && e.key !== ' ') {
        isStarted = true;
        startTime = Date.now();
        timerInterval = setInterval(updateLiveStats, 1000);
    }
    if (!isStarted) return;

    const words = container.querySelectorAll('.word');
    const currentWord = words[activeWordIdx];
    if (!currentWord) return;
    const letters = currentWord.querySelectorAll('.letter');

    if (e.key === 'Backspace') {
        if (activeModeConfig.script === 'sudden_death') return;

        if (activeCharIdx > 0) {
            activeCharIdx--;
            letters[activeCharIdx].className = 'letter';
        } else if (activeWordIdx > 0) {
            activeWordIdx--;
            const prevWord = words[activeWordIdx];
            activeCharIdx = prevWord.querySelectorAll('.letter').length;
            handleScroll(prevWord);
            if (activeModeConfig.type === 'words') statVal.innerText = `${activeWordIdx} / ${activeModeConfig.value}`;
        }
    } else if (e.key === ' ') {
        if (activeCharIdx > 0) {
            if (activeModeConfig.type === 'words' && activeWordIdx + 1 >= activeModeConfig.value) {
                finish(); return;
            }
            activeWordIdx++;
            activeCharIdx = 0;
            if (activeWordIdx >= words.length) { finish(); return; } // ran out of words on screen
            handleScroll(words[activeWordIdx]);
            if (activeModeConfig.type === 'words') statVal.innerText = `${activeWordIdx} / ${activeModeConfig.value}`;
        }
    } else if (activeCharIdx < letters.length) {
        totalKeystrokes++;
        keyPressTimestamps.push(Date.now());

        if (e.key === letters[activeCharIdx].innerText) {
            letters[activeCharIdx].classList.add('correct');
            correctChars++;
            updateCombo(false);
        } else {
            letters[activeCharIdx].classList.add('incorrect');
            updateCombo(true);
            if (activeModeConfig.script === 'sudden_death') {
                finish(true);
                return;
            }
        }
        activeCharIdx++;

        if (activeModeConfig.type === 'words' && activeWordIdx === activeModeConfig.value - 1 && activeCharIdx === letters.length) {
            finish();
            return;
        }
    }

    updateCaret();
});

function handleScroll(activeWord) {
    const offset = activeWord.offsetTop;
    container.style.top = offset > 40 ? `-${offset}px` : '0px';
}

async function finish(suddenDeathFailed = false) {
    if (isFinishing || !startTime) return;
    isFinishing = true;
    clearInterval(timerInterval);

    const durationMinutes = (Date.now() - startTime) / 60000;
    let wpm = Math.round((correctChars / 5) / durationMinutes) || 0;
    if (suddenDeathFailed) wpm = Math.round(correctChars / 5) || 0;
    const acc = totalKeystrokes > 0 ? Math.round((correctChars / totalKeystrokes) * 100) : 0;

    let isBot = false;
    if (keyPressTimestamps.length > 10) {
        const intervals = keyPressTimestamps.slice(1).map((t, i) => t - keyPressTimestamps[i]);
        const avg = intervals.reduce((a, b) => a + b, 0) / intervals.length;
        const sd = Math.sqrt(intervals.reduce((a, b) => a + (b - avg) ** 2, 0) / intervals.length);
        if (sd < 5 || wpm > 400) isBot = true;
    }

    await saveAndShowResults({ wpm, acc, isBot, suddenDeathFailed });
}

// Shared by every mode: save the score, hand out coins + XP, go to the results page
async function saveAndShowResults({ wpm, acc, isBot, timeMs = null, word = null, suddenDeathFailed = false }) {
    let saved = false;
    let earnedCoins = 0;
    let earnedXp = 0;
    let leveledUp = false;
    const isWorthyScore = wpm >= 10 && acc >= 50;
    const explicitlySaved = activeModeConfig.isSaved !== false;

    try {
        const { data: { session } } = await _supabase.auth.getSession();

        if (session && isWorthyScore && !isBot && explicitlySaved) {
            const row = { user_id: session.user.id, wpm, accuracy: acc, mode: activeModeConfig.id };
            if (timeMs) row.time_ms = timeMs;

            const [scoreRes, coinRes, xpRes] = await Promise.all([
                _supabase.from('scores').insert([row]),
                _supabase.rpc('reward_coins_for_game', { wpm_score: wpm, acc_score: acc, game_mode: activeModeConfig.id }),
                _supabase.rpc('reward_xp_for_game', { wpm_score: wpm, acc_score: acc, game_mode: activeModeConfig.id })
            ]);

            if (!scoreRes.error) saved = true;
            else console.error(scoreRes.error);
            if (!coinRes.error) earnedCoins = coinRes.data || 0;
            if (!xpRes.error && xpRes.data) {
                earnedXp = xpRes.data.xp_gained || 0;
                leveledUp = !!xpRes.data.leveled_up;
            }
        }
    } catch (dbError) {
        console.error(dbError);
    }

    sessionStorage.setItem('wpmTimeline', JSON.stringify(wpmTimeline));

    const params = new URLSearchParams({
        wpm, acc, mode: activeModeConfig.id, saved, coins: earnedCoins, xp: earnedXp,
        levelup: leveledUp, bot: isBot, worthy: isWorthyScore,
        isCustomMode: !explicitlySaved, failed: suddenDeathFailed
    });
    if (timeMs) params.set('time', timeMs);
    if (word) params.set('word', word);

    // Small pause on Spelling Bee so you can see the final time land
    setTimeout(() => { window.location.href = `results.html?${params}`; }, timeMs ? 700 : 0);
}

// Clicking the word area starts the Spelling Bee too
document.getElementById('typing-viewport').addEventListener('click', () => {
    if (isBee() && beePhase === 'ready') startBeeCountdown();
});

initModes();
