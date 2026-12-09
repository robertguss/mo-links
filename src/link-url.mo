module LinkUrl
expose UrlError(..), ParsedLinkUrl(..), canonicalize, extract_domain, check_fetch_url, public_host?
use Url

enum UrlError
  EmptyUrl
  MalformedUrl
  UnsupportedScheme(scheme: Text)
  CredentialsNotAllowed
  MalformedHost(host: Text)
  InvalidPort
  PrivateOrLocalHost(host: Text)
end

struct ParsedLinkUrl
  canonical_url: Text
  scheme: Text
  host: Text
  port: Option(Int)
  domain: Text
end

fn tracking_param?(key: Text) : Bool
  examples
    tracking_param?("utm_source")
    tracking_param?("UTM_CAMPAIGN")
    tracking_param?("fbclid")
    tracking_param?("gclid")
    not tracking_param?("page")
    not tracking_param?("q")
  end

  k = key.ascii_lowercase
  return true if k.starts_with?("utm_")
  k == "fbclid" or
    k == "gclid" or
    k == "dclid" or
    k == "gbraid" or
    k == "wbraid" or
    k == "msclkid" or
    k == "mc_cid" or
    k == "mc_eid" or
    k == "igshid" or
    k == "yclid" or
    k == "ref_src" or
    k == "ref_url" or
    k == "_hsenc" or
    k == "_hsmi" or
    k == "mkt_tok"
end

fn normalize_path(path: Text) : Text
  examples
    normalize_path("") == ""
    normalize_path("/") == ""
    normalize_path("///") == ""
    normalize_path("/articles/mo/") == "/articles/mo"
    normalize_path("/articles/mo///") == "/articles/mo"
    normalize_path("/a/b") == "/a/b"
  end

  promise "normalize_path is idempotent and never ends with a slash"
    normalize_path(result) == result and not result.ends_with?("/")
  end

  var current = path
  while current.ends_with?("/")
    current = current.drop_suffix("/") or break
  end
  current
end

fn parse_decimal_octet(part: Text) : Option(Int)
  return None if part.empty? or part.byte_count > 3
  return None if part.byte_count > 1 and part.starts_with?("0")
  for ch in part.chars
    return None if not ch.ascii_digit?
  end
  n = try part.to_int
  return None if n < 0 or n > 255
  Some(n)
end

fn parse_ipv4(host: Text) : Option((Int, Int, Int, Int))
  parts = host.split(".")
  return None if parts.size != 4
  a = try parse_decimal_octet(parts.get(0) or "")
  b = try parse_decimal_octet(parts.get(1) or "")
  c = try parse_decimal_octet(parts.get(2) or "")
  d = try parse_decimal_octet(parts.get(3) or "")
  Some((a, b, c, d))
end

fn hex_digit_value(ch: Char) : Option(Int)
  code = ch.code
  return Some(code - 48) if code >= 48 and code <= 57
  return Some(code - 97 + 10) if code >= 97 and code <= 102
  return Some(code - 65 + 10) if code >= 65 and code <= 70
  None
end

fn parse_hextet(part: Text) : Option(Int)
  return None if part.empty? or part.byte_count > 4
  var acc = 0
  for ch in part.chars
    d = try hex_digit_value(ch)
    acc = acc * 16 + d
  end
  Some(acc)
end

fn parse_ipv6_group_list(raw: Text) : Option(List(Int))
  return Some([]) if raw.empty?
  parts = raw.split(":")
  var out = []
  var idx = 0
  while idx < parts.size
    part = parts.get(idx) or ""
    if part.contains?(".")
      return None if idx != parts.size - 1
      (a, b, c, d) = try parse_ipv4(part)
      out = out.append(a * 256 + b).append(c * 256 + d)
    else
      val = try parse_hextet(part)
      out = out.append(val)
    end
    idx += 1
  end
  Some(out)
end

fn parse_ipv6(host: Text) : Option(List(Int))
  return None if host.empty? or host.contains?("%") or host.contains?(" ")
  double_parts = host.split("::")
  return None if double_parts.size > 2
  if double_parts.size == 1
    groups = try parse_ipv6_group_list(host)
    return None if groups.size != 8
    Some(groups)
  else
    left_raw = double_parts.get(0) or ""
    right_raw = double_parts.get(1) or ""
    return None if left_raw.contains?(".")
    left = try parse_ipv6_group_list(left_raw)
    right = try parse_ipv6_group_list(right_raw)
    missing = 8 - left.size - right.size
    return None if missing < 1
    var out = left
    var i = 0
    while i < missing
      out = out.append(0)
      i += 1
    end
    for v in right
      out = out.append(v)
    end
    Some(out)
  end
end

fn public_ipv4?(a: Int, b: Int, c: Int, d: Int) : Bool
  return false if a < 0 or a > 255 or b < 0 or b > 255 or c < 0 or c > 255 or d < 0 or d > 255
  return false if a == 0
  return false if a == 10
  return false if a == 100 and b >= 64 and b <= 127
  return false if a == 127
  return false if a == 169 and b == 254
  return false if a == 172 and b >= 16 and b <= 31
  return false if a == 192 and b == 0 and c == 0
  return false if a == 192 and b == 168
  return false if a == 198 and (b == 18 or b == 19)
  return false if a >= 224
  true
end

fn public_ipv6_groups?(groups: List(Int)) : Bool
  return false if groups.size != 8
  h0 = groups.get(0) or 0
  h1 = groups.get(1) or 0
  h2 = groups.get(2) or 0
  h3 = groups.get(3) or 0
  h4 = groups.get(4) or 0
  h5 = groups.get(5) or 0
  h6 = groups.get(6) or 0
  h7 = groups.get(7) or 0

  return false if h0 >= 64512 and h0 <= 65023
  return false if h0 >= 65152 and h0 <= 65279
  return false if h0 >= 65280
  return false if h0 == 256 and h1 == 0 and h2 == 0 and h3 == 0
  return false if h0 == 8193 and h1 == 0
  return false if h0 == 100 and h1 == 65435 and h2 == 1

  if h0 == 0 and h1 == 0 and h2 == 0 and h3 == 0 and h4 == 0 and (h5 == 0 or h5 == 65535)
    return false if h5 == 0 and h6 == 0 and (h7 == 0 or h7 == 1)
    return public_ipv4?(h6 / 256, h6 % 256, h7 / 256, h7 % 256)
  end

  if h0 == 100 and h1 == 65435 and h2 == 0 and h3 == 0 and h4 == 0 and h5 == 0
    return public_ipv4?(h6 / 256, h6 % 256, h7 / 256, h7 % 256)
  end

  if h0 == 8194
    return public_ipv4?(h1 / 256, h1 % 256, h2 / 256, h2 % 256)
  end

  true
end

fn numeric_like_label?(label: Text) : Bool
  return false if label.empty?
  lower = label.ascii_lowercase
  if lower.starts_with?("0x")
    rest = lower.drop_prefix("0x") or ""
    return false if rest.empty?
    return rest.chars.all?(fn(ch) hex_digit_value(ch) != None end)
  end
  lower.chars.all?(fn(ch) ch.ascii_digit? end)
end

fn valid_dns_label?(label: Text) : Bool
  return false if label.empty? or label.byte_count > 63
  return false if label.starts_with?("-") or label.ends_with?("-")
  label.chars.all?(fn(ch) ch.ascii_letter? or ch.ascii_digit? or ch == '-' end)
end

fn valid_host_syntax?(host: Text) : Bool
  return false if host.empty? or host.byte_count > 253
  if host.contains?(":")
    return parse_ipv6(host) != None
  end
  cleaned = host.drop_suffix(".") or host
  return false if cleaned.empty?
  labels = cleaned.split(".")
  return false if labels.any?(fn(l) not valid_dns_label?(l) end)
  if labels.all?(fn(l) numeric_like_label?(l) end)
    return parse_ipv4(cleaned) != None
  end
  true
end

fn strip_trailing_dot(host: Text) : Text
  host.drop_suffix(".") or host
end

fn public_host?(raw_host: Text) : Bool
  examples
    public_host?("example.com")
    public_host?("docs.mo-lang.org")
    public_host?("93.184.216.34")
    public_host?("2606:4700:4700::1111")
    not public_host?("localhost")
    not public_host?("sub.localhost")
    not public_host?("127.0.0.1")
    not public_host?("0.0.0.0")
    not public_host?("10.0.0.1")
    not public_host?("172.16.0.1")
    not public_host?("192.168.1.1")
    not public_host?("169.254.169.254")
    not public_host?("::1")
    not public_host?("fe80::1")
    not public_host?("fc00::1")
    not public_host?("fd12:3456::1")
    not public_host?("::ffff:127.0.0.1")
    not public_host?("::ffff:169.254.169.254")
    not public_host?("2130706433")
    not public_host?("0177.0.0.1")
    not public_host?("0x7f.0.0.1")
    not public_host?("intranet")
  end

  host = raw_host.trim.ascii_lowercase
  return false if not valid_host_syntax?(host)

  if host.contains?(":")
    return case parse_ipv6(host)
      Some(groups): public_ipv6_groups?(groups)
      None: false
    end
  end

  cleaned = strip_trailing_dot(host)
  case parse_ipv4(cleaned)
    Some((a, b, c, d)): return public_ipv4?(a, b, c, d)
    None: Unit
  end

  return false if cleaned == "localhost" or cleaned.ends_with?(".localhost")
  return false if cleaned.ends_with?(".local") or cleaned.ends_with?(".internal")
  return false if cleaned == "metadata.goog" or cleaned.ends_with?(".metadata.goog")
  return false if not cleaned.contains?(".")

  labels = cleaned.split(".")
  tld = labels.last or ""
  return false if numeric_like_label?(tld)
  true
end

fn display_domain(host: Text) : Text
  cleaned = strip_trailing_dot(host)
  if cleaned.starts_with?("www.")
    rest = cleaned.drop_prefix("www.") or cleaned
    return rest if rest.contains?(".")
  end
  cleaned
end

fn parse_normalized(raw: Text) : Result(ParsedLinkUrl, UrlError)
  trimmed = raw.trim
  return Error(EmptyUrl) if trimmed.empty?
  return Error(MalformedUrl) if trimmed.contains?("\r") or
    trimmed.contains?("\n") or
    trimmed.contains?("\u{0}")

  parsed = try Url.parse(trimmed).or_fail(MalformedUrl)
  scheme = parsed.scheme.ascii_lowercase
  if scheme != "http" and scheme != "https"
    return Error(UnsupportedScheme(scheme: scheme))
  end

  return Error(CredentialsNotAllowed) if parsed.userinfo != None

  raw_host = try parsed.host.or_fail(MalformedHost(host: ""))
  host_lower = raw_host.ascii_lowercase
  normalized_host = if host_lower.contains?(":"): host_lower else: strip_trailing_dot(host_lower)
  return Error(MalformedHost(host: raw_host)) if not valid_host_syntax?(normalized_host)

  explicit_port = case parsed.port_text
    None: None
    Some(pt):
      if pt.empty?
        None
      else
        p = try parsed.port.or_fail(InvalidPort)
        return Error(InvalidPort) if p < 1 or p > 65535
        is_default? = (scheme == "http" and p == 80) or (scheme == "https" and p == 443)
        if is_default?: None else: Some(p)
      end
  end

  clean_path = normalize_path(parsed.path)
  kept_params = case parsed.query
    None: []
    Some(_):
      raw_params = try parsed.query_params.or_fail(MalformedUrl)
      raw_params.filter(fn(pair) not tracking_param?(pair.0) end)
  end

  authority_host = if normalized_host.contains?(":"): "[#{normalized_host}]" else: normalized_host
  port_suffix = case explicit_port
    Some(p): ":#{p}"
    None: ""
  end
  query_suffix = if kept_params.empty?: "" else: "?#{Url.encode_query(kept_params)}"
  canon = "#{scheme}://#{authority_host}#{port_suffix}#{clean_path}#{query_suffix}"

  Ok(
    ParsedLinkUrl(
      canonical_url: canon,
      scheme: scheme,
      host: normalized_host,
      port: explicit_port,
      domain: display_domain(normalized_host)
    )
  )
end

fn canonicalize(raw: Text) : Result(Text, UrlError)
  examples
    canonicalize("  HTTPS://Example.COM:443/articles/mo/?utm_source=hn&id=7&fbclid=abc#top  ") ==
      Ok("https://example.com/articles/mo?id=7")
    canonicalize("http://example.com:80/") == Ok("http://example.com")
    canonicalize("https://example.com:8443/path/?gclid=123") == Ok("https://example.com:8443/path")
    canonicalize("file:///etc/passwd") == Error(UnsupportedScheme(scheme: "file"))
    canonicalize("javascript://alert(1)") == Error(UnsupportedScheme(scheme: "javascript"))
    canonicalize("https://user:pass@example.com/a") == Error(CredentialsNotAllowed)
  end

  promise "canonicalize is idempotent"
    case result
      Ok(canon): canonicalize(canon) == Ok(canon)
      Error(_): true
    end
  end

  parsed = try parse_normalized(raw)
  Ok(parsed.canonical_url)
end

fn extract_domain(raw: Text) : Result(Text, UrlError)
  examples
    extract_domain("https://www.Example.COM/posts/1") == Ok("example.com")
    extract_domain("https://docs.mo-lang.org/guide") == Ok("docs.mo-lang.org")
  end

  parsed = try parse_normalized(raw)
  Ok(parsed.domain)
end

fn check_fetch_url(raw: Text) : Result(ParsedLinkUrl, UrlError)
  examples
    check_fetch_url("https://example.com/articles/1?utm_medium=email#bio") ==
      Ok(
        ParsedLinkUrl(
          canonical_url: "https://example.com/articles/1",
          scheme: "https",
          host: "example.com",
          port: None,
          domain: "example.com"
        )
      )
    check_fetch_url("http://127.0.0.1:8080/admin") == Error(PrivateOrLocalHost(host: "127.0.0.1"))
    check_fetch_url("http://169.254.169.254/latest/meta-data/") ==
      Error(PrivateOrLocalHost(host: "169.254.169.254"))
    check_fetch_url("http://[::1]/") == Error(PrivateOrLocalHost(host: "::1"))
    check_fetch_url("https://user:secret@example.com/") == Error(CredentialsNotAllowed)
    check_fetch_url("file:///etc/passwd") == Error(UnsupportedScheme(scheme: "file"))
  end

  promise "check_fetch_url only approves canonical http or https public hosts"
    case result
      Ok(parsed): (parsed.scheme == "http" or parsed.scheme == "https") and
        public_host?(parsed.host) and
        canonicalize(parsed.canonical_url) == Ok(parsed.canonical_url)
      Error(_): true
    end
  end

  parsed = try parse_normalized(raw)
  return Error(PrivateOrLocalHost(host: parsed.host)) if not public_host?(parsed.host)
  Ok(parsed)
end

fn roundtrip_http_url(https?: Bool, slug: Text, keep_val: Text, track_val: Text) : Result(
  Text,
  UrlError
)
  promise "generated public URLs canonicalize idempotently and drop tracking params"
    case result
      Ok(canon): canonicalize(canon) == Ok(canon) and
        not canon.contains?("utm_source=") and
        not canon.contains?("#")
      Error(_): true
    end
  end

  scheme = if https?: "HTTPS" else: "HTTP"
  default_port = if https?: ":443" else: ":80"
  clean_slug = slug.chars.filter(fn(c) c.ascii_letter? or c.ascii_digit? or c == '-' end).take(16)
  clean_keep = keep_val.chars.filter(
    fn(c) c.ascii_letter? or c.ascii_digit? or c == '-' or c == '_' end
  ).take(16)
  clean_track = track_val.chars.filter(fn(c) c.ascii_letter? or c.ascii_digit? end).take(12)
  seg = Text.from_chars(clean_slug)
  path = if seg.empty?: "/" else: "/#{seg}/"
  qs = Url.encode_query([
    ("utm_source", Text.from_chars(clean_track)),
    ("q", Text.from_chars(clean_keep)),
    ("fbclid", Text.from_chars(clean_track))
  ])
  raw = " #{scheme}://Example.COM#{default_port}#{path}?#{qs}#frag "
  canonicalize(raw)
end

test "canonicalize handles round-trips, ports, tracking params, fragments, and IPv6"
  assert canonicalize("https://EXAMPLE.com/") == Ok("https://example.com")
  assert canonicalize("https://example.com:443") == Ok("https://example.com")
  assert canonicalize("http://example.com:80/a/b/?utm_source=x&utm_medium=y#frag") ==
    Ok("http://example.com/a/b")
  assert canonicalize("https://example.com/search?q=mo+lang&fbclid=1&gclid=2&page=2") ==
    Ok("https://example.com/search?q=mo%2Blang&page=2")
  assert canonicalize("https://example.com/search?q=mo%20lang&utm_campaign=launch&page=2") ==
    Ok("https://example.com/search?q=mo%20lang&page=2")
  assert canonicalize("https://[2606:4700:4700::1111]:443/docs/?mc_cid=9#top") ==
    Ok("https://[2606:4700:4700::1111]/docs")
  assert canonicalize("https://example.com:8443/api/") == Ok("https://example.com:8443/api")
  assert canonicalize("   ") == Error(EmptyUrl)
  assert canonicalize("https://example.com:99999/") == Error(InvalidPort)
  assert canonicalize("https://example.com:0/") == Error(InvalidPort)
  assert canonicalize("not a url") == Error(MalformedUrl)
  assert roundtrip_http_url(true, "mo-lang", "search", "hn") ==
    Ok("https://example.com/mo-lang?q=search")
end

test "SSRF guard rejects loopback, private IPv4/IPv6, metadata, bypass encodings, schemes, and credentials"
  blocked_hosts = [
    "http://localhost/",
    "http://localhost:3000/api",
    "http://LOCALHOST./",
    "http://api.localhost/",
    "http://printer.local/",
    "http://service.internal/",
    "http://metadata/",
    "http://metadata.google.internal/computeMetadata/v1/",
    "http://0.0.0.0/",
    "http://127.0.0.1/",
    "http://127.255.255.254/",
    "http://10.0.0.1/",
    "http://10.255.0.5/",
    "http://172.16.0.1/",
    "http://172.31.255.254/",
    "http://192.168.0.1/",
    "http://192.168.1.42/",
    "http://100.64.0.1/",
    "http://169.254.169.254/latest/meta-data/",
    "http://224.0.0.1/",
    "http://255.255.255.255/",
    "http://[::]/",
    "http://[::1]/",
    "http://[0:0:0:0:0:0:0:1]/",
    "http://[fe80::1]/",
    "http://[fc00::1]/",
    "http://[fd00:1234::1]/",
    "http://[ff02::1]/",
    "http://[::ffff:127.0.0.1]/",
    "http://[::ffff:7f00:1]/",
    "http://[::ffff:169.254.169.254]/",
    "http://[::ffff:10.0.0.1]/",
    "http://[64:ff9b::10.0.0.1]/",
    "http://[2002:7f00:0001::1]/"
  ]
  for bad in blocked_hosts
    assert check_fetch_url(bad) is Error(PrivateOrLocalHost(host: _))
  end

  malformed_or_bypass = [
    "http://2130706433/",
    "http://0177.0.0.1/",
    "http://0x7f.0.0.1/",
    "http://127.1/",
    "http://-bad.example.com/",
    "http://bad-.example.com/",
    "http://bad..example.com/",
    "http://[fe80::1%25eth0]/",
    "data:text/html,<script>alert(1)</script>"
  ]
  for bad in malformed_or_bypass
    assert check_fetch_url(bad) is Error(_)
  end

  bad_schemes = [
    "file:///etc/passwd",
    "javascript://alert(1)",
    "javascript:alert(1)",
    "data:text/plain,hello",
    "ftp://example.com/file.txt",
    "gopher://127.0.0.1:6379/_INFO"
  ]
  for bad in bad_schemes
    assert check_fetch_url(bad) is Error(UnsupportedScheme(scheme: _))
  end

  assert check_fetch_url("https://alice:secret@example.com/private") == Error(CredentialsNotAllowed)
  assert check_fetch_url("https://alice@example.com/private") == Error(CredentialsNotAllowed)

  assert check_fetch_url("https://93.184.216.34/page") is Ok(_)
  assert check_fetch_url("https://172.32.0.1/page") is Ok(_)
  assert check_fetch_url("https://[2606:4700:4700::1111]/") is Ok(_)
  assert check_fetch_url("https://[::ffff:93.184.216.34]/") is Ok(_)
end
