(function () {
  var boardEl = document.getElementById('board');
  var statusEl = document.getElementById('status');
  var resetEl = document.getElementById('reset');
  if (!boardEl || !statusEl || !resetEl) return;

  var LINES = [
    [0, 1, 2], [3, 4, 5], [6, 7, 8],
    [0, 3, 6], [1, 4, 7], [2, 5, 8],
    [0, 4, 8], [2, 4, 6]
  ];
  var cells = [];
  var state = [];
  var over = false;
  var busy = false;
  var timer = null;

  for (var i = 0; i < 9; i++) {
    var b = document.createElement('button');
    b.type = 'button';
    b.className = 'cell';
    b.addEventListener('click', makeHandler(i));
    boardEl.appendChild(b);
    cells.push(b);
  }

  function makeHandler(index) {
    return function () { playerMove(index); };
  }

  function findWinner(s) {
    for (var k = 0; k < LINES.length; k++) {
      var l = LINES[k];
      if (s[l[0]] && s[l[0]] === s[l[1]] && s[l[0]] === s[l[2]]) {
        return { mark: s[l[0]], line: l };
      }
    }
    return null;
  }

  function draw() {
    for (var n = 0; n < 9; n++) {
      var mark = state[n];
      cells[n].textContent = mark || '';
      cells[n].className = 'cell' + (mark ? ' ' + mark.toLowerCase() : '');
      cells[n].setAttribute('aria-label', 'Square ' + (n + 1) + ', ' + (mark || 'empty'));
    }
    boardEl.className = over ? 'board over' : 'board';
  }

  function finishIfDone() {
    var w = findWinner(state);
    if (w) {
      over = true;
      draw();
      w.line.forEach(function (idx) { cells[idx].classList.add('win'); });
      statusEl.textContent = w.mark === 'X' ? 'You win!' : 'The computer wins.';
      return true;
    }
    if (state.indexOf('') === -1) {
      over = true;
      draw();
      statusEl.textContent = "It's a draw.";
      return true;
    }
    return false;
  }

  function playerMove(index) {
    if (over || busy || state[index]) return;
    state[index] = 'X';
    draw();
    if (finishIfDone()) return;
    busy = true;
    statusEl.textContent = 'Computer is thinking…';
    timer = setTimeout(computerMove, 350);
  }

  function tryLine(mark) {
    for (var k = 0; k < LINES.length; k++) {
      var l = LINES[k];
      var marks = [state[l[0]], state[l[1]], state[l[2]]];
      var count = marks.filter(function (m) { return m === mark; }).length;
      var empty = marks.indexOf('');
      if (count === 2 && empty !== -1) return l[empty];
    }
    return -1;
  }

  function computerMove() {
    var pick = tryLine('O');
    if (pick === -1) pick = tryLine('X');
    if (pick === -1 && !state[4]) pick = 4;
    if (pick === -1) {
      var corners = [0, 2, 6, 8].filter(function (c) { return !state[c]; });
      if (corners.length) pick = corners[Math.floor(Math.random() * corners.length)];
    }
    if (pick === -1) {
      var open = [];
      for (var n = 0; n < 9; n++) if (!state[n]) open.push(n);
      pick = open[Math.floor(Math.random() * open.length)];
    }
    state[pick] = 'O';
    busy = false;
    draw();
    if (!finishIfDone()) statusEl.textContent = 'Your move.';
  }

  function reset() {
    clearTimeout(timer);
    state = ['', '', '', '', '', '', '', '', ''];
    over = false;
    busy = false;
    draw();
    statusEl.textContent = 'Your move. You are X.';
  }

  resetEl.addEventListener('click', reset);
  reset();

  // Shared download-click counter. This uses CounterAPI's public counter endpoint.
  // A click is counted when the visitor starts the APK download; installations
  // cannot be verified by a static website.
  var downloadLink = document.getElementById('download-app');
  var downloadCount = document.getElementById('download-count');
  var counterBase = 'https://api.counterapi.dev/v1/gamevio-website/android-downloads';

  function refreshDownloadCount() {
    if (!downloadCount) return;
    fetch(counterBase)
      .then(function (response) {
        if (!response.ok) throw new Error('Counter unavailable');
        return response.json();
      })
      .then(function (data) {
        var count = (data && typeof data.count === 'number') ? data.count : 0;
        downloadCount.textContent = count.toLocaleString();
      })
      .catch(function () {
        downloadCount.textContent = '—';
      });
  }

  if (downloadLink) {
    downloadLink.addEventListener('click', function (event) {
      event.preventDefault();
      var destination = downloadLink.href;
      fetch(counterBase + '/up', { method: 'GET', keepalive: true })
        .then(function () { refreshDownloadCount(); })
        .catch(function () {})
        .finally(function () { window.location.href = destination; });
      // Do not leave the visitor waiting if the counter service is slow.
      window.setTimeout(function () { window.location.href = destination; }, 1200);
    });
    refreshDownloadCount();
  }

})();
