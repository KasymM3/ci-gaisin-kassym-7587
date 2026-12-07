from urllib.parse import parse_qs, urlsplit

import boto3
import pytest
from botocore.stub import ANY, Stubber
from fastapi.testclient import TestClient

from app.config import ConfigError, load_settings
from app.main import create_app
from app.security import check_password
from app.storage import S3Storage

GOOD_KEY = "x" * 40


@pytest.fixture
def app_env(tmp_path, monkeypatch):
    monkeypatch.setenv("SECRET_KEY", GOOD_KEY)
    monkeypatch.setenv("DB_URL", "sqlite://")
    monkeypatch.setenv("STORAGE_BACKEND", "local")
    monkeypatch.setenv("BUCKET", str(tmp_path / "uploads"))
    monkeypatch.setenv("APP_OWNER", "Test Student 123")
    monkeypatch.delenv("PASSWORD_REQUIRE_SYMBOL", raising=False)
    monkeypatch.delenv("PASSWORD_REQUIRE_SYMBOL_FILE", raising=False)
    monkeypatch.delenv("PASSWORD_MIN_LENGTH", raising=False)
    monkeypatch.delenv("PASSWORD_MIN_LENGTH_FILE", raising=False)


@pytest.fixture
def client(app_env):
    with TestClient(create_app()) as c:
        yield c


def test_health_and_ready(client):
    assert client.get("/healthz").json() == {"status": "ok"}
    r = client.get("/readyz")
    assert r.status_code == 200
    assert r.json()["checks"] == {"db": True, "storage": True}


def test_home_and_info_show_owner(client):
    assert "Test Student 123" in client.get("/").text
    info = client.get("/info").json()
    assert info["owner"] == "Test Student 123"
    assert info["db_engine"] == "sqlite"


def test_items_crud(client):
    r = client.post("/api/items", json={"title": "Lab 1", "description": "docker"})
    assert r.status_code == 201
    item_id = r.json()["id"]
    assert client.get(f"/api/items/{item_id}").json()["title"] == "Lab 1"
    r = client.put(f"/api/items/{item_id}", json={"title": "Lab 1 v2"})
    assert r.json()["title"] == "Lab 1 v2"
    assert len(client.get("/api/items").json()) == 1
    assert client.delete(f"/api/items/{item_id}").status_code == 204
    assert client.get(f"/api/items/{item_id}").status_code == 404


def test_attachment_roundtrip(client):
    item_id = client.post("/api/items", json={"title": "with file"}).json()["id"]
    r = client.post(f"/api/items/{item_id}/attachment", files={"file": ("a.txt", b"hello", "text/plain")})
    assert r.json()["attachment_name"] == "a.txt"
    assert client.get(f"/api/items/{item_id}/attachment").content == b"hello"


def test_s3_attachment_download_redirect(app_env, monkeypatch):
    bucket = "campus-test-attachments"
    monkeypatch.setenv("STORAGE_BACKEND", "s3")
    monkeypatch.setenv("BUCKET", bucket)
    monkeypatch.setenv("AWS_ACCESS_KEY_ID", "test-key")
    monkeypatch.setenv("AWS_SECRET_ACCESS_KEY", "test-secret")
    monkeypatch.setenv("AWS_DEFAULT_REGION", "us-east-1")
    monkeypatch.setenv("AWS_IGNORE_CONFIGURED_ENDPOINT_URLS", "true")
    s3 = S3Storage(bucket).client
    monkeypatch.setattr(boto3, "client", lambda *args, **kwargs: s3)

    with Stubber(s3) as stubber, TestClient(create_app()) as client:
        stubber.add_response("list_objects_v2", {}, {"Bucket": bucket, "Prefix": "attachments/", "MaxKeys": 1})
        assert client.get("/readyz").status_code == 200
        stubber.add_response(
            "put_object", {}, {"Bucket": bucket, "Key": ANY, "Body": b"hello", "ContentType": "text/plain"}
        )
        item_id = client.post("/api/items", json={"title": "with file"}).json()["id"]
        path = f"/api/items/{item_id}/attachment"
        assert client.get(path, follow_redirects=False).status_code == 404
        assert client.post(path, files={"file": ("episode.txt", b"hello", "text/plain")}).status_code == 200
        response = client.get(path, follow_redirects=False)
        stubber.assert_no_pending_responses()

    assert response.status_code == 307
    assert response.headers["cache-control"] == "no-store"
    url = urlsplit(response.headers["location"])
    assert url.scheme == "https"
    assert url.hostname == f"{bucket}.s3.amazonaws.com"
    assert url.path.startswith(f"/attachments/{item_id}/")
    query = parse_qs(url.query)
    assert query["X-Amz-Expires"] == ["300"]
    assert query["X-Amz-Signature"][0]
    assert query["response-content-disposition"] == ['attachment; filename="episode.txt"']


def test_metrics(client):
    client.post("/api/items", json={"title": "m"})
    body = client.get("/metrics").text
    assert "http_requests_total" in body
    assert "items_total 1.0" in body
    assert "db_up 1.0" in body


def test_password_checker(client):
    weak = client.post("/api/admin/check-password", json={"password": "password"}).json()
    assert weak["ok"] is False
    assert weak["rules"]["not_common"] is False
    assert check_password("Str0ng!Passw0rd#2026")["ok"] is True
    assert check_password("Short1!", min_length=12)["rules"]["min_length"] is False


@pytest.mark.parametrize(
    ("password", "length", "accepted", "has_symbol"),
    [
        ("CloudPodcast26A", 15, False, False),
        ("CloudPodcast26Ab", 16, True, False),
        ("CloudPodcast26A!", 16, True, True),
    ],
)
def test_variant_password_policy(app_env, monkeypatch, password, length, accepted, has_symbol):
    monkeypatch.setenv("PASSWORD_MIN_LENGTH", "16")
    monkeypatch.setenv("PASSWORD_REQUIRE_SYMBOL", "false")

    assert len(password) == length
    with TestClient(create_app()) as client:
        response = client.post("/api/admin/check-password", json={"password": password})

    assert response.status_code == 200
    result = response.json()
    assert result["ok"] is accepted
    assert result["min_length"] == 16
    assert result["require_symbol"] is False
    assert result["rules"]["min_length"] is accepted
    assert result["rules"]["has_symbol"] is has_symbol


def test_required_password_symbol(app_env, monkeypatch):
    monkeypatch.setenv("PASSWORD_REQUIRE_SYMBOL", "true")
    with TestClient(create_app()) as client:
        missing = client.post("/api/admin/check-password", json={"password": "CloudPodcast2026Ab"}).json()
        assert missing["require_symbol"] is True
        assert missing["ok"] is False
        present = client.post("/api/admin/check-password", json={"password": "CloudPodcast2026Ab!"}).json()
        assert present["ok"] is True


def test_invalid_password_symbol_setting(app_env, monkeypatch):
    monkeypatch.setenv("PASSWORD_REQUIRE_SYMBOL", "sometimes")
    with pytest.raises(ConfigError, match="PASSWORD_REQUIRE_SYMBOL"):
        load_settings()


def test_secret_key_required(monkeypatch):
    monkeypatch.setenv("DB_URL", "sqlite://")
    monkeypatch.setenv("SECRET_KEY", "too-short")
    with pytest.raises(ConfigError):
        load_settings()


def test_secrets_from_files(tmp_path, monkeypatch):
    (tmp_path / "key").write_text(GOOD_KEY + "\n")
    (tmp_path / "pw").write_text("p@ss/word")
    monkeypatch.delenv("SECRET_KEY", raising=False)
    monkeypatch.setenv("SECRET_KEY_FILE", str(tmp_path / "key"))
    monkeypatch.setenv("DB_PASSWORD_FILE", str(tmp_path / "pw"))
    monkeypatch.setenv("DB_URL", "postgresql+psycopg://app_rw:${DB_PASSWORD}@db:5432/campus")
    s = load_settings()
    assert s.secret_key == GOOD_KEY
    assert s.db_url == "postgresql+psycopg://app_rw:p%40ss%2Fword@db:5432/campus"
    assert s.db_engine == "postgresql"
