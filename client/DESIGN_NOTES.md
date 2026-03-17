# Client

The client is responsible for presenting the game state to the player
and collecting player decisions.

It does not enforce game rules and does not attempt to infer hidden
information beyond what the server provides.

---

## Responsibilities

The client:

- Displays the current table state from a single player’s perspective
- Shows available actions when it is the player’s turn
- Requires explicit confirmation before sending actions to the server
- Handles basic error states and reconnects gracefully


My preference would be to have the client run in flutter/dart