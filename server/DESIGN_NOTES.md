# Server

The server is responsible for enforcing the rules of *Bang! The Dice Game*, maintaining game state, and coordinating player actions.

Players will create users, which will allow them to matchmake. Once the game begins, players will be given their secret role, and permitted to choose from one character card from each expansion. Games will be run according to the standard rules of "Bang the Dice Game", with gamestate recorded in the database. Players will be notified when there's a decision requiring their input.

## API Model

The server exposes a REST API used by the client to:

- fetch the current game state (filtered by player),
- submit player actions,
- receive updates when state changes.

Game state is stored server-side

The Server is a Python application (something like FAST API?)

## Matchmaking

- Config options:
  - room or ongoing game limit: 10
  - room player limit: 8
  - room spectator limit: 20
  - room toggle list:
    - "Turnbased friendly", which will disable characters marked unfriendly for turn based play. (note to self, move this definition to the server, and expose to the frontend)
- Players have the options to create rooms, to join games, or spectate ongoing games. These actions are conditional on respecting the respective configured limits.
- In the room, the host player retains the ability to start the game. Once the game begins, the table disappears.
- There will be some flags for the game the host can also toggle. These are listed in "room toggle list"
- There will be a basic chat feature in the room, which players can use.
- Players in each room can toggle themselves to spectate only, if this respects the room spectator limit.
- Spectators can toggle themselves as players, if this respects the room player limit.
