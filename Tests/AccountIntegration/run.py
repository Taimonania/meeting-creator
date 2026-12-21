import http.server
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
from urllib.parse import parse_qs, urlsplit


class Graph(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, status, value):
        self.entry["status"] = status
        data = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        try:
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def handle_graph(self):
        path = urlsplit(self.path).path.removeprefix("/v1.0")
        token = self.headers.get("Authorization", "").removeprefix("Bearer ")
        method = self.command
        size = int(self.headers.get("Content-Length", "0"))
        body = json.loads(self.rfile.read(size)) if size else {}
        entry = {"token": token, "method": method, "path": path}
        self.entry = entry
        self.server.calls.append(entry)
        if token not in {"fixture-a", "fixture-b"}:
            return self.reply(401, {"error": {"code": "UnexpectedBearer"}})
        if method == "POST" and path == "/me/events":
            expected = {"UI B": "fixture-b", "UI A": "fixture-a", "CLI B": "fixture-b", "MCP A": "fixture-a"}
            name = body.get("subject")
            entry["subject"] = name
            entry["attendees"] = [p["emailAddress"]["address"] for p in body["attendees"]]
            if expected.get(name) != token:
                return self.reply(403, {"error": {"code": "WrongOrganizer"}})
            meeting = name.lower().replace(" ", "-")
            self.server.meetings[meeting] = (token, False, None)
            url = f"https://teams.example.invalid/{meeting}"
            return self.reply(201, {"id": meeting, "onlineMeeting": {"joinUrl": url}})
        if path == "/me/onlineMeetings" and method == "GET":
            meeting = urlsplit(self.path).query
            options = [self.options(key, ready, language) for key, (owner, ready, language) in self.server.meetings.items()
                       if owner == token and key in meeting]
            return self.reply(200, {"value": options})
        if path.startswith("/me/onlineMeetings/"):
            meeting = path.rsplit("/", 1)[-1]
            owner, ready, language = self.server.meetings[meeting]
            if owner != token:
                return self.reply(403, {"error": {"code": "WrongOrganizer"}})
            if method == "PATCH":
                if body.get("recordAutomatically") is not True:
                    return self.reply(400, {"error": {"code": "MissingRecording"}})
                language = body.get("meetingSpokenLanguageTag")
                expected = {"cli-b": "en-GB", "mcp-a": "fr-FR"}.get(meeting, "de-DE")
                if language != expected:
                    return self.reply(400, {"error": {"code": "UnexpectedSpokenLanguage"}})
                self.server.meetings[meeting] = (owner, True, language)
                return self.reply(200, self.options(meeting, True, language))
            return self.reply(200, self.options(meeting, ready, language))
        if path == "/me/calendarView" and method == "GET":
            return self.reply(200, {"value": []})
        if path == "/users" and method == "GET":
            filters = parse_qs(urlsplit(self.path).query).get("$filter", [""])[0]
            term = next((name for name in ("Duo", "Ausfall", "Langsam", "Suchperson") if name in filters), "")
            entry["query"] = term
            if term == "Duo":
                email = "gast@example.invalid" if token == "fixture-a" else "GAST@example.invalid"
                return self.reply(200, {"value": [{"displayName": "Gemeinsamer Gast", "mail": email}]})
            if term == "Ausfall" and token == "fixture-b":
                return self.reply(503, {"error": {"code": "FixtureUnavailable"}})
            if term == "Langsam" and token == "fixture-b":
                entry["delaySeconds"] = 6
                time.sleep(6)
            email = "anna@firma-a.example.invalid" if token == "fixture-a" else "ben@firma-b.example.invalid"
            return self.reply(200, {"value": [{"displayName": "Suchperson", "mail": email}]})
        return self.reply(404, {"error": {"code": "UnexpectedRoute"}})

    def options(self, meeting, ready, language):
        return {"id": meeting, "recordAutomatically": ready, "allowRecording": True, "allowTranscription": True,
                "meetingSpokenLanguageTag": language}

    do_GET = handle_graph
    do_POST = handle_graph
    do_PATCH = handle_graph


def run(binary, output):
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as temp, http.server.ThreadingHTTPServer(("127.0.0.1", 0), Graph) as server:
        server.calls = []
        server.meetings = {}
        threading.Thread(target=server.serve_forever, daemon=True).start()
        fixture = Path(temp)
        (fixture / "graph-port").write_text(str(server.server_port))
        command = [str(binary), "--account-fixture", str(fixture)]

        def invoke(*args, stdin=None):
            return subprocess.run(command + list(args), input=stdin, text=True, capture_output=True, timeout=40, check=False)

        def checked(*args, stdin=None):
            result = invoke(*args, stdin=stdin)
            if result.returncode:
                raise RuntimeError(f"{args[0]} failed ({result.returncode})\n{result.stdout}{result.stderr}")
            return result.stdout

        a, b = "alex@firma-a.example.invalid", "bea@firma-b.example.invalid"
        try:
            print(checked("--ui-test", "--ui-test-accounts", "--screenshot", str(output / "composer.png")), end="")
            assert (output / "composer.png").stat().st_size > 0
            assert (output / "settings.png").stat().st_size > 0
            posts = [call for call in server.calls if call["method"] == "POST"]
            assert [(call["subject"], call["token"]) for call in posts] == [("UI B", "fixture-b"), ("UI A", "fixture-a")]
            assert set(posts[0]["attendees"]) == {"anna@firma-a.example.invalid", "team@example.invalid"}, posts[0]
            assert server.meetings == {"ui-b": ("fixture-b", True, "de-DE"), "ui-a": ("fixture-a", True, "de-DE")}
            assert {call["token"] for call in server.calls if call["path"] == "/me/calendarView"} == {"fixture-a", "fixture-b"}
            assert {call["token"] for call in server.calls if call["path"] == "/users"} == {"fixture-a", "fixture-b"}

            for upn in [a, b]:
                presets = json.loads(checked("presets", "--account", upn))
                assert [preset["name"] for preset in presets] == ["Team Alle"]
            assert (output / "search.png").stat().st_size > 0
            assert (output / "search-unavailable.png").stat().st_size > 0
            assert any(call.get("query") == "Ausfall" and call["token"] == "fixture-b" and call["status"] == 503
                       for call in server.calls)
            assert any(call.get("query") == "Langsam" and call["token"] == "fixture-b" and call.get("delaySeconds") == 6
                       for call in server.calls)
            shared = json.loads(checked("search", "Duo"))
            assert len(shared) == 1 and shared[0]["email"].lower() == "gast@example.invalid"
            assert {person["email"] for person in json.loads(checked("search", "Suchperson", "--account", b))} == {
                "anna@firma-a.example.invalid", "ben@firma-b.example.invalid",
            }
            defaults = ["defaults", "write", f"MeetingCreator.AccountFixture.{fixture.name}", "MeetingCreatorDirectoryScope",
                        "-string", "sender"]
            subprocess.run(defaults, check=True)
            assert json.loads(checked("search", "Suchperson", "--account", b))[0]["email"] == "ben@firma-b.example.invalid"
            assert json.loads(checked("search", "Suchperson"))[0]["email"] == "anna@firma-a.example.invalid"
            subprocess.run(["defaults", "write", f"MeetingCreator.AccountFixture.{fixture.name}",
                            "MeetingRecordingLanguage", "-string", "fr-FR"], check=True)
            cli = json.loads(checked("create", "--title", "CLI B", "--recording-language", "en-GB",
                                     "--start", "tomorrow 13:30", "--preset", "Team Alle", "--account", b))
            assert cli["recordingLanguage"] == "en-GB"
            requests = [
                {"name": "search_people", "arguments": {"query": "Suchperson", "account": b}},
                {"name": "create_meeting", "arguments": {"title": "MCP A", "start": "tomorrow 13:30", "presets": ["Team Alle"], "account": a}},
                {"name": "create_meeting", "arguments": {"title": "Wrong account", "start": "tomorrow 13:30", "account": "unknown@example.invalid"}},
            ]
            stdin = "".join(json.dumps({"jsonrpc": "2.0", "id": index, "method": "tools/call", "params": request}) + "\n"
                            for index, request in enumerate(requests))
            results = [json.loads(line)["result"] for line in checked("mcp", stdin=stdin).splitlines()]
            assert [person["email"] for person in json.loads(results[0]["content"][0]["text"])] == ["ben@firma-b.example.invalid"]
            subprocess.run(defaults[:-1] + ["all"], check=True)
            merged_request = json.dumps({"jsonrpc": "2.0", "id": 0, "method": "tools/call", "params": requests[0]}) + "\n"
            merged = json.loads(checked("mcp", stdin=merged_request))["result"]
            assert {person["email"] for person in json.loads(merged["content"][0]["text"])} == {
                "anna@firma-a.example.invalid", "ben@firma-b.example.invalid",
            }
            assert results[1]["isError"] is False
            assert results[2]["isError"] is True
            assert json.loads(results[1]["content"][0]["text"])["recordingLanguage"] == "fr-FR"
            assert server.meetings["cli-b"] == ("fixture-b", True, "en-GB")
            assert server.meetings["mcp-a"] == ("fixture-a", True, "fr-FR")
            assert all(call["attendees"] == ["team@example.invalid"] for call in server.calls
                       if call.get("subject") in {"CLI B", "MCP A"})
            for count in (1, 2, 5):
                with tempfile.TemporaryDirectory() as settings_temp:
                    settings_fixture = Path(settings_temp)
                    (settings_fixture / "graph-port").write_text(str(server.server_port))
                    ids = list("abcde"[:count])
                    (settings_fixture / "fixture-accounts.json").write_text(json.dumps(ids))
                    (settings_fixture / "fixture-expired-account").write_text(ids[-1])
                    strip = output / f"accounts-{count}-strip.png"
                    try:
                        result = subprocess.run([str(binary), "--account-fixture", settings_temp,
                                                 "--ui-test", "--ui-test-account-settings", "--screenshot", str(strip)],
                                                text=True, capture_output=True, timeout=40)
                        if result.returncode:
                            raise RuntimeError(f"Account settings fixture failed ({count})\n{result.stdout}{result.stderr}")
                        print(result.stdout, end="")
                        assert strip.stat().st_size > 0
                        assert (output / f"accounts-{count}-detail.png").stat().st_size > 0
                    finally:
                        subprocess.run(["defaults", "delete", f"MeetingCreator.AccountFixture.{settings_fixture.name}"],
                                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            print("Account integration passed for App, CLI and MCP.")
        finally:
            (output / "graph.jsonl").write_text("".join(json.dumps(call) + "\n" for call in server.calls))
            subprocess.run(["defaults", "delete", f"MeetingCreator.AccountFixture.{fixture.name}"],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            server.shutdown()


if __name__ == "__main__":
    run(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve())
