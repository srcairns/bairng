from __future__ import annotations

import asyncio
import json
from datetime import datetime, timezone

from fastapi import FastAPI, Query
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse, StreamingResponse
from pydantic import BaseModel

from .game_store import GameStore


class CreateUserRequest(BaseModel):
    name: str


class JoinMatchmakingRequest(BaseModel):
    userId: str


class CreateRoomRequest(BaseModel):
    userId: str
    name: str | None = None


class JoinRoomRequest(BaseModel):
    userId: str
    asSpectator: bool = False


class UpdateRoomMembershipRequest(BaseModel):
    userId: str
    spectating: bool


class UpdateRoomTogglesRequest(BaseModel):
    userId: str
    toggles: dict[str, bool]


class RoomMessageRequest(BaseModel):
    userId: str
    text: str


class SpectateGameRequest(BaseModel):
    userId: str


class ActionRequest(BaseModel):
    playerId: str
    confirm: bool
    action: dict


app = FastAPI(title="Bairng Server")
store = GameStore()

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)


def bad_request(message: str) -> JSONResponse:
    return JSONResponse(status_code=400, content={"error": message})


@app.get("/health")
def health() -> dict:
    return {"ok": True}


@app.post("/users", status_code=201)
def create_user(payload: CreateUserRequest):
    name = payload.name.strip()
    if not name:
        return bad_request("A non-empty name is required.")
    return store.create_user(name)


@app.post("/matchmaking/join")
def join_matchmaking(payload: JoinMatchmakingRequest):
    try:
        return store.join_matchmaking(payload.userId)
    except ValueError as error:
        return bad_request(str(error))


@app.get("/rooms")
def list_rooms():
    return store.list_rooms()


@app.post("/rooms", status_code=201)
def create_room(payload: CreateRoomRequest):
    try:
        return store.create_room(payload.userId, payload.name)
    except ValueError as error:
        return bad_request(str(error))


@app.get("/rooms/{room_id}")
def get_room(room_id: str, user_id: str = Query(alias="userId")):
    try:
        return store.get_room(room_id, user_id)
    except ValueError as error:
        return bad_request(str(error))


@app.post("/rooms/{room_id}/join")
def join_room(room_id: str, payload: JoinRoomRequest):
    try:
        return store.join_room(room_id, payload.userId, payload.asSpectator)
    except ValueError as error:
        return bad_request(str(error))


@app.post("/rooms/{room_id}/membership")
def update_room_membership(room_id: str, payload: UpdateRoomMembershipRequest):
    try:
        return store.set_room_membership(room_id, payload.userId, payload.spectating)
    except ValueError as error:
        return bad_request(str(error))


@app.post("/rooms/{room_id}/toggles")
def update_room_toggles(room_id: str, payload: UpdateRoomTogglesRequest):
    try:
        return store.set_room_toggles(room_id, payload.userId, payload.toggles)
    except ValueError as error:
        return bad_request(str(error))


@app.post("/rooms/{room_id}/messages")
def add_room_message(room_id: str, payload: RoomMessageRequest):
    try:
        return store.add_room_message(room_id, payload.userId, payload.text)
    except ValueError as error:
        return bad_request(str(error))


@app.post("/rooms/{room_id}/start")
def start_room(room_id: str, payload: JoinMatchmakingRequest):
    try:
        return store.start_room(room_id, payload.userId)
    except ValueError as error:
        return bad_request(str(error))


@app.get("/games")
def list_games():
    return store.list_games()


@app.post("/games/{game_id}/spectate")
def spectate_game(game_id: str, payload: SpectateGameRequest):
    try:
        return store.spectate_game(game_id, payload.userId)
    except ValueError as error:
        return bad_request(str(error))


@app.get("/games/{game_id}/state")
def game_state(game_id: str, player_id: str = Query(alias="playerId")):
    try:
        return store.get_state_for_player(game_id, player_id)
    except ValueError as error:
        return bad_request(str(error))


@app.post("/games/{game_id}/actions")
def game_action(game_id: str, payload: ActionRequest):
    if not payload.confirm:
        return bad_request("Action must be explicitly confirmed.")

    try:
        return store.submit_action(game_id, payload.playerId, payload.action)
    except ValueError as error:
        return bad_request(str(error))


@app.get("/games/{game_id}/stream", response_model=None)
async def game_stream(game_id: str, player_id: str = Query(alias="playerId")):
    try:
        store.get_state_for_player(game_id, player_id)
    except ValueError as error:
        return bad_request(str(error))

    queue: asyncio.Queue[str] = asyncio.Queue(maxsize=100)
    store.add_stream(game_id, queue)

    async def event_generator():
        connected = {
            "gameId": game_id,
            "at": datetime.now(timezone.utc).isoformat(),
        }
        yield f"event: connected\\ndata: {json.dumps(connected)}\\n\\n"
        try:
            while True:
                payload = await queue.get()
                yield payload
        finally:
            store.remove_stream(game_id, queue)

    return StreamingResponse(event_generator(), media_type="text/event-stream")
