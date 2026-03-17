import "dart:async";
import "dart:convert";

import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:http/http.dart" as http;

void main() {
  runApp(const BairngApp());
}

class BairngApp extends StatelessWidget {
  const BairngApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: "Bairng",
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        useMaterial3: true,
      ),
      home: const GameScreen(),
    );
  }
}

class GameScreen extends StatefulWidget {
  const GameScreen({super.key});

  @override
  State<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends State<GameScreen> {
  final TextEditingController _serverUrl = TextEditingController(text: "http://localhost:3001");
  final TextEditingController _playerName = TextEditingController();
  final TextEditingController _roomName = TextEditingController();
  final TextEditingController _roomCode = TextEditingController();
  final TextEditingController _chatMessage = TextEditingController();

  String? _userId;
  String? _userName;
  String? _roomId;
  Map<String, dynamic>? _room;
  String? _gameId;
  Map<String, dynamic>? _game;
  List<Map<String, dynamic>> _availableRooms = const [];
  List<Map<String, dynamic>> _availableGames = const [];
  String _connectionStatus = "Disconnected";
  String _errorLog = "";
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    final inviteRoom = Uri.base.queryParameters["room"];
    if (inviteRoom != null && inviteRoom.isNotEmpty) {
      _roomCode.text = inviteRoom;
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _serverUrl.dispose();
    _playerName.dispose();
    _roomName.dispose();
    _roomCode.dispose();
    _chatMessage.dispose();
    super.dispose();
  }

  Uri _uri(String path, [Map<String, String>? query]) {
    return Uri.parse("${_serverUrl.text.trim()}$path").replace(queryParameters: query);
  }

  Future<Map<String, dynamic>> _api(
    String path, {
    String method = "GET",
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) async {
    final uri = _uri(path, query);
    final headers = {"Content-Type": "application/json"};

    late final http.Response response;
    if (method == "POST") {
      response = await http.post(uri, headers: headers, body: jsonEncode(body ?? {}));
    } else {
      response = await http.get(uri, headers: headers);
    }

    final decoded = response.body.isEmpty ? <String, dynamic>{} : jsonDecode(response.body) as Map<String, dynamic>;
    if (response.statusCode >= 400) {
      throw Exception(decoded["error"] ?? decoded["detail"] ?? "Request failed");
    }

    return decoded;
  }

  void _logError(String message) {
    final stamp = DateTime.now().toUtc().toIso8601String();
    setState(() {
      _errorLog = "[$stamp] $message\n$_errorLog";
      if (_errorLog.length > 5000) {
        _errorLog = _errorLog.substring(0, 5000);
      }
    });
  }

  Future<void> _refreshGame() async {
    if (_gameId == null || _userId == null) {
      return;
    }

    final game = await _api(
      "/games/$_gameId/state",
      query: {"playerId": _userId!},
    );

    setState(() {
      _game = game;
    });
  }

  Future<void> _refreshLobby() async {
    final rooms = await _api("/rooms");
    final games = await _api("/games");

    setState(() {
      _availableRooms = ((rooms["rooms"] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((entry) => entry.map((key, value) => MapEntry(key.toString(), value)))
          .toList());
      _availableGames = ((games["games"] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((entry) => entry.map((key, value) => MapEntry(key.toString(), value)))
          .toList());
    });
  }

  Future<void> _refreshRoom() async {
    if (_roomId == null || _userId == null) {
      return;
    }

    final room = await _api(
      "/rooms/$_roomId",
      query: {"userId": _userId!},
    );

    setState(() {
      _room = room;
      _roomId = (room["id"] ?? room["roomId"] ?? _roomId) as String?;
    });

    final startedGameId = room["gameId"] as String?;
    if (startedGameId != null && startedGameId.isNotEmpty) {
      _gameId = startedGameId;
      await _refreshGame();
    }
    await _refreshLobby();
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(milliseconds: 1500), (_) async {
      try {
        if (_gameId != null) {
          await _refreshGame();
        } else if (_roomId != null) {
          await _refreshRoom();
        } else {
          await _refreshLobby();
        }
        setState(() {
          _connectionStatus = "Connected";
        });
      } catch (error) {
        setState(() {
          _connectionStatus = "Reconnecting...";
        });
        _logError(error.toString());
      }
    });
  }

  Future<void> _ensureUser() async {
    if (_userId != null) {
      return;
    }

    final name = _playerName.text.trim();
    if (name.isEmpty) {
      throw Exception("Player name is required.");
    }

    final user = await _api(
      "/users",
      method: "POST",
      body: {"name": name},
    );

    setState(() {
      _userId = user["id"] as String;
      _userName = name;
      _connectionStatus = "Registered as $name";
    });
    await _refreshLobby();
  }

  Future<void> _createUser() async {
    try {
      await _ensureUser();
      _startPolling();
    } catch (error) {
      _logError(error.toString());
    }
  }

  Future<void> _createRoom() async {
    try {
      await _ensureUser();
      final requestedName = _roomName.text.trim();
      final room = await _api(
        "/rooms",
        method: "POST",
        body: {
          "userId": _userId,
          if (requestedName.isNotEmpty) "name": requestedName,
        },
      );

      setState(() {
        _room = room;
        _roomId = (room["id"] ?? room["roomId"]) as String?;
        _gameId = room["gameId"] as String?;
        _game = null;
        _connectionStatus = "Joined room ${_roomId ?? ""}".trim();
      });
      _roomCode.text = _roomId ?? "";
      await _refreshLobby();
      _startPolling();
    } catch (error) {
      _logError(error.toString());
    }
  }

  Future<void> _joinRoom() async {
    try {
      await _ensureUser();
      final roomCode = _extractRoomCode(_roomCode.text);
      if (roomCode.isEmpty) {
        throw Exception("Invite link or room code is required.");
      }

      final room = await _api(
        "/rooms/$roomCode/join",
        method: "POST",
        body: {"userId": _userId},
      );

      setState(() {
        _room = room;
        _roomId = (room["id"] ?? room["roomId"] ?? roomCode) as String?;
        _gameId = room["gameId"] as String?;
        _game = null;
        _connectionStatus = "Joined room $_roomId";
      });
      await _refreshLobby();
      _startPolling();
    } catch (error) {
      _logError(error.toString());
    }
  }

  Future<void> _startRoomGame() async {
    if (_roomId == null) {
      return;
    }

    try {
      final response = await _api(
        "/rooms/$_roomId/start",
        method: "POST",
        body: {"userId": _userId},
      );

      final gameId = response["gameId"] as String?;
      setState(() {
        _room = response;
        _gameId = gameId;
        _connectionStatus = gameId == null ? "Room updated" : "Game started";
      });

      if (_gameId != null) {
        await _refreshGame();
      } else {
        await _refreshRoom();
      }
      await _refreshLobby();
      _startPolling();
    } catch (error) {
      _logError(error.toString());
    }
  }

  Future<void> _setSpectating(bool spectating) async {
    if (_roomId == null || _userId == null) {
      return;
    }

    try {
      final room = await _api(
        "/rooms/$_roomId/membership",
        method: "POST",
        body: {"userId": _userId, "spectating": spectating},
      );
      setState(() {
        _room = room;
      });
      await _refreshLobby();
    } catch (error) {
      _logError(error.toString());
    }
  }

  Future<void> _setTurnbasedFriendly(bool value) async {
    if (_roomId == null || _userId == null) {
      return;
    }

    try {
      final room = await _api(
        "/rooms/$_roomId/toggles",
        method: "POST",
        body: {
          "userId": _userId,
          "toggles": {"turnbasedFriendly": value},
        },
      );
      setState(() {
        _room = room;
      });
      await _refreshLobby();
    } catch (error) {
      _logError(error.toString());
    }
  }

  Future<void> _sendRoomMessage() async {
    if (_roomId == null || _userId == null) {
      return;
    }

    final text = _chatMessage.text.trim();
    if (text.isEmpty) {
      return;
    }

    try {
      final room = await _api(
        "/rooms/$_roomId/messages",
        method: "POST",
        body: {"userId": _userId, "text": text},
      );
      setState(() {
        _room = room;
        _chatMessage.clear();
      });
    } catch (error) {
      _logError(error.toString());
    }
  }

  Future<void> _spectateGame(String gameId) async {
    try {
      await _ensureUser();
      final game = await _api(
        "/games/$gameId/spectate",
        method: "POST",
        body: {"userId": _userId},
      );
      setState(() {
        _roomId = null;
        _room = null;
        _gameId = gameId;
        _game = game;
        _connectionStatus = "Spectating game $gameId";
      });
      await _refreshLobby();
      _startPolling();
    } catch (error) {
      _logError(error.toString());
    }
  }

  Future<void> _quickMatch() async {
    try {
      await _ensureUser();

      setState(() {
        _roomId = null;
        _room = null;
        _gameId = null;
        _game = null;
      });

      Map<String, dynamic> match;
      do {
        match = await _api(
          "/matchmaking/join",
          method: "POST",
          body: {"userId": _userId},
        );

        if (match["status"] == "queued") {
          setState(() {
            _connectionStatus = "Queued (${match["queuedPlayers"]}/4). Retry in 1.5s";
          });
          await Future<void>.delayed(const Duration(milliseconds: 1500));
        }
      } while (match["status"] == "queued");

      _gameId = match["gameId"] as String;
      await _refreshGame();
      await _refreshLobby();
      _startPolling();
    } catch (error) {
      _logError(error.toString());
    }
  }

  Future<void> _sendAction(Map<String, dynamic> action) async {
    if (_gameId == null || _userId == null) {
      return;
    }

    final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text("Confirm action"),
            content: Text("Send action: ${action["type"]}?"),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text("Cancel")),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text("Confirm")),
            ],
          ),
        ) ??
        false;

    if (!confirmed) {
      return;
    }

    try {
      await _api(
        "/games/$_gameId/actions",
        method: "POST",
        body: {
          "playerId": _userId,
          "confirm": true,
          "action": action,
        },
      );
      await _refreshGame();
    } catch (error) {
      _logError(error.toString());
    }
  }

  Widget _buildActions() {
    final game = _game;
    if (game == null) {
      return const SizedBox.shrink();
    }

    final phase = game["phase"] as String? ?? "";
    if (phase == "character_selection") {
      final expansions = (game["expansions"] as List<dynamic>? ?? []).cast<String>();
      const optionsByExpansion = {
        "base": ["Bart Cassidy", "Calamity Janet", "Jesse Jones", "Jourdonnais"],
        "oldSaloon": ["Madam Yto", "Bill Noface", "Tequila Joe", "Dutch Will"],
      };

      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text("Choose one character from each expansion."),
          const SizedBox(height: 8),
          for (final expansion in expansions) ...[
            Text(expansion, style: const TextStyle(fontWeight: FontWeight.bold)),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final character in (optionsByExpansion[expansion] ?? const <String>[]))
                  OutlinedButton(
                    onPressed: () => _sendAction({
                      "type": "select_character",
                      "payload": {"expansion": expansion, "character": character},
                    }),
                    child: Text(character),
                  ),
              ],
            ),
            const SizedBox(height: 8),
          ],
        ],
      );
    }

    return Wrap(
      spacing: 8,
      children: [
        FilledButton(
          onPressed: () => _sendAction({"type": "roll", "payload": {"keep": <int>[]}}),
          child: const Text("Roll Dice"),
        ),
        OutlinedButton(
          onPressed: () => _sendAction({"type": "end_turn", "payload": {}}),
          child: const Text("End Turn"),
        ),
      ],
    );
  }

  Widget _buildPlayers() {
    final players = (_game?["players"] as List<dynamic>? ?? []);
    if (players.isEmpty) {
      return const Text("No players");
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final raw in players)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              "${raw["name"]} | hp=${raw["hp"]} | arrows=${raw["arrows"]} | role=${raw["role"]} | chars=${(raw["characterChoices"] as Map<String, dynamic>).values.join(", ").isEmpty ? "-" : (raw["characterChoices"] as Map<String, dynamic>).values.join(", ")}",
            ),
          ),
      ],
    );
  }

  List<Map<String, dynamic>> _entriesFromRoomField(String key) {
    final raw = _room?[key];
    if (raw is! List) {
      return const [];
    }

    // Room payloads may evolve; normalize to a simple map list for display.
    return raw
        .whereType<Map>()
        .map((entry) => entry.map((roomKey, value) => MapEntry(roomKey.toString(), value)))
        .toList();
  }

  String _extractRoomCode(String rawValue) {
    final trimmed = rawValue.trim();
    if (trimmed.isEmpty) {
      return "";
    }

    final parsed = Uri.tryParse(trimmed);
    if (parsed != null) {
      final fromQuery = parsed.queryParameters["room"];
      if (fromQuery != null && fromQuery.isNotEmpty) {
        return fromQuery;
      }
    }

    return trimmed;
  }

  String _inviteLinkForRoom(String roomId) {
    final base = Uri.base;
    return base.replace(queryParameters: {"room": roomId}).toString();
  }

  Future<void> _copyInviteLink() async {
    if (_roomId == null) {
      return;
    }

    final inviteLink = _inviteLinkForRoom(_roomId!);
    await Clipboard.setData(ClipboardData(text: inviteLink));
    if (!mounted) {
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text("Invite link copied to clipboard")),
    );
  }

  Widget _buildRoomSection() {
    final players = _entriesFromRoomField("players");
    final spectators = _entriesFromRoomField("spectators");
    final chat = _entriesFromRoomField("chat");
    final roomName = (_room?["name"] ?? _room?["roomName"] ?? "Room").toString();
    final roomCode = (_room?["id"] ?? _room?["roomId"] ?? _roomId ?? "-").toString();
    final hostId = (_room?["hostUserId"] ?? _room?["hostId"])?.toString();
    final isHost = hostId != null && hostId == _userId;
    final isSpectator = spectators.any((entry) => entry["id"] == _userId);
    final toggles = (_room?["toggles"] as Map<String, dynamic>? ?? const <String, dynamic>{});
    final status = (_room?["status"] ?? "waiting").toString();
    final turnbasedFriendly = toggles["turnbasedFriendly"] == true;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text("Room: $roomName", style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text("Code: $roomCode | Status: $status"),
            if (hostId != null) Text("Host: ${hostId == _userId ? "You" : hostId}"),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: _copyInviteLink,
                  child: const Text("Copy Invite Link"),
                ),
                SelectableText(
                  _inviteLinkForRoom(roomCode),
                ),
              ],
            ),
            if (toggles.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text("Toggles: ${toggles.entries.map((entry) => "${entry.key}=${entry.value}").join(" | ")}"),
            ],
            const SizedBox(height: 12),
            Text("Players (${players.length})", style: const TextStyle(fontWeight: FontWeight.bold)),
            if (players.isEmpty)
              const Text("No players in room yet.")
            else
              for (final player in players)
                Text(
                  "${player["name"] ?? player["userName"] ?? player["id"] ?? "Unknown"}${player["id"] == _userId ? " (You)" : ""}",
                ),
            const SizedBox(height: 12),
            Text("Spectators (${spectators.length})", style: const TextStyle(fontWeight: FontWeight.bold)),
            if (spectators.isEmpty)
              const Text("No spectators in room.")
            else
              for (final spectator in spectators)
                Text(
                  "${spectator["name"] ?? spectator["userName"] ?? spectator["id"] ?? "Unknown"}${spectator["id"] == _userId ? " (You)" : ""}",
                ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: _refreshRoom,
                  child: const Text("Refresh Room"),
                ),
                if (isHost)
                  FilledButton(
                    onPressed: _startRoomGame,
                    child: const Text("Start Game"),
                  ),
                OutlinedButton(
                  onPressed: () => _setSpectating(!isSpectator),
                  child: Text(isSpectator ? "Join as Player" : "Switch to Spectator"),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SwitchListTile(
              value: turnbasedFriendly,
              onChanged: isHost ? _setTurnbasedFriendly : null,
              contentPadding: EdgeInsets.zero,
              title: const Text("Turnbased friendly"),
            ),
            const SizedBox(height: 12),
            Text("Chat", style: const TextStyle(fontWeight: FontWeight.bold)),
            if (chat.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text("No messages yet."),
              )
            else
              ...chat.map(
                (message) => Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text("${message["userName"] ?? message["userId"]}: ${message["text"]}"),
                ),
              ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _chatMessage,
                    decoration: const InputDecoration(labelText: "Send message"),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _sendRoomMessage,
                  child: const Text("Send"),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLobbySection() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: _refreshLobby,
                  child: const Text("Refresh Lobby"),
                ),
                Text("Rooms: ${_availableRooms.length} | Games: ${_availableGames.length}"),
              ],
            ),
            const SizedBox(height: 12),
            Text("Open Rooms", style: Theme.of(context).textTheme.titleMedium),
            if (_availableRooms.isEmpty)
              const Text("No open rooms.")
            else
              ..._availableRooms.map(
                (room) => Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        "${room["name"]} [${room["id"]}] ${room["playerCount"]}/${room["playerLimit"]} players, ${room["spectatorCount"]}/${room["spectatorLimit"]} spectators",
                      ),
                      OutlinedButton(
                        onPressed: () {
                          _roomCode.text = room["id"].toString();
                          _joinRoom();
                        },
                        child: const Text("Join"),
                      ),
                      OutlinedButton(
                        onPressed: () {
                          _roomCode.text = room["id"].toString();
                          _joinRoomAsSpectator();
                        },
                        child: const Text("Spectate Room"),
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 16),
            Text("Ongoing Games", style: Theme.of(context).textTheme.titleMedium),
            if (_availableGames.isEmpty)
              const Text("No active games.")
            else
              ..._availableGames.map(
                (game) => Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        "${game["id"]} ${game["playerCount"]} players, ${game["spectatorCount"]}/${game["spectatorLimit"]} spectators",
                      ),
                      OutlinedButton(
                        onPressed: () => _spectateGame(game["id"].toString()),
                        child: const Text("Spectate Game"),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _joinRoomAsSpectator() async {
    try {
      await _ensureUser();
      final roomCode = _extractRoomCode(_roomCode.text);
      if (roomCode.isEmpty) {
        throw Exception("Invite link or room code is required.");
      }

      final room = await _api(
        "/rooms/$roomCode/join",
        method: "POST",
        body: {"userId": _userId, "asSpectator": true},
      );

      setState(() {
        _room = room;
        _roomId = (room["id"] ?? room["roomId"] ?? roomCode) as String?;
        _gameId = room["gameId"] as String?;
        _game = null;
        _connectionStatus = "Spectating room $_roomId";
      });
      await _refreshLobby();
      _startPolling();
    } catch (error) {
      _logError(error.toString());
    }
  }

  Widget _buildTurn() {
    if (_game == null) {
      return const SizedBox.shrink();
    }

    final dice = (_game!["dice"] as List<dynamic>? ?? []).cast<String>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text("Turn player: ${_game!["turnPlayerId"]} | phase: ${_game!["phase"]}"),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            for (var i = 0; i < dice.length; i++) Chip(label: Text("#${i + 1} ${dice[i]}")),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("Bairng Client (Flutter)")),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: ListView(
          children: [
            TextField(
              controller: _serverUrl,
              decoration: const InputDecoration(labelText: "Server URL"),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _playerName,
              decoration: const InputDecoration(labelText: "Player Name"),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(onPressed: _createUser, child: const Text("Create User")),
                OutlinedButton(onPressed: _quickMatch, child: const Text("Quick Match")),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _roomName,
              decoration: const InputDecoration(labelText: "New Room Name"),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(onPressed: _createRoom, child: const Text("Create Room")),
                SizedBox(
                  width: 280,
                  child: TextField(
                    controller: _roomCode,
                    decoration: const InputDecoration(labelText: "Invite Link or Room Code"),
                  ),
                ),
                OutlinedButton(onPressed: _joinRoom, child: const Text("Join Room")),
                OutlinedButton(onPressed: _joinRoomAsSpectator, child: const Text("Spectate Room")),
              ],
            ),
            const SizedBox(height: 12),
            Text("Connection: $_connectionStatus"),
            const SizedBox(height: 4),
            Text("User: ${_userName ?? "-"} | Room: ${_roomId ?? "-"}"),
            const SizedBox(height: 8),
            _buildLobbySection(),
            const SizedBox(height: 8),
            if (_roomId != null && _gameId == null) ...[
              _buildRoomSection(),
              const SizedBox(height: 8),
            ],
            Text("Game: ${_game?["id"] ?? "-"} | Status: ${_game?["status"] ?? "-"}"),
            const Divider(height: 24),
            const Text("Players", style: TextStyle(fontWeight: FontWeight.bold)),
            _buildPlayers(),
            const Divider(height: 24),
            const Text("Turn", style: TextStyle(fontWeight: FontWeight.bold)),
            _buildTurn(),
            const Divider(height: 24),
            const Text("Actions", style: TextStyle(fontWeight: FontWeight.bold)),
            _buildActions(),
            const Divider(height: 24),
            const Text("Errors", style: TextStyle(fontWeight: FontWeight.bold)),
            SelectableText(_errorLog),
          ],
        ),
      ),
    );
  }
}
