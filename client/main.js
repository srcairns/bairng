const elements = {
  serverUrl: document.getElementById("serverUrl"),
  playerName: document.getElementById("playerName"),
  createAndJoin: document.getElementById("createAndJoin"),
  connectionStatus: document.getElementById("connectionStatus"),
  gameMeta: document.getElementById("gameMeta"),
  players: document.getElementById("players"),
  turn: document.getElementById("turn"),
  actions: document.getElementById("actions"),
  errors: document.getElementById("errors")
};

const state = {
  serverUrl: "http://localhost:3001",
  userId: null,
  gameId: null,
  playerName: null,
  game: null,
  eventSource: null,
  reconnectTimer: null
};

function logError(message) {
  const stamp = new Date().toISOString();
  elements.errors.textContent = `[${stamp}] ${message}\n${elements.errors.textContent}`.slice(0, 5000);
}

async function api(path, options = {}) {
  const response = await fetch(`${state.serverUrl}${path}`, {
    headers: { "Content-Type": "application/json" },
    ...options
  });
  const body = await response.json();
  if (!response.ok) {
    throw new Error(body.error ?? "Request failed");
  }
  return body;
}

function renderPlayers(players) {
  elements.players.innerHTML = "";
  players.forEach((player) => {
    const row = document.createElement("div");
    row.className = "player";
    const chars = Object.values(player.characterChoices ?? {});
    row.textContent = `${player.name} | hp=${player.hp} | arrows=${player.arrows} | role=${player.role} | chars=${chars.join(", ") || "-"}`;
    elements.players.appendChild(row);
  });
}

function renderTurn(game) {
  if (!game) {
    elements.turn.textContent = "";
    return;
  }
  const turnInfo = document.createElement("div");
  turnInfo.textContent = `Turn player: ${game.turnPlayerId} | phase: ${game.phase}`;

  const diceWrap = document.createElement("div");
  diceWrap.className = "dice";
  (game.dice ?? []).forEach((die, index) => {
    const el = document.createElement("div");
    el.className = "die";
    el.textContent = `#${index + 1} ${die}`;
    diceWrap.appendChild(el);
  });

  elements.turn.innerHTML = "";
  elements.turn.appendChild(turnInfo);
  elements.turn.appendChild(diceWrap);
}

async function sendAction(action) {
  if (!state.gameId || !state.userId) {
    return;
  }
  const confirmed = window.confirm(`Send action: ${action.type}?`);
  if (!confirmed) {
    return;
  }

  await api(`/games/${state.gameId}/actions`, {
    method: "POST",
    body: JSON.stringify({
      playerId: state.userId,
      confirm: true,
      action
    })
  });
  await refreshGame();
}

function renderActions(game) {
  elements.actions.innerHTML = "";
  if (!game) {
    return;
  }

  if (game.phase === "character_selection") {
    const heading = document.createElement("p");
    heading.textContent = "Choose one character from each expansion.";
    elements.actions.appendChild(heading);

    (game.expansions ?? []).forEach((expansion) => {
      const wrap = document.createElement("div");
      const label = document.createElement("strong");
      label.textContent = expansion;
      wrap.appendChild(label);

      const optionsByExpansion = {
        base: ["Bart Cassidy", "Calamity Janet", "Jesse Jones", "Jourdonnais"],
        oldSaloon: ["Madam Yto", "Bill Noface", "Tequila Joe", "Dutch Will"]
      };

      optionsByExpansion[expansion].forEach((character) => {
        const button = document.createElement("button");
        button.textContent = character;
        button.addEventListener("click", () =>
          sendAction({
            type: "select_character",
            payload: { expansion, character }
          })
        );
        wrap.appendChild(button);
      });
      elements.actions.appendChild(wrap);
    });
    return;
  }

  const roll = document.createElement("button");
  roll.textContent = "Roll Dice";
  roll.addEventListener("click", () => sendAction({ type: "roll", payload: { keep: [] } }));

  const endTurn = document.createElement("button");
  endTurn.textContent = "End Turn";
  endTurn.addEventListener("click", () => sendAction({ type: "end_turn", payload: {} }));

  elements.actions.appendChild(roll);
  elements.actions.appendChild(endTurn);
}

async function refreshGame() {
  if (!state.gameId || !state.userId) {
    return;
  }
  state.game = await api(`/games/${state.gameId}/state?playerId=${state.userId}`);
  elements.gameMeta.textContent = `Game: ${state.game.id} | Status: ${state.game.status}`;
  renderPlayers(state.game.players);
  renderTurn(state.game);
  renderActions(state.game);
}

function connectStream() {
  if (!state.gameId || !state.userId) {
    return;
  }
  if (state.eventSource) {
    state.eventSource.close();
  }

  const url = `${state.serverUrl}/games/${state.gameId}/stream?playerId=${state.userId}`;
  const source = new EventSource(url);
  state.eventSource = source;
  elements.connectionStatus.textContent = "Connected";

  source.addEventListener("state_changed", async () => {
    try {
      await refreshGame();
    } catch (error) {
      logError(error.message);
    }
  });

  source.onerror = () => {
    elements.connectionStatus.textContent = "Reconnecting...";
    source.close();
    clearTimeout(state.reconnectTimer);
    state.reconnectTimer = setTimeout(connectStream, 1500);
  };
}

async function createAndJoin() {
  try {
    state.serverUrl = elements.serverUrl.value.trim();
    state.playerName = elements.playerName.value.trim();
    if (!state.playerName) {
      throw new Error("Player name is required.");
    }

    const user = await api("/users", {
      method: "POST",
      body: JSON.stringify({ name: state.playerName })
    });
    state.userId = user.id;

    let match;
    do {
      match = await api("/matchmaking/join", {
        method: "POST",
        body: JSON.stringify({ userId: state.userId })
      });
      if (match.status === "queued") {
        elements.connectionStatus.textContent = `Queued (${match.queuedPlayers}/4). Retry in 1.5s`;
        await new Promise((resolve) => setTimeout(resolve, 1500));
      }
    } while (match.status === "queued");

    state.gameId = match.gameId;
    await refreshGame();
    connectStream();
  } catch (error) {
    logError(error.message);
  }
}

elements.createAndJoin.addEventListener("click", createAndJoin);
