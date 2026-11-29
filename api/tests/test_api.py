from fastapi.testclient import TestClient

import main

client = TestClient(main.app)


def test_health():
    r = client.get("/health")
    assert r.status_code == 200
    assert r.json() == {"status": "ok"}


def test_version_has_version_and_environment():
    r = client.get("/api/version")
    assert r.status_code == 200
    body = r.json()
    assert "version" in body
    assert "environment" in body


def test_ready_returns_503_when_database_is_down(monkeypatch):
    def broken():
        raise Exception("no database")

    monkeypatch.setattr(main, "connect", broken)
    assert client.get("/ready").status_code == 503


def test_empty_note_is_rejected():
    assert client.post("/api/notes", json={"text": ""}).status_code == 422


def test_note_over_200_characters_is_rejected():
    assert client.post("/api/notes", json={"text": "x" * 201}).status_code == 422
