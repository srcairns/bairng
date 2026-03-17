from __future__ import annotations

import asyncio
import json
import random
from dataclasses import dataclass, field
from datetime import datetime, timezone
from threading import Lock
from uuid import uuid4

SHERIFF = "Sheriff"
OUTLAW = "Outlaw"
DEPUTY = "Deputy"
RENEGADE = "Renegade"

ROOM_OR_GAME_LIMIT = 10
ROOM_PLAYER_LIMIT = 8
ROOM_SPECTATOR_LIMIT = 20
MIN_PLAYERS_TO_START = 4

ROLES_BY_PLAYER_COUNT = {
    4: [SHERIFF, RENEGADE, OUTLAW, OUTLAW],
    5: [SHERIFF, RENEGADE, DEPUTY, OUTLAW, OUTLAW],
    6: [SHERIFF, RENEGADE, DEPUTY, OUTLAW, OUTLAW, OUTLAW],
    7: [SHERIFF, RENEGADE, DEPUTY, DEPUTY, OUTLAW, OUTLAW, OUTLAW],
    8: [SHERIFF, RENEGADE, DEPUTY, DEPUTY, OUTLAW, OUTLAW, OUTLAW, OUTLAW],
}

ROOM_TOGGLE_DEFAULTS = {
    "turnbasedFriendly": False,
}

EXPANSION_CHARACTERS = {
    "base": ["Bart Cassidy", "Calamity Janet", "Jesse Jones", "Jourdonnais"],
    "oldSaloon": ["Madam Yto", "Bill Noface", "Tequila Joe", "Dutch Will"],
}

DICE_SIDES = ["arrow", "dynamite", "beer", "one", "two", "gatling"]


@dataclass
class Player:
    id: str
    name: str
    hp: int = 8
    arrows: int = 0
    role: str | None = None
    character_choices: dict[str, str] = field(default_factory=dict)
    alive: bool = True


@dataclass
class TurnState:
    player_id: str
    dice: list[str] = field(default_factory=list)
    rolls_left: int = 3


@dataclass
class Game:
    id: str
    status: str
    phase: str
    players: list[Player]
    turn_player_id: str
    turn: TurnState
    pending_decision: dict | None
    spectator_ids: list[str] = field(default_factory=list)
    room_id: str | None = None


@dataclass
class RoomMessage:
    id: str
    user_id: str
    text: str
    created_at: str


@dataclass
class Room:
    id: str
    name: str
    host_user_id: str
    player_ids: list[str]
    spectator_ids: list[str] = field(default_factory=list)
    toggles: dict[str, bool] = field(default_factory=lambda: dict(ROOM_TOGGLE_DEFAULTS))
    chat: list[RoomMessage] = field(default_factory=list)
    status: str = "waiting"
    game_id: str | None = None


def shuffle(values: list[str]) -> list[str]:
    copy = list(values)
    random.shuffle(copy)
    return copy


def roll_die() -> str:
    return random.choice(DICE_SIDES)


def timestamp() -> str:
    return datetime.now(timezone.utc).isoformat()


class GameStore:
    def __init__(self) -> None:
        self.users: dict[str, dict] = {}
        self.matchmaking_queue: list[str] = []
        self.rooms: dict[str, Room] = {}
        self.games: dict[str, Game] = {}
        self.streams: dict[str, list[asyncio.Queue[str]]] = {}
        self.lock = Lock()

    def create_user(self, name: str) -> dict:
        user = {"id": str(uuid4()), "name": name}
        with self.lock:
            self.users[user["id"]] = user
        return user

    def list_rooms(self) -> dict:
        with self.lock:
            rooms = [self._room_summary(room) for room in self.rooms.values() if room.status == "waiting"]
        return {
            "limit": ROOM_OR_GAME_LIMIT,
            "rooms": sorted(rooms, key=lambda room: room["createdAt"] if "createdAt" in room else room["id"]),
        }

    def create_room(self, user_id: str, name: str | None) -> dict:
        with self.lock:
            self._require_known_user(user_id)
            self._ensure_user_available(user_id)
            self._ensure_session_capacity()
            room = Room(
                id=str(uuid4())[:8],
                name=(name or "").strip() or f"{self.users[user_id]['name']}'s room",
                host_user_id=user_id,
                player_ids=[user_id],
            )
            self.rooms[room.id] = room
            return self._room_view(room)

    def get_room(self, room_id: str, user_id: str) -> dict:
        with self.lock:
            room = self._require_room(room_id)
            self._ensure_room_member(room, user_id)
            return self._room_view(room)

    def join_room(self, room_id: str, user_id: str, as_spectator: bool = False) -> dict:
        with self.lock:
            self._require_known_user(user_id)
            room = self._require_room(room_id)
            if room.status != "waiting":
                raise ValueError("Room is no longer accepting joins.")
            if user_id in room.player_ids or user_id in room.spectator_ids:
                return self._room_view(room)
            self._ensure_user_available(user_id, ignore_room_id=room_id)

            if as_spectator:
                if len(room.spectator_ids) >= ROOM_SPECTATOR_LIMIT:
                    raise ValueError("Room spectator limit reached.")
                room.spectator_ids.append(user_id)
            else:
                if len(room.player_ids) >= ROOM_PLAYER_LIMIT:
                    raise ValueError("Room player limit reached.")
                room.player_ids.append(user_id)
            return self._room_view(room)

    def set_room_membership(self, room_id: str, user_id: str, spectating: bool) -> dict:
        with self.lock:
            room = self._require_room(room_id)
            self._ensure_room_member(room, user_id)

            if spectating:
                if user_id in room.spectator_ids:
                    return self._room_view(room)
                if len(room.spectator_ids) >= ROOM_SPECTATOR_LIMIT:
                    raise ValueError("Room spectator limit reached.")
                room.player_ids = [entry for entry in room.player_ids if entry != user_id]
                room.spectator_ids.append(user_id)
                if room.host_user_id == user_id and room.player_ids:
                    room.host_user_id = room.player_ids[0]
            else:
                if user_id in room.player_ids:
                    return self._room_view(room)
                if len(room.player_ids) >= ROOM_PLAYER_LIMIT:
                    raise ValueError("Room player limit reached.")
                room.spectator_ids = [entry for entry in room.spectator_ids if entry != user_id]
                room.player_ids.append(user_id)
                if room.host_user_id not in room.player_ids:
                    room.host_user_id = user_id
            return self._room_view(room)

    def set_room_toggles(self, room_id: str, user_id: str, toggles: dict[str, bool]) -> dict:
        with self.lock:
            room = self._require_room(room_id)
            if room.host_user_id != user_id:
                raise ValueError("Only the host can update room toggles.")

            for key, value in toggles.items():
                if key not in ROOM_TOGGLE_DEFAULTS:
                    raise ValueError(f"Unsupported room toggle: {key}")
                room.toggles[key] = bool(value)
            return self._room_view(room)

    def add_room_message(self, room_id: str, user_id: str, text: str) -> dict:
        clean_text = text.strip()
        if not clean_text:
            raise ValueError("Message text is required.")

        with self.lock:
            room = self._require_room(room_id)
            self._ensure_room_member(room, user_id)
            message = RoomMessage(
                id=str(uuid4()),
                user_id=user_id,
                text=clean_text,
                created_at=timestamp(),
            )
            room.chat.append(message)
            room.chat = room.chat[-50:]
            return self._room_view(room)

    def list_games(self) -> dict:
        with self.lock:
            games = [self._game_summary(game) for game in self.games.values() if game.status == "active"]
        return {
            "games": sorted(games, key=lambda game: game["id"]),
            "spectatorLimit": ROOM_SPECTATOR_LIMIT,
        }

    def spectate_game(self, game_id: str, user_id: str) -> dict:
        with self.lock:
            self._require_known_user(user_id)
            game = self.games.get(game_id)
            if game is None or game.status != "active":
                raise ValueError("Game not found.")
            if any(player.id == user_id for player in game.players):
                return self._state_for_player(game, user_id)
            self._ensure_user_available(user_id, ignore_game_id=game_id)
            if user_id not in game.spectator_ids:
                if len(game.spectator_ids) >= ROOM_SPECTATOR_LIMIT:
                    raise ValueError("Game spectator limit reached.")
                game.spectator_ids.append(user_id)
            state = self._state_for_player(game, user_id)

        self.broadcast(game_id)
        return state

    def start_room(self, room_id: str, user_id: str) -> dict:
        with self.lock:
            room = self._require_room(room_id)
            if room.host_user_id != user_id:
                raise ValueError("Only the host can start the room.")
            if room.status != "waiting":
                raise ValueError("Room has already started.")
            if len(room.player_ids) < MIN_PLAYERS_TO_START:
                raise ValueError("At least 4 players are required to start.")

            game = self._create_game(room.player_ids, room.spectator_ids, room.id)
            room.status = "started"
            room.game_id = game.id
            view = self._room_view(room)

        self.broadcast(game.id)
        return view

    def join_matchmaking(self, user_id: str) -> dict:
        with self.lock:
            self._require_known_user(user_id)
            self._ensure_user_available(user_id)
            if user_id not in self.matchmaking_queue:
                self.matchmaking_queue.append(user_id)

            if len(self.matchmaking_queue) < MIN_PLAYERS_TO_START:
                return {"status": "queued", "queuedPlayers": len(self.matchmaking_queue)}

            self._ensure_session_capacity()
            player_count = min(ROOM_PLAYER_LIMIT, len(self.matchmaking_queue))
            user_ids = self.matchmaking_queue[:player_count]
            self.matchmaking_queue = self.matchmaking_queue[player_count:]
            game = self._create_game(user_ids, [], None)

        self.broadcast(game.id)
        return {"status": "matched", "gameId": game.id}

    def _create_game(self, user_ids: list[str], spectator_ids: list[str], room_id: str | None) -> Game:
        players: list[Player] = []
        for user_id in user_ids:
            user = self.users[user_id]
            players.append(Player(id=user_id, name=user["name"]))

        roles = shuffle(ROLES_BY_PLAYER_COUNT.get(len(players), ROLES_BY_PLAYER_COUNT[4]))
        for index, player in enumerate(players):
            player.role = roles[index]
            if player.role == SHERIFF:
                player.hp += 2

        sheriff = next((player for player in players if player.role == SHERIFF), None)
        if sheriff is None:
            raise ValueError("Could not assign sheriff.")

        game = Game(
            id=str(uuid4()),
            status="active",
            phase="character_selection",
            players=players,
            turn_player_id=sheriff.id,
            turn=TurnState(player_id=sheriff.id),
            pending_decision={
                "playerId": None,
                "type": "select_character",
                "expansions": EXPANSION_CHARACTERS,
            },
            spectator_ids=list(spectator_ids),
            room_id=room_id,
        )
        self.games[game.id] = game
        return game

    def get_state_for_player(self, game_id: str, player_id: str) -> dict:
        with self.lock:
            game = self.games.get(game_id)
            if game is None:
                raise ValueError("Game not found.")
            if not any(player.id == player_id for player in game.players) and player_id not in game.spectator_ids:
                raise ValueError("Viewer not in game.")
            return self._state_for_player(game, player_id)

    def submit_action(self, game_id: str, player_id: str, action: dict) -> dict:
        with self.lock:
            game = self.games.get(game_id)
            if game is None:
                raise ValueError("Game not found.")

            player = next((entry for entry in game.players if entry.id == player_id), None)
            if player is None:
                raise ValueError("Player not in game.")

            action_type = action.get("type")
            payload = action.get("payload") if isinstance(action, dict) else None

            if action_type == "select_character":
                self._select_character(game, player, payload)
                state = self._state_for_player(game, player_id)
            else:
                if game.phase != "in_turn":
                    raise ValueError("Turn actions are disabled until all players choose characters.")
                if game.turn_player_id != player_id:
                    raise ValueError("Not your turn.")

                if action_type == "roll":
                    keep = payload.get("keep", []) if isinstance(payload, dict) else []
                    self._roll_dice(game, keep)
                elif action_type == "end_turn":
                    self._end_turn(game)
                else:
                    raise ValueError("Unsupported action.")

                state = self._state_for_player(game, player_id)

        self.broadcast(game_id)
        return state

    def _select_character(self, game: Game, player: Player, payload: dict | None) -> None:
        if game.phase != "character_selection":
            raise ValueError("Character selection has ended.")

        payload = payload or {}
        expansion = payload.get("expansion")
        character = payload.get("character")
        choices = EXPANSION_CHARACTERS.get(expansion)
        if choices is None or character not in choices:
            raise ValueError("Invalid character selection.")

        player.character_choices[expansion] = character

        all_done = all(
            all(expansion_key in entry.character_choices for expansion_key in EXPANSION_CHARACTERS.keys())
            for entry in game.players
        )

        if all_done:
            game.phase = "in_turn"
            game.pending_decision = None
            game.turn.dice = [roll_die(), roll_die(), roll_die(), roll_die(), roll_die()]
            game.turn.rolls_left = 2

    def _roll_dice(self, game: Game, keep_indexes: list[int] | None) -> None:
        if game.turn.rolls_left <= 0:
            raise ValueError("No rolls left this turn.")

        keep_set = set(keep_indexes or [])
        next_dice: list[str] = []
        for index, value in enumerate(game.turn.dice):
            if index in keep_set or value == "dynamite":
                next_dice.append(value)
            else:
                next_dice.append(roll_die())

        game.turn.dice = next_dice
        game.turn.rolls_left -= 1

    def _end_turn(self, game: Game) -> None:
        alive_players = [player for player in game.players if player.alive]
        current_index = next((idx for idx, player in enumerate(alive_players) if player.id == game.turn_player_id), -1)
        if current_index == -1:
            raise ValueError("Turn player is not alive.")

        next_player = alive_players[(current_index + 1) % len(alive_players)]
        game.turn_player_id = next_player.id
        game.turn.player_id = next_player.id
        game.turn.dice = [roll_die(), roll_die(), roll_die(), roll_die(), roll_die()]
        game.turn.rolls_left = 2

    def _state_for_player(self, game: Game, viewer_id: str) -> dict:
        is_player = any(player.id == viewer_id for player in game.players)
        return {
            "id": game.id,
            "status": game.status,
            "phase": game.phase,
            "roomId": game.room_id,
            "turnPlayerId": game.turn_player_id,
            "viewerRole": "player" if is_player else "spectator",
            "players": [
                {
                    "id": player.id,
                    "name": player.name,
                    "hp": player.hp,
                    "arrows": player.arrows,
                    "alive": player.alive,
                    "role": player.role if player.id == viewer_id or player.role == SHERIFF else "Hidden",
                    "characterChoices": player.character_choices if player.id == viewer_id else {},
                }
                for player in game.players
            ],
            "spectators": [self._user_summary(user_id) for user_id in game.spectator_ids],
            "pendingDecision": game.pending_decision,
            "dice": game.turn.dice if game.turn.player_id == viewer_id else [],
            "rollsLeft": game.turn.rolls_left if game.turn.player_id == viewer_id else None,
            "expansions": list(EXPANSION_CHARACTERS.keys()),
        }

    def add_stream(self, game_id: str, queue: asyncio.Queue[str]) -> None:
        with self.lock:
            listeners = self.streams.get(game_id, [])
            listeners.append(queue)
            self.streams[game_id] = listeners

    def remove_stream(self, game_id: str, queue: asyncio.Queue[str]) -> None:
        with self.lock:
            listeners = self.streams.get(game_id, [])
            self.streams[game_id] = [entry for entry in listeners if entry is not queue]

    def broadcast(self, game_id: str) -> None:
        with self.lock:
            listeners = list(self.streams.get(game_id, []))

        payload = {"gameId": game_id, "at": timestamp()}
        event_data = f"event: state_changed\\ndata: {json.dumps(payload)}\\n\\n"
        for queue in listeners:
            try:
                queue.put_nowait(event_data)
            except asyncio.QueueFull:
                continue

    def _ensure_session_capacity(self) -> None:
        active_rooms = sum(1 for room in self.rooms.values() if room.status == "waiting")
        active_games = sum(1 for game in self.games.values() if game.status == "active")
        if active_rooms + active_games >= ROOM_OR_GAME_LIMIT:
            raise ValueError("Room or game limit reached.")

    def _ensure_user_available(
        self,
        user_id: str,
        ignore_room_id: str | None = None,
        ignore_game_id: str | None = None,
    ) -> None:
        for room in self.rooms.values():
            if room.id == ignore_room_id or room.status != "waiting":
                continue
            if user_id in room.player_ids or user_id in room.spectator_ids:
                raise ValueError("User is already in another room.")

        for game in self.games.values():
            if game.id == ignore_game_id or game.status != "active":
                continue
            if any(player.id == user_id for player in game.players) or user_id in game.spectator_ids:
                raise ValueError("User is already in another active game.")

    def _require_known_user(self, user_id: str) -> None:
        if user_id not in self.users:
            raise ValueError("Unknown user.")

    def _require_room(self, room_id: str) -> Room:
        room = self.rooms.get(room_id)
        if room is None:
            raise ValueError("Room not found.")
        return room

    def _ensure_room_member(self, room: Room, user_id: str) -> None:
        self._require_known_user(user_id)
        if user_id not in room.player_ids and user_id not in room.spectator_ids:
            raise ValueError("User is not in this room.")

    def _user_summary(self, user_id: str) -> dict:
        user = self.users[user_id]
        return {"id": user_id, "name": user["name"]}

    def _room_summary(self, room: Room) -> dict:
        return {
            "id": room.id,
            "name": room.name,
            "status": room.status,
            "hostUserId": room.host_user_id,
            "playerCount": len(room.player_ids),
            "spectatorCount": len(room.spectator_ids),
            "playerLimit": ROOM_PLAYER_LIMIT,
            "spectatorLimit": ROOM_SPECTATOR_LIMIT,
            "toggles": room.toggles,
        }

    def _room_view(self, room: Room) -> dict:
        return {
            **self._room_summary(room),
            "players": [self._user_summary(user_id) for user_id in room.player_ids],
            "spectators": [self._user_summary(user_id) for user_id in room.spectator_ids],
            "gameId": room.game_id,
            "chat": [
                {
                    "id": message.id,
                    "userId": message.user_id,
                    "userName": self.users[message.user_id]["name"],
                    "text": message.text,
                    "createdAt": message.created_at,
                }
                for message in room.chat
            ],
        }

    def _game_summary(self, game: Game) -> dict:
        return {
            "id": game.id,
            "status": game.status,
            "phase": game.phase,
            "roomId": game.room_id,
            "playerCount": len(game.players),
            "spectatorCount": len(game.spectator_ids),
            "spectatorLimit": ROOM_SPECTATOR_LIMIT,
            "players": [{"id": player.id, "name": player.name} for player in game.players],
        }
