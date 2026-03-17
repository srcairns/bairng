# Server

Python FastAPI server for Bairng. All backend game logic lives in `server/app`.

## Start

1. `python -m venv .venv`
2. `./.venv/Scripts/Activate.ps1`
3. `pip install -r requirements.txt`
4. `uvicorn app.main:app --reload --host 0.0.0.0 --port 3001`

Server runs on `http://localhost:3001` by default.

## API Summary

- `POST /users` create a user
- `GET /rooms` list open rooms
- `POST /rooms` create a room
- `GET /rooms/{roomId}?userId=...` fetch room state for a member
- `POST /rooms/{roomId}/join` join a room as a player or spectator
- `POST /rooms/{roomId}/membership` toggle between player and spectator within a room
- `POST /rooms/{roomId}/toggles` update host-controlled room flags
- `POST /rooms/{roomId}/messages` send a room chat message
- `POST /rooms/{roomId}/start` start the room as a game
- `GET /games` list active games
- `POST /games/{gameId}/spectate` join an active game as a spectator
- `POST /matchmaking/join` queue/match user into a game directly
- `GET /games/{gameId}/state?playerId=...` fetch player-filtered state
- `POST /games/{gameId}/actions` submit confirmed player actions
- `GET /games/{gameId}/stream?playerId=...` subscribe to state updates (SSE)
