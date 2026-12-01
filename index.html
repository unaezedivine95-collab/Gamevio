(function () {
  "use strict";

  /* ---------- Download counter ---------- */
  // Shared, free counter service. Change NAMESPACE to something unique to you.
  var NAMESPACE = "gamevio-unaeze";
  var KEY = "apk-downloads";
  var API = "https://abacus.jasoncameron.dev";
  var COUNT_ONCE_PER_DEVICE = true; // set false to count every click
  var FLAG = "gamevio_download_counted";

  var countEl = document.getElementById("download-count");
  var statEl = countEl ? countEl.closest(".download-stat") : null;
  var dlBtn = document.getElementById("download-app");
  var current = null;

  function show(n) {
    current = n;
    if (countEl) countEl.textContent = Number(n).toLocaleString("en-US");
  }

  function request(path) {
    return fetch(API + path).then(function (r) {
      if (!r.ok) throw new Error("HTTP " + r.status);
      return r.json();
    });
  }

  function loadCount() {
    request("/get/" + NAMESPACE + "/" + KEY)
      .then(function (d) { show(d.value || 0); })
      .catch(function () {
        // key does not exist yet: create it at 0
        request("/create/" + NAMESPACE + "/" + KEY + "?initializer=0")
          .then(function () { show(0); })
          .catch(function () { if (countEl) countEl.textContent = "-"; });
      });
  }

  function alreadyCounted() {
    try { return COUNT_ONCE_PER_DEVICE && localStorage.getItem(FLAG) === "1"; }
    catch (e) { return false; }
  }

  function registerDownload() {
    if (alreadyCounted()) return;
    try { localStorage.setItem(FLAG, "1"); } catch (e) {}
    // show the new number right away, then confirm with the server value
    if (current !== null) show(current + 1);
    if (statEl) {
      statEl.classList.remove("bump");
      void statEl.offsetWidth;
      statEl.classList.add("bump");
    }
    request("/hit/" + NAMESPACE + "/" + KEY)
      .then(function (d) { if (typeof d.value === "number") show(d.value); })
      .catch(function () {});
  }

  if (dlBtn) dlBtn.addEventListener("click", registerDownload);
  loadCount();

  /* ---------- Tic Tac Toe demo ---------- */
  var boardEl = document.getElementById("board");
  var statusEl = document.getElementById("status");
  var resetBtn = document.getElementById("reset");
  if (!boardEl) return;

  var LINES = [[0,1,2],[3,4,5],[6,7,8],[0,3,6],[1,4,7],[2,5,8],[0,4,8],[2,4,6]];
  var cells = [];
  var state, over, busy;

  function build() {
    boardEl.innerHTML = "";
    cells = [];
    for (var i = 0; i < 9; i++) {
      var b = document.createElement("button");
      b.type = "button";
      b.className = "cell";
      b.setAttribute("aria-label", "Square " + (i + 1) + ", empty");
      (function (idx) { b.addEventListener("click", function () { play(idx); }); })(i);
      boardEl.appendChild(b);
      cells.push(b);
    }
  }

  function winner(s) {
    for (var i = 0; i < LINES.length; i++) {
      var l = LINES[i];
      if (s[l[0]] && s[l[0]] === s[l[1]] && s[l[0]] === s[l[2]]) return { who: s[l[0]], line: l };
    }
    return null;
  }

  function mark(i, who) {
    state[i] = who;
    cells[i].textContent = who;
    cells[i].classList.add(who.toLowerCase());
    cells[i].disabled = true;
    cells[i].setAttribute("aria-label", "Square " + (i + 1) + ", " + who);
  }

  function minimax(s, turn) {
    var w = winner(s);
    if (w) return w.who === "O" ? 1 : -1;
    if (s.every(Boolean)) return 0;
    var best = turn === "O" ? -2 : 2;
    for (var i = 0; i < 9; i++) {
      if (!s[i]) {
        s[i] = turn;
        var v = minimax(s, turn === "O" ? "X" : "O");
        s[i] = null;
        best = turn === "O" ? Math.max(best, v) : Math.min(best, v);
      }
    }
    return best;
  }

  function computerMove() {
    var empty = [], i;
    for (i = 0; i < 9; i++) if (!state[i]) empty.push(i);
    // sometimes plays a random move so the demo is beatable
    if (Math.random() < 0.25) return empty[Math.floor(Math.random() * empty.length)];
    var bestScore = -2, pick = empty[0];
    empty.forEach(function (m) {
      state[m] = "O";
      var sc = minimax(state, "X");
      state[m] = null;
      if (sc > bestScore) { bestScore = sc; pick = m; }
    });
    return pick;
  }

  function finish() {
    var w = winner(state);
    if (w) {
      over = true;
      w.line.forEach(function (i) { cells[i].classList.add("win"); });
      cells.forEach(function (c) { c.disabled = true; });
      statusEl.textContent = w.who === "X" ? "You win! Nice one." : "The computer wins. Try again?";
      return true;
    }
    if (state.every(Boolean)) {
      over = true;
      statusEl.textContent = "It's a draw.";
      return true;
    }
    return false;
  }

  function play(i) {
    if (over || busy || state[i]) return;
    mark(i, "X");
    if (finish()) return;
    busy = true;
    statusEl.textContent = "Computer is thinking…";
    setTimeout(function () {
      mark(computerMove(), "O");
      busy = false;
      if (!finish()) statusEl.textContent = "Your move. You are X.";
    }, 450);
  }

  function reset() {
    state = Array(9).fill(null);
    over = false;
    busy = false;
    build();
    statusEl.textContent = "Your move. You are X.";
  }

  resetBtn.addEventListener("click", reset);
  reset();
})();
