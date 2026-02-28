# Server

The server is responsible for enforcing the rules of *Bang! The Dice Game*, maintaining game state, and coordinating player actions.

Players will create users, which will allow them to matchmake. Once the game begins, players will be given their secret role, and permitted to choose from one character card from each expansion. Games will be run according to the standard rules of "Bang the Dice Game", with gamestate recorded in the database. Players will be notified when there's a decision requiring their input.

## API Model

The server exposes a REST API used by the client to:

- fetch the current game state (filtered by player),
- submit player actions,
- receive updates when state changes.

Game state is stored server-side