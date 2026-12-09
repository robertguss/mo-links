module OwnerAuth
expose AuthConfigError(..),
OwnerConfig(..),
owner_member_id,
session_cookie_name,
config_from_env,
verify_owner_password,
verify_bearer_token,
create_owner_session,
load_owner_session,
revoke_owner_session,
verify_csrf_request,
login_redirect,
logout_redirect
use Auth
use Crypto
use Csrf
use HttpServer
use Session

owner_member_id = "owner"
session_cookie_name = "mo_links_session"
default_ttl_seconds = 1209600
min_session_secret_bytes = 16

enum AuthConfigError
  MissingEnv(name: Text)
  WeakSessionSecret
  KeyDerivationFailed
end

struct OwnerConfig
  password_hash: Text
  session_key: Bytes
  api_token: Option(Text)
  session_config: Session.SessionConfig
end

fn parse_secure_cookie_flag(raw: Option(Text)) : Bool
  examples
    parse_secure_cookie_flag(None)
    parse_secure_cookie_flag(Some("true"))
    parse_secure_cookie_flag(Some("1"))
    not parse_secure_cookie_flag(Some("false"))
    not parse_secure_cookie_flag(Some("0"))
  end

  case raw
    None: true
    Some(v):
      norm = v.trim.ascii_lowercase
      norm != "false" and norm != "0"
  end
end

fn derive_session_key(secret: Text) : Result(Bytes, AuthConfigError)
  raw_bytes = secret.bytes
  return Error(WeakSessionSecret) if raw_bytes.size < min_session_secret_bytes
  derived = try Crypto.hkdf_sha256(
    raw_bytes,
    "mo-links:salt:v1".bytes,
    "mo-links:session-key:v1".bytes,
    32
  ).or_fail(KeyDerivationFailed)
  return Error(KeyDerivationFailed) if derived.size != 32
  Ok(derived)
end

fn config_from_env(env: Env) : Result(OwnerConfig, AuthConfigError)
  raw_hash = (env.get("MO_LINKS_OWNER_PASSWORD_HASH") or "").trim
  return Error(MissingEnv(name: "MO_LINKS_OWNER_PASSWORD_HASH")) if raw_hash.empty?

  raw_secret = (env.get("MO_LINKS_SESSION_SECRET") or "").trim
  return Error(MissingEnv(name: "MO_LINKS_SESSION_SECRET")) if raw_secret.empty?
  session_key = try derive_session_key(raw_secret)

  api_token = case env.get("MO_LINKS_API_TOKEN")
    None: None
    Some(t):
      clean = t.trim
      if clean.empty?: None else: Some(clean)
  end

  secure? = parse_secure_cookie_flag(env.get("MO_LINKS_SECURE_COOKIES"))
  sess_cfg = Session.SessionConfig(
    cookie_name: session_cookie_name,
    ttl_seconds: default_ttl_seconds,
    secure?: secure?
  )

  Ok(
    OwnerConfig(
      password_hash: raw_hash,
      session_key: session_key,
      api_token: api_token,
      session_config: sess_cfg
    )
  )
end

fn verify_owner_password(cfg: OwnerConfig, candidate: Text) : Bool
  return false if candidate.empty?
  Auth.verify_password(candidate, cfg.password_hash)
end

fn verify_bearer_token(cfg: OwnerConfig, req: HttpServer.Request) : Bool
  expected = case cfg.api_token
    Some(t): t
    None: return false
  end
  presented = case req.bearer_token
    Some(t): t
    None: return false
  end
  return false if expected.empty? or presented.empty?
  Crypto.constant_time_eq?(presented.bytes, expected.bytes)
end

fn create_owner_session(db: Sqlite.Database, rng: SecureRandom, clock: Clock, cfg: OwnerConfig) : Result(
  (Session.Session, Text),
  Session.SessionError
)
  Session.create(db, rng, clock, cfg.session_key, owner_member_id, cfg.session_config)
end

fn load_owner_session(req: HttpServer.Request, db: Sqlite.Database, clock: Clock, cfg: OwnerConfig) : Result(
  Option(Session.Session),
  Session.SessionError
)
  loaded = try Session.load(req, db, clock, cfg.session_key, cfg.session_config)
  case loaded
    None: Ok(None)
    Some(sess):
      if Crypto.constant_time_eq?(sess.member_id.bytes, owner_member_id.bytes)
        Ok(Some(sess))
      else
        Ok(None)
      end
  end
end

fn revoke_owner_session(db: Sqlite.Database, session: Session.Session) : Result(Unit, SqliteError)
  Session.revoke(db, session.id)
end

fn verify_csrf_request(req: HttpServer.Request, form_csrf: Option(Text), session: Session.Session) : Bool
  return true if Csrf.safe_method?(req)
  return true if Csrf.verify(req, session)
  case form_csrf
    Some(tok): Csrf.verify_token(tok.trim, session)
    None: false
  end
end

fn login_redirect(to: Text, session: Session.Session, cookie_val: Text, cfg: OwnerConfig) : HttpServer
  .Response
  Auth.login_response(HttpServer.redirect_see_other(to), session, cookie_val, cfg.session_config)
end

fn logout_redirect(to: Text, cfg: OwnerConfig) : HttpServer.Response
  Auth.logout_response(HttpServer.redirect_see_other(to), cfg.session_config)
end

fn must_ok_auth(res: Result(A, B)) : A
  case res
    Ok(v): v
    Error(_): stop "unexpected owner auth test error"
  end
end

test "config_from_env enforces required env vars, strong secret, and secure cookie defaults"
  rng = SecureRandom.seeded(11)
  pw_hash = must_ok_auth(Auth.hash_password(rng, "correct-horse-battery"))

  assert config_from_env(Env.of({})) == Error(MissingEnv(name: "MO_LINKS_OWNER_PASSWORD_HASH"))
  assert config_from_env(Env.of({"MO_LINKS_OWNER_PASSWORD_HASH": pw_hash})) ==
    Error(MissingEnv(name: "MO_LINKS_SESSION_SECRET"))
  assert config_from_env(
    Env.of({"MO_LINKS_OWNER_PASSWORD_HASH": pw_hash, "MO_LINKS_SESSION_SECRET": "too-short"})
  ) ==
    Error(WeakSessionSecret)

  cfg = must_ok_auth(
    config_from_env(
      Env.of({
        "MO_LINKS_OWNER_PASSWORD_HASH": pw_hash,
        "MO_LINKS_SESSION_SECRET": "a-very-strong-test-session-secret-32b",
        "MO_LINKS_API_TOKEN": "tok_test_value_12345"
      })
    )
  )
  assert cfg.session_key.size == 32
  assert cfg.session_config.secure?
  assert cfg.session_config.cookie_name == "mo_links_session"
  assert verify_owner_password(cfg, "correct-horse-battery")
  assert not verify_owner_password(cfg, "wrong-password")
  assert not verify_owner_password(cfg, "")
  assert verify_bearer_token(cfg, HttpServer.get("/").with_bearer("tok_test_value_12345"))
  assert not verify_bearer_token(cfg, HttpServer.get("/").with_bearer("tok_wrong"))
  assert not verify_bearer_token(cfg, HttpServer.get("/"))

  dev_cfg = must_ok_auth(
    config_from_env(
      Env.of({
        "MO_LINKS_OWNER_PASSWORD_HASH": pw_hash,
        "MO_LINKS_SESSION_SECRET": "a-very-strong-test-session-secret-32b",
        "MO_LINKS_SECURE_COOKIES": "false"
      })
    )
  )
  assert not dev_cfg.session_config.secure?
  assert not verify_bearer_token(dev_cfg, HttpServer.get("/").with_bearer("anything"))
end

test "session lifecycle and CSRF verification via header or form token"
  sql = Sqlite.fake()
  db = must_ok_auth(sql.open("owner-auth.sqlite"))
  _init = must_ok_auth(Session.init_schema(db))
  rng = SecureRandom.seeded(19)
  t0 = Time.parse("2026-12-09T12:00:00Z") or stop "t0"
  clock = Clock.fixed(t0)
  pw_hash = must_ok_auth(Auth.hash_password(rng, "owner-pass"))
  cfg = must_ok_auth(
    config_from_env(
      Env.of({
        "MO_LINKS_OWNER_PASSWORD_HASH": pw_hash,
        "MO_LINKS_SESSION_SECRET": "session-secret-for-lifecycle-test"
      })
    )
  )

  (sess, cval) = must_ok_auth(create_owner_session(db, rng, clock, cfg))
  req_authed = HttpServer.get("/").with_header("Cookie", "mo_links_session=#{cval}")
  assert must_ok_auth(load_owner_session(req_authed, db, clock, cfg)) == Some(sess)

  assert verify_csrf_request(HttpServer.get("/"), None, sess)
  assert not verify_csrf_request(HttpServer.post("/logout"), None, sess)
  assert not verify_csrf_request(HttpServer.post("/logout"), Some("wrong"), sess)
  assert verify_csrf_request(HttpServer.post("/logout"), Some(sess.csrf_token), sess)
  assert verify_csrf_request(
    HttpServer.post("/logout").with_header("X-XSRF-TOKEN", sess.csrf_token),
    None,
    sess
  )

  _rev = must_ok_auth(revoke_owner_session(db, sess))
  assert must_ok_auth(load_owner_session(req_authed, db, clock, cfg)) == None
end
